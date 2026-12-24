; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; dume.s - Dume: a first-person engine for Doom-format maps, on VIC-X.
;
; An engine of its own, written for this machine, that plays a map of the
; free Freedoom game data (converted by ../tools/dume_conv.py; the WAD is
; not in this repository, see build.py).  It draws the way id Tech 1 does,
; front to back through the map's BSP tree, but every pixel is put down by
; VIC-X's DMA engine:
;
;   - the 6502 walks the BSP, culls subtrees by their bounding boxes, and
;     fetches each visible subsector's segs from XRAM with the REU;
;   - for each seg it works out, column by column, which rows are wall
;     (upper, lower or middle texture) and which are floor or ceiling;
;   - each piece of wall becomes a record for a scaled copy (a texture
;     column in XRAM, pre-shaded, to a column of the 160-wide 8-bit bitmap
;     in VRAM, the step set by the distance), each floor or ceiling span a
;     record for a fill (spans in neighbouring columns that match are
;     merged into one rectangle);
;   - at the end of the frame 2D DMA copies scatter the records into a
;     fill list and a piece list in VRAM, 32 bytes a descriptor, and two
;     DMA_CMD writes run them into the back buffer; the 6502 goes on to the
;     next frame meanwhile.
;
; The maths is 16- and 24-bit fixed point with log2/exp tables for products
; and quotients (VIC-X v1 has no maths unit) and exact quarter-square
; products where the error would show.  ../tools/dume_model.py is the
; same engine in Python: the blueprint, and the way to check this one.
;
; On top of the renderer is a game (dume_game.s, dume_spr.s, dume_ai.s):
; the map's doors, lifts and exit switch, its things as sprites, monsters,
; three weapons and a status bar on the VIC-II's text screen under a
; 160x168 view.  The BSP nodes are fetched from XRAM like the subsectors,
; which leaves C64 RAM for all that.
; Sound effects are made on the SID's three voices (snd_play).
; A map with more sectors than a byte numbers is played in zones, each with
; data of its own, loaded as the viewer walks into a sector of another;
; the exit loads the next map's REU image and program (dume_zone.s).
;
; Controls (joystick in port 2, and the keyboard):
;   up, down        walk
;   left, right     turn; step sideways while C= is held
;   fire            shoot (the fist, when the ammunition is out)
;   space           use: doors, lifts, switches
;   , and .         step sideways
;   1, 2, 3         fist, pistol, shotgun
;   F1              detail: automatic, high, low
;   F3              window: narrow (128 columns of the 160; it starts so), full
;   F5              far walls: textured (it starts so), or flat, in their texture's average colour
;   F               the frame rate on the top row, or not (it starts off); in a match the top
;                   row has each player's name in its colour
;   + and -         test: the frame rate at which automatic detail goes low (walls two columns wide):
;                   + keeps high detail down to a lower rate, - goes low sooner
;   X               test: monsters in full detail when the walls are in low (it starts so), or as the walls
;   (the benchmark is a build of its own: DUME_BENCH)
;
; Dume stops with instructions and goes back to BASIC where it cannot run:
; no REU of 16 MB, its data not in the REU, a 6502 at 1 MHz (it counts
; a loop against VIC-X's frames after switching the turbo on), or, where
; there is a next level to load, the Ultimate's command interface off.  A
; build with DUME_SLOW, DUME_BENCH or DUME_JOYTEST runs at any speed and
; without the command interface (VICE has neither).
;
; Play starts at the map's start, with the Ultimate's turbo switched on if
; the Turbo Control setting gives programs its registers (turbo_on).
; The benchmark is a fixed camera path three times, at 1 MHz and with the
; Ultimate's turbo at $D031 = $0F and $8F (the 1 MHz pass takes over two
; minutes), with the timings left at RESULTS for reading back (see
; notes/dume-issues.md); play then starts with $D031 left at $8F.

NEED_XRAM_MB = 16
UCI_PATIENCE = 255                  ; a level's 16 MB image takes seconds, and in turbo the wait counts fast
FAIL_EXITS   = 1                    ; after a "this is missing" message: back to BASIC
DATA_NO_DISK = 1                    ; no disk holds the data (build.py, NO_DISK): say how to load the REU
NEED_FEAT    = VICX_FEAT_BITMAP | VICX_FEAT_BLITTER
CPU_TEXT     = $0400 + 0 * 40 + 32  ; top row, right
LD_IN        = $7C00                ; the loader's buffers: where the records and the
LD_OUT       = $9D00                ; RAM image go, which is copied in after loading
.include "kit.inc"                  ; the vicx-kit's start-up and loader (kit/asm)
.include "assets.inc"
.include "dume_map.inc"

.macro MOV16 src, dst
        lda src
        sta dst
        lda src + 1
        sta dst + 1
.endmacro

.assert DUME_DATA = 0, error, "the converter's XRAM addresses start at 0"
.assert log_hi = log_lo + $400, error, "log tables"
.assert exp_hi = exp_lo + $400, error, "exp tables"
.assert atan_hi = atan_lo + $400, error, "atan tables"
.assert sin_hi = sin_lo + $400, error, "sin tables"
.assert <sqr_lo = 0 && <sqr_hi = 0 && <sqm_lo = 0 && <sqm_hi = 0, error, "square tables"

; --- memory -------------------------------------------------------------------
BUF0    = $00000                ; three frame buffers in VRAM, 160 x 200; none
BUF1    = $07D00                ; crosses a 64 KB line, so a record's third
BUF2    = $10000                ; address byte is the buffer's
FLIST   = $17E00                ; fill descriptors (list in VRAM)
PLIST   = $1A800                ; scaled-copy descriptors
.assert PLIST + (MAXP + 1) * 32 <= $20000, error, "the lists run past VRAM"
MAXF    = 320                   ; fill records a frame
.ifdef FAR_S                            ; (a test build's: far walls flat from the start)
FAR_START = 1
.else
FAR_START = 0                   ; every wall textured to begin with
FAR_S   = 768                   ; a wall at a scale under this is drawn flat, when F5 switches that on
.endif
MAXW    = 448                   ; piece records a frame: the walls',
MAXS    = 255                   ; the sprites'
MAXP    = MAXW + MAXS
PREC    = $7600                 ; piece records, 11 bytes: descriptor +2-+12
FREC    = PREC + MAXW * 11      ; fill records, 7 bytes: +6-+12
.assert FREC + MAXF * 7 <= MAP_RAM0_C64, error, "records run into the RAM image"
NCACHE1 = FREC + MAXF * 7        ; the node cache's second half: 64 * 22 bytes after the fill records
.assert NCACHE1 + 64 * 22 <= MAP_RAM0_C64, error, "the node cache runs into the RAM image"
SPREC   = $D000                 ; the sprites' piece records and steps: the RAM under the I/O
SPSTEP  = SPREC + MAXS * 11
.assert SPSTEP + MAXS * 3 <= $E000, error, "sprite records run out of the RAM under the I/O"
PSTEP   = $F700                 ; the pieces' Y steps and start fractions: +26-+28
FVAL    = PSTEP + MAXW * 3      ; the fills' values: +18
.assert MAP_RAM1_C64 + MAP_RAM1_LEN <= PSTEP, error, "the RAM image runs into the steps"
vc_v    = FVAL + MAXF           ; the vertex cache: 64 places; view X and Z, 6 bytes,
vc_xl   = vc_v + 6 * 64         ; and the map x and y they are of
vc_xh   = vc_xl + 64
vc_yl   = vc_xh + 64
vc_yh   = NCACHE1 + 64 * 22
.assert vc_yl + 64 <= $FFF0, error, "the vertex cache runs into the vectors"
.assert vc_yh + 64 <= MAP_RAM0_C64, error, "the vertex cache runs into the RAM image"
RESULTS = $CF00                 ; benchmark results, read back over REST
VIEWH   = 168                   ; rows of the 3D view (the status bar is below)
VIEWC   = 84                    ; its centre row
WMARGIN = 16                    ; columns left out each side in the narrow window (128 of 160)
.ifdef TEST_X                           ; a test build's start
START_X   = TEST_X
START_Y   = TEST_Y
START_ANG = TEST_A
.else
START_X   = MAP_START_X
START_Y   = MAP_START_Y
START_ANG = MAP_START_ANG
.endif
NEAR    = 64                    ; near plane: 4 map units, 12.4
SMIN    = 200                   ; scale limits (4.12 rows per map unit)
SMAX    = 65000
PATHN   = 64                    ; frames along the camera path

REU_CMD  = $DF01
REU_C64  = $DF02
REU_ADDR = $DF04
REU_LEN  = $DF07
REU_CTRL = $DF0A

; seg record fields (dume_conv.py)
SG_V1X = 0
SG_V1Y = 2
SG_V2X = 4
SG_V2Y = 6
SG_U   = 8
SG_LEN = 10
SG_FS  = 12
SG_BS  = 13
SG_TM  = 14
SG_TU  = 15
SG_TL  = 16
SG_FL  = 17
SG_TT0 = 18
SG_TT1 = 19
SG_TT2 = 20
SG_YOFF = 21

; --- zero page -------------------------------------------------------------------
sqp1    = $02                   ; multiply: sqr_lo + a
sqp2    = $04                   ; sqr_hi + a
sqp3    = $06                   ; sqm_lo + ~a
sqp4    = $08                   ; sqm_hi + ~a
lgp     = $0A                   ; table pointer (low byte 0)
lv      = $0C                   ; lg input, 4 bytes
lr      = $10                   ; lg result, 2
ex      = $12                   ; exp input, 2 (signed)
er      = $14                   ; exp result, 4
t0      = $18                   ; scratch t0-t7
t1      = $19
t2      = $1A
t3      = $1B
t4      = $1C
t5      = $1D
t6      = $1E
t7      = $1F
ma      = $20                   ; 16x16 multiply: ma, mb -> mr (4)
mb      = $22
mr      = $24
msg     = $28                   ; sign of a product
px      = $29                   ; viewer x, y (map units), angle
py      = $2B
ang     = $2D
viewz   = $2F
cosv    = $31
sinv    = $33
lgcos   = $35
lgsin   = $37
csg     = $39                   ; $80: cos negative; bit 6: cos zero
ssg     = $3A
bgc     = $3B                   ; background ceiling and floor colours
bgf     = $3C
bufb    = $3D                   ; base of the buffer being drawn (16 bits)
frp     = $3F                   ; next fill record
fvp     = $41
nf      = $43                   ; fill records (16 bits)
prp     = $45                   ; next piece record
psp     = $47
np      = $49
node    = $4B
ssp     = $4D                   ; the seg record being drawn
nsolid  = $4F                   ; columns done
vx      = $50                   ; vertex in view space: X (3), Z (3)
vz      = $53
X1      = $56
Z1      = $59
X2      = $5C
Z2      = $5F
u1      = $62
u2      = $64
sx1     = $66                   ; screen x of the ends, 8.8 (3 bytes)
sx2     = $69
c1      = $6C
c2      = $6D
cc      = $6E                   ; the column
S1      = $6F
S2      = $71
US1     = $73                   ; 3 bytes
US2     = $76
dS      = $79                   ; 4 bytes, 16.16
dUS     = $7D                   ; 4 bytes, 24.8
Sacc    = $81
USacc   = $85
lgS     = $89
istep   = $8B
ucol    = $8D
shade   = $8F
lptr    = $90                   ; lighttab row of the seg's light
ylB     = $92                   ; rows, biased by one (0 = row -1)
yhB     = $93
ccB     = $94
fcB     = $95
midB    = $96
pk      = $97                   ; piece: which texture (0 mid, 1 upper, 2 lower)
py1     = $98                   ; piece rows
py2     = $99
fy1     = $9A                   ; fill rows
fn      = $9B
fcol    = $9C
fkind   = $9D
wside   = $9E
lgZ     = $9F
dvx     = $A1                   ; view transform: dx, dy and their logs
dvy     = $A3
lgdx    = $A5
lgdy    = $A7
sdx     = $A9                   ; sign/zero of dx, dy
sdy     = $AA
acc     = $AB                   ; 4-byte accumulator
pdx     = $AF                   ; point_angle: dx, dy; result
pdy     = $B1
pang    = $B3
tmp32   = $B5                   ; 4 bytes
stp     = $B9                   ; walk stack depth
rowR    = $C1                   ; row accumulators: top, bottom, high, low (16.16)
rowD    = $D1                   ; and their steps a column (to $E0)
lt2     = $BA                   ; lg's own scratch
lt3     = $BB
lt4     = $BC
lt5     = $BD
mt      = $BE                   ; the multiplies' own scratch (2)
xt      = $C0                   ; exp's own scratch
sprp    = $E1                   ; the lowest sprite record, and its step
spsp    = $E3
nstep   = $E5                   ; the game's steps: still to run before this frame is drawn,
vfdraw  = $E6                   ; the VIC-X frame the last frame's steps were worked out at,
fdt     = $E7                   ; VIC-X frames since the last frame (8 at most: detail_tick),
inp     = $E8                   ; the step's input byte (INP_*)
tpx     = $E9                   ; mon_delta's player: x, y, angle (md_one)
tpy     = $EB
tang    = $ED

.if .defined(DUME_JOYTEST) .or .defined(TEST_KIT)
TEST_TEXTLESS = 1               ; (test builds: the overlay's texts left out, for room)
.endif

; the players (stage 3 of notes/dume-multiplayer.md): records for NPL of
; them, the local one in the working set (px ... dmgt) between steps
.ifdef DUME_PROF
NPL       = 1                   ; (a profiling build is short of room: one)
.else
NPL       = 4
.endif

.if NPL > 1
; The players' arrays, in the cassette buffer ($0340-$03FF: nothing uses it
; while the game runs; the menu's trampoline is there only before it starts).
pl_rec  = $0340                 ; the players' records (PL_FIELDS), NPL * RECL
pl_on   = pl_rec + 4 * 22       ; 1: the slot plays
pl_inp  = pl_on + 4             ; its step's input byte
pl_th   = pl_inp + 4            ; the thing it is drawn as (another player)
msave   = pl_th + 4             ; mon_delta's nearest so far (mdx ... mdist)
mbest   = msave + 10
.assert mbest + 2 <= $0400, error, "the players' arrays run past the cassette buffer"
.endif

; the game's steps
.if .not (.defined(DUME_PROF) .or .defined(DUME_BENCH) .or .defined(DUME_NET))
DUME_RISE = 1                   ; skill 5's monsters rise again (dume_level.s): not in the measuring
                                ; builds, nor the network's (a match plays at skill 3)
.endif
.ifndef STEP_DT                         ; (a build may set them: STEP_DT=8 STEP_SLOW=1 is the old game in VICE)
STEP_DT   = 4                   ; VIC-X frames a step: 15 a second at 60 Hz (the board)
.endif
STEP_MAX  = 32 / STEP_DT        ; steps at most before a frame: slower than 1.9 frames a second the game slows
.ifndef STEP_SLOW
STEP_SLOW = 8 / STEP_DT         ; DUME_SLOW and DUME_JOYTEST: steps a frame, whatever the time (VICE: 8 VIC-X frames, as before)
.endif

; the network (stage 5 of notes/dume-multiplayer.md): the steps come from
; the relay into a ring.  DUME_NETTEST (VICE, with DUME_REPLAY and
; DUME_JOYTEST) fills it from the scripts instead, late and out of order.
.ifdef DUME_NETTEST
DUME_NET = 1
.if .not (.defined(DUME_REPLAY) .and .defined(DUME_JOYTEST))
.error "DUME_NETTEST needs DUME_REPLAY and DUME_JOYTEST"
.endif
.endif
.ifdef DUME_NET
.include "dume_net.inc"         ; RELAY_HOST, RELAY_PORT, NET_NAME, NET_GROUP (build.py)
.assert NPL = 4, error, "the network needs 4 player records"
RING      = 32                  ; steps held ahead (a power of 2)
RING_SH   = 5                   ; (its log 2: a step's tag is step >> RING_SH)
.ifndef NET_DELAY
NET_DELAY = 2                   ; the input delay (START's, over the relay)
.endif
; What a level's end leaves the next level's program (and the same level
; again), in page 2 after CARRY (nothing of the KERNAL's, BASIC's or the
; kit's start-up is there): how the level ended, START's names and every
; player's kit (pstat's 8, the keys 0), slots 0-3.
NCARRY    = $02B0
NC_NAMES  = NCARRY + 1
NC_KITS   = NC_NAMES + 32
.assert NC_KITS + 32 <= $0300, error, "NCARRY runs into the KERNAL's vectors"
NAME_W    = 8                   ; a name's columns on the top row: slot * 8 (the frame rate at 32)
NC_SOCK   = NC_KITS + 32        ; NC_JOIN and NC_KIT: the socket, left open for the next level
.assert NC_SOCK < $0300, error, "NCARRY runs into the KERNAL's vectors"
NC_ALONE  = $D0                 ; a game alone: the next level is alone too
NC_JOIN   = $D1                 ; a match the relay ended early: the next joins, no kits
NC_KIT    = $D3                 ; a match to the level's end: the next joins, the kits by name
; The menu's MULTIPLAYER line (dume_menu.s) leaves the relay's HELLO and
; OPEN_UDP here, made from the name, group and token (VICX.ID) and the
; relay (VICX.RLY): "MP", HELLO's 34 bytes (no cookie), then the command
; (its length first, as u_do takes it).  A level loaded without the menu
; (a test) puts the build's own there (net_lobby).  Kept for the next
; level; the KERNAL's page, not touched once the game runs ($02A6 is).
NB        = $0200
NB_HELLO  = NB + 2
NB_OPEN   = NB_HELLO + 34
.assert NB_OPEN + 5 + 63 + 1 <= $0277, error, "the menu's block runs into the keyboard buffer"
.endif

; the input byte (bit set: pressed)
INP_UP    = $01
INP_DOWN  = $02
INP_LEFT  = $04
INP_RIGHT = $08
INP_FIRE  = $10
INP_SIDE  = $20                 ; left and right step sideways (C=; , and . are this with left or right)
INP_USE   = $40                 ; use (space), newly pressed
INP_PICK  = INP_UP | INP_DOWN   ; both: a weapon's pick, its number in bits 2-4, and nothing else

.code
main:
        lda #$35                        ; RAM under BASIC and KERNAL, I/O on
        sta $01
        lda #<nmi
        sta $FFFA
        lda #>nmi
        sta $FFFB
        lda VICX_CAP_BLIT               ; scaled copy and lists in VRAM?
        and #VICX_BLIT_SCALED | VICX_BLIT_LIST
        cmp #VICX_BLIT_SCALED | VICX_BLIT_LIST
        beq :+
        lda #$37
        sta $01
        ldx #<msg_noblit
        ldy #>msg_noblit
        jmp demo_fail
:       lda VICX_CAP_VRAM
        cmp #$10
        bcs :+
        lda #$37
        sta $01
        ldx #<msg_noblit
        ldy #>msg_noblit
        jmp demo_fail
:
        lda VICX_CAP_BLIT               ; start fractions: where the build has them
        and #VICX_BLIT_FRACTION
        beq :+
        lda #$FF
:       sta fracmask
        jsr once
        jsr setup
        lda #1                          ; the narrow window to begin with (F3 changes it)
.ifdef TEST_WIDE
        lda #0                          ; (a test build's: the full window)
.endif
        sta narrow
        lda #1
        sta sprfull                     ; monsters in full detail (X changes it)
        lda #10                         ; automatic detail: low at 6 frames a second (+ and - change it)
        sta dlow
        lda #<FAR_S
        sta fars
        lda #>FAR_S
        sta fars + 1
        lda #FAR_START                  ; far walls textured (F5 makes them flat)
        sta farflat
        jsr ovl_get                     ; a new game (in the overlay)
        jsr ovl_init
.ifdef DUME_BENCH                       ; (the benchmark is a build of its own: no room for both)
        jsr bench
        jsr to_start
.endif
        jmp play

nmi:    rti

; --- sounds ----------------------------------------------------------------------
; Sound effects on the SID's three voices: each a waveform and envelope at a
; pitch that slides for so many frames, then released.  snd_tick runs in the
; frame IRQ; a new sound takes the voice with the least left to play.
; (Samples through the volume register were tried: static on the C64U's SID.
; A profiling or benchmark build has no room, and no use for sounds.)
.if .defined(DUME_PROF) .or .defined(DUME_BENCH) .or .defined(DUME_JOYTEST)
snd_tick: rts
snd_play: rts
SND_PISTOL = 0
SND_SHOTGN = 0
SND_PUNCH = 0
SND_DOROPN = 0
SND_LIFT = 0
SND_SWITCH = 0
SND_ITEM = 0
SND_PLPAIN = 0
SND_PLDETH = 0
SND_POPAIN = 0
SND_PODTH = 0
SND_BGDTH = 0
SND_SGTDTH = 0
SND_POSIT = 0
SND_BGSIT = 0
SND_SGTSIT = 0
SND_FIRSHT = 0
SND_CLAW = 0
SND_SGTATK = 0
SND_NOWAY = 0
.else
.macro SOUND name, ctrl, ad, sr, pitch, slide, frames
name = (* - snd_tab) / 7
        .byte ctrl | 1, ad, sr, pitch, <(slide), >(slide), frames
.endmacro
SW_TRI   = $10
SW_SAW   = $20
SW_PULSE = $40
SW_NOISE = $80
; pitch: the frequency's high byte (16 is 240 Hz); slide: added to the 16-bit frequency a frame
snd_tab:
        ; (fitted to the WAD's own effects: their length, how they rise and die
        ; away, how noisy they are and where their pitch goes, measured from
        ; the samples; a noise's pitch here is its mean frequency / 61 Hz)
        SOUND SND_PISTOL, SW_NOISE, $09, $00,  7, -$0018, 19    ; a thump: 360 Hz and under, a third of a second
        SOUND SND_SHOTGN, SW_NOISE, $0A, $00, 11, -$0010, 45
        SOUND SND_PUNCH,  SW_NOISE, $06, $00,  8, 0, 8
        SOUND SND_DOROPN, SW_SAW,   $A0, $A8,  5, $0013, 90     ; 83 Hz up to 180, slow to rise
        SOUND SND_LIFT,   SW_PULSE, $80, $A8,  4, $0004, 65
        SOUND SND_SWITCH, SW_NOISE, $09, $00,  5, -$0010, 30
        SOUND SND_ITEM,   SW_TRI,   $00, $F2,  8, $0266, 10     ; 127 Hz up to 500
        SOUND SND_PLPAIN, SW_PULSE, $00, $C4, 22, -$00F0, 17
        SOUND SND_PLDETH, SW_SAW,   $00, $C8, 46, -$005A, 43
        SOUND SND_POPAIN, SW_PULSE, $00, $C4, 16, 0, 20
        SOUND SND_PODTH,  SW_PULSE, $00, $A9, 15, -$001B, 95
        SOUND SND_BGDTH,  SW_SAW,   $20, $A6, 35, $0159, 40
        SOUND SND_SGTDTH, SW_PULSE, $40, $C9,  4, 0, 70         ; a growl at 60 Hz
        SOUND SND_POSIT,  SW_PULSE, $90, $A9,  5, 0, 80
        SOUND SND_BGSIT,  SW_SAW,   $20, $A6, 14, -$000D, 40
        SOUND SND_SGTSIT, SW_PULSE, $40, $A8,  5, -$0004, 58
        SOUND SND_FIRSHT, SW_NOISE, $A0, $88, 20, $0025, 110    ; a whoosh that swells for a second
        SOUND SND_CLAW,   SW_NOISE, $08, $00, 80, 0, 24
        SOUND SND_SGTATK, SW_SAW,   $00, $C6, 46, -$0190, 26
        SOUND SND_NOWAY,  SW_PULSE, $00, $C3, 14, -$008C, 11
snd_voff: .byte 0, 7, 14

; Start sound A.  X and Y are kept.
snd_play:
        stx snd_x
        sty snd_y
        sta snd_e                       ; * 7
        asl a
        asl a
        asl a
        sec
        sbc snd_e
        sta snd_e
        php
        sei
        ldy #0                          ; the voice with the least left
        lda sv_tm
        cmp sv_tm + 1
        bcc :+
        beq :+
        ldy #1
        lda sv_tm + 1
:       cmp sv_tm + 2
        bcc :+
        beq :+
        ldy #2
:       sty snd_v
        ldx snd_voff,y
        ldy snd_e
        lda #0
        sta $D404,x                     ; the gate off first: the envelope starts again
        sta $D400,x
        lda snd_tab + 1,y
        sta $D405,x
        lda snd_tab + 2,y
        sta $D406,x
        lda snd_tab + 3,y
        sta $D401,x
        lda snd_tab,y
        sta $D404,x
        ldx snd_v
        sta sv_ct,x
        lda #0
        sta sv_fl,x
        lda snd_tab + 3,y
        sta sv_fh,x
        lda snd_tab + 4,y
        sta sv_dl,x
        lda snd_tab + 5,y
        sta sv_dh,x
        lda snd_tab + 6,y
        sta sv_tm,x
        plp
        ldx snd_x
        ldy snd_y
        rts

; Once a frame (the IRQ): each voice's pitch slides on; at its end the gate goes off.
snd_tick:
        tya
        pha
        ldy #2
@v:     lda sv_tm,y
        beq @next
        ldx snd_voff,y
        clc
        lda sv_fl,y
        adc sv_dl,y
        sta sv_fl,y
        sta $D400,x
        lda sv_fh,y
        adc sv_dh,y
        sta sv_fh,y
        sta $D401,x
        sec
        lda sv_tm,y
        sbc #1
        sta sv_tm,y
        bne @next
        lda sv_ct,y
        and #$FE
        sta $D404,x
@next:  dey
        bpl @v
        pla
        tay
        rts
.endif

; --- profiling (a build with -D DUME_PROF) ---------------------------------------
; PS n / PE n time a section with CIA 1 timer A into PROF + 4 n (32 bits);
; lg and exp calls and the columns walked are counted after them.
PROF    = $CE40                 ; (after the variables, before RESULTS)
.ifdef DUME_PROF
.import __BSS_RUN__, __BSS_SIZE__
.assert __BSS_RUN__ + __BSS_SIZE__ <= PROF, lderror, "the variables run into the profile"
.endif
.macro PS n
.ifdef DUME_PROF
        php
        pha
        lda #2 * n
        jsr prof_start
        pla
        plp
.endif
.endmacro
.macro PE n
.ifdef DUME_PROF
        php
        pha
        lda #n
        jsr prof_end
        pla
        plp
.endif
.endmacro
.ifdef DUME_PROF
prof_start:                             ; A = 2 n: the timer now into PROF + $80 + A
        stx prof_x
        sty prof_y
        tay
:       ldx $DC05                       ; high, low, high again: no torn reads
        lda $DC04
        cpx $DC05
        bne :-
        sta PROF + $80,y
        txa
        sta PROF + $81,y
        ldx prof_x
        ldy prof_y
        rts
prof_end:                               ; A = n: add the time since its start to PROF + 4 n
        stx prof_x
        sty prof_y
        sta prof_n
:       ldx $DC05
        lda $DC04
        cpx $DC05
        bne :-
        sta PROF + $A2
        stx PROF + $A3
        lda prof_n
        asl
        tay                             ; 2 n
        sec
        lda PROF + $80,y
        sbc PROF + $A2
        sta PROF + $A0
        lda PROF + $81,y
        sbc PROF + $A3
        sta PROF + $A1
        tya
        asl
        tay                             ; 4 n
        clc
        lda PROF,y
        adc PROF + $A0
        sta PROF,y
        lda PROF + 1,y
        adc PROF + $A1
        sta PROF + 1,y
        lda PROF + 2,y
        adc #0
        sta PROF + 2,y
        lda PROF + 3,y
        adc #0
        sta PROF + 3,y
        ldx prof_x
        ldy prof_y
        rts
prof_x: .byte 0
prof_y: .byte 0
prof_n: .byte 0
.endif
.macro PCOUNT n
.ifdef DUME_PROF
        inc PROF + $40 + 2 * n
        bne *+5
        inc PROF + $41 + 2 * n
.endif
.endmacro

; --- once -----------------------------------------------------------------------
; What is done once, at the start, and its texts: loaded where the node
; cache's first half is (ONCE in dume.cfg), which is empty until the first frame.
.segment "ONCE"
once:
        jsr zone_once                   ; (first: the overlay is where the game's tables go)
.if .not (.defined(DUME_PROF) .or .defined(DUME_BENCH) .or .defined(DUME_JOYTEST))
        ldx #14                         ; the sounds: the voices quiet, pulses square, full volume
:       lda #0
        sta $D404,x
        sta $D402,x
        lda #$08
        sta $D403,x
        txa
        sec
        sbc #7
        tax
        bpl :-
        lda #0
        sta sv_tm
        sta sv_tm + 1
        sta sv_tm + 2
        sta $D415
        lda #$58                        ; all three through the low pass: darker
        sta $D416
        lda #$07
        sta $D417
        lda #$1F
        sta $D418
.endif
.if .not(.defined(DUME_SLOW) .or .defined(DUME_BENCH) .or .defined(DUME_JOYTEST))
        ; fast enough?  The turbo on if the machine gives it, then count how
        ; often a short loop runs in one of VIC-X's frames: about 1400 times
        ; at 1 MHz (1700 at 50 Hz), 16000 in turbo.  Up to 256 frames are
        ; tried: after a reset the Ultimate holds the C64 at 1 MHz for 2^22
        ; cycles (4.2 s) whatever speed is set, and a program started by its
        ; menu begins inside that; $D031 reads back the new speed at once.
        jsr turbo_on
        ldy #0
@try:   lda VICX_FRAME
:       cmp VICX_FRAME
        beq :-
        lda VICX_FRAME
        ldx #0
        stx t0
@cnt:   inx
        bne :+
        inc t0
:       cmp VICX_FRAME
        beq @cnt
        lda t0
        cmp #16                         ; 4096 times and more: fast
        bcs :+
        dey
        bne @try
        lda #$37
        sta $01
        ldx #<msg_slow
        ldy #>msg_slow
        jmp demo_fail
:
.endif
; (No command interface, as on a MiSTer or in VICE: Dume runs, and the exit
; starts the level again, zn_next.)
        XRAM_TO_VRAM DUME_DATA, VICX_PALETTE, 1024
        lda #>sqr_lo
        sta sqp1 + 1
        lda #>sqr_hi
        sta sqp2 + 1
        lda #>sqm_lo
        sta sqp3 + 1
        lda #>sqm_hi
        sta sqp4 + 1
        lda #0
        sta lgp
        ldx #0                          ; row * 160
        lda #0
        sta t0
        sta t1
:       lda t0
        sta rowaddr_lo,x
        lda t1
        sta rowaddr_hi,x
        clc
        lda t0
        adc #160
        sta t0
        bcc :+
        inc t1
:       inx
        cpx #202
        bne :--
        ; every list slot: a template copied in by one 2D DMA (source stride 0)
        DMA_DESC 0, VICX_DMA_COPY, VICX_DMA_SRC_C64 | VICX_DMA_DST_VRAM | VICX_DMA_2D, ftempl, FLIST, 32, MAXF + 1, 0, 32, 0, 0, VICX_DMA_NONE
        lda #0
        sta VICX_DMA_CMD
        DMA_WAIT
        DMA_DESC 0, VICX_DMA_COPY, VICX_DMA_SRC_C64 | VICX_DMA_DST_VRAM | VICX_DMA_2D, ptempl, PLIST, 32, MAXP + 1, 0, 32, 0, 0, VICX_DMA_NONE
        lda #0
        sta VICX_DMA_CMD
        DMA_WAIT
        lda #0                          ; no list has an end yet (kick takes the last ends out
        sta oldnf                       ; again; a new level goes on from the old one's)
        sta oldnf + 1
        sta oldnp
        sta oldnp + 1
        ; CIA 1 timers A and B as one 32-bit down counter of microseconds
        lda #$FF
        sta $DC04
        sta $DC05
        sta $DC06
        sta $DC07
        lda #%01010001                  ; B: count A's underflows, load, start
        sta $DC0F
        lda #%00010001                  ; A: phi2, continuous, load, start
        sta $DC0E
        ; the node cache: empty, and where each place is
.ifdef DUME_NCSTAT
        lda #0
        sta $CFF8
        sta $CFF9
.endif
        ldx #0
        lda #$FF
:       sta nc_th,x
        inx
        bpl :-
        lda #<ncache0
        sta t0
        lda #>ncache0
        sta t1
        ldx #0
:       lda t0
        sta nc_al,x
        lda t1
        sta nc_ah,x
        clc
        lda t0
        adc #22
        sta t0
        bcc :+
        inc t1
:       inx
        cpx #64
        bne :--
        rts

.if .not(.defined(DUME_SLOW) .or .defined(DUME_BENCH) .or .defined(DUME_JOYTEST))
msg_slow:
        .byte "DUME NEEDS A FASTER 6502 THAN 1 MHZ.", 13, 13
        .byte "ON AN ULTIMATE, IN THE MENU UNDER", 13
        .byte "C64 AND CARTRIDGE SETTINGS, SET", 13, 13
        .byte "  TURBO CONTROL: U64 TURBO REGISTERS", 13, 13
        .byte "(DUME THEN SWITCHES THE TURBO ON), OR", 13, 13
        .byte "  TURBO CONTROL: MANUAL", 13
        .byte "  CPU SPEED: THE HIGHEST", 13, 13
        .byte "ON A MISTER (C64X CORE), IN THE OSD SET", 13
        .byte "  TURBO MODE: U64 REGISTERS", 13, 13
        .byte "THEN RUN DUME AGAIN.", 13, 0
.endif
msg_noblit:
.ifdef DUME_PROF                        ; (a profiling build is short of room)
        .byte "NO BLIT", 0
.else
        .byte "THIS DEMO NEEDS VIC-X WITH 128 KB VRAM,", 13
        .byte "THE SCALED COPY AND LISTS IN VRAM.", 0
.endif

; list slot templates: everything but what the scatter writes
ftempl: .byte VICX_DMA_FILL, VICX_DMA_DST_VRAM | VICX_DMA_2D
        .dword 0, 0
        .word 1, 0, 0, 160
        .byte 0, 0, VICX_DMA_NONE, 0, 0, 0
        .word $0100, $0100
        .byte 0, 0, 0, 0
ptempl: .byte VICX_DMA_SCALED, VICX_DMA_SRC_XRAM | VICX_DMA_DST_VRAM | VICX_DMA_2D
        .dword 0, 0
        .word 1, 0, 1, 160
        .byte 0, MAP_TRANS, VICX_DMA_NONE, 0, 0, 0
        .word 0, $0100                  ; X step 0: a piece two columns wide (low detail) repeats its texel
        .byte 0, 0, 0, 0

.code

; --- set-up ---------------------------------------------------------------------
setup:
        ; the level from its start: its state, and the start zone's RAM
        ; image (tables and the map) and things (dume_zone.s)
        jsr ovl_get
        jsr ovl_level
        ; the text screen: blank, white (the top row: the frame rate on F,
        ; a match's names)
        ldx #0
:       lda #$20
        sta $0400,x
        sta $0500,x
        sta $0600,x
        sta $06E8,x
        lda #1
        sta $D800,x
        sta $D900,x
        sta $DA00,x
        sta $DAE8,x
        inx
        bne :-
        lda #0
        sta $D020
        sta $D021
        lda #$1B                        ; text mode, 25 rows
        sta $D011
        lda #$15
        sta $D018
        ; the frame buffers black
        DMA_DESC 0, VICX_DMA_FILL, VICX_DMA_DST_VRAM, 0, BUF0, 64000, 0, 0, 0, 0, 0, VICX_DMA_NONE
        lda #0
        sta VICX_DMA_CMD
        DMA_WAIT
        DMA_DESC 0, VICX_DMA_FILL, VICX_DMA_DST_VRAM, 0, BUF2, 32000, 0, 0, 0, 0, 0, VICX_DMA_NONE
        lda #0
        sta VICX_DMA_CMD
        DMA_WAIT
        ; the scatter: four chained descriptors, C64 RAM to the lists
        DMA_DESC 0, VICX_DMA_COPY, VICX_DMA_SRC_C64 | VICX_DMA_DST_VRAM | VICX_DMA_2D, FREC, FLIST + 6, 7, 0, 7, 32, 0, 0, 1
        DMA_DESC 1, VICX_DMA_COPY, VICX_DMA_SRC_C64 | VICX_DMA_DST_VRAM | VICX_DMA_2D, FVAL, FLIST + 18, 1, 0, 1, 32, 0, 0, 2
        DMA_DESC 2, VICX_DMA_COPY, VICX_DMA_SRC_C64 | VICX_DMA_DST_VRAM | VICX_DMA_2D, PREC, PLIST + 2, 11, 0, 11, 32, 0, 0, 3
        DMA_DESC 3, VICX_DMA_COPY, VICX_DMA_SRC_C64 | VICX_DMA_DST_VRAM | VICX_DMA_2D, PSTEP, PLIST + 26, 3, 0, 3, 32, 0, 0, VICX_DMA_NONE
        ; layer 0: 8-bit bitmap, double-width pixels, 160 bytes a line
        LAYER_SET VICX_LAYER0, VICX_LMODE_BITMAP8 | VICX_LMODE_DOUBLE, 0, BUF0, 0, 0, 0, 160, 0
        lda #VICX_CTRL_L0 | VICX_CTRL_BGTRANS
        sta VICX_CTRL
        lda #0
        sta buf
        sta pend
        sta pendok
        sta prevok
        lda #$FF                        ; nothing drawn on show yet
        sta dispbuf
        ; the flip: at the start of each frame VIC-X raises IRQ_STAT bit 2;
        ; the handler shows the buffer waiting to be shown (port 1 only)
.ifdef DUME_NET
        lda #NM_OFF                     ; (the variables are not cleared: no relay
        sta nmode                       ; commands from the IRQ until the lobby)
.endif
        lda #<irq
        sta $FFFE
        lda #>irq
        sta $FFFF
        lda #$07
        sta VICX_IRQ_STAT
        lda #VICX_IRQ_FRAME
        sta VICX_IRQ_EN
        cli
        jsr things_init
        ; the viewer, at the map's start
to_start:
        lda #<START_X
        sta px
        lda #>START_X
        sta px + 1
        lda #<START_Y
        sta py
        lda #>START_Y
        sta py + 1
        lda #<START_ANG
        sta ang
        lda #>START_ANG
        sta ang + 1
        lda #0
        sta pxf
        sta pyf
        jsr cell_here
        lda cellv
        cmp #$FF
        bne :+
        lda #0
:       sta vsec
        rts

showfps: .byte 0                        ; 1: the frame rate on the top row (F; a new program: off)

; --- the frame ---------------------------------------------------------------------
; One frame: draw it (records), let the last frame's lists finish, show
; that frame, start this one's.  Times each part into the current pass.
frame:
        jsr tnow
        jsr render
        ldx #R_TREND
        jsr tadd
        jsr dma_drain
        ldx #R_TDRAIN
        jsr tadd
        jsr flip
        ldx #R_TFLIP
        jsr tadd
        jsr kick
        ldx #R_TKICK
        jsr tadd
        lda showfps                     ; the frame rate on the top row: F (detail_keys)
        beq :+
        jsr cpu_end
:       ; counters
        clc                             ; (with what was drawn early: flush)
        lda nf
        adc fl_nf
        sta t0
        lda nf + 1
        adc fl_nf + 1
        sta t1
        ldx #R_NF
        jsr radd16b
        clc
        lda np
        adc fl_np
        sta t0
        lda np + 1
        adc fl_np + 1
        sta t1
        ldx #R_NP
        jsr radd16b
        rts

; Let the lists run to the end (starting the piece list when the fill list
; is done).
dma_drain:
:       jsr poll_dma
        lda pend
        bne :-
:       lda VICX_DMA_CMD
        bmi :-
        rts

; Start the piece list once the fill list has finished.
poll_dma:
        jsr vf_count                    ; (often, so the 8-bit counter cannot wrap unseen)
        lda pend
        beq @out
        lda VICX_DMA_CMD
        bmi @out
        VICX_P0_SET VICX_DMALIST, VICX_STEP_1
        lda #<PLIST
        sta VICX_P0_DATA
        lda #>PLIST
        sta VICX_P0_DATA
        lda #^PLIST
        sta VICX_P0_DATA
        lda #VICX_DMA_LIST
        sta VICX_DMA_CMD
        lda #0
        sta pend
@out:   rts

; The last frame's lists have finished: its buffer is shown at the start of
; the next frame (irq).  This frame's buffer must not be the one on show
; (only possible when two frames finish within one): then wait for the IRQ.
flip:
        lda prevok
        beq @wait
        sei
        lda prevbuf
        sta pendbuf
        lda #1
        sta pendok
        cli
@wait:  lda dispbuf
        cmp buf
        beq @wait
        lda buf
        sta prevbuf
        lda #1
        sta prevok
        rts

; Start of a frame: show the buffer waiting to be shown.
irq:    pha
        lda $01                         ; (the I/O may be switched out: sprite records)
        pha
        lda #$35
        sta $01
        lda VICX_IRQ_STAT
        and #VICX_IRQ_FRAME
        beq @out
        sta VICX_IRQ_STAT               ; (1 clears)
        txa
        pha
        jsr snd_tick
        pla
        tax
        lda pendok
.ifdef DUME_NET
        beq @net
.else
        beq @out
.endif
        txa
        pha
        ldx pendbuf
        stx dispbuf
        lda #<(VICX_LAYER0 + VICX_L_BASE)
        sta VICX_P1_ADDRL
        lda #>(VICX_LAYER0 + VICX_L_BASE)
        sta VICX_P1_ADDRM
        lda #((VICX_LAYER0 + VICX_L_BASE) >> 16) | VICX_STEP_1
        sta VICX_P1_ADDRH
        lda bufs_lo,x
        sta VICX_P1_DATA
        lda bufs_hi,x
        sta VICX_P1_DATA
        lda bufs_b2,x
        sta VICX_P1_DATA
        lda #0
        sta pendok
        pla
        tax
.ifdef DUME_NET
@net:   txa                             ; one command to the relay, after the flip
        pha
        jsr net_irq                     ; (keeps Y)
        pla
        tax
.endif
@out:   pla
        sta $01
        pla
        rti

bufs_lo: .byte <BUF0, <BUF1, <BUF2
bufs_hi: .byte >BUF0, >BUF1, >BUF2
bufs_b2: .byte ^BUF0, ^BUF1, ^BUF2

; The records are full in the middle of a frame: those there are go to the
; lists and are drawn now, into this frame's buffer (the last frame's lists
; finish first, and the buffer must be off the screen, as in flip), and the
; records start again.  The sprites' wait for the end of the frame: they go
; over the walls.  X, Y and t0-t7 are kept.
flush:
        stx fl_x
        sty fl_y
        ldx #7
:       lda t0,x
        pha
        dex
        bpl :-
        jsr dma_drain
:       lda dispbuf
        cmp buf
        beq :-
        clc                             ; (for the counts of the frame)
        lda fl_nf
        adc nf
        sta fl_nf
        lda fl_nf + 1
        adc nf + 1
        sta fl_nf + 1
        clc
        lda fl_np
        adc np
        sta fl_np
        lda fl_np + 1
        adc np + 1
        sta fl_np + 1
        lda nsp
        pha
        lda nsp + 1
        pha
        lda buf
        pha
        lda #0
        sta nsp
        sta nsp + 1
        jsr kick
        jsr dma_drain
        pla
        sta buf
        pla
        sta nsp + 1
        pla
        sta nsp
        lda #0
        sta nf
        sta nf + 1
        sta np
        sta np + 1
        ldx #4
:       sta lastf_ok,x
        dex
        bpl :-
        jsr rec_start
        ldx #0
:       pla
        sta t0,x
        inx
        cpx #8
        bne :-
        ldx fl_x
        ldy fl_y
        rts

; The record pointers at the start of their buffers.
rec_start:
        lda #<FREC
        sta frp
        lda #>FREC
        sta frp + 1
        lda #<FVAL
        sta fvp
        lda #>FVAL
        sta fvp + 1
        lda #<PREC
        sta prp
        lda #>PREC
        sta prp + 1
        lda #<PSTEP
        sta psp
        lda #>PSTEP
        sta psp + 1
        rts

; Scatter this frame's records into the lists and start the fill list.
kick:
        ; the old ends back to their operations, the new ends $FF
        lda oldnf
        ldx oldnf + 1
        ldy #VICX_DMA_FILL
        jsr fend
        lda oldnp
        ldx oldnp + 1
        ldy #VICX_DMA_SCALED
        jsr pend_set
        lda nf
        sta oldnf
        ldx nf + 1
        stx oldnf + 1
        ldy #$FF
        jsr fend
        clc                             ; pieces: the walls', then the sprites'
        lda np
        adc nsp
        sta oldnp
        lda np + 1
        adc nsp + 1
        sta oldnp + 1
        tax
        lda oldnp
        ldy #$FF
        jsr pend_set
        ; the heights of the four scatter descriptors
        VICX_P0_SET VICX_DMADESC + 0 * 32 + VICX_D_HEIGHT, VICX_STEP_1
        lda nf
        sta VICX_P0_DATA
        lda nf + 1
        sta VICX_P0_DATA
        VICX_P0_SET VICX_DMADESC + 1 * 32 + VICX_D_HEIGHT, VICX_STEP_1
        lda nf
        sta VICX_P0_DATA
        lda nf + 1
        sta VICX_P0_DATA
        lda #<PREC                      ; the walls' records to slot 0 on
        sta sc_src
        lda #>PREC
        sta sc_src + 1
        lda #<PSTEP
        sta sc_stp
        lda #>PSTEP
        sta sc_stp + 1
        lda #0
        sta sc_slot
        sta sc_slot + 1
        lda np
        sta sc_n
        lda np + 1
        sta sc_n + 1
        jsr scat_set
        lda #0
        sta VICX_DMA_CMD                ; the CPU stops while it reads C64 RAM
:       lda VICX_DMA_CMD
        bmi :-
        lda nsp                         ; the sprites' records after them
        ora nsp + 1
        beq @nospr
        MOV16 sprp, sc_src
        MOV16 spsp, sc_stp
        MOV16 np, sc_slot
        MOV16 nsp, sc_n
        jsr scat_set
        lda #2
        sta VICX_DMA_CMD
:       lda VICX_DMA_CMD
        bmi :-
@nospr:
        VICX_P0_SET VICX_DMALIST, VICX_STEP_1
        lda #<FLIST
        sta VICX_P0_DATA
        lda #>FLIST
        sta VICX_P0_DATA
        lda #^FLIST
        sta VICX_P0_DATA
        lda #VICX_DMA_LIST
        sta VICX_DMA_CMD
        lda #1
        sta pend
        ldx buf                         ; the next frame draws the next buffer
        inx
        cpx #3
        bcc :+
        ldx #0
:       stx buf
        rts

; Scatter descriptors 2 and 3: sc_n piece records at sc_src and their steps
; at sc_stp to list slots sc_slot on.
scat_set:
        lda sc_slot                     ; slot * 32
        sta t0
        lda sc_slot + 1
        ldx #5
:       asl t0
        rol a
        dex
        bne :-
        sta t1
        VICX_P0_SET VICX_DMADESC + 2 * 32 + VICX_D_SRC, VICX_STEP_1
        lda sc_src
        ldx sc_src + 1
        jsr @src
        clc
        lda t0
        adc #<(PLIST + 2)
        sta VICX_P0_DATA
        lda t1
        adc #>(PLIST + 2)
        sta VICX_P0_DATA
        lda #^(PLIST + 2)
        adc #0
        ldx #11
        jsr @end
        VICX_P0_SET VICX_DMADESC + 3 * 32 + VICX_D_SRC, VICX_STEP_1
        lda sc_stp
        ldx sc_stp + 1
        jsr @src
        clc
        lda t0
        adc #<(PLIST + 26)
        sta VICX_P0_DATA
        lda t1
        adc #>(PLIST + 26)
        sta VICX_P0_DATA
        lda #^(PLIST + 26)
        adc #0
        ldx #3
@end:   sta VICX_P0_DATA
        lda #0
        sta VICX_P0_DATA
        stx VICX_P0_DATA                ; width
        sta VICX_P0_DATA
        lda sc_n                        ; height
        sta VICX_P0_DATA
        lda sc_n + 1
        sta VICX_P0_DATA
        rts
@src:   sta VICX_P0_DATA
        stx VICX_P0_DATA
        lda #0
        sta VICX_P0_DATA
        sta VICX_P0_DATA
        rts

; Write Y as the operation of fill slot X:A / piece slot X:A.
fend:   sty t2
        sta t0
        stx t1
        lda #<FLIST
        ldx #>FLIST
        ldy #^FLIST
        jmp slot_op
pend_set:
        sty t2
        sta t0
        stx t1
        lda #<PLIST
        ldx #>PLIST
        ldy #^PLIST
slot_op:                                ; port 0 = list + slot * 32, write t2
        sta t3
        stx t4
        sty t5
        lda t0                          ; slot * 32 (slot < 2048)
        sta t6
        lda t1
        ldx #5
:       asl t6
        rol a
        dex
        bne :-
        sta t7
        clc
        lda t6
        adc t3
        sta VICX_P0_ADDRL
        lda t7
        adc t4
        sta VICX_P0_ADDRM
        lda t5
        adc #0
        ora #VICX_STEP_1
        sta VICX_P0_ADDRH
        lda t2
        sta VICX_P0_DATA
        rts

; --- drawing a frame ------------------------------------------------------------
render:
        jsr trig
        jmp render2

; The sine and cosine of the angle (1024 steps), and their logarithms.
trig:
        lda ang + 1
        lsr
        lsr
        lsr
        lsr
        lsr
        lsr
        sta t0                          ; index bits 8-9
        lda ang
        lsr
        lsr
        lsr
        lsr
        lsr
        lsr
        sta t1
        lda ang + 1
        asl
        asl
        ora t1
        sta t2                          ; index bits 0-7
        clc
        lda t0
        adc #>sin_lo
        sta lgp + 1
        ldy t2
        lda (lgp),y
        sta sinv
        lda lgp + 1
        adc #4
        sta lgp + 1
        lda (lgp),y
        sta sinv + 1
        lda t0                          ; cos = sin(a + 256)
        clc
        adc #1
        and #3
        adc #>sin_lo
        sta lgp + 1
        lda (lgp),y
        sta cosv
        lda lgp + 1
        clc
        adc #4
        sta lgp + 1
        lda (lgp),y
        sta cosv + 1
        ldx #cosv
        jsr lg_signed16
        lda lr
        sta lgcos
        lda lr + 1
        sta lgcos + 1
        stx csg
        ldx #sinv
        jsr lg_signed16
        lda lr
        sta lgsin
        lda lr + 1
        sta lgsin + 1
        stx ssg
        rts
render2:
        ; the eye and the background, from the viewer's sector
        ldx vsec
        clc
        lda fl_lo,x
        adc #VIEWZ_EYE
        sta viewz
        lda fl_hi,x
        adc #0
        sta viewz + 1
        lda sec_ccol,x
        sta bgc
        lda sec_fcol,x
        sta bgf
        ldx buf
        lda bufs_lo,x
        sta bufb
        lda bufs_hi,x
        sta bufb + 1
        lda bufs_b2,x
        sta bufb2
        ; clip arrays: nothing drawn yet
        ldx #159
:       lda #0
        sta ccbuf,x
        sta solid,x
        lda #VIEWH + 1
        sta fcbuf,x
        dex
        cpx #$FF
        bne :-
        jsr vc_clear                    ; the viewer has moved: no cached vertex
.ifndef DUME_PROF
        lda #$FF                        ; and no sector's height logs
        sta lgh_sec
.endif
        lda #0
        sta nsolid
        sta wx0
        lda #160
        sta wxw
        lda narrow                      ; the narrow window: 16 columns each side are done before
        beq @full                       ; anything is drawn, so nothing is worked out for them
        ldx #WMARGIN - 1
:       lda #1
        sta solid,x
        sta solid + 160 - WMARGIN,x
        lda #VIEWH + 1
        sta ccbuf,x
        sta ccbuf + 160 - WMARGIN,x
        lda #0
        sta fcbuf,x
        sta fcbuf + 160 - WMARGIN,x
        dex
        bpl :-
        lda #2 * WMARGIN
        sta nsolid
        lda #WMARGIN
        sta wx0
        lda #160 - 2 * WMARGIN
        sta wxw
        lda #0
@full:
        sta nf
        sta nf + 1
        sta np
        sta np + 1
        sta stp
        sta fl_nf
        sta fl_nf + 1
        sta fl_np
        sta fl_np + 1
        jsr rec_start
        lda lowd_next                   ; this frame's detail: pieces and fills 1 or 2 columns wide
        sta lowd
        clc
        adc #1
        sta pwid
        lda #0                          ; no sprite records yet
        sta nsp
        sta nsp + 1
        lda #<(SPREC + MAXS * 11)
        sta sprp
        lda #>(SPREC + MAXS * 11)
        sta sprp + 1
        lda #<(SPSTEP + MAXS * 3)
        sta spsp
        lda #>(SPSTEP + MAXS * 3)
        sta spsp + 1
.ifndef DUME_NOWPN                      ; (builds without, to time the parts)
        jsr weapon_draw                 ; first made, last drawn
.endif
        ; the background: two fills, ceiling colour over the top half
        lda #0
        sta fy1
        lda #VIEWC
        sta fn
        lda bgc
        sta fcol
        jsr new_fill_wide
        lda #VIEWC
        sta fy1
        lda #VIEWH - VIEWC
        sta fn
        lda bgf
        sta fcol
        jsr new_fill_wide
        lda narrow                      ; the margins black (they may hold a wider frame)
        beq :+
        lda #0
        sta fy1
        sta fcol
        lda #VIEWH
        sta fn
        lda #0
        jsr @margin
        lda #160 - WMARGIN
        jsr @margin
        jmp :+
@margin:
        sta cc
        jsr new_fill
        ldy #4
        lda #WMARGIN
        sta (frp),y
        jmp fill_next
:       lda zroot
        sta nid
        lda zroot + 1
        sta nid + 1
        jmp walk

; A fill as wide as the window, of fn rows from row fy1, colour fcol.
new_fill_wide:
        lda wx0
        sta cc
        jsr new_fill
        ldy #4
        lda wxw
        sta (frp),y
        jmp fill_next

; --- the BSP ----------------------------------------------------------------------
; Front to back from node `nid' (its XRAM address / 8): the side the viewer
; is on, then the other side if its bounding box is in view and not hidden.
; The node's record is at `node', in the cache (node_get).
walk:
        jsr poll_dma
        jsr node_get
        inc st_nodes
        bne :+
        inc st_nodes + 1
:       PS 0
        jsr node_side                   ; A = 0 or 1
        PE 0
        ldx stp
        sta wstk_s,x
        lda nid
        sta wstk_l,x
        lda nid + 1
        sta wstk_h,x
        inc stp
        lda wstk_s,x
        jsr walk_child
        dec stp
        lda nsolid
        cmp #160
        beq @ret
        ldx stp                         ; this node again (the walk below may have pushed
        lda wstk_l,x                    ; it out of the cache)
        sta nid
        lda wstk_h,x
        sta nid + 1
        jsr node_get
        ldx stp
        lda wstk_s,x
        eor #1
        sta wside
        PS 1
        jsr bbox_vis
        PE 1
        bcc @ret
        lda wside
        jmp walk_child
@ret:   rts

; Child A (0 right, 1 left) of `node': a node (walked) or a subsector.
walk_child:
        clc
        adc #12
        tay
        lda (node),y                    ; its seg count (0: a node)
        sta t7
        tya
        sec
        sbc #12
        asl
        adc #8
        tay
        lda (node),y
        sta nid
        iny
        lda (node),y
        sta nid + 1
        lda t7
        beq :+
        jmp subsector
:       jmp walk

; `node' = node nid's record.  128 of them are kept in C64 RAM, each in the
; place its number's low 7 bits give it (a node's number is its XRAM address
; / 8, and they are 3 apart); one that is not there is fetched over the one
; that is.  The walk comes to much the same nodes frame after frame.
node_get:
        lda nid
        and #$7F
        tax
        and #$3F
        tay
        lda nc_al,y
        sta node
        lda nc_ah,y
        sta node + 1
        cpx #64                         ; the second half is elsewhere
        bcc :+
        clc
        lda node
        adc #<(NCACHE1 - ncache0)
        sta node
        lda node + 1
        adc #>(NCACHE1 - ncache0)
        sta node + 1
:       lda nc_tl,x
        cmp nid
        bne @miss
        lda nc_th,x
        cmp nid + 1
        bne @miss
        rts
@miss:  lda nid
        sta nc_tl,x
        lda nid + 1
        sta nc_th,x
.ifdef DUME_NCSTAT                      ; (a test build counts the misses at $CFF8)
        inc $CFF8
        bne :+
        inc $CFF9
:
.endif
        ; fall through

; Node nid's record into the place at `node'.
node_fetch:
        lda node
        sta REU_C64
        lda node + 1
        sta REU_C64 + 1
        jsr reu_nid
        lda #22
        sta REU_LEN
        lda #0
        sta REU_LEN + 1
        sta REU_CTRL
        lda #$91                        ; REU to C64, now
        sta REU_CMD
        rts

; REU address = the zone's base + nid * 8.
reu_nid:
        lda nid
        sta t0
        lda nid + 1
        sta t1
        lda #0
        sta t2
        ldx #3
:       asl t0
        rol t1
        rol t2
        dex
        bne :-
        lda t0
        sta REU_ADDR
        clc
        lda t1
        adc zbase
        sta REU_ADDR + 1
        lda t2
        adc zbase + 1
        sta REU_ADDR + 2
        rts

; Fetch subsector (nid * 8 in XRAM, t7 segs) with the REU and draw its segs.
subsector:
        inc st_ssecs
        bne :+
        inc st_ssecs + 1
:
        lda #<ssbuf
        sta REU_C64
        lda #>ssbuf
        sta REU_C64 + 1
        jsr reu_nid
        lda t7                          ; length = 2 + 24 * segs
        sta t3
        lda #0
        sta t4
        ldx #3                          ; * 8
:       asl t3
        rol t4
        dex
        bne :-
        lda t3                          ; * 3
        asl
        sta t5
        lda t4
        rol a
        sta t6
        clc
        lda t5
        adc t3
        sta t5
        lda t6
        adc t4
        sta t6
        clc
        lda t5
        adc #2
        sta REU_LEN
        lda t6
        adc #0
        sta REU_LEN + 1
        lda #0
        sta REU_CTRL
        lda #$91                        ; REU to C64, now
        PS 2
        sta REU_CMD
        PE 2
        lda #<(ssbuf + 2)
        sta ssp
        lda #>(ssbuf + 2)
        sta ssp + 1
        lda t7
        sta segleft
.ifndef DUME_NOTHINGS
        jsr ss_things                   ; its things, cut by the walls so far
.endif
@seg:   PS 3
        jsr seg
        PE 3
        lda nsolid
        cmp #160
        beq @done
        clc
        lda ssp
        adc #24
        sta ssp
        bcc :+
        inc ssp + 1
:       dec segleft
        bne @seg
@done:  rts

; Which side of node's partition line the viewer is on: A = 0 (right) or 1.
node_side:
        ldy #4                          ; dx
        lda (node),y
        iny
        ora (node),y
        bne @dx
        ; dx = 0: x <= nx ? dy > 0 : dy < 0
        ldy #0
        sec
        lda (node),y
        sbc px
        iny
        lda (node),y
        sbc px + 1
        bvc :+
        eor #$80
:       ; N set: nx < px
        bmi @xgt
        ldy #7                          ; x <= nx: dy > 0
        lda (node),y
        bmi @e0
        dey
        ora (node),y
        beq @e0
        bne @e1
@xgt:   ldy #7                          ; dy < 0
        lda (node),y
        bmi @e1
@e0:    lda #0
        rts
@e1:    lda #1
        rts
@dx:    ldy #6                          ; dy
        lda (node),y
        iny
        ora (node),y
        bne @gen
        ; dy = 0: y <= ny ? dx < 0 : dx > 0
        ldy #2
        sec
        lda (node),y
        sbc py
        iny
        lda (node),y
        sbc py + 1
        bvc :+
        eor #$80
:       bmi @ygt
        ldy #5                          ; dx < 0
        lda (node),y
        bmi @r1
        bpl @r0
@ygt:   ldy #5                          ; dx > 0
        lda (node),y
        bmi @r0
        dey
        ora (node),y
        beq @r0
        bne @r1
@gen:   ; left = dy * (x - nx), right = (y - ny) * dx; 0 if right < left
        ldy #6
        lda (node),y
        sta ma
        iny
        lda (node),y
        sta ma + 1
        ldy #0
        sec
        lda px
        sbc (node),y
        sta mb
        iny
        lda px + 1
        sbc (node),y
        sta mb + 1
        jsr smul16
        ldx #3
:       lda mr,x
        sta tmp32,x
        dex
        bpl :-
        ldy #2
        sec
        lda py
        sbc (node),y
        sta ma
        iny
        lda py + 1
        sbc (node),y
        sta ma + 1
        ldy #4
        lda (node),y
        sta mb
        iny
        lda (node),y
        sta mb + 1
        jsr smul16                      ; mr = right
        ; right < left?
        sec
        lda mr
        sbc tmp32
        lda mr + 1
        sbc tmp32 + 1
        lda mr + 2
        sbc tmp32 + 2
        lda mr + 3
        sbc tmp32 + 3
        bvc :+
        eor #$80
:       bmi @r0
@r1:    lda #1
        rts
@r0:    lda #0
        rts

; Is the bounding box of child `wside' of `node' in view and not all hidden?
; Carry set: yes.  (The id Tech 1 test: the box's two silhouette corners as
; angles from the viewer, clipped to the view, as columns.)
bbox_vis:
        inc st_bbox
        bne :+
        inc st_bbox + 1
:       lda wside
        asl
        asl
        clc
        adc #14
        tay
        ldx #0
:       lda (node),y                    ; top, bottom, left, right, in map units
        sta t0
        lda #0
        .repeat MAP_BBSHIFT
        asl t0
        rol a
        .endrepeat
        sta t1
        clc
        lda t0
        adc bborg_lo,x
        sta bbx_lo,x
        lda t1
        adc bborg_hi,x
        sta bbx_hi,x
        iny
        inx
        cpx #4
        bne :-
        ; boxx: 0 px <= left, 1 px < right, 2
        ldx #0
        lda bbx_lo + 2                  ; left - px >= 0 ?
        sec
        sbc px
        lda bbx_hi + 2
        sbc px + 1
        bvc :+
        eor #$80
:       bpl @bx
        inx
        lda px                          ; px - right < 0 ?
        sec
        sbc bbx_lo + 3
        lda px + 1
        sbc bbx_hi + 3
        bvc :+
        eor #$80
:       bmi @bx
        inx
@bx:    stx t2
        ldx #0
        lda py                          ; py - top >= 0 ?
        sec
        sbc bbx_lo + 0
        lda py + 1
        sbc bbx_hi + 0
        bvc :+
        eor #$80
:       bpl @by
        inx
        lda bbx_lo + 1                  ; bottom - py < 0 ?
        sec
        sbc py
        lda bbx_hi + 1
        sbc py + 1
        bvc :+
        eor #$80
:       bmi @by
        inx
@by:    txa
        asl
        asl
        ora t2
        cmp #5
        bne :+
        sec                             ; the viewer is inside
        rts
:       asl
        asl
        tax                             ; checkcoord[pos] * 4
        lda checkcoord,x
        tay
        lda bbx_lo,y
        sec
        sbc px
        sta pdx
        lda bbx_hi,y
        sbc px + 1
        sta pdx + 1
        lda checkcoord + 1,x
        tay
        lda bbx_lo,y
        sec
        sbc py
        sta pdy
        lda bbx_hi,y
        sbc py + 1
        sta pdy + 1
        stx bbidx
        jsr point_angle
        sec
        lda pang
        sbc ang
        sta bba1
        lda pang + 1
        sbc ang + 1
        sta bba1 + 1
        ldx bbidx
        lda checkcoord + 2,x
        tay
        lda bbx_lo,y
        sec
        sbc px
        sta pdx
        lda bbx_hi,y
        sbc px + 1
        sta pdx + 1
        lda checkcoord + 3,x
        tay
        lda bbx_lo,y
        sec
        sbc py
        sta pdy
        lda bbx_hi,y
        sbc py + 1
        sta pdy + 1
        jsr point_angle
        sec
        lda pang
        sbc ang
        sta bba2
        lda pang + 1
        sbc ang + 1
        sta bba2 + 1
        ; span = a1 - a2; >= 180 degrees: the viewer is in it
        sec
        lda bba1
        sbc bba2
        sta bbsp
        lda bba1 + 1
        sbc bba2 + 1
        sta bbsp + 1
        bpl :+
        sec
        rts
:       ; t = a1 + clip; if t > 2 clip: t -= 2 clip; t >= span: hidden; a1 = clip
        clc
        lda bba1
        adc #<CLIPA
        sta t0
        lda bba1 + 1
        adc #>CLIPA
        sta t1
        lda #<(2 * CLIPA)
        cmp t0
        lda #>(2 * CLIPA)
        sbc t1
        bcs @a1ok                       ; 2 clip >= t
        sec
        lda t0
        sbc #<(2 * CLIPA)
        sta t0
        lda t1
        sbc #>(2 * CLIPA)
        sta t1
        lda t0
        cmp bbsp
        lda t1
        sbc bbsp + 1
        bcc :+
        jmp @hid
:       lda #<CLIPA
        sta bba1
        lda #>CLIPA
        sta bba1 + 1
@a1ok:  sec                             ; t = clip - a2
        lda #<CLIPA
        sbc bba2
        sta t0
        lda #>CLIPA
        sbc bba2 + 1
        sta t1
        lda #<(2 * CLIPA)
        cmp t0
        lda #>(2 * CLIPA)
        sbc t1
        bcs @a2ok
        sec
        lda t0
        sbc #<(2 * CLIPA)
        sta t0
        lda t1
        sbc #>(2 * CLIPA)
        sta t1
        lda t0
        cmp bbsp
        lda t1
        sbc bbsp + 1
        bcs @hid
        lda #<(-CLIPA)
        sta bba2
        lda #>(-CLIPA)
        sta bba2 + 1
@a2ok:  ; columns: vatox[(a + clip) >> 5]
        clc
        lda bba1
        adc #<CLIPA
        sta t0
        lda bba1 + 1
        adc #>CLIPA
        jsr vatox_a
        sta t2                          ; x1
        clc
        lda bba2
        adc #<CLIPA
        sta t0
        lda bba2 + 1
        adc #>CLIPA
        jsr vatox_a
        sta t3                          ; x2
        ldx t2                          ; a column's grace each side
        beq :+
        dex
:       lda t3
        cmp #160
        bcc :+
        lda #159
        sta t3
:       cpx t3
        beq :+
        bcs @hid
:
@scan:  lda solid,x
        beq @vis
        cpx t3
        beq @hid
        inx
        bne @scan
@hid:   inc st_bbfail
        clc
        rts
@vis:   sec
        rts

; vatox[(A:t0) >> 5], A:t0 in 0-$4000
vatox_a:
        sta t1
        lda t0
        lsr t1                          ; >> 5
        ror a
        lsr t1
        ror a
        lsr t1
        ror a
        lsr t1
        ror a
        lsr t1
        ror a
        tay
        lda t1
        beq @p0
        cmp #1
        beq @p1
        lda vatox + 512
        rts
@p1:    lda vatox + 256,y
        rts
@p0:    lda vatox,y
        rts

CLIPA = $2000
checkcoord:                             ; box corner indices (0 top, 1 bottom, 2 left, 3 right)
        .byte 3, 0, 2, 1,  3, 0, 2, 0,  3, 1, 2, 0,  0, 0, 0, 0
        .byte 2, 0, 2, 1,  0, 0, 0, 0,  3, 1, 3, 0,  0, 0, 0, 0
        .byte 2, 0, 3, 1,  2, 1, 3, 1,  2, 1, 3, 0
bborg_lo: .byte <MAP_ORG_Y, <MAP_ORG_Y, <MAP_ORG_X, <MAP_ORG_X
bborg_hi: .byte >MAP_ORG_Y, >MAP_ORG_Y, >MAP_ORG_X, >MAP_ORG_X

; --- a seg -------------------------------------------------------------------------
seg:
        inc st_segs
        bne :+
        inc st_segs + 1
:       ; the back, or edge on?  (v2x - v1x) * (py - v1y) >= (v2y - v1y) * (px - v1x)
        ldy #SG_V2X
        sec
        lda (ssp),y
        ldy #SG_V1X
        sbc (ssp),y
        sta ma
        ldy #SG_V2X + 1
        lda (ssp),y
        ldy #SG_V1X + 1
        sbc (ssp),y
        sta ma + 1
        ; along an axis (most are): the signs decide, without the products
        ora ma
        bne @ndx
        ldy #SG_V1X                     ; dx = 0: faces us when px - v1x and dy have one sign
        sec
        lda px
        sbc (ssp),y
        sta t0
        iny
        lda px + 1
        sbc (ssp),y
        tax
        ora t0
        beq @back
        ldy #SG_V2Y
        sec
        lda (ssp),y
        ldy #SG_V1Y
        sbc (ssp),y
        ldy #SG_V2Y + 1
        lda (ssp),y
        ldy #SG_V1Y + 1
        sbc (ssp),y
        stx t0
        eor t0
        bmi @back
        jmp @front
@ndx:   ldy #SG_V2Y
        lda (ssp),y
        ldy #SG_V1Y
        cmp (ssp),y
        bne @gen
        ldy #SG_V2Y + 1
        lda (ssp),y
        ldy #SG_V1Y + 1
        cmp (ssp),y
        bne @gen
        ldy #SG_V1Y                     ; dy = 0: when py - v1y and dx differ in sign
        sec
        lda py
        sbc (ssp),y
        sta t0
        iny
        lda py + 1
        sbc (ssp),y
        tax
        ora t0
        beq @back
        txa
        eor ma + 1
        bpl @back
        jmp @front
@back:  rts
@gen:   ldy #SG_V1Y
        sec
        lda py
        sbc (ssp),y
        sta mb
        iny
        lda py + 1
        sbc (ssp),y
        sta mb + 1
        jsr smul16
        ldx #3
:       lda mr,x
        sta tmp32,x
        dex
        bpl :-
        ldy #SG_V2Y
        sec
        lda (ssp),y
        ldy #SG_V1Y
        sbc (ssp),y
        sta ma
        ldy #SG_V2Y + 1
        lda (ssp),y
        ldy #SG_V1Y + 1
        sbc (ssp),y
        sta ma + 1
        ldy #SG_V1X
        sec
        lda px
        sbc (ssp),y
        sta mb
        iny
        lda px + 1
        sbc (ssp),y
        sta mb + 1
        jsr smul16
        sec                             ; tmp32 - mr >= 0: not facing
        lda tmp32
        sbc mr
        lda tmp32 + 1
        sbc mr + 1
        lda tmp32 + 2
        sbc mr + 2
        lda tmp32 + 3
        sbc mr + 3
        bvc :+
        eor #$80
:       bmi :+
        rts
:
@front: ; both ends in view space
        ldy #SG_V1X
        jsr vertex_c
        ldx #5
:       lda vx,x
        sta X1,x
        dex
        bpl :-
        ldy #SG_V2X
        jsr vertex_c
        ldx #5
:       lda vx,x
        sta X2,x
        dex
        bpl :-
        ; both behind the near plane?
        ldx #Z1
        jsr z_near
        bcs :+
        ldx #Z2
        jsr z_near
        bcs :+
        rts
:       ; sectors; a two-sided line that changes nothing is not drawn
        ldy #SG_FS
        lda (ssp),y
        sta fsec
        iny
        lda (ssp),y
        sta bsec
        cmp #$FF
        beq @tex
        tax
        ldy fsec
        lda ce_lo,x
        cmp ce_lo,y
        bne @tex
        lda ce_hi,x
        cmp ce_hi,y
        bne @tex
        lda fl_lo,x
        cmp fl_lo,y
        bne @tex
        lda fl_hi,x
        cmp fl_hi,y
        bne @tex
        lda sec_ccol,x
        cmp sec_ccol,y
        bne @tex
        lda sec_fcol,x
        cmp sec_fcol,y
        bne @tex
        rts
@tex:   ; u at each end: u1 = texture x & (full width - 1), u2 = u1 + length
        ldy #SG_TM
        lda (ssp),y
        bne :+
        iny
        lda (ssp),y
        bne :+
        iny
        lda (ssp),y
:       tax
        lda tx_wmask,x                  ; full width - 1 = 2 * wmask + 1
        sec
        rol a
        ldy #SG_U
        and (ssp),y
        sta u1
        lda #0
        sta u1 + 1
        txa
        bne :+
        sta u1                          ; no texture: 0
:       ldy #SG_LEN
        clc
        lda u1
        adc (ssp),y
        sta u2
        iny
        lda u1 + 1
        adc (ssp),y
        sta u2 + 1
        ; near clip
        ldx #Z1
        jsr z_near
        bcs :+
        jsr clip_v1
        jmp @proj
:       ldx #Z2
        jsr z_near
        bcs @proj
        jsr clip_v2
@proj:  ; screen x of each end, and the scale there
        ldx #X1
        jsr project                     ; -> t0-t2, lgZ
        lda t0
        sta sx1
        lda t1
        sta sx1 + 1
        lda t2
        sta sx1 + 2
        jsr scale_z
        sta S1 + 1
        stx S1
        ldx #X2
        jsr project
        lda t0
        sta sx2
        lda t1
        sta sx2 + 1
        lda t2
        sta sx2 + 2
        jsr scale_z
        sta S2 + 1
        stx S2
        ; sx1 >= sx2: nothing
        sec
        lda sx1
        sbc sx2
        lda sx1 + 1
        sbc sx2 + 1
        lda sx1 + 2
        sbc sx2 + 2
        bvc :+
        eor #$80
:       bmi :+
        rts
:       ; first and last column whose centre is in [sx1, sx2)
        clc
        lda sx1
        adc #127
        lda sx1 + 1
        adc #0
        sta t0
        lda sx1 + 2
        adc #0
        bmi @c1z                        ; before column 0
        bne @off                        ; past the right edge
        lda t0
        cmp #160
        bcs @off
        bcc @c1s
@c1z:   lda #0
@c1s:   sta c1
        clc
        lda sx2
        adc #127
        lda sx2 + 1
        adc #0
        sta t0
        lda sx2 + 2
        adc #0
        bmi @off
        bne @c2m
        lda t0
        beq @off                        ; column -1
        cmp #161
        bcs @c2m
        sec
        sbc #1
        bcs @c2s
@c2m:   lda #159
@c2s:   sta c2
        cmp c1
        bcs :+
@off:   rts
:       ; columns done already at either end are left out, and a seg with
        ; none open is left before any of its set-up
        ldx c1
:       lda solid,x
        beq :+
        cpx c2
        beq @off
        inx
        bne :-
:       stx c1
        ldx c2                          ; (stops at c1, which is open)
:       lda solid,x
        beq :+
        dex
        bne :-
:       stx c2
        inc st_drawn
        bne :+
        inc st_drawn + 1
:       jsr seg_prep                    ; (first: it says whether the seg has a wall texture)
        lda has_mid
        ora has_up
        ora has_lo
        sta hastex
        beq @nous                       ; none: no u, and no step of it
        ; u * S at each end
        lda u1
        ldx u1 + 1
        ldy #S1
        jsr uscale
        lda er
        sta US1
        lda er + 1
        sta US1 + 1
        lda er + 2
        sta US1 + 2
        lda u2
        ldx u2 + 1
        ldy #S2
        jsr uscale
        lda er
        sta US2
        lda er + 1
        sta US2 + 1
        lda er + 2
        sta US2 + 2
@nous:  jsr steps                       ; dS, dUS, Sacc, USacc
        jsr rows_init
        ; the columns
        PS 4
        lda c1
        sta cc
@col:   ldx cc
        PCOUNT 2
        lda solid,x
        bne @next
        lda lowd                        ; low detail: the even columns only, each drawn two
        beq :+                          ; wide; the odd one takes its neighbour's clips
        txa
        lsr
        bcs @next
:       PS 5
        jsr column
        PE 5
        lda lowd
        beq @next
        ldx cc
        lda ccbuf,x
        sta ccbuf + 1,x
        lda fcbuf,x
        sta fcbuf + 1,x
        lda solid,x
        beq @next
        lda solid + 1,x
        bne @next
        inc solid + 1,x
        inc nsolid
@next:  clc
        lda Sacc
        adc dS
        sta Sacc
        lda Sacc + 1
        adc dS + 1
        sta Sacc + 1
        lda Sacc + 2
        adc dS + 2
        sta Sacc + 2
        lda Sacc + 3
        adc dS + 3
        sta Sacc + 3
        clc
        lda USacc
        adc dUS
        sta USacc
        lda USacc + 1
        adc dUS + 1
        sta USacc + 1
        lda USacc + 2
        adc dUS + 2
        sta USacc + 2
        lda USacc + 3
        adc dUS + 3
        sta USacc + 3
        ; and the rows (their low three bytes are 8.8 rows: the steps are rounded to that)
        .repeat 2, K
        clc
        .repeat 3, I
        lda rowR + 4 * K + 1 + I
        adc rowD + 4 * K + 1 + I
        sta rowR + 4 * K + 1 + I
        .endrepeat
        .endrepeat
        lda nrb                         ; one-sided: two heights
        cmp #16
        bne @rdone
        .repeat 2, K
        clc
        .repeat 3, I
        lda rowR + 8 + 4 * K + 1 + I
        adc rowD + 8 + 4 * K + 1 + I
        sta rowR + 8 + 4 * K + 1 + I
        .endrepeat
        .endrepeat
@rdone:
        lda cc
        cmp c2
        beq @end
        inc cc
        jmp @col
@end:   PE 4
        lda closed                      ; a solid wall hides what is behind
        beq @out
        lda c2                          ; (low detail: its last pair whole)
        ldx lowd
        beq :+
        ora #1
:       sta t0
        ldx c1
:       lda solid,x
        bne :+
        inc solid,x
        inc nsolid
:       cpx t0
        beq @out
        inx
        bne :--
@out:   rts

; Carry clear when the Z (3 bytes at X) is in front of the near plane... no:
; carry set when Z >= NEAR.
z_near: lda 2,x
        bmi @no
        bne @yes
        lda 1,x
        bne @yes
        lda 0,x
        cmp #NEAR
        rts
@no:    clc
        rts
@yes:   sec
        rts

; view_vertex through a cache of 64 vertices, cleared each frame: most
; vertices end several segs.  The place is bits 3-8 of x and of y, exclusive
; or'd (map vertices sit on a grid of 8 or more, mostly).
vertex_c:
        sty t6
        iny
        lda (ssp),y
        lsr
        dey
        lda (ssp),y
        ror
        lsr
        lsr
        sta t5
        iny
        iny
        iny
        lda (ssp),y
        lsr
        dey
        lda (ssp),y
        ror
        lsr
        lsr
        eor t5
        tax
        lda (ssp),y
        cmp vc_yl,x
        bne @miss
        iny
        lda (ssp),y
        cmp vc_yh,x
        bne @miss
        ldy t6
        lda (ssp),y
        cmp vc_xl,x
        bne @miss
        iny
        lda (ssp),y
        cmp vc_xh,x
        bne @miss
        .repeat 6, I
        lda vc_v + 64 * I,x
        sta vx + I
        .endrepeat
        rts
@miss:  stx vc_i
        ldy t6
        jsr view_vertex
        ldx vc_i
        ldy t6
        lda (ssp),y
        sta vc_xl,x
        iny
        lda (ssp),y
        sta vc_xh,x
        iny
        lda (ssp),y
        sta vc_yl,x
        iny
        lda (ssp),y
        sta vc_yh,x
        .repeat 6, I
        lda vx + I
        sta vc_v + 64 * I,x
        .endrepeat
        rts

; Empty the vertex cache: every place holds vertex (0, 0), which belongs in
; place 0, and place 0 one that belongs in place 1.
vc_clear:
        lda #0
        ldx #63
:       sta vc_xl,x
        sta vc_xh,x
        sta vc_yl,x
        sta vc_yh,x
        dex
        bpl :-
        lda #8
        sta vc_xl
        rts

; The seg record's vertex at Y (x, then y) into view space: vx (X), vz (Z),
; 24-bit signed, 12.4.  X = dx sin - dy cos, Z = dx cos + dy sin.
.ifdef DUME_PROF
view_vertex: PS 10
        jsr view_vertex_i
        PE 10
        rts
view_vertex_i:
.else
view_vertex:
.endif
        sec
        lda (ssp),y
        sbc px
        sta dvx
        iny
        lda (ssp),y
        sbc px + 1
        sta dvx + 1
        iny
        sec
        lda (ssp),y
        sbc py
        sta dvy
        iny
        lda (ssp),y
        sbc py + 1
        sta dvy + 1
        ldx #dvx
        jsr lg_signed16
        lda lr
        sta lgdx
        lda lr + 1
        sta lgdx + 1
        stx sdx
        ldx #dvy
        jsr lg_signed16
        lda lr
        sta lgdy
        lda lr + 1
        sta lgdy + 1
        stx sdy
        ; Z
        lda #0
        ldx #3
:       sta acc,x
        dex
        bpl :-
        ldx #0                          ; dx * cos
        ldy #0
        jsr vterm
        jsr acc_add
        ldx #1                          ; dy * sin
        ldy #1
        jsr vterm
        jsr acc_add
        lda acc
        sta vz
        lda acc + 1
        sta vz + 1
        lda acc + 2
        sta vz + 2
        ; X
        lda #0
        ldx #3
:       sta acc,x
        dex
        bpl :-
        ldx #0                          ; dx * sin
        ldy #1
        jsr vterm
        jsr acc_add
        ldx #1                          ; - dy * cos
        ldy #0
        jsr vterm
        jsr acc_sub
        lda acc
        sta vx
        lda acc + 1
        sta vx + 1
        lda acc + 2
        sta vx + 2
        rts

; er = dx or dy (X = 0 / 1) times cos or sin (Y = 0 / 1) >> 10, signed.
vterm:  lda sdx,x
        and #$40
        bne @zero
        lda csg,y
        and #$40
        bne @zero
        lda csg,y
        eor sdx,x
        and #$80
        sta t0                          ; sign of the product
        txa
        asl
        tax
        tya
        asl
        tay
        clc
        lda lgdx,x
        adc lgcos,y
        sta ex
        lda lgdx + 1,x
        adc lgcos + 1,y
        sta ex + 1
        sec
        lda ex
        sbc #<10240
        sta ex
        lda ex + 1
        sbc #>10240
        sta ex + 1
        jsr exp
        lda t0
        jmp er_sign
@zero:  lda #0
        sta er
        sta er + 1
        sta er + 2
        sta er + 3
        rts

acc_add:
        clc
        .repeat 4, I
        lda acc + I
        adc er + I
        sta acc + I
        .endrepeat
        rts
acc_sub:
        sec
        .repeat 4, I
        lda acc + I
        sbc er + I
        sta acc + I
        .endrepeat
        rts

; Negate er (4 bytes) if A bit 7 is set.
er_sign:
        bpl er_out
neg_er: sec
        .repeat 4, I
        lda #0
        sbc er + I
        sta er + I
        .endrepeat
er_out: rts

; Near clip of the v1 end: f = (NEAR - Z1) / (Z2 - Z1) (16 fraction bits),
; X1 += (X2 - X1) f, u1 += length f, Z1 = NEAR.
clip_v1:
        sec
        lda #NEAR
        sbc Z1
        sta lv
        lda #0
        sbc Z1 + 1
        sta lv + 1
        lda #0
        sbc Z1 + 2
        sta lv + 2
        lda #0
        sta lv + 3
        sec
        lda Z2
        sbc Z1
        sta cz
        lda Z2 + 1
        sbc Z1 + 1
        sta cz + 1
        lda Z2 + 2
        sbc Z1 + 2
        sta cz + 2
        jsr clip_f                      ; lgf = log2 f
        sec
        lda X2
        sbc X1
        sta lv
        lda X2 + 1
        sbc X1 + 1
        sta lv + 1
        lda X2 + 2
        sbc X1 + 2
        sta lv + 2
        jsr clip_mul                    ; er = (lv, signed) * f
        clc
        lda X1
        adc er
        sta X1
        lda X1 + 1
        adc er + 1
        sta X1 + 1
        lda X1 + 2
        adc er + 2
        sta X1 + 2
        jsr clip_len                    ; er = length * f
        clc
        lda u1
        adc er
        sta u1
        lda u1 + 1
        adc er + 1
        sta u1 + 1
        lda #NEAR
        sta Z1
        lda #0
        sta Z1 + 1
        sta Z1 + 2
        rts

clip_v2:
        sec
        lda #NEAR
        sbc Z2
        sta lv
        lda #0
        sbc Z2 + 1
        sta lv + 1
        lda #0
        sbc Z2 + 2
        sta lv + 2
        lda #0
        sta lv + 3
        sec
        lda Z1
        sbc Z2
        sta cz
        lda Z1 + 1
        sbc Z2 + 1
        sta cz + 1
        lda Z1 + 2
        sbc Z2 + 2
        sta cz + 2
        jsr clip_f
        sec
        lda X1
        sbc X2
        sta lv
        lda X1 + 1
        sbc X2 + 1
        sta lv + 1
        lda X1 + 2
        sbc X2 + 2
        sta lv + 2
        jsr clip_mul
        clc
        lda X2
        adc er
        sta X2
        lda X2 + 1
        adc er + 1
        sta X2 + 1
        lda X2 + 2
        adc er + 2
        sta X2 + 2
        jsr clip_len
        sec
        lda u2
        sbc er
        sta u2
        lda u2 + 1
        sbc er + 1
        sta u2 + 1
        lda #NEAR
        sta Z2
        lda #0
        sta Z2 + 1
        sta Z2 + 2
        rts

; lgf = log2 of lv / cz (both positive, 24 bits), 1024ths
clip_f: jsr lg
        lda lr
        sta lgf
        lda lr + 1
        sta lgf + 1
        lda cz
        sta lv
        lda cz + 1
        sta lv + 1
        lda cz + 2
        sta lv + 2
        lda #0
        sta lv + 3
        jsr lg
        sec
        lda lgf
        sbc lr
        sta lgf
        lda lgf + 1
        sbc lr + 1
        sta lgf + 1
        rts

; er = lv (24-bit signed) * f
clip_mul:
        lda lv + 2
        sta t7                          ; sign
        bpl :+
        sec
        lda #0
        sbc lv
        sta lv
        lda #0
        sbc lv + 1
        sta lv + 1
        lda #0
        sbc lv + 2
        sta lv + 2
:       lda #0
        sta lv + 3
        lda lv
        ora lv + 1
        ora lv + 2
        bne :+
        sta er
        sta er + 1
        sta er + 2
        sta er + 3
        rts
:       jsr lg
        clc
        lda lr
        adc lgf
        sta ex
        lda lr + 1
        adc lgf + 1
        sta ex + 1
        jsr exp
        lda t7
        jmp er_sign

clip_len:
        ldy #SG_LEN
        lda (ssp),y
        sta lv
        iny
        lda (ssp),y
        sta lv + 1
        lda #0
        sta lv + 2
        jmp clip_mul

; Screen x (8.8, 3 bytes signed: t0-t2) of the view-space point at X
; (X, then Z, 3 bytes each); lgZ = log2 Z.  20480 + 20480 X / Z, held
; to +-2^21.
.ifdef DUME_PROF
project: PS 8
        jsr project_i
        PE 8
        rts
project_i:
.else
project:
.endif
        stx t6
        lda 3,x
        sta lv
        lda 4,x
        sta lv + 1
        lda 5,x
        sta lv + 2
        lda #0
        sta lv + 3
        jsr lg
        lda lr
        sta lgZ
        lda lr + 1
        sta lgZ + 1
        ldx t6
        lda 2,x
        sta t7                          ; sign of X
        bpl :+
        sec
        lda #0
        sbc 0,x
        sta lv
        lda #0
        sbc 1,x
        sta lv + 1
        lda #0
        sbc 2,x
        sta lv + 2
        jmp :++
:       lda 0,x
        sta lv
        lda 1,x
        sta lv + 1
        lda 2,x
        sta lv + 2
:       lda #0
        sta lv + 3
        lda lv
        ora lv + 1
        ora lv + 2
        bne :+
        lda #<20480
        sta t0
        lda #>20480
        sta t1
        lda #0
        sta t2
        rts
:       jsr lg
        clc
        lda lr
        adc #<LG_20480
        sta ex
        lda lr + 1
        adc #>LG_20480
        sta ex + 1
        sec
        lda ex
        sbc lgZ
        sta ex
        lda ex + 1
        sbc lgZ + 1
        sta ex + 1
        jsr exp
        lda er + 3                      ; hold to 2^21
        bne @big
        lda er + 2
        cmp #$20
        bcc :+
@big:   lda #$FF
        sta er
        sta er + 1
        lda #$1F
        sta er + 2
:       lda t7
        bpl :+
        jsr neg_er
:       clc
        lda er
        adc #<20480
        sta t0
        lda er + 1
        adc #>20480
        sta t1
        lda er + 2
        adc #0
        sta t2
        rts

; Scale at the point just projected: 160 * 16 * 4096 / Z, held to
; SMIN-SMAX.  A = high, X = low.
scale_z:
        sec
        lda #<LG_SCALE
        sbc lgZ
        sta ex
        lda #>LG_SCALE
        sbc lgZ + 1
        sta ex + 1
        jsr exp
        lda er + 3
        ora er + 2
        bne @max
        lda er + 1
        cmp #>SMAX
        bcc :+
        bne @max
        lda er
        cmp #<SMAX
        bcs @max
:       lda er + 1
        cmp #>SMIN
        bcc @min
        bne :+
        lda er
        cmp #<SMIN
        bcc @min
:       ldx er
        lda er + 1
        rts
@max:   ldx #<SMAX
        lda #>SMAX
        rts
@min:   ldx #<SMIN
        lda #>SMIN
        rts

; er = u (A low, X high) * S (zero page word at Y) / 16; 0 for u = 0
uscale: sta lv
        stx lv + 1
        ora lv + 1
        bne :+
        sta er
        sta er + 1
        sta er + 2
        sta er + 3
        rts
:       lda #0
        sta lv + 2
        sta lv + 3
        sty t6
        jsr lg
        lda lr
        sta lgu
        lda lr + 1
        sta lgu + 1
        ldx t6
        lda 0,x
        sta lv
        lda 1,x
        sta lv + 1
        lda #0
        sta lv + 2
        sta lv + 3
        jsr lg
        clc
        lda lr
        adc lgu
        sta ex
        lda lr + 1
        adc lgu + 1
        sta ex + 1
        sec
        lda ex
        sbc #<4096
        sta ex
        lda ex + 1
        sbc #>4096
        sta ex + 1
        jmp exp

; dS = (S2 - S1) * 2^24 / span, dUS = (US2 - US1) * 2^16 / span (span =
; sx2 - sx1, 8.8); then the accumulators at the first column's centre.
; Under a column wide: no steps.
.ifdef DUME_PROF
steps: PS 11
        jsr steps_i
        PE 11
        rts
steps_i:
.else
steps:
.endif
  sec
        lda sx2
        sbc sx1
        sta lv
        lda sx2 + 1
        sbc sx1 + 1
        sta lv + 1
        lda sx2 + 2
        sbc sx1 + 2
        sta lv + 2
        lda #0
        sta lv + 3
        lda lv + 2
        ora lv + 1
        bne :+
        jmp @flat
:       jsr lg
        lda lr
        sta lgspan
        lda lr + 1
        sta lgspan + 1
        ; dS
        sec
        lda S2
        sbc S1
        sta lv
        lda S2 + 1
        sbc S1 + 1
        sta lv + 1
        lda #0
        sbc #0
        sta lv + 2                      ; sign: 0 or $FF
        ldx #dS
        lda #>(24 * 1024)
        jsr dstep
        lda hastex
        beq :+
        ; dUS
        sec
        lda US2
        sbc US1
        sta lv
        lda US2 + 1
        sbc US1 + 1
        sta lv + 1
        lda US2 + 2
        sbc US1 + 2
        sta lv + 2
        ldx #dUS
        lda #>(16 * 1024)
        jsr dstep
:       ; x0 = c1 * 256 + 128 - sx1 (>= 0)
        sec
        lda #128
        sbc sx1
        sta lv
        lda c1
        sbc sx1 + 1
        sta lv + 1
        lda #0
        sbc sx1 + 2
        sta lv + 2
        lda #0
        sta lv + 3
        lda lv
        ora lv + 1
        ora lv + 2
        bne :+
        sta lgx0                        ; x0 = 0: no offset
        sta lgx0 + 1
        lda #$FF
        sta x0z
        bne @acc
:       lda #0
        sta x0z
        jsr lg
        lda lr
        sta lgx0
        lda lr + 1
        sta lgx0 + 1
@acc:   ; Sacc = S1 << 16 + dS * x0 / 256
        lda #0
        sta Sacc
        sta Sacc + 1
        lda S1
        sta Sacc + 2
        lda S1 + 1
        sta Sacc + 3
        ldx #dS
        jsr offset
        clc
        .repeat 4, I
        lda Sacc + I
        adc er + I
        sta Sacc + I
        .endrepeat
        lda hastex
        bne :+
        rts
:       ; USacc = US1 << 8 + dUS * x0 / 256
        lda #0
        sta USacc
        lda US1
        sta USacc + 1
        lda US1 + 1
        sta USacc + 2
        lda US1 + 2
        sta USacc + 3
        ldx #dUS
        jsr offset
        clc
        .repeat 4, I
        lda USacc + I
        adc er + I
        sta USacc + I
        .endrepeat
        rts
@flat:  lda #0
        ldx #3
:       sta dS,x
        sta dUS,x
        dex
        bpl :-
        sta Sacc
        sta Sacc + 1
        sta USacc
        lda S1
        sta Sacc + 2
        lda S1 + 1
        sta Sacc + 3
        lda US1
        sta USacc + 1
        lda US1 + 1
        sta USacc + 2
        lda US1 + 2
        sta USacc + 3
        rts

; The step at X (4 bytes): lv (24-bit signed) * 2^(A * 256 / 1024... A is
; the high byte of the shift in 1024ths) / span.
dstep:  stx t6
        sta dsh
        lda lv + 2
        sta t7
        bpl :+
        sec
        lda #0
        sbc lv
        sta lv
        lda #0
        sbc lv + 1
        sta lv + 1
        lda #0
        sbc lv + 2
        sta lv + 2
:       lda #0
        sta lv + 3
        lda lv
        ora lv + 1
        ora lv + 2
        bne :+
        ldx t6
        sta 0,x
        sta 1,x
        sta 2,x
        sta 3,x
        rts
:       jsr lg
        sec
        lda lr
        sbc lgspan
        sta ex
        lda lr + 1
        sbc lgspan + 1
        clc
        adc dsh
        sta ex + 1
        bvc :+
        lda #$7F                        ; past 2^31: as big as it goes
        sta ex + 1
:       jsr exp
        lda t7
        jsr er_sign
        ldx t6
        lda er
        sta 0,x
        lda er + 1
        sta 1,x
        lda er + 2
        sta 2,x
        lda er + 3
        sta 3,x
        rts

; er = (step at X) * x0 / 256, signed
offset: lda x0z
        bne @zero
        lda 3,x
        sta t7
        bpl :+
        sec
        lda #0
        sbc 0,x
        sta lv
        lda #0
        sbc 1,x
        sta lv + 1
        lda #0
        sbc 2,x
        sta lv + 2
        lda #0
        sbc 3,x
        sta lv + 3
        jmp :++
:       lda 0,x
        sta lv
        lda 1,x
        sta lv + 1
        lda 2,x
        sta lv + 2
        lda 3,x
        sta lv + 3
:       lda lv
        ora lv + 1
        ora lv + 2
        ora lv + 3
        beq @zero
        jsr lg
        sec
        lda lr
        sbc #<8192
        sta ex
        lda lr + 1
        sbc #>8192
        sta ex + 1
        clc
        lda ex
        adc lgx0
        sta ex
        lda ex + 1
        adc lgx0 + 1
        sta ex + 1
        bvc :+
        lda #$7F
        sta ex + 1
:       jsr exp
        lda t7
        jmp er_sign
@zero:  lda #0
        sta er
        sta er + 1
        sta er + 2
        sta er + 3
        rts

; The seg's heights, flags, light and textures.
.ifdef DUME_PROF
seg_prep: PS 13
        jsr seg_prep_i
        PE 13
        rts
seg_prep_i:
.else
seg_prep:
.endif
        ldx fsec
        sec
        lda ce_lo,x
        sbc viewz
        sta h_top
        lda ce_hi,x
        sbc viewz + 1
        sta h_top + 1
        sec
        lda fl_lo,x
        sbc viewz
        sta h_bot
        lda fl_hi,x
        sbc viewz + 1
        sta h_bot + 1
        ; light: the sector's, one darker along x, one lighter along y
        lda sec_light,x
        and #$0F                        ; (bits 4-5: what the floor does to the viewer)
        ldy #SG_FL
        sta t0
        lda (ssp),y
        sta sflags
        asl
        bcc :+
        inc t0                          ; bit 7: lighter
:       asl
        bcc :+
        dec t0                          ; bit 6: darker
:       lda t0
        bpl :+
        lda #0
:       cmp #16
        bcc :+
        lda #15
:       ldx #0                          ; lptr = lighttab + light * 64
        stx lptr
        lsr
        ror lptr
        lsr
        ror lptr
        clc
        adc #>lighttab
        sta lptr + 1
        lda lptr
        clc
        adc #<lighttab
        sta lptr
        bcc :+
        inc lptr + 1
:       lda sflags                      ; next to a moving sector: the top texels now
        and #8
        beq :+
        jsr dyn_tt
:       lda #0
        sta has_up
        sta has_lo
        sta has_mid
        lda bsec
        cmp #$FF
        bne @two
        ; one-sided
        lda #1
        sta markc
        sta markf
        sta closed
        ldy #SG_TM
        lda (ssp),y
        beq :+
        sta has_mid
        ldx #0
        jsr tex_cache
        ldy #SG_TT0                     ; tm = tt0 + top
        lda (ssp),y
        clc
        adc h_top
        sta t0
        lda #0
        adc h_top + 1
        ldx #0
        jsr set_tm
:       jmp @lgs
@two:   ldx bsec
        sec
        lda ce_lo,x
        sbc viewz
        sta h_high
        lda ce_hi,x
        sbc viewz + 1
        sta h_high + 1
        sec
        lda fl_lo,x
        sbc viewz
        sta h_low
        lda fl_hi,x
        sbc viewz + 1
        sta h_low + 1
        ldy fsec                        ; both skies: no upper wall
        lda sec_flags,y
        and sec_flags,x
        and #1
        beq :+
        lda h_top
        sta h_high
        lda h_top + 1
        sta h_high + 1
:       lda #0
        sta markc
        sta markf
        sta closed
        lda h_high                      ; markc: high != top or colours differ
        cmp h_top
        bne @mc
        lda h_high + 1
        cmp h_top + 1
        bne @mc
        lda sec_ccol,x
        cmp sec_ccol,y
        beq :+
@mc:    inc markc
:       lda h_low
        cmp h_bot
        bne @mf
        lda h_low + 1
        cmp h_bot + 1
        bne @mf
        lda sec_fcol,x
        cmp sec_fcol,y
        beq :+
@mf:    inc markf
:       ; closed: back ceiling <= front floor, or back floor >= front ceiling
        sec
        lda fl_lo,y
        sbc ce_lo,x
        lda fl_hi,y
        sbc ce_hi,x
        bvc :+
        eor #$80
:       bpl @cl                         ; front floor >= back ceiling
        sec
        lda fl_lo,x
        sbc ce_lo,y
        lda fl_hi,x
        sbc ce_hi,y
        bvc :+
        eor #$80
:       bmi @ncl
@cl:    lda #1
        sta closed
        sta markc
        sta markf
@ncl:   ; an upper wall: texture and high < top
        ldy #SG_TU
        lda (ssp),y
        beq @nup
        sec
        lda h_high
        sbc h_top
        lda h_high + 1
        sbc h_top + 1
        bvc :+
        eor #$80
:       bpl @nup
        lda (ssp),y
        sta has_up
        ldx #1
        jsr tex_cache
        ldy #SG_TT1
        lda (ssp),y
        clc
        adc h_top
        sta t0
        lda #0
        adc h_top + 1
        ldx #1
        jsr set_tm
@nup:   ; a lower wall: texture and low > bottom
        ldy #SG_TL
        lda (ssp),y
        beq @lgs
        sec
        lda h_bot
        sbc h_low
        lda h_bot + 1
        sbc h_low + 1
        bvc :+
        eor #$80
:       bpl @lgs
        lda (ssp),y
        sta has_lo
        ldx #2
        jsr tex_cache
        ldy #SG_TT2
        lda (ssp),y
        clc
        adc h_low
        sta t0
        lda #0
        adc h_low + 1
        ldx #2
        jsr set_tm
@lgs:   ; drawc = markc and (top > 0 or sky); drawf = markf and bottom < 0
        lda #0
        sta drawc
        sta drawf
        lda markc
        beq :+
        ldx fsec
        lda sec_flags,x
        and #1
        bne @dc
        lda h_top + 1
        bmi :+
        ora h_top
        beq :+
@dc:    inc drawc
:       lda markf
        beq :+
        lda h_bot + 1
        bpl :+
        inc drawf
:       ; logs of the heights
.ifndef DUME_PROF                       ; (a profiling build is short of room)
        lda fsec                        ; (the front sector's are kept from seg to seg)
        cmp lgh_sec
        beq :+
        sta lgh_sec
.endif
        ldx #0
        jsr lg_height
        ldx #2
        jsr lg_height
:       lda bsec
        cmp #$FF
        beq :+
        ldx #4
        jsr lg_height
        ldx #6
        jsr lg_height
:       lda #0
        sta lastf_ok
        sta lastf_ok + 1
        sta lastf_ok + 2
        sta lastf_ok + 3
        sta lastf_ok + 4
        rts

; log2 of |height X/2| (h_top, h_bot, h_high, h_low), its sign in hsg
lg_height:
        lda h_top,x
        sta t0
        lda h_top + 1,x
        sta t1
        stx t6
        txa
        lsr
        tay
        lda t1
        and #$80
        sta hsg,y
        bpl :+
        sec
        lda #0
        sbc t0
        sta t0
        lda #0
        sbc t1
        sta t1
:       lda t0
        ora t1
        bne :+
        lda #$40
        sta hsg,y                       ; zero
        rts
:       lda t0
        sta lv
        lda t1
        sta lv + 1
        lda #0
        sta lv + 2
        sta lv + 3
        jsr lg
        ldx t6
        lda lr
        sta lg_h,x
        lda lr + 1
        sta lg_h + 1,x
        rts

; Texture A into cache slot X (0 mid, 1 upper, 2 lower)
tex_cache:
        tay
        sta tc_id,x
        lda tx_a0,y
        sta tc_a0,x
        lda tx_a1,y
        sta tc_a1,x
        lda tx_a2,y
        sta tc_a2,x
        lda tx_s0,y
        sta tc_s0,x
        lda tx_s1,y
        sta tc_s1,x
        lda tx_s2,y
        sta tc_s2,x
        lda tx_l0,y
        sta tc_l0,x
        lda tx_l1,y
        sta tc_l1,x
        lda tx_l0,y                     ; collen - 1, for the clamp
        sec
        sbc #1
        sta tc_m0,x
        lda tx_l1,y
        sbc #0
        sta tc_m1,x
        lda tx_wmask,y
        sta tc_w,x
        lda #$FF
        sta tc_sh,x                     ; no shade cached
        rts

; tm * 128 (t0 low, A high: a signed map-unit height) into slot X
set_tm: sta t1
        lda #0
        sta t2
        lda t1
        bpl :+
        dec t2
:       lda t1                          ; * 256: texels, 8.8
        sta tc_tm2,x
        lda t0
        sta tc_tm1,x
        lda #0
        sta tc_tm0,x
        rts

; --- a column ----------------------------------------------------------------------
column:
        PCOUNT 5
        inc st_cols
        bne :+
        inc st_cols + 1
:       ; a far wall (a small scale) is drawn flat, in its texture's average
        ; colour: no texture step, no column, and its fills join up
        lda #0
        sta far
        lda farflat
        beq @near
        lda Sacc + 2
        cmp fars
        lda Sacc + 3
        sbc fars + 1
        bcs @near
        inc far
@near:  lda #0                          ; the texture step and column are worked out when the
        sta texok                       ; column's first piece is drawn (col_tex): most have none
        ldx cc
        lda ccbuf,x
        sta ccB
        lda fcbuf,x
        sta fcB
        ; yl = max(ceil(row of top), cc + 1); yh = min(floor(row of bottom), fc - 1)
        ldx #0
        jsr row_ceil
        ldx ccB
        inx
        stx t0
        cmp t0
        bcs :+
        lda t0
:       sta ylB
        ldx #2
        jsr row_floor
        ldx fcB
        dex
        stx t0
        cmp t0
        bcc :+
        lda t0
:       sta yhB
        ; ceiling: rows cc+1 .. min(yl-1, fc-1)
        lda drawc
        beq @nofc
        ldx ylB
        dex
        cpx ccB
        beq @nofc
        bcc @nofc
        txa                             ; ylB - 1
        ldx fcB
        dex
        stx t0
        cmp t0
        bcc :+
        lda t0
:       sec
        sbc ccB
        beq @nofc
        bcc @nofc
        sta fn
        lda ccB
        sta fy1
        ldx fsec
        lda sec_ccol,x
        sta fcol
        lda #0
        sta fkind
        PS 7
        jsr fill
        PE 7
@nofc:  ; floor: rows max(yh+1, cc+1) .. fc-1
        lda drawf
        beq @noff
        ldx fcB
        dex
        cpx yhB
        beq @noff
        bcc @noff
        lda yhB
        cmp ccB
        bcs :+
        lda ccB
:       sta fy1
        lda fcB
        sec
        sbc #1
        sec
        sbc fy1
        beq @noff
        bcc @noff
        sta fn
        ldx fsec
        lda sec_fcol,x
        sta fcol
        lda #1
        sta fkind
        PS 7
        jsr fill
        PE 7
@noff:
@shd:   lda Sacc + 3                    ; shade: lighttab[light][min(63, S >> 8)]
        cmp #64
        bcc :+
        lda #63
:       tay
        lda (lptr),y
        sta shade
        ; the walls
        lda bsec
        cmp #$FF
        bne @two
        lda has_mid
        beq :+
        lda ylB
        sta py1
        lda yhB
        sta py2
        ldx #0
        PS 6
        jsr piece
        PE 6
:       ldx cc
        lda #VIEWH + 1
        sta ccbuf,x
        lda #0
        sta fcbuf,x
        jmp mark_solid
@two:   lda has_up
        beq @noup
        ldx #4
        jsr row_floor                   ; mid = min(row of high, fc - 1)
        ldx fcB
        dex
        stx t0
        cmp t0
        bcc :+
        lda t0
:       sta midB
        cmp ylB
        bcc @upno
        lda ylB
        sta py1
        lda midB
        sta py2
        ldx #1
        PS 6
        jsr piece
        PE 6
        lda midB
        sta ccB
        jmp @lower
@upno:  ldx ylB
        dex
        stx ccB
        jmp @lower
@noup:  lda markc
        beq @lower
        ldx ylB
        dex
        stx ccB
@lower: lda has_lo
        beq @nolo
        ldx #6
        jsr row_ceil                    ; mid = max(row of low, cc + 1)
        ldx ccB
        inx
        stx t0
        cmp t0
        bcs :+
        lda t0
:       sta midB
        lda yhB
        cmp midB
        bcc @lono
        lda midB
        sta py1
        lda yhB
        sta py2
        ldx #2
        PS 6
        jsr piece
        PE 6
        lda midB
        sta fcB
        jmp @clips
@lono:  ldx yhB
        inx
        stx fcB
        jmp @clips
@nolo:  lda markf
        beq @clips
        ldx yhB
        inx
        stx fcB
@clips: ldx cc
        lda ccB
        sta ccbuf,x
        lda fcB
        sta fcbuf,x
        ldy fcB                         ; ceilclip >= floorclip - 1: done
        dey
        cpy ccB
        beq mark_solid
        bcc mark_solid
        rts

mark_solid:
        ldx cc
        lda solid,x
        bne :+
        inc solid,x
        inc nsolid
:       rts

; This column's texture step (istep), texture column (ucol) and the log of
; its scale, once a column, and only for a column that has a piece to draw.
col_tex:
        inc texok
        lda Sacc + 2                    ; S (16 bits), its log
        sta lv
        lda Sacc + 3
        sta lv + 1
        ora lv
        bne :+
        lda #1
        sta lv
:       lda #0
        sta lv + 2
        sta lv + 3
        jsr lg
        lda lr
        sta lgS
        lda lr + 1
        sta lgS + 1
        sec                             ; istep = 2^20 / S: texels a row, 8.8
        lda #<(20 * 1024)
        sbc lgS
        sta ex
        lda #>(20 * 1024)
        sbc lgS + 1
        sta ex + 1
        jsr exp
        lda er + 2
        ora er + 3
        beq :+
        lda #$FF
        sta er
        sta er + 1
:       lda er
        sta istep
        lda er + 1
        sta istep + 1
        ; u = US * 16 / S
        lda USacc + 3
        bmi @u0
        sta lv + 2
        lda USacc + 2
        sta lv + 1
        lda USacc + 1
        sta lv
        ora lv + 1
        ora lv + 2
        beq @u0
        lda #0
        sta lv + 3
        jsr lg
        clc
        lda lr
        adc #<4096
        sta ex
        lda lr + 1
        adc #>4096
        sta ex + 1
        sec
        lda ex
        sbc lgS
        sta ex
        lda ex + 1
        sbc lgS + 1
        sta ex + 1
        jsr exp
        lda er
        sta ucol
        lda er + 1
        sta ucol + 1
        rts
@u0:    lda #0
        sta ucol
        sta ucol + 1
        rts

; Row of height X (0 top, 2 bottom, 4 high, 6 low) at this column's scale,
; 8.8, into t2:t1 (t2 sign); then the row biased by one and held to 0-202.
; row_ceil rounds up, row_floor down.
row_ceil:
        jsr row_v
        clc
        lda t0
        adc #$FF
        lda t1
        adc #0
        sta t1
        lda t2
        adc #0
        sta t2
        jmp row_b
row_floor:
        jsr row_v
row_b:  ; t2:t1 = row (signed); +1, held to 0-202
        lda t2
        bmi @lo
        bne @hi
        lda t1
        cmp #VIEWH + 2
        bcs @hi
        adc #1
        rts
@lo:    lda t1
        cmp #$FF
        bne :+
        lda t2
        cmp #$FF
        bne :+
        lda #0                          ; row -1
        rts
:       lda #0
        rts
@hi:    lda #VIEWH + 2
        rts

; t0-t2 = the row of height X (0 top, 2 bottom, 4 high, 6 low) at this
; column, 8.8 signed: the accumulator's bits 8-31
row_v:  txa
        asl
        tax
        lda rowR + 1,x
        sta t0
        lda rowR + 2,x
        sta t1
        lda rowR + 3,x
        sta t2
        rts

; The row accumulators at the first column, and their steps:
; R = 100 * 65536 - h * Sacc / 4096, D = - h * dS / 4096 (16.16 rows),
; for the seg's heights (two, or four for a two-sided seg).
.ifdef DUME_PROF
rows_init: PS 12
        jsr rows_init_i
        PE 12
        rts
rows_init_i:
.else
rows_init:
.endif
        ldx #3
:       lda Sacc,x
        sta lv,x
        dex
        bpl :-
        jsr lg
        sec
        lda lr
        sbc #<12288
        sta lgSa
        lda lr + 1
        sbc #>12288
        sta lgSa + 1
.ifndef DUME_PROF
        lda c1                          ; one column: nothing is stepped
        cmp c2
        bne :+
        lda #$40
        sta dsg
        bne @k
:
.endif
        lda dS + 3                      ; |dS|, its sign, its log
        and #$80
        sta dsg
        ldx #3
:       lda dS,x
        sta lv,x
        dex
        bpl :-
        lda dsg
        bpl :+
        sec
        .repeat 4, I
        lda #0
        sbc lv + I
        sta lv + I
        .endrepeat
:       lda lv
        ora lv + 1
        ora lv + 2
        ora lv + 3
        bne :+
        lda #$40                        ; no step
        sta dsg
        bne @k
:       jsr lg
        sec
        lda lr
        sbc #<12288
        sta lgdS
        lda lr + 1
        sbc #>12288
        sta lgdS + 1
@k:     lda #8                          ; heights: 2, or 4 for a two-sided seg
        ldx bsec
        cpx #$FF
        beq :+
        lda #16
:       sta nrb
        ldx #0                          ; X: 0, 4, 8, 12 into rowR / rowD
@h:     txa
        lsr
        lsr
        tay                             ; Y: the height, 0-3
        lda #0
        sta rowR,x
        sta rowR + 1,x
        sta rowD,x
        sta rowD + 1,x
        sta rowD + 2,x
        sta rowD + 3,x
        lda #VIEWC
        sta rowR + 2,x
        lda #0
        sta rowR + 3,x
        lda hsg,y
        and #$40
        beq :+
        jmp @nxt                        ; height 0: row 100, no step
:       stx t6
        sty t5
        tya
        asl
        tay
        clc                             ; R -= h * S / 4096
        lda lg_h,y
        adc lgSa
        sta ex
        lda lg_h + 1,y
        adc lgSa + 1
        sta ex + 1
        jsr exp
        ldy t5
        lda hsg,y
        eor #$80                        ; minus
        jsr er_sign
        ldx t6
        clc
        lda rowR,x
        adc er
        sta rowR,x
        lda rowR + 1,x
        adc er + 1
        sta rowR + 1,x
        lda rowR + 2,x
        adc er + 2
        sta rowR + 2,x
        lda rowR + 3,x
        adc er + 3
        sta rowR + 3,x
        lda dsg                         ; D = - h * dS / 4096
        and #$40
        beq :+
        jmp @nxt
:
        ldy t5
        tya
        asl
        tay
        clc
        lda lg_h,y
        adc lgdS
        sta ex
        lda lg_h + 1,y
        adc lgdS + 1
        sta ex + 1
        jsr exp
        ldy t5
        lda hsg,y
        eor dsg
        eor #$80
        jsr er_sign
        ldx t6
        lda er                          ; rounded to 24.8: the columns step three bytes
        asl
        lda er + 1
        adc #0
        sta rowD + 1,x
        lda er + 2
        adc #0
        sta rowD + 2,x
        lda er + 3
        adc #0
        sta rowD + 3,x
@nxt:   txa
        clc
        adc #4
        tax
        cpx nrb
        beq :+
        jmp @h
:       rts

; A fill of fn rows from row fy1 (actual), colour fcol, kind fkind (0
; ceiling, 1 floor), at column cc: skipped if the background has it, merged
; with the seg's last fill of its kind if that one is the column before.
fill:   PCOUNT 3
        ldy fkind
        cpy #2                          ; a far wall's: kept as it is
        bcs @keep
        tya
        bne @fl
        lda fcol                        ; ceiling: the background colour, above row 100
        cmp bgc
        bne @keep
        clc
        lda fy1
        adc fn
        cmp #VIEWC + 1                        ; last row < 100
        bcs @keep
        rts
@fl:    lda fcol
        cmp bgf
        bne @keep
        lda fy1
        cmp #VIEWC
        bcc @keep
        rts
@keep:  lda lastf_ok,y
        beq @new
        clc
        lda lastf_c,y
        adc pwid
        cmp cc
        bne @new
        lda lastf_y,y
        cmp fy1
        bne @new
        lda lastf_n,y
        cmp fn
        bne @new
        lda lastf_v,y
        cmp fcol
        bne @new
        ; one column wider
        lda cc
        sta lastf_c,y
        lda lastf_p,y
        sta t0
        lda lastf_ph,y
        sta t1
        ldy #4
        lda (t0),y
        clc
        adc pwid
        sta (t0),y
        inc st_merged
        rts
@new:   lda nf + 1                      ; room?  If not: what there is is drawn now
        cmp #>MAXF
        bcc :+
        lda nf
        cmp #<MAXF
        bcc :+
        jsr flush
:       ldy fkind
        lda frp
        sta lastf_p,y
        lda frp + 1
        sta lastf_ph,y
        lda cc
        sta lastf_c,y
        lda fy1
        sta lastf_y,y
        lda fn
        sta lastf_n,y
        lda fcol
        sta lastf_v,y
        lda #1
        sta lastf_ok,y
        jsr new_fill
fill_next:
        clc
        lda frp
        adc #7
        sta frp
        bcc :+
        inc frp + 1
:       inc fvp
        bne :+
        inc fvp + 1
:       inc nf
        bne :+
        inc nf + 1
:       rts

; Write the fill record at frp: rows fy1, fn, column cc, colour fcol.
new_fill:
        ldx fy1
        clc
        lda rowaddr_lo,x
        adc cc
        sta t0
        lda rowaddr_hi,x
        adc #0
        sta t1
        clc
        lda t0
        adc bufb
        ldy #0
        sta (frp),y
        lda t1
        adc bufb + 1
        iny
        sta (frp),y
        lda bufb2
        iny
        sta (frp),y                     ; +8
        lda #0
        iny
        sta (frp),y                     ; +9
        iny
        lda pwid
        sta (frp),y                     ; +10 width
        iny
        lda #0
        sta (frp),y
        iny
        lda fn
        sta (frp),y                     ; +12 height
        ldy #0
        lda fcol
        sta (fvp),y
        rts

; A piece of wall, rows py1-py2 biased, texture slot X, at column cc.
piece:  PCOUNT 4
        lda py2                         ; nothing left of it?
        cmp py1
        bcs :+
        rts
:       lda far
        beq :+
        jmp wall_fill
:       lda np + 1                      ; room?  If not: what there is is drawn now
        cmp #>MAXW
        bcc :+
        lda np
        cmp #<MAXW
        bcc :+
        jsr flush
:       stx pk
        lda texok
        bne :+
        jsr col_tex
:       dec py1                         ; actual rows
        dec py2
        ; t0 = (tm * 256 + (y1 - centre) * istep) >> 8, held to 0 .. collen - 1
        lda py1
        sec
        sbc #VIEWC
        sta t7                          ; signed
        bpl :+
        eor #$FF
        clc
        adc #1
:       sta ma
        lda istep
        sta mb
        lda istep + 1
        sta mb + 1
        jsr mul8x16                     ; mr0-2
        lda t7
        bpl :+
        sec
        lda #0
        sbc mr
        sta mr
        lda #0
        sbc mr + 1
        sta mr + 1
        lda #0
        sbc mr + 2
        sta mr + 2
:       ldx pk
        clc
        lda mr
        adc tc_tm0,x
        and fracmask
        sta pfrac                       ; the first texel's fraction (if the build has them)
        lda mr + 1
        adc tc_tm1,x
        sta t0
        lda mr + 2
        adc tc_tm2,x
        sta t1                          ; t1:t0 = first texel (signed)
        bpl :+
        lda #0
        sta t0
        sta t1
        sta pfrac
:       lda t0                          ; > collen - 1: hold
        cmp tc_m0,x
        lda t1
        sbc tc_m1,x
        bcc :+
        lda tc_m0,x
        sta t0
        lda tc_m1,x
        sta t1
        lda #0
        sta pfrac
:       ; shade * stride (cached per slot)
        lda shade
        cmp tc_sh,x
        beq @shok
        sta tc_sh,x
        sta ma
        lda tc_s0,x
        sta mb
        lda tc_s1,x
        sta mb + 1
        stx t6
        jsr mul8x16
        ldx t6
        ldy tc_s2,x                     ; (a stride of 64 KB and more)
        beq :++
:       clc
        lda mr + 2
        adc tc_sh,x
        sta mr + 2
        dey
        bne :-
:       clc
        lda mr
        adc tc_a0,x
        sta tc_b0,x
        lda mr + 1
        adc tc_a1,x
        sta tc_b1,x
        lda mr + 2
        adc tc_a2,x
        sta tc_b2,x
@shok:  ; + column * collen
        lda ucol                        ; column = u & wmask
        and tc_w,x
        sta ma
        lda tc_l0,x
        sta mb
        lda tc_l1,x
        sta mb + 1
        stx t6
        jsr mul8x16
        ldx t6
        clc
        lda mr
        adc t0
        sta mr
        lda mr + 1
        adc t1
        sta mr + 1
        bcc :+
        inc mr + 2
:       ldy #0
        clc
        lda mr
        adc tc_b0,x
        sta (prp),y                     ; +2 source
        iny
        lda mr + 1
        adc tc_b1,x
        sta (prp),y
        iny
        lda mr + 2
        adc tc_b2,x
        sta (prp),y
        iny
        lda #0
        sta (prp),y                     ; +5
        ; destination: buffer + row * 160 + column
        ldx py1
        clc
        lda rowaddr_lo,x
        adc cc
        sta t0
        lda rowaddr_hi,x
        adc #0
        sta t1
        clc
        lda t0
        adc bufb
        iny
        sta (prp),y                     ; +6
        lda t1
        adc bufb + 1
        iny
        sta (prp),y
        lda bufb2
        iny
        sta (prp),y                     ; +8
        lda #0
        iny
        sta (prp),y                     ; +9
        iny
        lda pwid
        sta (prp),y                     ; +10 width
        iny
        lda #0
        sta (prp),y
        iny
        lda py2                         ; +12 height
        sec
        sbc py1
        clc
        adc #1
        sta (prp),y
        ldy #0
        lda istep
        sta (psp),y
        iny
        lda istep + 1
        sta (psp),y
        iny
        lda pfrac
        sta (psp),y
        clc
        lda prp
        adc #11
        sta prp
        bcc :+
        inc prp + 1
:       clc
        lda psp
        adc #3
        sta psp
        bcc :+
        inc psp + 1
:       inc np
        bne :+
        inc np + 1
:       rts

; A far wall's piece as a fill: rows py1-py2 biased, slot X, the texture's
; average colour in this shade.  Fills of one slot join across columns.
wall_fill:
        ldy shade
        lda avg_lo,y
        sta t0
        lda avg_hi,y
        sta t1
        ldy tc_id,x
        lda (t0),y
        sta fcol
        ldy py1
        dey
        sty fy1
        sec
        lda py2
        sbc py1
        clc
        adc #1
        sta fn
        inx
        inx
        stx fkind
        jmp fill
avg_lo: .repeat 8, I
        .byte <(tx_avg + I * (MAP_NTEX + 1))
        .endrepeat
avg_hi: .repeat 8, I
        .byte >(tx_avg + I * (MAP_NTEX + 1))
        .endrepeat

; --- maths ----------------------------------------------------------------------
; Quarter-square products: mset (A = a), then mby (Y = b): X low, A high.
mset:   sta sqp1
        sta sqp2
        eor #$FF
        sta sqp3
        sta sqp4
        rts
mby:    sec
        lda (sqp1),y
        sbc (sqp3),y
        tax
        lda (sqp2),y
        sbc (sqp4),y
        rts

; mr (3 bytes) = ma (8 bits) * mb (16 bits)
mul8x16:
        lda ma
        jsr mset
        ldy mb
        jsr mby
        stx mr
        sta mr + 1
        ldy mb + 1
        jsr mby
        stx mt + 1
        sta mr + 2
        clc
        lda mt + 1
        adc mr + 1
        sta mr + 1
        bcc :+
        inc mr + 2
:       rts

; mr (4 bytes) = ma * mb, 16x16 unsigned
; (a seg's or a partition line's dx and dy are mostly under 256: a high
; byte that is 0 has no products)
mul16:  lda ma
        jsr mset
        ldy mb
        jsr mby
        stx mr
        sta mr + 1
        lda #0
        sta mr + 2
        sta mr + 3
        ldy mb + 1
        beq :+
        jsr mby                         ; a0 b1
        sta mr + 2
        clc
        txa
        adc mr + 1
        sta mr + 1
        bcc :+
        inc mr + 2
:       lda ma + 1
        beq @out
        jsr mset
        ldy mb
        jsr mby                         ; a1 b0
        stx mt
        sta mt + 1
        clc
        lda mt
        adc mr + 1
        sta mr + 1
        lda mt + 1
        adc mr + 2
        sta mr + 2
        bcc :+
        inc mr + 3
:       ldy mb + 1
        beq @out
        jsr mby                         ; a1 b1
        stx mt
        clc
        adc mr + 3
        sta mr + 3
        clc
        lda mt
        adc mr + 2
        sta mr + 2
        bcc @out
        inc mr + 3
@out:   rts

; mr = ma * mb, signed 16x16 -> 32
.ifdef DUME_PROF
smul16: PS 15
        jsr smul16_i
        PE 15
        rts
smul16_i:
.else
smul16:
.endif
 lda ma + 1
        eor mb + 1
        sta msg
        lda ma + 1
        bpl :+
        sec
        lda #0
        sbc ma
        sta ma
        lda #0
        sbc ma + 1
        sta ma + 1
:       lda mb + 1
        bpl :+
        sec
        lda #0
        sbc mb
        sta mb
        lda #0
        sbc mb + 1
        sta mb + 1
:       jsr mul16
        lda msg
        bpl :+
        sec
        .repeat 4, I
        lda #0
        sbc mr + I
        sta mr + I
        .endrepeat
:       rts

; The same three by the VIC-X maths unit (v2's X6): zone_once (when a test
; product comes out right) copies this over the table mul16, which is not
; used any more then, and puts a JMP to it at mul8x16 and smul16.  The code
; has only relative branches, so it runs where it is copied; hw_mul16 is
; its first byte (mul16's start), and it must end before smul16 (its JMP).
; The products are exact either way, so the machines of a match agree
; whichever have the unit.  (ma and mb are left as they were: no caller
; reads them after smul16.)
MATH_A  = $D061                         ; (vicx-kit hw/v2/vicx.inc: VICX_MATH_*)
MATH_B  = $D063
MATH_OP = $D065                         ; W: 0 unsigned, 1 signed multiply; R: bit 7 busy
MATH_R  = $D066
.pushseg
.segment "MATHHW"
hw_mul16:
        lda #0                          ; unsigned
        .byte $2C                       ; (bit abs: skips the lda #1)
hw_smul16:
        lda #1                          ; signed
        ldx ma
        stx MATH_A
        ldx ma + 1
        stx MATH_A + 1
        ldx mb
        stx MATH_B
        ldx mb + 1
        stx MATH_B + 1
        sta MATH_OP
:       bit MATH_OP
        bmi :-
        lda MATH_R
        sta mr
        lda MATH_R + 1
        sta mr + 1
        lda MATH_R + 2
        sta mr + 2
        lda MATH_R + 3
        sta mr + 3
        rts
hw_mul8x16:
        ldx ma                          ; A = ma's low byte only
        stx MATH_A
        lda #0
        sta MATH_A + 1
        ldx mb
        stx MATH_B
        ldx mb + 1
        stx MATH_B + 1
        sta MATH_OP                     ; (0: unsigned)
:       bit MATH_OP
        bmi :-
        lda MATH_R
        sta mr
        lda MATH_R + 1
        sta mr + 1
        lda MATH_R + 2
        sta mr + 2                      ; (mr + 3 as it was)
        rts
.popseg

; lr = 1024 * log2(lv), lv (4 bytes) > 0.  The top byte that is not 0,
; with the next two, is shifted so that the leading 1 is at bit 10; the 10
; bits under it index the table (dume_conv.LG does the same).
lg:     PCOUNT 0
        lda lv + 3
        beq :+
        sta lt4
        lda lv + 2
        sta lt5
        lda lv + 1
        sta lgg
        lda #23                         ; n = 8 k + bl - 1, k = 3
        bne @core
:       lda lv + 2
        beq :+
        sta lt4
        lda lv + 1
        sta lt5
        lda lv
        sta lgg
        lda #15
        bne @core
:       lda lv + 1
        beq :+
        sta lt4
        lda lv
        sta lt5
        lda #0
        sta lgg
        lda #7
        bne @core
:       lda lv
        sta lt4
        lda #0
        sta lt5
        sta lgg
        lda #$FF                        ; -1
@core:  ldy lt4
        clc
        adc bitlen,y                    ; + bl
        sta lt3                         ; n
        ldx bitlen,y
        cpx #3
        bcc @left
        lda @rofs - 3,x                 ; bl 3-8: right by bl - 3 (a ladder)
        sta @rjmp + 1
        lda lt5
        clv
@rjmp:  bvc @rlad
@rlad:  lsr lt4
        ror a
        lsr lt4
        ror a
        lsr lt4
        ror a
        lsr lt4
        ror a
        lsr lt4
        ror a
        tay                             ; index low
        jmp @idx
@left:  dex                             ; bl 1-2: left by 3 - bl
        bne :+
        asl lgg                         ; bl 1: twice
        rol lt5
        rol lt4
:       asl lgg
        rol lt5
        rol lt4
        ldy lt5
@idx:   lda lt4                         ; the table page: index bits 8-9
        and #3
        beq @p0
        cmp #2
        bcc @p1
        beq @p2
        lda log_lo + $300,y
        sta lr
        lda log_hi + $300,y
        jmp @n
@p2:    lda log_lo + $200,y
        sta lr
        lda log_hi + $200,y
        jmp @n
@p1:    lda log_lo + $100,y
        sta lr
        lda log_hi + $100,y
        jmp @n
@p0:    lda log_lo,y
        sta lr
        lda log_hi,y
@n:     sta lgg
        lda lt3
        asl
        asl
        ora lgg
        sta lr + 1
        rts
@rofs:  .byte 15, 12, 9, 6, 3, 0        ; bl 3-8: skip 8 - bl steps of 3 bytes

; The log of the signed 16-bit value at zero page X: lr; X = its sign
; ($80 negative, $40 zero, 0 positive).
lg_signed16:
        lda 1,x
        bpl @pos
        sec
        lda #0
        sbc 0,x
        sta lv
        lda #0
        sbc 1,x
        sta lv + 1
        lda #0
        sta lv + 2
        sta lv + 3
        jsr lg
        ldx #$80
        rts
@pos:   ora 0,x
        bne :+
        sta lr
        sta lr + 1
        ldx #$40
        rts
:       lda 0,x
        sta lv
        lda 1,x
        sta lv + 1
        lda #0
        sta lv + 2
        sta lv + 3
        jsr lg
        ldx #0
        rts

; er (4 bytes) = 2^(ex / 1024), ex signed; 0 below 1, $FFFFFFFF at 2^32
.ifdef DUME_PROF
exp: PS 9
        jsr exp_i
        PE 9
        rts
exp_i:
.else
exp:
.endif
    PCOUNT 1
        lda ex + 1
        bpl :+
        jmp @zero
:       lsr
        lsr
        sta xt                          ; n, 0-31
        ldy ex
        lda ex + 1                      ; the table page: f bits 8-9
        and #3
        beq @p0
        cmp #2
        bcc @p1
        beq @p2
        lda exp_lo + $300,y
        sta er
        lda exp_hi + $300,y
        jmp @m
@p2:    lda exp_lo + $200,y
        sta er
        lda exp_hi + $200,y
        jmp @m
@p1:    lda exp_lo + $100,y
        sta er
        lda exp_hi + $100,y
        jmp @m
@p0:    lda exp_lo,y
        sta er
        lda exp_hi,y
@m:     sta er + 1
        lda #0
        sta er + 2
        sta er + 3
        lda xt
        sec
        sbc #15
        bcc @right
        beq @out
@left:  cmp #8                          ; by bytes
        bcc @lbits
        sbc #8
        ldx er + 2
        stx er + 3
        ldx er + 1
        stx er + 2
        ldx er
        stx er + 1
        ldx #0
        stx er
        beq @left
@lbits: tax
        beq @out
:       asl er
        rol er + 1
        rol er + 2
        rol er + 3
        dex
        bne :-
@out:   rts
@right: eor #$FF                        ; s = 15 - n, 1-15
        adc #1
        cmp #8
        bcs @rbyte
        tax                             ; s 1-7: (m1:m0) >> s, into a ladder
        lda @rofs - 1,x              ; (the branch's offset: self-modifying)
        sta @rjmp + 1
        lda er + 1                      ; m1 >= $80: not zero, the branch is taken
@rjmp:  bne @rlad
@rlad:  lsr a
        ror er
        lsr a
        ror er
        lsr a
        ror er
        lsr a
        ror er
        lsr a
        ror er
        lsr a
        ror er
        lsr a
        ror er
        sta er + 1
        rts
@rbyte: sbc #8                          ; s 8-15: m >> s = m1 >> (s - 8)
        tax
        lda @bofs,x
        sta @bjmp + 1
        lda er + 1
@bjmp:  bne @blad
@blad:  lsr a
        lsr a
        lsr a
        lsr a
        lsr a
        lsr a
        lsr a
        sta er
        lda #0
        sta er + 1
        rts
@rofs:  .byte 18, 15, 12, 9, 6, 3, 0  ; s 1-7: skip 7 - s steps of 3 bytes
@bofs:  .byte 7, 6, 5, 4, 3, 2, 1, 0  ; s - 8 = 0-7: skip 7 - (s - 8) steps
@zero:  lda #0
        sta er
        sta er + 1
        sta er + 2
        sta er + 3
        rts

; pang = the angle of (pdx, pdy), 65536 a turn (id Tech 1's octants)
.ifdef DUME_PROF
point_angle: PS 14
        jsr point_angle_i
        PE 14
        rts
point_angle_i:
.else
point_angle:
.endif
        lda pdx
        ora pdx + 1
        ora pdy
        ora pdy + 1
        bne :+
        sta pang
        sta pang + 1
        rts
:       lda pdx + 1
        sta pa_sx
        bpl :+
        sec
        lda #0
        sbc pdx
        sta pdx
        lda #0
        sbc pdx + 1
        sta pdx + 1
:       lda pdy + 1
        sta pa_sy
        bpl :+
        sec
        lda #0
        sbc pdy
        sta pdy
        lda #0
        sbc pdy + 1
        sta pdy + 1
:       ; dx > dy?
        lda pdy
        cmp pdx
        lda pdy + 1
        sbc pdx + 1
        bcs @dyge
        ; atan(dy / dx)
        ldx #pdy
        ldy #pdx
        jsr at_ratio
        ; dx >= 0: dy >= 0 a, else -a;  dx < 0: dy >= 0 $8000 - a, else $8000 + a
        lda pa_sx
        bmi @xn1
        lda pa_sy
        bpl @out
        jmp @neg
@xn1:   lda pa_sy
        bmi @p8000
        jsr @neg
        jmp @add8000
@p8000: jmp @add8000
@dyge:  ldx #pdx
        ldy #pdy
        jsr at_ratio                    ; atan(dx / dy)
        ; dx >= 0: dy >= 0 $4000 - a, else -$4000 + a;
        ; dx < 0: dy >= 0 $4000 + a, else $C000 - a
        lda pa_sx
        bmi @xn2
        lda pa_sy
        bmi @m4000
        jsr @neg
        jmp @add4000
@m4000: clc
        lda pang + 1
        adc #$C0
        sta pang + 1
        rts
@xn2:   lda pa_sy
        bmi @c000
@add4000:
        clc
        lda pang + 1
        adc #$40
        sta pang + 1
        rts
@c000:  jsr @neg
        clc
        lda pang + 1
        adc #$C0
        sta pang + 1
        rts
@add8000:
        clc
        lda pang + 1
        adc #$80
        sta pang + 1
@out:   rts
@neg:   sec
        lda #0
        sbc pang
        sta pang
        lda #0
        sbc pang + 1
        sta pang + 1
        rts

; pang = atan(small / big), small at zero page X, big at Y (16 bits each)
at_ratio:
        lda 0,x
        ora 1,x
        bne :+
        sta pang
        sta pang + 1
        rts
:       stx t6
        lda 0,y
        sta lv
        lda 1,y
        sta lv + 1
        lda #0
        sta lv + 2
        sta lv + 3
        jsr lg
        lda lr
        sta t0
        lda lr + 1
        sta t1
        ldx t6
        lda 0,x
        sta lv
        lda 1,x
        sta lv + 1
        lda #0
        sta lv + 2
        sta lv + 3
        jsr lg
        sec                             ; d = lg(big) - lg(small) >= 0
        lda t0
        sbc lr
        sta t0
        lda t1
        sbc lr + 1
        sta t1
        cmp #>8192
        bcs @far
        ; atan[d >> 3]
        lsr t1
        ror t0
        lsr t1
        ror t0
        lsr t1
        ror t0
        clc
        lda t1
        adc #>atan_lo
        sta lgp + 1
        ldy t0
        lda (lgp),y
        sta pang
        lda lgp + 1
        clc
        adc #4
        sta lgp + 1
        lda (lgp),y
        sta pang + 1
        rts
@far:   sec                             ; ~ 10430 * 2^-d
        lda #<LG_10430
        sbc t0
        sta ex
        lda #>LG_10430
        sbc t1
        sta ex + 1
        jsr exp
        lda er
        sta pang
        lda er + 1
        sta pang + 1
        rts

; --- time ------------------------------------------------------------------------
; tnow: tlast = the 32-bit CIA 1 count.  tadd (X = result offset): add the
; microseconds since tlast to the current pass's sum, then tnow.
tnow:   jsr tread
        ldx #3
:       lda tcur,x
        sta tlast,x
        dex
        bpl :-
        rts
tadd:   stx t6
        jsr tread
        ; elapsed = tlast - tcur (a down counter)
        sec
        ldx #0
        ldy #4
:       lda tlast,x
        sbc tcur,x
        sta tdiff,x
        inx
        dey
        bne :-
        ldx #3
:       lda tcur,x
        sta tlast,x
        dex
        bpl :-
        lda rbase
        clc
        adc t6
        tay
        ldx #0
        lda #4
        sta t6
        clc
:       lda RESULTS,y
        adc tdiff,x
        sta RESULTS,y
        iny
        inx
        dec t6                          ; (not cpx: the carry must pass)
        bne :-
        rts
; tcur = timer B : timer A, read so the two agree
tread:  lda $DC07
        sta tcur + 3
        lda $DC06
        sta tcur + 2
        lda $DC05
        sta tcur + 1
        lda $DC04
        sta tcur
        lda $DC07
        cmp tcur + 3
        bne tread
        lda $DC06
        cmp tcur + 2
        bne tread
        rts

; Add A (and t0/t1 for radd16b) to the 32-bit counter at RESULTS + rbase + X.
radd16: sta t0
        lda #0
        sta t1
radd16b:
        txa
        clc
        adc rbase
        tay
        clc
        lda RESULTS,y
        adc t0
        sta RESULTS,y
        lda RESULTS + 1,y
        adc t1
        sta RESULTS + 1,y
        lda RESULTS + 2,y
        adc #0
        sta RESULTS + 2,y
        lda RESULTS + 3,y
        adc #0
        sta RESULTS + 3,y
        rts

; --- the benchmark ------------------------------------------------------------------
; RESULTS: "DUME", status (passes done), 3 bytes, then a block of R_SIZE
; bytes a pass.
R_SPEED  = 0                    ; $D031 value
R_FRAMES = 1                    ; frames drawn (1)
R_VFR    = 2                    ; VIC-X frames meanwhile (2)
R_TREND  = 4                    ; microseconds: drawing (records)
R_TDRAIN = 8                    ;   waiting for the lists
R_TFLIP  = 12                   ;   waiting for the frame to show
R_TKICK  = 16                   ;   scatter and list start
R_NODES  = 20                   ; counters, summed
R_SSECS  = 24
R_SEGS   = 28
R_DRAWN  = 32
R_COLS   = 36
R_NF     = 40
R_NP     = 44
R_MERGED = 48
R_BBOX   = 52
R_SIZE   = 56

.ifdef DUME_BENCH
bench:
.ifdef DUME_PROF
        ldx #0
        lda #0
:       sta PROF,x
        inx
        cpx #$C0
        bne :-
.endif
        ldx #0
        lda #0
:       sta RESULTS,x
        inx
        cpx #8 + 3 * R_SIZE
        bne :-
        lda #'D'
        sta RESULTS
        lda #'U'
        sta RESULTS + 1
        lda #'M'
        sta RESULTS + 2
        lda #'E'
        sta RESULTS + 3
        lda narrow                      ; (the full window, whatever the game has: the numbers
        pha                             ; are compared with older ones)
        lda #0
        sta narrow
        sta pass
@pass:  ldx pass
        lda speeds,x
        sta $D031
        lda pass_off,x
        sta rbase
        tay
        lda speeds,x
        sta RESULTS + R_SPEED,y
        jsr dma_drain
        lda VICX_FRAME
        sta vfclast
        lda #0
        sta pfr
        sta vfacc
        sta vfacc + 1
@fr:    jsr path_at
        jsr zero_stats
        jsr frame
        jsr add_stats
        inc pfr
        lda pfr
        cmp #PATHN
        bne @fr
        jsr dma_drain
        ldy rbase
        lda pfr
        sta RESULTS + R_FRAMES,y
        jsr vf_count                    ; VIC-X frames, through the counter's wraps
        ldy rbase
        lda vfacc
        sta RESULTS + R_VFR,y
        lda vfacc + 1
        sta RESULTS + R_VFR + 1,y
        inc pass
        lda pass
        sta RESULTS + 4
        cmp #3
        bne @pass
        pla
        sta narrow
        rts

speeds:   .byte $00, $0F, $8F
pass_off: .byte 8, 8 + R_SIZE, 8 + 2 * R_SIZE


; The camera path: legs between waypoints, PATHN / legs frames each.
path_at:
.ifdef DUME_BENCHFIX                    ; (a test build: every frame from the start position)
        rts
.endif
        lda pfr
        lsr
        lsr
        lsr
        lsr                             ; 16 frames a leg
        tax
        lda pfr
        and #15
        sta t0                          ; 0-15 along the leg
        ; x = wx[k] + (wx[k+1] - wx[k]) * t / 16 (and y, angle)
        lda #<path_x
        ldy #>path_x
        jsr path_lerp
        lda t4
        sta px
        lda t5
        sta px + 1
        lda #<path_y
        ldy #>path_y
        jsr path_lerp
        lda t4
        sta py
        lda t5
        sta py + 1
        lda #<path_a
        ldy #>path_a
        jsr path_lerp
        lda t4
        sta ang
        lda t5
        sta ang + 1
        jsr vf_count
        jsr cell_here
        lda cellv
        cmp #$FF
        beq :+
        sta vsec
:       rts

.endif

; vfacc += VIC-X frames since the last call
vf_count:
        lda VICX_FRAME
        tax
        sec
        sbc vfclast
        stx vfclast
        clc
        adc vfacc
        sta vfacc
        bcc :+
        inc vfacc + 1
:       rts

.ifdef DUME_BENCH
; t5:t4 = table (A:Y, 16-bit words) [X] + ([X+1] - [X]) * t0 / 16
path_lerp:
        sta t6
        sty t7
        stx pleg
        lda pleg
        asl
        tay
        lda (t6),y
        sta t4
        iny
        lda (t6),y
        sta t5
        iny
        sec
        lda (t6),y
        sbc t4
        sta t2
        iny
        lda (t6),y
        sbc t5
        sta t3                          ; difference (signed)
        ; * t0 / 16: arithmetic, via a 16x8 product
        lda t3
        sta msg
        bpl :+
        sec
        lda #0
        sbc t2
        sta t2
        lda #0
        sbc t3
        sta t3
:       lda t0
        sta ma
        lda t2
        sta mb
        lda t3
        sta mb + 1
        jsr mul8x16
        ldx #4
:       lsr mr + 2
        ror mr + 1
        ror mr
        dex
        bne :-
        lda msg
        bpl :+
        sec
        lda #0
        sbc mr
        sta mr
        lda #0
        sbc mr + 1
        sta mr + 1
:       clc
        lda t4
        adc mr
        sta t4
        lda t5
        adc mr + 1
        sta t5
        ldx pleg
        rts

.endif

zero_stats:
        lda #0
        ldx #st_end - st_nodes - 1
:       sta st_nodes,x
        dex
        bpl :-
        rts

add_stats:
        lda st_nodes
        sta t0
        lda st_nodes + 1
        sta t1
        ldx #R_NODES
        jsr radd16b
        lda st_ssecs
        sta t0
        lda st_ssecs + 1
        sta t1
        ldx #R_SSECS
        jsr radd16b
        lda st_segs
        sta t0
        lda st_segs + 1
        sta t1
        ldx #R_SEGS
        jsr radd16b
        lda st_drawn
        sta t0
        lda st_drawn + 1
        sta t1
        ldx #R_DRAWN
        jsr radd16b
        lda st_cols
        sta t0
        lda st_cols + 1
        sta t1
        ldx #R_COLS
        jsr radd16b
        lda st_merged
        ldx #R_MERGED
        jsr radd16
        lda st_bbox
        sta t0
        lda st_bbox + 1
        sta t1
        ldx #R_BBOX
        jsr radd16b
        rts

; --- playing ------------------------------------------------------------------------
; The game runs in steps of STEP_DT VIC-X frames, whatever the frame rate:
; before each frame, the steps due since the last (STEP_MAX at most), each
; with the input byte read for the frame (its use and weapon's pick for the
; first step only).  Then the frame shows the game as it stands.
play:   lda #8 + 3 * R_SIZE             ; play frames count into a 4th block
        sta rbase
        jsr turbo_on
        jsr ovl_get                     ; a new game (in the overlay)
        jsr ovl_init
.ifdef DUME_NET
        jsr net_start
.ifndef DUME_NETTEST
        jsr net_lobby                   ; the relay's lobby, to START (or alone)
.endif
.endif
        jsr time_now
@loop:
.if .defined(DUME_NET) .and .not .defined(DUME_NETTEST)
        ; In a match the relay is the clock: every step it has sent is played
        ; at once (net_due), none held back, and the stick read again while
        ; none is in, so what is drawn is as new as the relay's steps.
        lda nmode
        beq @clk
        lda #0                          ; (net_alone, if the match ends in net_mail: nothing yet)
        sta nstep
        jsr keys
        jsr inp_read
        jsr linp_set
        jsr net_due
        lda nstep
        beq @loop
        jsr frame_dt
        jmp @step
@clk:
.endif
        jsr steps_due
.ifdef DUME_NET
.ifndef DUME_NETTEST
        jsr keys
        jsr inp_read                    ; what this machine sends
        jsr linp_set
.endif
        jsr net_due                     ; no more than the ring holds
        lda nstep
        beq @loop                       ; none yet: wait, nothing new to draw
.endif
.if .not (.defined(DUME_NET) .and .not .defined(DUME_NETTEST))
        jsr keys
.endif
.if .defined(DUME_NET)
@step:  jsr ring_take                   ; every player's byte from the ring
.elseif .defined(DUME_REPLAY)
@step:  jsr inp_read                    ; (a replay test: each step's own byte from the script)
.else
        jsr inp_read
@step:
.endif
        jsr pl_steps
.ifdef DUME_NET
        jsr net_sum
.ifdef DUME_DUMP
        jsr dump_maybe
.endif
.endif
.ifdef DUME_REPLAY
        jsr rp_sum
.endif
.if NPL > 1
        jsr zn_agree                    ; the zone the players are in, when they all are (dume_zone.s)
.else
        ldx vsec                        ; not a home sector of the zone: the zone it is home in
        lda sec_flags,x
        lsr
        beq :+
        jsr zone_go
        jsr time_now                    ; (the time the switch took is not played)
:
.endif
        lda gstate
        bne @end
.ifndef DUME_NET                        ; (the ring has a byte a step)
        lda inp                         ; a weapon's pick and use: once
        and #$FF ^ INP_USE
        tax
        and #INP_PICK
        cmp #INP_PICK
        bne :+
        ldx #0
:       stx inp
.endif
        dec nstep
        bne @step
        jsr detail_tick
        jsr hud
        jsr zero_stats
        jsr frame
        jmp @loop
.ifdef DUME_REPLAY
@end:   jmp rp_stop
.else
@end:
.ifdef DUME_NET
        jsr net_end                     ; RESULT, END, the kits kept, the socket closed
.endif
.endif
        jsr ovl_fetch                   ; the end screen (in the overlay)
        jsr ovl_done
        lda gstate                      ; the exit: the next level, where there is one to load
        cmp #1
        bne :+
        jsr ovl_next
:       jsr setup                       ; dead, or no next level: this one again, from the start
        jmp play

; The Ultimate's turbo, where the user's Turbo Control setting lets a
; program have it: with "U64 Turbo Registers" $D031 is live (bits 0-3 the
; speed, 15 the fastest: 64 MHz on a C64 Ultimate, 48 on the first Ultimate
; 64): the fastest, unless a speed is already set; with
; "TurboEnable Bit" $D030 bit 0 switches the menu's speed on.  In any other
; setting, and on a machine without them, both read $FF and nothing is
; written.
turbo_on:
        lda $D031
        cmp #$FF
        beq @d030
        and #$0F
        bne @done                       ; a speed is set already: keep it
        lda $D031                       ; (bit 7, no badline stalls, stays as it is: with it set
        ora #$0F                        ; a one-byte REU fetch wrote two bytes on the C64U)
        sta $D031
        rts
@d030:  lda $D030
        cmp #$FF
        beq @done
        lda #1
        sta $D030
@done:  rts

.include "dume_game.s"
.include "dume_spr.s"
.include "dume_ai.s"
.include "dume_zone.s"

; --- the steps -----------------------------------------------------------------------
; The clock starts now: no steps owed.  (vflast is the game's time: the
; VIC-X frame its last step ends at.)
time_now:
        lda VICX_FRAME
        sta vflast
        rts

; nstep: the steps due (STEP_DT VIC-X frames each), waiting for one;
; STEP_MAX at most, and then nothing owed.  fdt: the VIC-X frames since the
; last call, 8 at most.
steps_due:
.if .defined(DUME_SLOW) .or .defined(DUME_JOYTEST)
        lda #8                          ; (a frame takes seconds at 1 MHz: as fast as before)
        sta fdt
        lda #STEP_SLOW
        sta nstep
        rts
.else
@wait:  lda VICX_FRAME
        sta t0
        sec
        sbc vflast
        cmp #STEP_DT
        bcc @wait
        ldx #0                          ; (carry set)
:       inx
        sbc #STEP_DT
        cmp #STEP_DT
        bcs :-
        cpx #STEP_MAX + 1
        bcc :+
        ldx #STEP_MAX
        lda #0
:       stx nstep
        eor #$FF                        ; the time owed stays owed: vflast = now - A
        sec
        adc t0
        sta vflast
        lda t0
        jmp fdt_at
.endif

; fdt: the VIC-X frames since the last call (8 at most), now (A at fdt_at).
frame_dt:
        lda VICX_FRAME
fdt_at: tax
        sec
        sbc vfdraw
        stx vfdraw
        cmp #9
        bcc :+
        lda #8
:       sta fdt
        rts

; inp: the input byte from joystick 2 and the keys.
inp_read:
.ifdef DUME_JOYTEST
        jsr joy_script
.else
        lda $DC00
.endif
        eor #$FF
        and #INP_UP | INP_DOWN | INP_LEFT | INP_RIGHT | INP_FIRE
        sta inp
        ldx #4                          ; a weapon's key (1-3 in kedge, 4 and 5 in ktedge): its pick
@wk:    lda kedge
        and wkey,x
        bne @wp
        lda ktedge
        and wkey2,x
        bne @wp
        dex
        bpl @wk
        lda kedge
        and #K_USE
        beq :+
        lda #INP_USE
        ora inp
        sta inp
:       ldx #2
@k:     lda kdown
        and inp_key,x
        beq :+
        lda inp_bit,x
        ora inp
        sta inp
:       dex
        bpl @k
        rts
@wp:    txa
        asl
        asl
        ora #INP_PICK
        sta inp
        rts
inp_key: .byte K_CBM, K_LEFT, K_RIGHT
inp_bit: .byte INP_SIDE, INP_SIDE | INP_LEFT, INP_SIDE | INP_RIGHT

; --- the players ---------------------------------------------------------------------
; A step: every player that is on (pl_on) moves by its input byte (pl_inp;
; the local player's, slot me, is inp) and does its own part (pl_tick), in
; slot order, each in the working set in turn; then the world's part
; (world_tick) with the local player in the working set; then (pl_after)
; the dead come back at their starts (co-op) and the others' things follow
; them.  Monsters go for the nearest player alive (mon_delta, tgt), and
; hurt it through its record (hurt).
.if NPL > 1
pl_steps:
.ifndef DUME_NET                        ; (with the network: ring_take)
.ifdef DUME_P2TEST
        jsr p2_feed
.endif
        lda inp
        ldx me
        sta pl_inp,x
.endif
        jsr pl_out
        ldx #0
@p:     stx pl_i
.ifdef DUME_NET
        stx ksrc                        ; (a monster its shot kills is its)
.endif
        lda pl_on,x
        beq @n
        jsr pl_in
        ldx pl_i
        lda pl_inp,x
        sta pinp
        MOV16 px, opx
        MOV16 py, opy
        jsr move
        jsr pl_tick
        ldx pl_i
        jsr pl_out
@n:     ldx pl_i
        inx
        cpx #NPL
        bne @p
        ldx me
        jsr pl_in
        jsr world_tick
; The dead come back (co-op: none while the level ends), the others' things
; follow them.
pl_after:
        ldx me
        jsr pl_out
        ldx #NPL - 1
@p:     stx pl_i
        lda pl_on,x
        beq @n
        ldy pl_ofs,x
        lda pl_rec + F_HEALTH,y
        bne @alive
        lda gstate
        bne @alive
        jsr ovl_fetch                   ; (in the overlay: respawn_ovl)
        ldx pl_i
        jsr ovl_respawn
@alive: ldx pl_i                        ; every player's thing, the local one's too: the
        jsr pl_thing                    ; things are in the checksum, so every machine keeps
                                        ; the same (the local one is not drawn: it is at the
                                        ; eye, too near, spr_thing)
@n:     ldx pl_i
        dex
        bpl @p
        ldx me
; Player X's record into the working set (pl_in, cur = X), or the working
; set into it (pl_out).
pl_in:  stx cur
        clc
        .byte $24                       ; (bit zp: skips the sec)
pl_out: sec
        ror pl_dir
        lda pl_ofs,x
        tax
        lda #0
        sta t5
@l:     ldy t5
        lda pl_alo,y
        sta t6
        lda pl_ahi,y
        sta t7
        ldy #0
        bit pl_dir
        bmi @o
        lda pl_rec,x
        sta (t6),y
        jmp @nx
@o:     lda (t6),y
        sta pl_rec,x
@nx:    inx
        inc t5
        lda t5
        cmp #RECL
        bne @l
        rts
.define PL_FIELDS px, px + 1, py, py + 1, ang, ang + 1, pxf, pyf, vsec, health, armour, bullets, shells, pkeys, wowned, weapon, rockets, wtime, wlate, flasht, suit, dmgt
pl_alo: .lobytes PL_FIELDS
pl_ahi: .hibytes PL_FIELDS
RECL     = 22                   ; a record's bytes
F_VSEC   = 8                    ; (vsec's place in it)
F_HEALTH = 9                    ; (health's place in it)
pl_ofs: .byte 0, RECL, 2 * RECL, 3 * RECL
.assert RECL = 22 .and NPL <= 4, error, "pl_rec's room ($0340) is for 4 records of 22"

; Player X's thing (another player, drawn as a thing): where it is now.
pl_thing:
        ldy pl_th,x
        lda th_kind,y
        cmp #TK_PLAYER
        beq @has
        stx pl_i
        jsr spare_find                  ; (none yet, or a zone switch dropped it)
        bcs @out
        txa
        tay
        ldx pl_i
        sta pl_th,x
        lda #TK_PLAYER
        sta th_kind,y
@has:   lda pl_ofs,x
        tax
        lda #0                          ; t5: not 0 if it moved (its low bytes: a step
        sta t5                          ; moves less than 256)
        lda pl_rec,x
        cmp th_x,y
        beq :+
        sta th_x,y
        dec t5
:       lda pl_rec + 1,x
        sta th_x + MAP_MAXTH,y
        lda pl_rec + 2,x
        cmp th_y,y
        beq :+
        sta th_y,y
        dec t5
:       lda pl_rec + 3,x
        sta th_y + MAP_MAXTH,y
        lda pl_rec + 5,x
        sta th_ang,y
        lda t5                          ; standing: frame A
        beq @st
        lda gclk                        ; walking: four frames
        lsr
        lsr
        lsr
        and #3
        asl
        asl
        asl
@st:    sta th_frame,y
        sty thi
        jmp th_locate
@out:   rts
.else
pl_steps:                               ; (one player)
        lda inp
        sta pinp
        MOV16 px, opx
        MOV16 py, opy
        jsr move
        jsr pl_tick
        jmp world_tick
.endif

.ifdef DUME_NET
; --- the step ring ---------------------------------------------------------------------
; Steps from `played' on, held at step & (RING - 1), 4 bytes each (slots
; 0-3), with a tag (step >> RING_SH) saying which step a place holds; a
; place played has its tag's bit 7 flipped, so it holds no step.  `held':
; the first step not held, counting only steps held in order.
net_start:
        lda #0
        sta held
        sta held + 1
        sta played
        sta played + 1
        sta playing
        sta linp
        lda #NET_DELAY
        sta delay
        lda #$FF                        ; no checksum yet
        sta sum_step
        sta sum_step + 1
        lda #1
        sta lsent
.ifdef DUME_DUMP
        lda #0
        sta dmp_i
.endif
        lda #14                         ; checksums after steps 0, 15, 30, ... (the guide's way)
        sta ns_n
        lda #0
        sta nmode
        sta nhold
        sta ns
        sta mbox_n
        sta ntick
        sta nlast
        sta nopen
        sta nwas
        ldx #7
:       sta pkill,x                     ; (and pdeath)
        dex
        bpl :-
        ldx #MAP_MAXTH - MAP_NTHINGS - 1
:       sta bown,x                      ; (the same on every machine: a cyberdemon's rocket
        dex                             ; bursts as the last rocket in its place did)
        bpl :-
        ldx #RING - 1
        lda #$80                        ; (step 0-31's tag is 0)
:       sta rtag,x
        dex
        bpl :-
.ifdef DUME_NETTEST
        lda #0
        sta nt_pi
        sta nt_n
        sta nt_made
        sta nt_made + 1
        ldx #7
:       sta nt_cnt,x
        dex
        bpl :-
.endif
        rts

; nstep (the steps the clock says are due) cut to what the ring holds;
; none until the input delay's steps are in; when the ring holds more than
; the delay + 1, enough to come back to the delay.  STEP_MAX at most.
net_due:
.ifdef DUME_NETTEST
        jsr nt_feed
.else
        jsr net_mail
        lda nmode
        bne :+
        jsr net_alone                   ; no relay: this machine's own steps
:
.endif
        sec
        lda held
        sbc played
        sta t0                          ; the backlog (RING at most)
.ifndef DUME_NETTEST
        ldx nmode                       ; a match: all of it now (STEP_MAX at most), no
        beq @clock                      ; input delay held back (the frame takes the jitter)
        stx playing
        sta nstep
        bne @cap                        ; (always: X was not 0)
@clock:
.endif
.ifdef DUME_NETTEST
        cmp nt_cnt + 4                  ; (the test's counts: the most held)
        bcc :+
        sta nt_cnt + 4
:
.endif
        lda playing
        bne @on
        lda t0
        cmp delay
        bcc @none
        lda #1
        sta playing
@on:    lda t0
        cmp nstep
        bcs :+
        sta nstep                       ; late: the game waits, nothing owed
.ifdef DUME_NETTEST
        inc nt_cnt                      ; (late)
        bne :+
        inc nt_cnt + 1
.endif
:       lda delay
        sec
        adc #0                          ; (delay + 1)
        cmp t0
        bcs @cap
        lda t0                          ; behind: catch up
        sec
        sbc delay
        cmp nstep
        bcc @cap
        sta nstep
.ifdef DUME_NETTEST
        inc nt_cnt + 2                  ; (caught up)
        bne @cap
        inc nt_cnt + 3
.endif
@cap:   lda nstep
        cmp #STEP_MAX + 1
        bcc :+
        lda #STEP_MAX
        sta nstep
:
.ifdef DUME_NETTEST
        lda nstep
        beq @wait
.endif
        rts
@none:  lda #0
        sta nstep
.ifdef DUME_NETTEST
@wait:  inc nt_cnt + 5                  ; (no step for this frame: it waits)
        bne :+
        inc nt_cnt + 6
:
.endif
        rts

; The step `played' out of the ring into pl_inp (inp: the local player's).
; A slot holding $FF (no byte of ours has bit 7) is not in the match, or
; its player has left: from this step on it is off.
ring_take:
        lda played
        and #RING - 1
        pha
        asl
        asl
        tay
        ldx #0
@s:     lda ring,y
        bpl @in
        lda pl_on,x
        beq :+
        jsr pl_leave
:       lda #0
@in:    sta pl_inp,x
        iny
        inx
        cpx #NPL
        bne @s
        pla
        tax
        lda rtag,x
        eor #$80
        sta rtag,x
        inc played
        bne :+
        inc played + 1
:       ldx me
        lda pl_inp,x
        sta inp
        rts

; Player X leaves: off, its thing gone, its name grey.  Keeps X and Y.
pl_leave:
        tya
        pha
        txa
        pha
.ifdef DUME_NET
        asl
        asl
        asl
        tay
        lda #11
        ldx #NAME_W
:       sta $D800,y
        iny
        dex
        bne :-
        pla
        pha
        tax
.endif
        lda #0
        sta pl_on,x
        dec npl_on
        ldy pl_th,x
        lda th_kind,y
        cmp #TK_PLAYER
        bne :+
        jsr th_unlink                   ; (keeps Y)
        lda #TK_NONE
        sta th_kind,y
:       pla
        tax
        pla
        tay
        rts

; Step rs_st (16 bits; its bytes in rs_in) into the ring, if it is one the
; ring has room for and not played yet; then `held' moves on over the
; steps held in order.  A step held already is written again (the same).
; (Called in the IRQ: no zero page of the main loop's.)
ring_put:
        sec
        lda rs_st
        sbc played
        tax
        lda rs_st + 1
        sbc played + 1
        bne @out                        ; played already, or far ahead
        cpx #RING
        bcs @out
        lda rs_st
        and #RING - 1
        pha
        asl
        asl
        tay
        ldx #0
:       lda rs_in,x
        sta ring,y
        iny
        inx
        cpx #4
        bne :-
        lda rs_st + 1
        ldx rs_st
        jsr tag_of
        tay
        pla
        tax
        tya
        sta rtag,x
@h:     sec                             ; held on
        lda held
        sbc played
        cmp #RING
        bcs @out
        lda held + 1
        ldx held
        jsr tag_of
        sta rg_d
        lda held
        and #RING - 1
        tax
        lda rtag,x
        cmp rg_d
        bne @out
        inc held
        bne @h
        inc held + 1
        bne @h
@out:   rts

; A = the tag of step A:X (high:low): the step >> RING_SH, 8 bits.
tag_of: sta rg_t
        txa
        .repeat RING_SH
        lsr rg_t
        ror
        .endrepeat
        rts


; --- the relay, in the frame IRQ ------------------------------------------------------
; One command-interface command an IRQ (60 a second on the board), as Arena
; does one a frame: the IRQ collects the last one's reply when it is done,
; then sends what is due (HELLO every 30 IRQs in the lobby, INPUT every 4 in
; the match: 15 a second; RESULT and INPUT in turn when the round is over)
; or READs a datagram.  STEPS go into the ring; anything else into the
; mailbox (mbox, mbox_n its length) for the main loop, which empties it;
; while it is full the rest are dropped (the relay repeats what matters).
; nmode: 0 off (no socket: VICE, or before the lobby), 1 the lobby, 2 the
; match, 3 the round over, 4 leaving (BYE, then off).  nhold: the main loop
; is using the command interface (net_quiet).
NET_T      = $03                        ; the command interface's network target
N_READ     = $10
N_WRITE    = $11
UST_BUSY   = $01
UST_DACC   = $02
UST_ERR    = $08
UST_STATE  = $30
UST_STATAV = $40
UST_DATAAV = $80
UCT_PUSH   = $01
UCT_DACC   = $02
UCT_ABORT  = $04
UCT_CLRERR = $08
N_UDP      = $08
NS_IDLE    = 0
NS_WRITE   = 1
NS_READ    = 2
NRMAX      = 80                         ; a READ's most: STEPS is 69, START 41
NRBUF      = NRMAX + 2                  ; (the reply: 2 bytes of length, then the datagram)
MBOX       = 48
NM_OFF     = 0
NM_LOBBY   = 1
NM_MATCH   = 2
NM_OVER    = 3
NM_BYE     = 4

net_irq:
        lda nmode
        beq @no
        lda nhold
        beq :+
@no:    rts
:       tya
        pha
        inc ntick
        lda ns
        beq @issue
        jsr u_ready
        bcc @done                       ; the last one still runs
        jsr u_collect
        lda ns
        cmp #NS_READ
        bne :+
        jsr on_read
:       lda #NS_IDLE
        sta ns
@issue: lda nmode
        cmp #NM_BYE
        beq @bye
        ldx #30                         ; HELLO twice a second
        cmp #NM_LOBBY
        beq :+
        ldx #4                          ; INPUT 15 times a second
:       stx nper
        sec
        lda ntick
        sbc nlast
        cmp nper
        bcc @read
        lda ntick
        sta nlast
        lda nmode
        cmp #NM_LOBBY
        beq @hello
        cmp #NM_OVER
        bne @input
        lda ntog
        eor #1
        sta ntog
        beq @input
        ldx #<fbuf                      ; RESULT
        ldy #>fbuf
        lda #12
        bne @send
@hello: ldx #<hbuf
        ldy #>hbuf
        lda #34
        bne @send
@bye:   lda #NM_OFF
        sta nmode
        ldx #<bye_m
        ldy #>bye_m
        lda #1
@send:  jsr n_write
        jmp @done
@input: jsr n_input
        jmp @done
@read:  jsr n_read
@done:  pla
        tay
        rts

; INPUT: the first step not held, the local byte, the last checksum.
n_input:
        lda #'I'
        sta ibuf
        lda held
        sta ibuf + 1
        lda held + 1
        sta ibuf + 2
        lda linp                        ; the byte: the stick as it is now, the keys' part as
        tax                             ; the frame read it (a weapon's pick: as it is)
        and #INP_PICK
        cmp #INP_PICK
        beq @put
        txa
        and #INP_SIDE
        beq :+
        lda #INP_SIDE | INP_LEFT | INP_RIGHT
:       ora #INP_USE
        sta nin_m
        txa
        and nin_m
        sta nin_m
        lda $DC00                       ; (the main loop may be between the keyboard's columns)
        pha
        lda #$FF
        sta $DC00
        lda $DC00
        eor #$FF
        and #INP_UP | INP_DOWN | INP_LEFT | INP_RIGHT | INP_FIRE
        ora nin_m
        tax
        pla
        sta $DC00
@put:   stx ibuf + 3
        lda #1                          ; (linp_set may change it now)
        sta lsent
        ldx #3
:       lda sum_step,x
        sta ibuf + 4,x
        dex
        bpl :-
        ldx #<ibuf
        ldy #>ibuf
        lda #8
; WRITE_SOCKET: the datagram at Y:X, A bytes, then start it.
n_write:
        sta nlen
        stx @src + 1
        sty @src + 2
        lda #NET_T
        sta UCI_CMD
        lda #N_WRITE
        sta UCI_CMD
        lda nsock
        sta UCI_CMD
        ldx #0
@src:   lda $FFFF,x                     ; (the datagram's address, written above)
        sta UCI_CMD
        inx
        cpx nlen
        bne @src
        lda #NS_WRITE
        bne n_push
; READ_SOCKET: one datagram, NRMAX bytes at most.
n_read: lda #NET_T
        sta UCI_CMD
        lda #N_READ
        sta UCI_CMD
        lda nsock
        sta UCI_CMD
        lda #NRMAX
        sta UCI_CMD
        lda #0
        sta UCI_CMD
        lda #NS_READ
n_push: sta ns
        lda #UCT_PUSH
        sta UCI_CTRL
        rts

; Carry set: the command has finished.
u_ready:
        lda UCI_CTRL
        tax
        and #UST_STATE
        cmp #$10
        beq :+
        txa
        and #UST_BUSY
        bne :+
        sec
        rts
:       clc
        rts

; The reply into nrbuf (NRBUF bytes kept, the rest read and dropped; nrlen
; how many kept), the status's first two characters into nst ("00": done).
u_collect:
        ldx #0                          ; at 64 MHz the state can say done before the
        ldy #16                         ; data and status bits are up: wait for one
:       lda UCI_CTRL                    ; (4096 reads at most, under 1 ms)
        and #UST_DATAAV | UST_STATAV
        bne :+
        dex
        bne :-
        dey
        bne :-
:       lda UCI_CTRL
        and #UST_ERR
        beq :+
        lda #UCT_CLRERR
        sta UCI_CTRL
:       ldx #0
@data:  lda UCI_CTRL
        and #UST_DATAAV
        beq @stat
        lda UCI_RESP
        cpx #NRBUF
        bcs @data
        sta nrbuf,x
        inx
        bne @data
@stat:  stx nrlen
        ldx #0
@st:    lda UCI_CTRL
        and #UST_STATAV
        beq @end
        lda UCI_STAT
        cpx #2
        bcs @st
        sta nst,x
        inx
        bne @st
@end:   lda UCI_CTRL                    ; acknowledge (a reply here is one block)
        and #UST_STATE
        beq @idle
        lda #UCT_DACC
        sta UCI_CTRL
:       lda UCI_CTRL
        and #UST_DACC
        bne :-
@idle:  rts

; A datagram read: STEPS into the ring (in the match), anything else into
; the mailbox.
on_read:
        lda nrlen
        cmp #3
        bcc @out
        lda nrbuf + 1                   ; $FFFF: nothing came
        bne @out
        ldx nrbuf
        beq @out
        lda nrbuf + 2
        cmp #'T'
        beq on_steps
        lda mbox_n
        bne @out                        ; full: dropped
        cpx #MBOX + 1
        bcs @out
        stx t9n
        ldx #0
:       lda nrbuf + 2,x
        sta mbox,x
        inx
        cpx t9n
        bne :-
        stx mbox_n
@out:   rts

; STEPS: first (2), count, 4 bytes a step, then the steps.
on_steps:
        lda nmode
        cmp #NM_MATCH
        bcc @out
        lda nrbuf + 6
        cmp #4
        bne @out
        lda nrbuf + 5
        beq @out
        cmp #17
        bcs @out
        sta t9n
        asl
        asl
        adc #5                          ; (carry clear: count <= 16)
        cmp nrbuf                       ; the length must fit
        bne @out
        lda nrbuf + 3
        sta rs_st
        lda nrbuf + 4
        sta rs_st + 1
        ldx #7
@row:   lda nrbuf,x
        sta rs_in
        lda nrbuf + 1,x
        sta rs_in + 1
        lda nrbuf + 2,x
        sta rs_in + 2
        lda nrbuf + 3,x
        sta rs_in + 3
        stx t9x
        jsr ring_put
        lda t9x
        clc
        adc #4
        tax
        inc rs_st
        bne :+
        inc rs_st + 1
:       dec t9n
        bne @row
@out:   rts

bye_m:  .byte "B"

.ifdef DUME_DUMP
; A test: at each checksum (net_sum's, every 15 steps), a 16-bit sum of each
; of ns_tab's 8 parts, after the step's number: 18 bytes, the last 9 kept
; at RESULTS (under rbase's block at + 176; the board's, read over REST),
; and sent as the tail of a GET_PATH, which a MiSTer's bridge logs.  Two
; machines' entries of a step say which part differs, and from when.
DMP_K = 13                      ; the things' arrays: th_x's two, th_y's, th_ss's, then th_kind ... th_tm
DMP_N = 2 + 2 * DMP_K
DMP_E = 6
dump_maybe:
        lda ns_n                        ; (0: net_sum summed this step)
        beq :+
        rts
:       jsr net_quiet
        ldy dmp_i
        lda sum_step
        sta RESULTS,y
        lda sum_step + 1
        sta RESULTS + 1,y
        iny
        iny
        sty dmp_y
        lda #<th_x                      ; array k: th_x + k * MAP_MAXTH, MAP_MAXTH bytes
        sta dmp_e
        lda #>th_x
        sta dmp_e + 1
        lda #DMP_K
        sta dmp_x
@r:     ldx #dmp_e - rp_tab
        lda #dmp_e - rp_tab + 4
        jsr sum_state
        ldy dmp_y
        lda rp_s
        sta RESULTS,y
        lda rp_s + 1
        sta RESULTS + 1,y
        iny
        iny
        sty dmp_y
        clc
        lda dmp_e
        adc #<MAP_MAXTH
        sta dmp_e
        bcc :+
        inc dmp_e + 1
:       dec dmp_x
        bne @r
        lda #$01                        ; GET_PATH, the entry after it
        sta UCI_CMD
        lda #$12
        sta UCI_CMD
        ldx dmp_i
        ldy #DMP_N
:       lda RESULTS,x
        sta UCI_CMD
        inx
        dey
        bne :-
        lda #UCT_PUSH
        sta UCI_CTRL
:       jsr u_ready
        bcc :-
        jsr u_collect
        clc
        lda dmp_i
        adc #DMP_N
        cmp #DMP_E * DMP_N
        bcc :+
        lda #0
:       sta dmp_i
        lda #0
        sta nhold
        rts
.assert DMP_E * DMP_N <= 176, error, "the entries run into rbase's block"
.assert th_tm + MAP_MAXTH = th_x + DMP_K * MAP_MAXTH, error, "the things' arrays are not 13 in a row"
.endif

; The main loop takes the command interface (to load the next level): the
; IRQ leaves it alone from now, and a command it left running is finished.
net_quiet:
        lda #1
        sta nhold
        lda nmode
        beq @out
        lda ns
        beq @out
:       jsr u_ready
        bcc :-
        jsr u_collect
        lda #NS_IDLE
        sta ns
@out:   rts

; linp, the byte INPUT sends, from inp: a weapon's pick or a use not sent
; yet stays (a frame can be shorter than the 4 IRQs between INPUTs).
linp_set:
        lda inp
        php
        sei
        ldx lsent
        bne @new                        ; the last one went: this one
        sta t9n
        lda linp
        and #INP_PICK
        cmp #INP_PICK
        beq @keep                       ; a pick not sent: kept as it is
        lda linp
        and #INP_USE
        ora t9n
@new:   sta linp
        lda #0
        sta lsent
@keep:  plp
        rts


.ifndef DUME_NETTEST
; --- without the relay -------------------------------------------------------------------
; No relay (no command interface, no network, refused, or the match ended):
; the ring is filled with this machine's own steps, as many as the clock
; says, slot 0 ... 3 $FF but this one's; a pick and a use in the first only.
net_alone:
        lda #1
        sta playing
        lda linp
        sta rg_l
        lda #1
        sta lsent
@f:     sec
        lda held
        sbc played
        cmp nstep
        bcs @out
        cmp #RING
        bcs @out
        lda held
        sta rs_st
        lda held + 1
        sta rs_st + 1
        ldx #3
        lda #$FF
:       sta rs_in,x
        dex
        bpl :-
        ldx me
        lda rg_l
        sta rs_in,x
        jsr ring_put
        lda rg_l                        ; the next: no pick, no use
        and #INP_PICK
        cmp #INP_PICK
        bne :+
        lda #0
        sta rg_l
:       lda rg_l
        and #$FF ^ INP_USE
        sta rg_l
        jmp @f
@out:   rts

; --- the lobby ------------------------------------------------------------------------
; Open the socket and join (HELLO, every half second from the IRQ), the
; lobby on the message line, until START; then the game as START says
; (net_go).  Space leaves for a game alone; so does any failure, with its
; reason on the message line.
net_lobby:
.ifdef NET_DBG
        lda #0
        sta ndbg_i
        ldx #63
:       sta ndbg,x
        dex
        bpl :-
.endif
        lda NCARRY                      ; the level before was played alone: so is this one
        cmp #NC_ALONE
        beq @out
        lda NB                          ; no menu's block: the build's own
        cmp #'M'
        bne @own
        lda NB + 1
        cmp #'P'
        beq @nb
@own:   ldx #NB_T_LEN - 1
:       lda nb_t,x
        sta NB,x
        dex
        bpl :-
@nb:    lda NCARRY                      ; the match before: its socket, still open
        cmp #NC_JOIN
        beq @keep
        cmp #NC_KIT
        beq @keep
        jsr net_open
        bcs @out
        bcc @hel
@keep:  jsr u_abort                     ; (the interface idle: the IRQ's first command works)
        lda NC_SOCK
        jsr net_sock
@hel:
        ldx #HELLO_T_LEN - 1
:       lda NB_HELLO,x
        sta hbuf,x
        dex
        bpl :-
        lda #<m_join
        ldy #>m_join
        jsr message
        lda #NM_LOBBY
        sta nmode
@w:     jsr keys
        lda kedge
        and #K_USE
        beq :+
        jmp net_bye                     ; space: BYE, the socket closed, alone
:       lda ktedge                      ; run/stop: quit to the menu? (as in the game)
        and #$40
        beq :+
        jsr ovl_fetch
        jsr ovl_quit
:       jsr net_mail
        lda nmode
        cmp #NM_LOBBY
        beq @w
@out:   rts

; IDENTIFY, then OPEN_UDP to the relay, three tries (Arena: the first
; command after the interface is switched on failed once).  Carry set:
; no socket, the reason on the message line.
net_open:
        lda UCI_CMD
        cmp #UCI_ID
        beq :+
        lda #<m_nouci
        ldy #>m_nouci
        jsr message
        sec
        rts
:       jsr u_abort
        ldx #<c_ident
        ldy #>c_ident
        jsr u_do
        lda #3
        sta rg_l
@open:  ldx #<NB_OPEN
        ldy #>NB_OPEN
        jsr u_do
        bcs @retry
        lda nst
        cmp #'0'
        bne @retry
        lda nst + 1
        cmp #'0'
        bne @retry
        lda nrbuf
        jmp net_sock
@retry: jsr u_abort
        dec rg_l
        bne @open
        lda #<m_nonet
        ldy #>m_nonet
        jsr message
        sec
        rts
; A, the socket: into the commands that name it; carry clear.
net_sock:
        sta nsock
        sta c_bye + 3
        sta c_close + 3
        lda #1
        sta nopen
        clc
        rts

; The command at Y:X (its length, then its bytes) to its end, its reply
; collected; carry set when it took too long (about 5 s at 64 MHz; aborted).
u_do:   stx t6
        sty t7
        ldy #0
        lda (t6),y
        sta nlen
:       iny
        lda (t6),y
        sta UCI_CMD
        cpy nlen
        bne :-
        lda #UCT_PUSH
        sta UCI_CTRL
.ifdef NET_DBG
        lda UCI_CTRL                    ; (a test: the status right after the push)
        ldx ndbg_i
        sta ndbg,x
.endif
        lda #0
        sta rg_w
        sta rg_w + 1
        lda #8
        sta rg_w + 2
@wait:  jsr u_ready
        bcs @done
        inc rg_w
        bne @wait
        inc rg_w + 1
        bne @wait
        dec rg_w + 2
        bne @wait
        jsr u_abort
        sec
        rts
@done:
.ifdef NET_DBG
        ldx ndbg_i                      ; (the status as done, the polls, the reply's length, the status's 2)
        lda UCI_CTRL
        sta ndbg + 1,x
        lda rg_w
        sta ndbg + 2,x
        lda rg_w + 1
        sta ndbg + 3,x
.endif
        jsr u_collect
.ifdef NET_DBG
        ldx ndbg_i
        lda nrlen
        sta ndbg + 4,x
        lda nst
        sta ndbg + 5,x
        lda nst + 1
        sta ndbg + 6,x
        lda nrbuf
        sta ndbg + 7,x
        txa
        clc
        adc #8
        cmp #64
        bcs :+
        sta ndbg_i
:
.endif
        clc
        rts

; Abort what runs, clear the error, wait for idle (a while at most).
u_abort:
        lda #UCT_ABORT | UCT_CLRERR
        sta UCI_CTRL
        ldx #0
        ldy #0
:       lda UCI_CTRL
        and #UST_STATE
        beq :+
        dex
        bne :-
        dey
        bne :-
:       rts

; --- the relay's messages, in the main loop -----------------------------------------------
; The mailbox's datagram, if any: CHALLENGE (its cookie into HELLO),
; WELCOME, REFUSED (alone, the reason shown), LOBBY (shown), START (the
; game begins: net_go), DESYNC (shown), END (alone: step 5 will end the
; level).
net_mail:
        lda mbox_n
        beq @rt0
        jsr @one
        lda #0
        sta mbox_n
@rt0:   rts
@one:   lda mbox
        cmp #'C'
        bne @w
        ldx #7                          ; the cookie: HELLO's last 8 bytes
:       lda mbox + 1,x
        sta hbuf + 26,x
        dex
        bpl :-
@rt1:   rts
@w:     cmp #'W'                        ; WELCOME (each HELLO's answer): LOBBY's line says it all
        beq @rt1
@r:     cmp #'R'
        bne @l
        lda nmode
        cmp #NM_LOBBY
        bne @rt3
        lda mbox + 1                    ; "THE RELAY SAID NO: n"
        ora #'0'
        sta m_no_n
        lda #<m_no
        ldy #>m_no
        jsr message
        lda #NM_OFF
        sta nmode
@rt3:   rts
@l:     cmp #'L'
        bne @s
        lda nmode
        cmp #NM_LOBBY
        bne @rt3
        jsr show_lobby
@rt4:   rts
@s:     cmp #'S'
        bne @d
        lda nmode
        cmp #NM_LOBBY
        bne @rt4                       ; (repeats)
        jsr net_go
@rt5:   rts
@d:     cmp #'D'
        bne @e
        lda mbox + 2                    ; "DESYNC AT ssss"
        ldx #0
        jsr hex2
        lda mbox + 1
        jsr hex2
        lda #<m_desync
        ldy #>m_desync
        jsr message
@rt6:   rts
@e:     cmp #'E'
        bne @rt6
        lda nmode
        cmp #NM_MATCH
        bcc @rt6
        bne @off                        ; the round over: what net_end waits for
        lda #<m_ended                   ; mid-level (the relay stopped it, or its longest
        ldy #>m_ended                   ; time): the rest alone
        jsr message
@off:   lda #NM_OFF
        sta nmode
        rts

; A as two hex digits into m_desync's number at X; X on by 2.
hex2:   pha
        lsr
        lsr
        lsr
        lsr
        jsr @d
        pla
        and #$0F
@d:     cmp #10
        bcc :+
        adc #'A' - '0' - 11             ; (carry set)
:       adc #'0'
        sta m_desync_n,x
        inx
        rts

; LOBBY: "PLAYERS n, STARTING IN ss" or "WAITING FOR PLAYERS": its texts
; in the overlay (MAIN's room is short), fetched first.
show_lobby:
        jsr ovl_fetch
        lda mbox + 7                    ; the players: bits in the mask
        ldx #0
@b:     lsr
        bcc :+
        inx
:       cmp #0
        bne @b
        txa
        ora #'0'
        sta m_lob_n
        lda mbox + 5
        beq @wait
        lda mbox + 6                    ; seconds: two digits
        ldx #'0' - 1
        sec
:       inx
        sbc #10
        bcs :-
        adc #10 + '0'
        stx m_lob_s
        sta m_lob_s + 1
        lda #<m_lob
        ldy #>m_lob
        jmp message
@wait:  lda #<m_lobw
        ldy #>m_lobw
        jmp message

; START: the seed, the players, the input delay, this machine's slot, the
; names; every player in the match at its own start with the pistol (the
; same on every machine: nothing is carried from a level before, yet).
net_go: lda mbox + 1
        ora #1                          ; (never 0)
        sta seed
        lda mbox + 2
        sta seed + 1
        lda mbox + 7
        cmp #RING - 4
        bcc :+
        lda #RING - 4
:       sta delay
        lda mbox + 8
        and #NPL - 1
        sta me
        ldx #31
:       lda mbox + 9,x
        sta pnames,x
        dex
        bpl :-
        ldx cur                         ; the working set back in its record
        jsr pl_out
        lda #0
        sta npl_on
        ldx #0
@p:     stx pl_i
        lda mbox + 5
        and bit_of,x
        beq :+
        lda #1
:       sta pl_on,x
        beq @n
        inc npl_on
        jsr ovl_fetch                   ; (respawn_ovl is in the overlay)
        ldx pl_i
        jsr ovl_respawn
@n:     ldx pl_i
        inx
        cpx #NPL
        bne @p
        ldx npl_on
        dex
        stx coop
        jsr ovl_fetch                   ; the kits from the match before (NCARRY)
        jsr ovl_kits
        lda #1
        sta nwas
        ldx me
        jsr pl_in
        lda #<m_go
        ldy #>m_go
        jsr message
        lda #NM_MATCH                   ; the IRQ: INPUT now, and STEPS into the ring
        sta nmode
        rts

; The level's end.  In a match: RESULT (the step, no winner, each slot's
; kills and deaths) with every INPUT until END, 6 s at most; every
; player's kit and START's names kept in NCARRY for the next START.
; NCARRY says how the next level begins; for a match (NC_JOIN, NC_KIT) the
; socket stays open for it, its handle in NC_SOCK and HELLO's cookie in NB
; (a level that opened a new socket was not heard: the second board test),
; else it is closed.  RUN/STOP before the next level still closes it.
nc_keep: sta NCARRY
        cmp #NC_ALONE
        beq net_close
        lda nopen
        beq @out
        jsr net_quiet
        lda nsock
        sta NC_SOCK
        ldx #7
:       lda hbuf + 26,x
        sta NB_HELLO + 26,x
        dex
        bpl :-
        lda #0
        sta nmode
@out:   rts
net_end:
        lda #NC_ALONE
        ldx nwas
        beq nc_keep
        lda #NC_JOIN
        ldx nmode
        cpx #NM_MATCH
        bne nc_keep                     ; the relay ended it early: no kits
        jsr ovl_fetch                   ; (in the overlay)
        jsr ovl_netend
        jmp nc_keep
; The socket closed, if open (the IRQ left alone from now).
net_close:
        lda nopen
        beq @out
        jsr net_quiet
        ldx #<c_close
        ldy #>c_close
        jsr u_do
        lda #0
        sta nopen
        sta nmode
@out:   rts

; Back to the menu (RUN/STOP): BYE if in the lobby or a match, the socket
; closed, nothing for the next game.
net_bye:
        lda #0
        sta NCARRY
        lda nmode
        beq net_close
        jsr net_quiet
        ldx #<c_bye
        ldy #>c_bye
        jsr u_do
        jmp net_close

.segment "OVL"
m_lob:    .byte "PLAYERS "                ; (show_lobby's: the lobby, before the game's lists)
m_lob_n:  .byte "1, STARTING IN "
m_lob_s:  .byte "00", 0
m_lobw:   .byte "WAITING FOR PLAYERS  (SPACE: ALONE)", 0
; START, in the overlay: if the match before went to the level's end
; (NCARRY), each player's kit, by its name, if every player has one.
kits_ovl:
        jsr names_ovl
        lda NCARRY                      ; the match before went to the level's end: each
        cmp #NC_KIT                     ; player's kit, by its name, if every player has one
        bne @out                        ; (on every machine of that match: the same)
        ldx #0
@k:     lda pl_on,x
        beq :+
        jsr nc_find
        bcs @out                        ; one is new: no kits for any
:       inx
        cpx #NPL
        bne @k
        ldx #0
@kp:    lda pl_on,x
        beq @kn
        jsr nc_find
        stx pl_i
        lda pl_ofs,x
        tax
        lda #8
        sta t2
:       lda NC_KITS,y
        sta pl_rec + F_HEALTH,x
        inx
        iny
        dec t2
        bne :-
        ldx pl_i
@kn:    inx
        cpx #NPL
        bne @kp
@out:   rts

; Slot X's name (START's) in NC_NAMES: carry clear, Y its kit's place;
; carry set, not there.  Keeps X.
nc_find:
        stx t3
        txa
        asl
        asl
        asl
        sta t0
        ldy #0
@k:     sty t1
        ldx t0
        lda #8
        sta t2
:       lda pnames,x
        cmp NC_NAMES,y
        bne @no
        inx
        iny
        dec t2
        bne :-
        ldy t1
        ldx t3
        clc
        rts
@no:    lda t1
        clc
        adc #8
        tay
        cpy #32
        bne @k
        ldx t3
        sec
        rts

; The level's end in a match, in the overlay: RESULT (the step, no
; winner, each slot's kills and deaths) with every INPUT until END, 6 s at
; most; then every player's kit and START's names into NCARRY, for the
; next START.  A: NC_KIT.
netend_ovl:
        lda #'F'
        sta fbuf
        lda played
        sta fbuf + 1
        lda played + 1
        sta fbuf + 2
        lda #$FF                        ; no winner
        sta fbuf + 3
        ldx #7
:       lda pkill,x                     ; (and pdeath)
        sta fbuf + 4,x
        dex
        bpl :-
        lda #NM_OVER                    ; the IRQ: RESULT and INPUT in turn
        sta nmode
        lda #<m_over
        ldy #>m_over
        jsr message
        lda #6                          ; END, or 6 s (6 times 64 IRQs)
        sta t3
        lda ntick
        and #$40
        sta t4
@w:     jsr net_mail
        lda nmode
        cmp #NM_OVER
        bne @kits
        lda ntick
        and #$40
        cmp t4
        beq @w
        sta t4
        dec t3
        bne @w
@kits:  ldx cur                         ; every player's kit, the keys left behind
        jsr pl_out
        ldy #0
@ks:    tya
        lsr
        lsr
        lsr
        tax
        lda pl_ofs,x
        tax
        lda #8
        sta t2
:       lda pl_rec + F_HEALTH,x
        sta NC_KITS,y
        inx
        iny
        dec t2
        bne :-
        lda #0
        sta NC_KITS + (pkeys - health) - 8,y
        cpy #32
        bne @ks
        ldx #31
:       lda pnames,x
        sta NC_NAMES,x
        dex
        bpl :-
        lda #NC_KIT
        rts
m_over:   .byte "LEVEL DONE: WAITING FOR THE OTHERS", 0

; START's names on the top row, each in its slot's colour (Arena's way), an
; empty slot blank; columns slot * 8 (NAME_W), the frame rate's at 32.
names_ovl:
        ldy #0                          ; the name's byte and the screen column
@ch:    tya
        lsr
        lsr
        lsr
        tax
        lda pl_on,x
        beq @sp
        lda nm_col,x
        sta $D800,y
        lda pnames,y                    ; ASCII: A-Z to screen codes, 0-9 and - as they are
        cmp #'A'
        bcc :+
        sbc #$40
:       cmp #0
        bne @put
@sp:    lda #' '
@put:   sta $0400,y
        iny
        cpy #4 * NAME_W
        bne @ch
        rts
nm_col:   .byte 5, 14, 8, 2             ; green, light blue, orange, red (the sprites': dume_conv.py, translation)
.code

bit_of: .byte 1, 2, 4, 8
c_bye:   .byte 4, NET_T, N_WRITE, 0, 'B' ; (the socket: net_open)
c_close: .byte 3, NET_T, $09, 0          ; CLOSE_SOCKET

c_ident: .byte 2, NET_T, $01

.macro PADSTR text, n                   ; ASCII, padded with $00 to n bytes
        .byte text
        .res n - .strlen(text), 0
.endmacro
nb_t:    .byte "MP"                     ; NB's, for a level loaded without the menu (build.py's)
hello_t: .byte "H", 4, "DUME"           ; protocol 4: GAME, NAME, GROUP, TOKEN (none), COOKIE (none yet)
        PADSTR NET_NAME, 8
        PADSTR NET_GROUP, 4
        .res 16, 0
HELLO_T_LEN = * - hello_t
.assert HELLO_T_LEN = 34, error, "HELLO is 34 bytes"
c_open:  .byte .strlen(RELAY_HOST) + 5, NET_T, N_UDP, <RELAY_PORT, >RELAY_PORT, RELAY_HOST, 0
NB_T_LEN = * - nb_t
.assert nb_t + 2 = hello_t .and hello_t + 34 = c_open, error, "nb_t is NB's layout"

m_nouci:  .byte "NO COMMAND INTERFACE: PLAYING ALONE", 0
m_nonet:  .byte "NO NETWORK: PLAYING ALONE", 0
m_join:   .byte "JOINING THE RELAY  (SPACE: ALONE)", 0
m_no:     .byte "THE RELAY SAID NO: "
m_no_n:   .byte "0, PLAYING ALONE", 0
m_desync: .byte "DESYNC AT "
m_desync_n: .byte "0000", 0
m_ended:  .byte "THE RELAY ENDED THE MATCH", 0
m_go:     .byte "GO!", 0
.endif

; After steps 0, 15, 30, ... a checksum of the state every machine shares (the players'
; records, not the working set, which is each machine's own player), for
; INPUT to carry; the step and the sum written together (the IRQ reads them).
net_sum:
        inc ns_n
        lda ns_n
        cmp #15
        bcc @out
        lda #0
        sta ns_n
        ldx #ns_tab - rp_tab
        lda #ns_end - rp_tab
        jsr sum_state
        php
        sei
        sec
        lda played
        sbc #1
        sta sum_step
        lda played + 1
        sbc #0
        sta sum_step + 1
        lda rp_s
        sta sum_val
        lda rp_s + 1
        sta sum_val + 1
        plp
@out:   rts

.ifdef DUME_NETTEST
; The test's relay: each call makes nt_pat's next count of steps (fewer
; when the ring has no room), slot 0's byte from the joystick script
; (inp_read), slot 1's from p2tab (DUME_P2TEST; $FF from step NT_LEAVE on)
; or $FF, slots 2 and 3 $FF; and puts them in the ring last first, then
; the first again.  0s make the game wait, the 5s and 6s make it catch up.
nt_feed:
        ldx nt_pi
        lda nt_pat,x
        cmp #$FF
        bne :+
        ldx #0
        stx nt_pi
        lda nt_pat
:       sta nt_k
        inc nt_pi
@m:     lda nt_k
        beq @put
        sec
        lda nt_made
        sbc played
        cmp #RING
        bcs @put
        ldx nt_n
        cpx #8
        bcs @put
        jsr inp_read
        ldx nt_n
        lda inp
        sta nt_b0,x
.ifdef DUME_P2TEST
        jsr p2_feed                     ; (its byte from p2tab: pl_inp + 1 holds
        ldx p2i                         ; ring_take's, an older step's)
        lda p2tab - 1,x
.ifdef NT_LEAVE
        ldy nt_made + 1
        cpy #>NT_LEAVE
        bcc @stay
        bne @gone
        ldy nt_made
        cpy #<NT_LEAVE
        bcc @stay
@gone:  lda #$FF
@stay:
.endif
.else
        lda #$FF
.endif
        ldx nt_n
        sta nt_b1,x
        lda nt_made
        sta nt_sl,x
        lda nt_made + 1
        sta nt_sh,x
        inc nt_n
        inc nt_made
        bne :+
        inc nt_made + 1
:       dec nt_k
        jmp @m
@put:   ldx nt_n
        beq @out
@p:     dex
        jsr nt_put
        bne @p
        jsr nt_put                      ; (X = 0: the first again)
        lda #0
        sta nt_n
@out:   rts

nt_put: stx nt_x                        ; made step X into the ring; X kept, Z from it
        lda nt_sl,x
        sta rs_st
        lda nt_sh,x
        sta rs_st + 1
        lda nt_b0,x
        sta rs_in
        lda nt_b1,x
        sta rs_in + 1
        lda #$FF
        sta rs_in + 2
        sta rs_in + 3
        jsr ring_put
        ldx nt_x
        rts
nt_pat: .byte 2, 0, 1, 3, 0, 0, 4, 2, 2, 1, 0, 6, 2, 0, 2, 5, 1, 0, 0, 2, $FF
.endif
.endif

.ifdef DUME_P2TEST
; A test: the second player's input byte, a step at a time, from p2tab
; (steps, byte; again from the start at the end).
p2_feed:
        lda p2c
        bne @on
        ldx p2i
        lda p2tab,x
        bne :+
        tax
        lda p2tab
:       sta p2c
        lda p2tab + 1,x
        sta pl_inp + 1
        inx
        inx
        stx p2i
@on:    dec p2c
        rts
p2tab:  .byte 8, 0, 30, INP_UP, 6, INP_LEFT, 30, INP_UP | INP_FIRE, 12, INP_RIGHT, 30, INP_UP
        .byte 20, INP_FIRE, 10, INP_DOWN, 0
p2c:    .byte 0
p2i:    .byte 0
.endif

; A step of the viewer by the input byte: turn, walk, step sideways, or a
; weapon's pick.  joy: the byte as $DC00 has it (bit clear: pressed).
move:   lda pinp
        tax
        eor #$FF
        sta joy
        txa
        and #INP_PICK
        cmp #INP_PICK
        bne @stick
        lda #$FF                        ; a weapon's pick: nothing else
        sta joy
        txa
        lsr
        lsr
        and #7
        tax
        jmp wpn_pick
@stick: lda joy
        and #INP_SIDE
        beq @strafe
        lda joy                         ; left: angle up
        and #4
        bne @nl
        clc
        lda ang
        adc #<(TURN * STEP_DT)
        sta ang
        lda ang + 1
        adc #>(TURN * STEP_DT)
        sta ang + 1
@nl:    lda joy
        and #8
        bne @walk
        sec
        lda ang
        sbc #<(TURN * STEP_DT)
        sta ang
        lda ang + 1
        sbc #>(TURN * STEP_DT)
        sta ang + 1
        jmp @walk
@strafe:
        lda joy
        and #4
        bne :+
        lda #$40                        ; left: angle + 90 degrees
        jsr step_dir
:       lda joy
        and #8
        bne @walk
        lda #$C0                        ; right: angle - 90 degrees
        jsr step_dir
@walk:  lda joy
        and #1
        bne :+
        lda #0                          ; forwards
        jsr step_dir
:       lda joy
        and #2
        bne :+
        lda #$80                        ; backwards
        jsr step_dir
:       rts

.ifdef DUME_JOYTEST
; Test build (-D DUME_JOYTEST=n picks a script): the joystick and the keys
; from a script (frames, joystick, keys held), and each frame's position
; (x, y, angle, sector) logged at JLOG.  TEST_X, TEST_Y and TEST_A, if
; defined, are where the viewer starts.
JLOG = $0200                            ; (the KERNAL's page: nothing of the game's is there)
joy_script:
        lda #0
        sta kedge
        ldx jsi
        lda jsc
        bne :+
        lda jtab,x                      ; next step
        beq @hold
        sta jsc
        lda jtab + 2,x
        sta kedge
        inx
        inx
        inx
        stx jsi
:       dec jsc
        ldx jsi
        lda jtab - 1,x
        sta kdown
        lda jtab - 2,x
        pha
        ldx jlog                        ; log x, y, angle, sector
        cpx #248
        bcs :+
        lda px
        sta JLOG,x
        lda px + 1
        sta JLOG + 1,x
        lda py
        sta JLOG + 2,x
        lda py + 1
        sta JLOG + 3,x
        lda ang
        sta JLOG + 4,x
        lda ang + 1
        sta JLOG + 5,x
        lda vsec
        sta JLOG + 6,x
        lda nstep
        sta JLOG + 7,x
        txa
        clc
        adc #8
        sta jlog
:       ldx #0                          ; x, y and the sector on the top row
        lda px + 1
        jsr @hex
        lda px
        jsr @hex
        inx
        lda py + 1
        jsr @hex
        lda py
        jsr @hex
        inx
        lda vsec
        jsr @hex
        pla
        rts
@hold:  lda #0                          ; (a breakpoint here: the script is over)
        sta kdown
        lda #$FF
        rts
@hex:   pha
        lsr
        lsr
        lsr
        lsr
        jsr @dig
        pla
        and #$0F
@dig:   cmp #10
        bcc :+
        sbc #57
:       adc #$30
        sta $0400 + 11,x
        inx
        rts
jtab:
.if DUME_JOYTEST = 1                    ; up, left, up, right, up
        .byte 6, $FE, 0, 8, $FB, 0, 10, $FE, 0, 6, $F7, 0, 10, $FE, 0, 0
.elseif DUME_JOYTEST = 2                ; use, wait, walk on
        .byte 2, $FF, 0, 1, $FF, K_USE, 8, $FF, 0, 12, $FE, 0, 0
.elseif DUME_JOYTEST = 7                ; walk up to a door, use, wait, walk on
        .byte 8, $FE, 0, 1, $FF, K_USE, 8, $FF, 0, 12, $FE, 0, 0
.elseif DUME_JOYTEST = 3                ; use, and look
        .byte 2, $FF, 0, 1, $FF, K_USE, 200, $FF, 0, 0
.elseif DUME_JOYTEST = 4                ; fire held
        .byte 250, $EF, 0, 0
.elseif DUME_JOYTEST = 5                ; fire held, shorter
        .byte 50, $EF, 0, 0
.elseif DUME_JOYTEST = 6                ; fire held, longer
        .byte 120, $EF, 0, 0
.elseif DUME_JOYTEST = 8                ; stand, walk on, walk back, stand
        .byte 2, $FF, 0, 4, $FE, 0, 4, $FD, 0, 0
.elseif DUME_JOYTEST = 9                ; stand, walk on, stand, walk back, stand
        .byte 2, $FF, 0, 6, $FE, 0, 3, $FF, 0, 6, $FD, 0, 0
.elseif DUME_JOYTEST = 10               ; the same, further
        .byte 2, $FF, 0, 9, $FE, 0, 3, $FF, 0, 9, $FD, 0, 0
.elseif DUME_JOYTEST = 11               ; a long walk
        .byte 2, $FF, 0, 40, $FE, 0, 0
.elseif DUME_JOYTEST = 12               ; use, walk back, stand, walk on again, stand
        .byte 2, $FF, 0, 1, $FF, K_USE, 1, $FF, 0, 5, $FD, 0, 2, $FF, 0, 5, $FE, 0, 3, $FF, 0, 0
.elseif DUME_JOYTEST = 13               ; use, stand as long
        .byte 2, $FF, 0, 1, $FF, K_USE, 1, $FF, 0, 15, $FF, 0, 0
.elseif DUME_JOYTEST = 14               ; stand, then fire held
        .byte 3, $FF, 0, 50, $EF, 0, 0
.elseif DUME_JOYTEST = 15               ; (steps, for DUME_REPLAY with TEST_KIT) launcher, shotgun, pistol, moving
        .byte 10, $FF, 0, 30, $EF, 0, 1, $FF, K_3, 30, $EF, 0, 12, $EB, 0, 20, $EE, 0, 1, $FF, K_USE
        .byte 10, $FD, 0, 1, $FF, K_2, 10, $F7, K_CBM, 40, $EF, 0, 10, $F3, 0, 0
.endif
jsi:    .byte 0
jsc:    .byte 0
jlog:   .byte 0
.endif

.ifdef DUME_REPLAY
; A replay test (with DUME_JOYTEST, the script read a step at a time): every
; 15 steps a 16-bit checksum of the game's state at RLOG (88 at most), the
; number of them at RLOG - 1.  rp_stop is where it ends (the level over, or
; the log full): a breakpoint there saves RLOG.  Two runs that draw
; differently must give the same log.
RLOG = $CF00
rp_sum: inc rp_n
        lda rp_n
        cmp #15
        bne rp_ret
        lda #0
        sta rp_n
.ifdef TEST_NS                          ; (a test: the network's checksum, which every machine shares)
        ldx #ns_tab - rp_tab
        lda #ns_end - rp_tab
.else
        tax
        lda #rp_end - rp_tab
.endif
        jsr sum_state
        ldx rp_i
        lda rp_s
        sta RLOG,x
        lda rp_s + 1
        sta RLOG + 1,x
        inx
        inx
        stx rp_i
rp_log: txa                             ; (a breakpoint here: a checksum is done)
        lsr
        sta RLOG - 1
.ifdef RP_STOPAT                        ; (a test may stop after so many checksums)
        cpx #2 * RP_STOPAT
        beq rp_stop
.endif
        cpx #2 * 88                     ; (88 at most: RESULTS + 176 on is the play's timing block, rbase)
        beq rp_stop
rp_ret: rts
rp_stop:
        jmp rp_stop
rp_n:   .byte 0
rp_i:   .byte 0
.endif

.if .defined(DUME_REPLAY) .or .defined(DUME_NET)
; rp_s: a 16-bit sum of the state the table's entries from X up to A
; (offsets in rp_tab) name: each byte rotated in and added.
sum_state:
        sta sum_stop
        lda #0
        sta rp_s
        sta rp_s + 1
@r:     lda rp_tab,x
        sta t6
        lda rp_tab + 1,x
        sta t7
        lda rp_tab + 2,x
        sta t4
        lda rp_tab + 3,x
        sta t5
        ldy #0
@b:     lda rp_s + 1                    ; rotate left, then add the byte
        asl
        rol rp_s
        rol rp_s + 1
        lda (t6),y
        clc
        adc rp_s
        sta rp_s
        bcc :+
        inc rp_s + 1
:       iny
        bne :+
        inc t7
:       lda t4
        bne :+
        dec t5
:       dec t4
        lda t4
        ora t5
        bne @b
        txa
        clc
        adc #4
        tax
        cpx sum_stop
        bne @r
        rts
rp_tab: .word px, 6                     ; the viewer's place and angle
        .word pstat, 8                  ; health ... rockets
        .word seed, 2
        .word wtime, 2                  ; (and wlate)
        .word kills, 1
        .word th_x, th_tm + MAP_MAXTH - th_x   ; every thing
        .word fl_lo, ce_hi + MAP_NSECT - fl_lo ; the sectors' heights
        .word mv_st, MAP_NMOVERS
        .word ln_kind, MAP_NLINES
.if NPL > 1
        .word pl_rec, NPL * RECL        ; the players
.endif
rp_end:
ns_tab: .word seed, 2                   ; (the network's: no working set, each machine's own)
        .word kills, 1
        .word th_x, th_tm + MAP_MAXTH - th_x
        .word fl_lo, ce_hi + MAP_NSECT - fl_lo
        .word mv_st, MAP_NMOVERS
        .word ln_kind, MAP_NLINES
        .word pl_rec, NPL * RECL
.ifdef DUME_NET
        .word pkill, 8                  ; (and pdeath)
.endif
ns_end:
.ifdef DUME_DUMP
dmp_e:  .word 0, MAP_MAXTH              ; (dump_maybe's part, for sum_state)
.endif
rp_s:   .word 0
sum_stop: .byte 0
.endif

TURN  = 400                     ; binary angle units a VIC-X frame
SPEED = 6                       ; map units a VIC-X frame

; Step SPEED map units STEP_DT times towards angle + A * 256, each if the way is
; clear (else along x or y alone).
step_dir:
        clc
        adc ang + 1
        sta t6                          ; direction, high byte
        lda ang
        sta t7
        ; index = direction >> 6 (10 bits)
        lda t6
        lsr
        lsr
        lsr
        lsr
        lsr
        lsr
        sta t0
        lda t7
        lsr
        lsr
        lsr
        lsr
        lsr
        lsr
        sta t1
        lda t6
        asl
        asl
        ora t1
        sta t1
        ldx #0                          ; dx from cos, dy from sin
        lda t0
        clc
        adc #1
        and #3
        jsr step_comp
        sta mvx
        stx mvx + 1
        sty mvx + 2
        lda t0
        jsr step_comp
        sta mvy
        stx mvy + 1
        sty mvy + 2
        ldx #5                          ; (mvx, mvy: one frame's step)
:       lda mvx,x
        sta mv1,x
        dex
        bpl :-
        ; a step for each frame gone by: one long step could cross a door or
        ; a thin wall without ever standing in it
        lda #STEP_DT
        sta stepn
@step:  ldx #5
:       lda mv1,x
        sta mvx,x
        dex
        bpl :-
        ; try x and y, then x alone, then y alone
        jsr try_xy
        bcs @ok
        ldx #2
:       lda mvy,x
        sta mvs,x
        lda #0
        sta mvy,x
        dex
        bpl :-
        jsr try_xy
        bcs @ok
        ldx #2
:       lda mvs,x
        sta mvy,x
        lda #0
        sta mvx,x
        dex
        bpl :-
        jsr try_xy
        bcc @out                        ; stuck: no use trying again
@ok:    dec stepn
        bne @step
@out:   rts

; sin table entry (page A, index t1) * SPEED >> 6: 8.8 map units in
; A (fraction), X (low), Y (high)
step_comp:
        clc
        adc #>sin_lo
        sta lgp + 1
        ldy t1
        lda (lgp),y
        sta mb
        lda lgp + 1
        adc #4
        sta lgp + 1
        lda (lgp),y
        sta mb + 1
        sta msg
        bpl :+
        sec
        lda #0
        sbc mb
        sta mb
        lda #0
        sbc mb + 1
        sta mb + 1
:       lda #SPEED
        sta ma
        jsr mul8x16                     ; sin(2.14) * speed: >> 6 for 8.8
        ldx #6
:       lsr mr + 2
        ror mr + 1
        ror mr
        dex
        bne :-
        lda msg
        bpl :+
        sec
        lda #0
        sbc mr
        sta mr
        lda #0
        sbc mr + 1
        sta mr + 1
        lda #0
        sbc mr + 2
        sta mr + 2
:       lda mr
        ldx mr + 1
        ldy mr + 2
        rts

; Move by (mvx, mvy) if the cell there is open and not a step too high.
; Carry set: moved.
try_xy: clc
        lda pxf
        adc mvx
        sta nxf
        lda px
        adc mvx + 1
        sta nx
        lda px + 1
        adc mvx + 2
        sta nx + 1
        clc
        lda pyf
        adc mvy
        sta nyf
        lda py
        adc mvy + 1
        sta ny
        lda py + 1
        adc mvy + 2
        sta ny + 1
        jsr cell_at
        lda cellv
        cmp #$FF
        beq @no
        tax
        ldy vsec                        ; floor[new] - floor[here] <= 24
        sec
        lda fl_lo,x
        sbc fl_lo,y
        sta t0
        lda fl_hi,x
        sbc fl_hi,y
        bmi :+
        bne @no
        lda t0
        cmp #25
        bcs @no
:       sec                             ; ceiling - floor >= 56
        lda ce_lo,x
        sbc fl_lo,x
        sta t0
        lda ce_hi,x
        sbc fl_hi,x
        bmi @no
        bne :+
        lda t0
        cmp #56
        bcc @no
:       stx tsec
        jsr box_floor                   ; (first: radius_ok's steps are from the box's floor)
        jsr radius_ok
        bcc @no
        ldx tsec
        stx vsec
        lda nxf
        sta pxf
        lda nx
        sta px
        lda nx + 1
        sta px + 1
        lda nyf
        sta pyf
        lda ny
        sta py
        lda ny + 1
        sta py + 1
        sec
        rts
@no:    clc
        rts

; tsec: the highest floor under the viewer's box (16 units each way from
; (nx, ny)) that is no higher than vsec's.  As in Doom, the viewer drops to
; a lower floor only once clear of the higher one: a gap narrower than the
; viewer (E2M2's gutter by the stairs) is no pit to fall into.
box_floor:
        ldy #3
@p:     sty bf_i
        ldx #0
        lda bf_d,y
        jsr bf_add
        ldy bf_i
        ldx #2
        lda bf_d + 4,y
        jsr bf_add
        jsr cell_at
        ldx cellv
        cpx #$FF
        beq @n
        ldy vsec                        ; not above where the viewer is
        lda fl_lo,y
        cmp fl_lo,x
        lda fl_hi,y
        sbc fl_hi,x
        bmi @n
        ldy tsec                        ; above the floor so far: this one
        lda fl_lo,y
        cmp fl_lo,x
        lda fl_hi,y
        sbc fl_hi,x
        bpl @n
        stx tsec
@n:     ldy bf_i
        dey
        bpl @p
        lda #16                         ; back to (nx, ny)
        ldx #2
; nx (X 0) or ny (X 2) += A, signed.
bf_add: ldy #0
        cmp #$80
        bcc :+
        dey
:       clc
        adc nx,x
        sta nx,x
        tya
        adc nx + 1,x
        sta nx + 1,x
        rts
bf_d:   .byte 0, 16, <-32, 16           ; the box's sides, last first: x (+16, -32, +16, 0),
        .byte <-32, 16, 0, 0            ; then y (0, 0, +16, -32)
.assert ny = nx + 2, error, "box_floor: ny after nx"

; The viewer has a radius: 16 units further the way of the step (mvx, mvy)
; from (nx, ny) there must be no closed door and no step too high either
; (walls proper are in the grid).  Without it the viewer could stand in a
; door's face and see through it.  Carry set: clear.
radius_ok:
        MOV16 nx, snx
        MOV16 ny, sny
        lda mvx
        ora mvx + 1
        ora mvx + 2
        beq @sy
        lda #16
        ldx #0
        bit mvx + 2
        bpl :+
        lda #$F0
        dex
:       clc
        adc snx
        sta nx
        txa
        adc snx + 1
        sta nx + 1
        jsr side_ok
        bcc @no
@sy:    MOV16 snx, nx
        lda mvy
        ora mvy + 1
        ora mvy + 2
        beq @go
        lda #16
        ldx #0
        bit mvy + 2
        bpl :+
        lda #$F0
        dex
:       clc
        adc sny
        sta ny
        txa
        adc sny + 1
        sta ny + 1
        jsr side_ok
        bcc @no
@go:    MOV16 sny, ny
        sec
        rts
@no:    clc
        rts

; Carry set: the sector at (nx, ny) is no higher than 24 above sector tsec's
; floor and has room to stand in, or the place is a wall's (the grid's own
; business).
side_ok:
        jsr cell_at
        ldx cellv
        cpx #$FF
        beq @ok
        ldy tsec
        sec
        lda fl_lo,x
        sbc fl_lo,y
        sta t0
        lda fl_hi,x
        sbc fl_hi,y
        bmi :+
        bne @no
        lda t0
        cmp #25
        bcs @no
:       sec
        lda ce_lo,x
        sbc fl_lo,x
        sta t0
        lda ce_hi,x
        sbc fl_hi,x
        bmi @no
        bne @ok
        lda t0
        cmp #56
        bcc @no
@ok:    sec
        rts
@no:    clc
        rts

; cellv = the collision grid's cell under (px, py) / (nx, ny), by the REU
cell_here:
        lda px
        sta nx
        lda px + 1
        sta nx + 1
        lda py
        sta ny
        lda py + 1
        sta ny + 1
cell_at:
        sec
        lda nx
        sbc #<GRID_ORG_X
        sta t0
        lda nx + 1
        sbc #>GRID_ORG_X
        sta t1
        bmi @out
        sec
        lda ny
        sbc #<GRID_ORG_Y
        sta t2
        lda ny + 1
        sbc #>GRID_ORG_Y
        sta t3
        bmi @out
        ldx #GRID_SHIFT
:       lsr t1
        ror t0
        lsr t3
        ror t2
        dex
        bne :-
        lda t1
        bne @out
        lda t2                          ; (rows: GRID_H, which may be over 256)
        cmp #<GRID_H
        lda t3
        sbc #>GRID_H
        bcs @out
        lda #<cellv
        sta REU_C64
        lda #>cellv
        sta REU_C64 + 1
        clc
        lda zgrid
        adc t0
        sta REU_ADDR
        lda zgrid + 1
        adc t2
        sta REU_ADDR + 1
        lda zgrid + 2
        adc t3
        sta REU_ADDR + 2
        lda #1
        sta REU_LEN
        lda #0
        sta REU_LEN + 1
        sta REU_CTRL
        lda #$91
        sta REU_CMD
        rts
@out:   lda #$FF
        sta cellv
        rts

; --- tables ---------------------------------------------------------------------
.rodata
; the camera path (E1M1): through the first room and out into the next,
; turning, then up to a curved wall; PATHN / 16 legs of 16 frames
.ifdef DUME_BENCH
path_x: .word (-416) & $FFFF, (-100) & $FFFF, 300, 600, 700
path_y: .word 256, 256, 256, 300, 350
path_a: .word 0, 0, 3641, 10923, 21845
.endif

; --- variables ------------------------------------------------------------------
.bss
sc_src:   .res 2                ; scat_set's
sc_stp:   .res 2
sc_slot:  .res 2
sc_n:     .res 2
ssbuf:    .res 2 + 24 * 32      ; a subsector's segs
rowaddr_lo: .res 202            ; row * 160
rowaddr_hi: .res 202
ccbuf:    .res 160              ; ceiling clip + 1, a column
fcbuf:    .res 160              ; floor clip + 1
solid:    .res 160              ; column done
wstk_s:   .res 64               ; walk stack: the side taken first,
wstk_l:   .res 64               ; and the node
wstk_h:   .res 64
nc_tl:    .res 128              ; the node cache: which node is in each place,
nc_th:    .res 128
nc_al:    .res 64               ; and where the first 64 places are
nc_ah:    .res 64
.segment "BSS2"
ncache0:  .res 64 * 22          ; the first 64 places; the others at NCACHE1
.bss
nid:      .res 2                ; the node or subsector to fetch (XRAM address / 8)
bbx_lo:   .res 4                ; box: top, bottom, left, right
bbx_hi:   .res 4
bba1:     .res 2
bba2:     .res 2
bbsp:     .res 2
pa_sx:    .res 1
pa_sy:    .res 1
lgg:      .res 1
lgf:      .res 2
lgSa:     .res 2
lgdS:     .res 2
dsg:      .res 1
nrb:      .res 1
lgu:      .res 2
cz:       .res 3
dsh:      .res 1
bbidx:    .res 1
fracmask: .res 1                ; $FF: the build takes start fractions
pfrac:    .res 1
fl_x:     .res 1                ; flush: X and Y kept, the records drawn early this frame
fl_y:     .res 1
fl_nf:    .res 2
fl_np:    .res 2
snd_x:    .res 1                ; snd_play: X and Y kept, the sound * 7, the voice
snd_y:    .res 1
snd_e:    .res 1
snd_v:    .res 1
sv_tm:    .res 3                ; the voices: frames left, frequency, its slide, the control byte
sv_fl:    .res 3
sv_fh:    .res 3
sv_dl:    .res 3
sv_dh:    .res 3
sv_ct:    .res 3
vc_i:     .res 1                ; the vertex cache's place in use
pleg:     .res 1
mvs:      .res 3
lgspan:   .res 2
lgx0:     .res 2
x0z:      .res 1
segleft:  .res 1
fsec:     .res 1
bsec:     .res 1
sflags:   .res 1
closed:   .res 1
markc:    .res 1
markf:    .res 1
drawc:    .res 1
drawf:    .res 1
has_mid:  .res 1
has_up:   .res 1
has_lo:   .res 1
lgh_sec:  .res 1                ; the sector lg_h and hsg hold the top and bottom of
hastex:   .res 1                ; the seg has a wall texture (so u is worked out)
h_top:    .res 2                ; heights from the eye: top, bottom, high, low
h_bot:    .res 2
h_high:   .res 2
h_low:    .res 2
lg_h:     .res 8                ; their logs
hsg:      .res 4                ; their signs
tc_a0:    .res 3                ; texture cache: mid, upper, lower
tc_a1:    .res 3
tc_a2:    .res 3
tc_s0:    .res 3
tc_s1:    .res 3
tc_s2:    .res 3
tc_l0:    .res 3
tc_l1:    .res 3
tc_m0:    .res 3
tc_m1:    .res 3
tc_w:     .res 3
tc_sh:    .res 3
tc_id:    .res 3                ; the texture's number
tc_b0:    .res 3
tc_b1:    .res 3
tc_b2:    .res 3
tc_tm0:   .res 3
tc_tm1:   .res 3
tc_tm2:   .res 3
lastf_ok: .res 5                ; the seg's last fill: ceiling, floor, far wall (mid, upper, lower)
lastf_p:  .res 5
lastf_ph: .res 5
lastf_c:  .res 5
lastf_y:  .res 5
lastf_n:  .res 5
lastf_v:  .res 5
buf:      .res 1                ; the buffer this frame draws (0-2)
bufb2:    .res 1                ; its third address byte
pend:     .res 1
dispbuf:  .res 1                ; the buffer on show
pendbuf:  .res 1                ; the buffer to show at the next frame start
pendok:   .res 1
prevbuf:  .res 1                ; the buffer the last frame drew
prevok:   .res 1
oldnf:    .res 2
oldnp:    .res 2
tlast:    .res 4
tcur:     .res 4
tdiff:    .res 4
rbase:    .res 1
pass:     .res 1
pfr:      .res 1
vfacc:    .res 2
vflast:   .res 1
vfclast:  .res 1
vsec:     .res 1
cellv:    .res 1
narrow:   .res 1                ; 1: the narrow window
farflat:  .res 1                ; 1: far walls are drawn flat
fars:     .res 2                ; under this scale
sprfull:  .res 1                ; 1: monsters in every column in low detail too (X)
far:      .res 1                ; this column is a far wall's
texok:    .res 1                ; this column's texture step and column are worked out
wx0:      .res 1                ; the window's first column and its width
wxw:      .res 1
lowd:     .res 1                ; 1: this frame is in low detail
lowd_next: .res 1               ; the next frame's
pwid:     .res 1                ; columns a piece or fill covers: 1 + lowd
tsec:     .res 1                ; try_xy: the sector stepped into
bf_i:     .res 1                ; box_floor's side
snx:      .res 2                ; and the place
sny:      .res 2
pxf:      .res 1
pyf:      .res 1
nx:       .res 2
ny:       .res 2
nxf:      .res 1
nyf:      .res 1
mvx:      .res 3                ; (mvy follows: they are copied as one)
mvy:      .res 3
mv1:      .res 6                ; one frame's step (x, y)
stepn:    .res 1
joy:      .res 1
pinp:     .res 1                ; the input byte of the player moving (pl_steps)
.if NPL > 1
cur:      .res 1                ; the player in the working set
me:       .res 1                ; the local player's slot
tgt:      .res 1                ; mon_delta's player
npl_on:   .res 1                ; players on
coop:     .res 1                ; not 0: the game began with two or more (a death respawns)
pl_dir:   .res 1                ; pl_in or pl_out
pl_i:     .res 1
md_p:     .res 1
hurt_n:   .res 1
.endif
.ifdef DUME_NET
ring:     .res 4 * RING         ; the steps' bytes (net_start)
rtag:     .res RING             ; which step each place holds
held:     .res 2                ; the first step not held (in order)
played:   .res 2                ; the next step to run
delay:    .res 1                ; steps held before the first is run
playing:  .res 1                ; 1: the delay's steps came
linp:     .res 1                ; the local input byte, to send
rs_st:    .res 2                ; ring_put's step
rs_in:    .res 4                ; and its bytes
rg_d:     .res 1                ; ring_put's and tag_of's own scratch
rg_t:     .res 1
sum_step: .res 2                ; the last checksum's step ($FFFF: none) and sum: INPUT's
sum_val:  .res 2
ns_n:     .res 1                ; steps since the last checksum
lsent:    .res 1                ; 1: linp has gone in an INPUT
nin_m:    .res 1                ; n_input's own scratch (the IRQ's)
nmode:    .res 1                ; NM_*: what the IRQ does
nhold:    .res 1                ; 1: the main loop has the command interface
.ifdef DUME_DUMP
dmp_i:    .res 1
dmp_x:    .res 1
dmp_y:    .res 1
.endif
nsock:    .res 1                ; the socket
ns:       .res 1                ; NS_*: the command running
ntick:    .res 1                ; IRQs
nlast:    .res 1                ; the IRQ of the last send
nper:     .res 1
ntog:     .res 1
nlen:     .res 1
nrlen:    .res 1
nst:      .res 2                ; the last command's status, 2 characters
t9n:      .res 1                ; the IRQ's own scratch
t9x:      .res 1
mbox_n:   .res 1                ; the mailbox: a datagram's length, 0 empty
mbox:     .res MBOX
nrbuf:    .res NRBUF            ; a READ's reply
ibuf:     .res 8                ; INPUT
hbuf:     .res 34               ; HELLO (the lobby, step 4)
fbuf:     .res 12               ; RESULT (step 5)
rg_l:     .res 1                ; net_alone's byte, net_open's tries
rg_w:     .res 3                ; u_do's patience
pnames:   .res 32               ; START's names, slots 0-3 (ASCII)
pkill:    .res 4                ; each slot's kills this level (RESULT's score)
pdeath:   .res 4                ; and deaths (RESULT's other): after pkill
ksrc:     .res 1                ; whose kill a monster's death is
bown:     .res MAP_MAXTH - MAP_NTHINGS  ; a rocket's player
nopen:    .res 1                ; 1: the socket is open
nwas:     .res 1                ; 1: this level began as a match (START)
.ifdef NET_DBG
ndbg_i:   .res 1                ; (a test's log of u_do: 8 bytes a command)
ndbg:     .res 64
.endif
.ifdef DUME_NETTEST
nt_pi:    .res 1
nt_k:     .res 1
nt_n:     .res 1
nt_x:     .res 1
nt_made:  .res 2
nt_b0:    .res 8
nt_b1:    .res 8
nt_sl:    .res 8
nt_sh:    .res 8
nt_cnt:   .res 8                ; late, caught up (2 each), the most held, frames with no step (2)
.endif
.endif
st_nodes: .res 2                ; this frame's counters
st_ssecs: .res 2
st_segs:  .res 2
st_drawn: .res 2
st_cols:  .res 2
st_bbox:  .res 2
st_bbfail: .res 1
st_merged: .res 1
st_end:
