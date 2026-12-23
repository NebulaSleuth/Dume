; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; dume_menu.s - Dume's menu: where a game starts, and where run/stop's quit
; comes back to.
;
; The title picture (src/art/dume-title.png, made 16 colours by
; tools/dume_title.py) is a VIC-X 4-bit bitmap layer behind the text screen.
; NEW GAME starts E1M1, at the skill the SKILL line chooses, 1 to 5 by
; Freedoom's names for them (3 at first, or the game's last); the game keeps
; it in page 2 from level to level (dume_zone.s's SKILL).  A match over the
; relay plays at skill 3 on every machine, whatever the line says: the
; machines of a match must play the same game.  Unless DUME_RELEASE is
; defined (build.py defines it unless DUME_MENU_DEBUG=1), debug lines
; follow: the level by its episode and map, and the full kit (200 health and
; armour, the most bullets, shells and rockets, every weapon).
;
; QUICK MATCH and ROOM play a level with others over the relay (co-op,
; notes/dume-multiplayer.md).  QUICK MATCH needs only the name (typed, or
; VICX.ID's): the relay's first public lobby with room, at the first co-op
; level (MP_LV's first), the same for every quick-match player.  ROOM's
; lines are the name, the room's code (the relay's group: every player in a
; match types the same, which is how they agree on the level) and the
; level (MP_LV: every level a co-op build makes, E1M1 first).  The first time one of
; those lines is chosen, VICX.ID (the name and the relay's token
; for it) and VICX.RLY (the relay, host[:port]) are read where every VIC-X
; game looks for them: the root of /SD, /Usb0, /Usb1, else the home folder.
; A name typed is saved there as a guest's (no token), unless the file holds
; a registered name: that is renamed in Arena or X-Racer, and a new name
; here plays as a guest.  The level is dume-mp-eXmY.reu (a DUME_COOP
; DUME_NET build); what it needs is left in page 2 (NB, dume.s's).
;
; Up and down (cursor keys or a joystick in port 2) choose a line, left and
; right change it, letters type on the name's and code's lines (DEL
; deletes), and fire, return or space plays (not on SKILL, EPISODE or MAP,
; where a joystick's bounce would start a game): the level's REU image is loaded
; through the Ultimate's command interface (from the folder on show, else
; the home directory, else the folder the build names), then the level's
; own program copied from the image (at PRG_X) over this one and started,
; as the game does at an exit.  Without the command interface (VICE,
; MiSTer) fire plays the level the REU holds already.
;
; The game holds a copy of this program in each level's image (MENU_X, put
; there by build.py) and starts it when the player quits, so it starts from
; whatever state the game left: VIC-X off, the KERNAL's own set-up again.
; The image names are the ones on the board: E1M1's image is GO_E1M1
; (dume_menu.inc, written by build.py), the others dume-eXmY.reu.

PRG_X    = $FE0000                      ; the level's program: its length, then its bytes from $0801
PRG_END  = $7E00                        ; its overlay loads after ONCE, to ONCEMEM's end (dume.cfg): nothing past that
SIG_X    = $FFFFF0                      ; the image's signature: "DUME" first (vicx-kit's pack)
CARRY    = $02A7                        ; what a level brings to the next (dume_zone.s)
NCARRY   = $02B0                        ; and a match's end to the next (dume.s)
SKILL    = $02F2                        ; the skill, as the game has it: 0-4 for skills 3, 4, 5, 1, 2 (dume_zone.s)
TRAMP    = $0340                        ; the last steps, out of the program's way
REU_CMD  = $DF01
REU_C64  = $DF02
REU_ADDR = $DF04
REU_LEN  = $DF07
REU_CTRL = $DF0A
GETIN    = $FFE4
SCREEN   = $0400
COLOUR   = $D800

.include "vicx.inc"                     ; (kit/hw/v1)
.include "vicxlib.inc"

ld_src = $FB                            ; uci.inc's zero page
ld_cnt = $FD
ptr    = $F7                            ; a place on the screen,
cp     = $F9                            ; the same in colour RAM
sp     = $FB                            ; a text (over uci.inc's, never in use at once)
tp     = $FD                            ; the fixed texts' list

; uci.inc's own loader (uci_load) is not used here: what it would need
.macro XRAM_TO_C64 xa, c64, n
.endmacro
SIG_XRAM      = 0
REU_IMAGE_LEN = 0
REU_NAME_LEN  = 0
demo_sig      = 0
reu_name      = 0
ld_sig        = 0

; the menu's lines
; Two pages: the main one (page 0: NEW GAME, the skill, MULTIPLAYER and the
; debug lines) and MULTIPLAYER's (page 1: QUICK MATCH, ROOM with its name,
; code and level, BACK).  A line's number is the same on either page.
L_PLAY  = 0
L_SKILL = 1                             ; the skill, by its name alone
L_MULTI = 2                             ; MULTIPLAYER: its page
.ifndef DUME_RELEASE
L_EP   = 3                              ; the debug lines
L_MAP  = 4
L_KIT  = 5
NMAIN  = 6
.else
NMAIN  = 3
.endif
L_QUICK = NMAIN                         ; QUICK MATCH: the relay's first open lobby, the first co-op level
L_MP    = NMAIN + 1                     ; ROOM, and its name, code (the relay's group) and level
L_NAME  = NMAIN + 2
L_GROUP = NMAIN + 3
L_LEVEL = NMAIN + 4
L_BACK  = NMAIN + 5                     ; back to the main page (RUN/STOP too)
NLINES  = NMAIN + 6
R_SKILL = 13
COL_SK = 11                             ; the skill's name: its column, its room
SK_W   = 21
JSTILL = 2                              ; the joystick taken after 3 frames the same (switch bounce)
COL_VAL = 24                            ; the values' column

; What MULTIPLAYER leaves the level (dume.s's NB): "MP", HELLO, OPEN_UDP's
; command (its length first), and the level chosen, for this menu's next
; start (with the group, from HELLO).
NB       = $0200
NB_HELLO = NB + 2
NB_OPEN  = NB_HELLO + 34
NB_LV    = NB_OPEN + 5 + 63 + 1
.assert NB_LV < $0277, error, "NB runs into the keyboard buffer"
NET_T    = $03                          ; the command interface's network target
N_UDP    = $08                          ; its OPEN_UDP
RBUF     = 128                          ; a command's reply kept (uci_get)
ROW_STATUS = 23
ROW_LOAD   = 17                     ; the loading line, in the dark below the logo
COL_LOAD   = (40 - 8 - 16) / 2      ; its text and bar centred: "LOADING " (8)
COL_LOAD_AT = (40 - 13 - 16) / 2    ; or "LOADING EXMY " (13), the debug lines' other levels
C_DIM  = 12                             ; mid grey
C_TEXT = 15                             ; light grey
C_SEL  = 7                              ; yellow
C_DEBUG = 8                             ; orange: the debug lines' labels
C_BAD  = 10                             ; light red
PIC    = 0                              ; the picture in VRAM (the game clears it)

.segment "LOADADDR"
        .word $0801

.segment "EXEHDR"
        .word @next
        .word 10                        ; 10 SYS 2061
        .byte $9E, "2061", 0
@next:  .word 0

.code
start:  sei
        cld
        ldx #$FF
        txs
        lda #$2F                        ; the port as at power-on
        sta $00
        lda #$37
        sta $01
        VICX_UNLOCK_SEQ                 ; VIC-X off: no layers, sprites, windows or interrupts
        lda #0
        sta VICX_CTRL
        sta VICX_IRQ_EN
        sta VICX_W0_SLOT
        sta VICX_W1_SLOT
        lda #$FF
        sta VICX_IRQ_STAT
        VICX_LOCK_SEQ
        lda #0
        ldx #$18                        ; the SID quiet
:       sta $D400,x
        dex
        bpl :-
        jsr $FDA3                       ; the KERNAL's own: the CIAs, its vectors, the screen
        jsr $FD15
        lda #>SCREEN
        sta $0288
        jsr $FF5B
        cli
        lda #0
        sta $D020
        sta $D021
        sta sel
        sta page
        sta kit_on
        sta jcnt
        sta $C6                         ; no keys waiting
        lda $DC00                       ; the joystick as it is now: not a press
        eor #$FF
        and #$1F
        sta jold
        sta jraw
        lda #1
        sta ep
        sta map
        lda #3                          ; the skill the game had, else 3
        ldx SKILL
        cpx #5
        bcs :+
        lda sk_of,x
:       sta sk
        jsr nb_read
        lda #$80                        ; upper case, and no switching it
        sta $0291
        jsr draw
        jsr picture
        lda page                        ; back from a match on MULTIPLAYER's page: its name
        beq :+                          ; and relay (VICX.ID, VICX.RLY) at once
        jsr hint
:       lda UCI_CMD                     ; no command interface (VICE, MiSTer): the level the REU holds
        cmp #UCI_ID
        beq loop
        ldx #<m_nouci
        ldy #>m_nouci
        lda #C_DIM
        jsr status
        jmp loop

; --- the keys ---------------------------------------------------------------------
go_up:  jmp up                          ; (in reach of loop's branches)
go_dn:  jmp down
loop:   jsr GETIN
        cmp #$91                        ; cursor up
        beq go_up
        cmp #$11                        ; down
        beq go_dn
        cmp #$9D                        ; left
        beq @left
        cmp #$1D                        ; right
        beq @right
        cmp #13                         ; return
        beq @play
        cmp #' '
        beq @play
        cmp #3                          ; RUN/STOP: MULTIPLAYER's page left
        beq @back
        ldx sel                         ; the name's or the group's line: typing
        cpx #L_NAME
        beq :+
        cpx #L_GROUP
        bne @joy
:       jsr type
@joy:   lda $A2                         ; the joystick in port 2, once a frame (the KERNAL's clock),
        cmp jtime                       ; taken once it has held still for JSTILL frames: its
        beq @idle                       ; switches bounce, and each bounce was a press
        sta jtime
        lda $DC00
        eor #$FF
        and #$1F
        cmp jraw
        beq :+
        sta jraw                        ; changed: count again
        lda #0
        sta jcnt
        beq @idle
:       inc jcnt
        lda jcnt
        cmp #JSTILL
        bne @idle
        ldx jraw                        ; still: what is newly pressed
        txa
        eor jold
        stx jold
        and jold
        lsr
        bcs go_up
        lsr
        bcs go_dn
        lsr
        bcs @left
        lsr
        bcs @right
        lsr
        bcs @play
@idle:  jmp loop
@back:  lda page
        beq @idle
        jmp back
@play:  jmp fire
@left:  jmp left
@right: jmp right

up:     ldy page                        ; round, on the page's lines
        ldx sel
        lda sel
        cmp pg_lo,y
        bne :+
        ldx pg_hi,y
        inx
:       dex
        stx sel
        jmp moved
down:   ldy page
        ldx sel
        lda sel
        cmp pg_hi,y
        bne :+
        ldx pg_lo,y
        dex
:       inx
        stx sel
moved:  jsr lines
        jsr hint
        jmp loop
left:   lda #$FF
        bne change
right:  lda #1
change: sta dir
        ldx sel
        cpx #L_SKILL                    ; the skill, 1 to 5, round
        bne :+
        lda sk
        ldy #5
        jsr step
        sta sk
        jmp redraw
:       cpx #L_LEVEL                    ; ROOM's level, round
        bne @dbg
        clc
        adc nlv
        bpl :+
        lda #MP_NLV - 1
:       cmp #MP_NLV
        bcc :+
        lda #0
:       sta nlv
        jmp redraw
@dbg:
.ifndef DUME_RELEASE
        cpx #L_EP
        bne :+
        lda ep
        ldy #4
        jsr step
        sta ep
        jmp redraw
:       cpx #L_MAP
        bne :+
        lda map
        ldy #9
        jsr step
        sta map
        jmp redraw
:       cpx #L_KIT
        bne redraw
        lda kit_on
        eor #1
        sta kit_on
.endif
redraw: jsr lines
        jmp loop

; A (1 to Y) one up or down (dir), round.
step:   sty hi
        clc
        adc dir
        beq @top
        cmp hi
        beq :+
        bcs @one
:       rts
@top:   lda hi
        rts
@one:   lda #1
        rts

; --- playing ----------------------------------------------------------------------
fire:   lda sel                         ; not on SKILL, EPISODE or MAP (a joystick's bounce)
        cmp #L_SKILL
        beq @no
.ifndef DUME_RELEASE
        cmp #L_EP
        beq @no
        cmp #L_MAP
        beq @no
.endif
        cmp #L_MULTI
        beq @in
        cmp #L_BACK
        beq back
        cmp #L_QUICK                    ; QUICK MATCH, or a ROOM line: its level, with the relay
        bcc sp_play
        bne @mp
        jmp quick_play
@mp:    jmp mp_play
@no:    jmp loop
@in:    lda #1                          ; MULTIPLAYER's page, on QUICK MATCH
        ldx #L_QUICK
        bne pg_go
back:   lda #0                          ; the main page, on MULTIPLAYER
        ldx #L_MULTI
pg_go:  sta page
        stx sel
        jsr draw
        jsr hint
        jmp loop
sp_play:
        ldx sk                          ; the skill, as the game has it
        lda skill_of,x
        sta SKILL
        lda ep
        sta pe
        lda map
        sta pm
        lda #0
        sta mp
        lda kit_on                      ; the full kit, as if brought from the level before,
        beq :+                          ; or a new game's
        ldx #8
@kit:   lda kit,x
        sta CARRY,x
        dex
        bpl @kit
        bmi :++
:       sta CARRY
:       lda #0                          ; nothing from a match before (NCARRY, dume.s)
        sta NCARRY
; level pe, map pm (mp: MULTIPLAYER's image)
ld:     lda UCI_CMD
        cmp #UCI_ID
        beq :+
        jmp go
:       lda pe                          ; the image's name: dume-eXmY.reu, dume-mp-eXmY.reu
        ora #'0'                        ; or GO_E1M1
        sta name + 6
        sta mpname + 9
        lda pm
        ora #'0'
        sta name + 8
        sta mpname + 11
        lda pe                          ; tmp: 0 for E1M1 alone
        eor #1
        sta tmp
        lda pm
        eor #1
        ora tmp
        ora mp
        sta tmp
        jsr blank                       ; the picture alone, and what is loading, centred
        ldx #COL_LOAD                   ; below the logo: "LOADING " and 16 blocks for a new
        lda tmp                         ; game, "LOADING EXMY " and 16 for another level
        beq :+
        ldx #COL_LOAD_AT
:       txa
        ldx #ROW_LOAD
        jsr at
        ldy #13 + 16 - 1                ; all of it bright
        lda #C_TEXT
:       sta (cp),y
        dey
        bpl :-
        lda #<m_load
        sta sp
        lda #>m_load
        sta sp + 1
        lda #C_TEXT
        sta col
        jsr puts
        iny
        lda tmp
        beq :+
        lda #$05                        ; E
        sta (ptr),y
        iny
        lda name + 6
        sta (ptr),y                     ; (puts leaves ptr and Y at the text's end)
        iny
        lda #$0D                        ; M
        sta (ptr),y
        iny
        lda name + 8
        sta (ptr),y
        iny
        iny
:       sty dots
        lda mp
        bne @mp
        lda tmp
        bne @other
        lda #<GO_E1M1
        sta fname
        lda #>GO_E1M1
        sta fname + 1
        lda #GO_E1M1_LEN
        bne @len
@other: lda #<name
        sta fname
        lda #>name
        sta fname + 1
        lda #NAME_LEN
        bne @len
@mp:    lda #<mpname
        sta fname
        lda #>mpname
        sta fname + 1
        lda #MPNAME_LEN
@len:   sta flen
        jsr load
        bcc go
        lda mp                          ; a new game: E1M1's image is dume-hd.reu on the
        ora tmp                         ; board's card, dume.reu (the build's name) on a
        bne @fail                       ; MiSTer's: the other name too
        lda fname
        cmp #<e1m1_b
        beq @fail
        lda #<e1m1_b
        sta fname
        lda #>e1m1_b
        sta fname + 1
        lda #E1M1_B_LEN
        sta flen
        jsr load
        bcc go
@fail:  jsr draw                        ; the menu back
        ldx #<m_fail
        ldy #>m_fail
        lda #C_BAD
        jsr status
        jmp loop

; --- its program over this one -----------------------------------------------
; Only if the REU holds a Dume level: its signature, and a program of the
; right size that starts as a BASIC SYS line does.
go:     lda #<sig                       ; the signature and the program's first bytes
        ldx #>sig
        ldy #4
        jsr rd_sig
        lda #<len
        ldx #>len
        ldy #2 + 9
        jsr rd_prg
        ldx #3
:       lda sig,x
        cmp m_dume,x
        bne @bad
        dex
        bpl :-
        lda len                         ; none, or more than it can be
        ora len + 1
        beq @bad
        lda len
        cmp #<(PRG_END - $0801 + 1)
        lda len + 1
        sbc #>(PRG_END - $0801 + 1)
        bcs @bad
        ldx #4
:       lda len + 2 + 4,x               ; SYS 2061
        cmp sys,x
        bne @bad
        dex
        bpl :-
        bmi @go
@bad:   jsr draw
        ldx #<m_bad
        ldy #>m_bad
        lda #C_BAD
        jsr status
        jmp loop
@go:    sei                             ; the picture off: the level's own screen next
        VICX_UNLOCK_SEQ
        lda #0
        sta VICX_CTRL
        VICX_LOCK_SEQ
        ldx #tramp_end - tramp - 1
:       lda tramp,x
        sta TRAMP,x
        dex
        bpl :-
        sei
        lda #<$0801
        sta REU_C64
        lda #>$0801
        sta REU_C64 + 1
        lda #<(PRG_X + 2)
        sta REU_ADDR
        lda #>(PRG_X + 2)
        sta REU_ADDR + 1
        lda #^(PRG_X + 2)
        sta REU_ADDR + 2
        lda len
        sta REU_LEN
        lda len + 1
        sta REU_LEN + 1
        lda #0
        sta REU_CTRL
        jmp TRAMP
tramp:  lda #$91                        ; (runs at TRAMP: the copy lands where this program was)
        sta REU_CMD
        jmp $080D                       ; its start-up, as from SYS 2061
tramp_end:

; From the REU: Y bytes to X:A, from the signature (rd_sig) or the program (rd_prg).
rd_sig: pha
        lda #<SIG_X
        sta REU_ADDR
        lda #>SIG_X
        sta REU_ADDR + 1
        lda #^SIG_X
        bne rd
rd_prg: pha
        lda #<PRG_X
        sta REU_ADDR
        lda #>PRG_X
        sta REU_ADDR + 1
        lda #^PRG_X
rd:     sta REU_ADDR + 2
        pla
        sta REU_C64
        stx REU_C64 + 1
        sty REU_LEN
        lda #0
        sta REU_LEN + 1
        sta REU_CTRL
        lda #$91
        sta REU_CMD
        rts

; --- the image ---------------------------------------------------------------
; Carry clear when it is in the REU.  Tried twice: on the board, a load
; started just after id_load's commands (RETURN at once on QUICK MATCH)
; failed every open with "84"; half a second later the same load works.
load:   lda #2
        sta ltry
@try:   jsr u_idle                      ; abort anything pending
        jsr open
        bcc @load
        ldx #<uci_c_home                ; not here: the home directory
        ldy #>uci_c_home
        lda #2
        jsr uci_send
        jsr uci_run
        jsr open
        bcc @load
        ldx #<c_cd                      ; nor there: the folder the build names
        ldy #>c_cd
        lda #2
        jsr uci_send
        ldx #<GO_DIR
        ldy #>GO_DIR
        lda #GO_DIR_LEN
        jsr uci_send
        jsr uci_run
        jsr open
        bcc @load
        dec ltry                        ; once more, after half a second
        beq @no
        lda $A2
        clc
        adc #30
:       cmp $A2
        bne :-
        jmp @try
@no:    sec
        rts
@load:  lda #0                          ; a megabyte at a time, a block of the bar for each
        sta c_mb + 4
@mb:    ldx #<c_mb
        ldy #>c_mb
        lda #10
        jsr uci_send
        jsr uci_run
        bcs @bad
        ldy dots
        lda #$A0                        ; a block of the bar, as the game's at an exit
        sta (ptr),y
        lda #C_TEXT
        sta (cp),y
        inc dots
        clc
        lda c_mb + 4
        adc #$10
        sta c_mb + 4
        bcc @mb
        jsr close
        clc
        rts
@bad:   jsr close
        sec
        rts
open:   ldx #<uci_c_open
        ldy #>uci_c_open
        lda #3
        jsr uci_send
        ldx fname
        ldy fname + 1
        lda flen
        jsr uci_send
        jmp uci_run
close:  ldx #<uci_c_close
        ldy #>uci_c_close
        lda #2
        jsr uci_send
        jmp uci_run

; --- the screen --------------------------------------------------------------
; The whole menu: the fixed texts, the lines (blank: none of it).
draw:   jsr blank
        jmp texts_draw
blank:  ldx #0                          ; clear, in the dim colour
:       lda #' '
        sta SCREEN,x
        sta SCREEN + $100,x
        sta SCREEN + $200,x
        sta SCREEN + $2E8,x
        lda #C_DIM
        sta COLOUR,x
        sta COLOUR + $100,x
        sta COLOUR + $200,x
        sta COLOUR + $2E8,x
        inx
        bne :-
        rts
texts_draw:
        ldx page                        ; the page's fixed texts: row, column, colour, text
        lda tx_lo,x
        sta tp
        lda tx_hi,x
        sta tp + 1
@txt:   ldy #0
        lda (tp),y
        bmi lines
        tax
        iny
        lda (tp),y
        jsr at
        ldy #2
        lda (tp),y
        sta col
        clc
        lda tp
        adc #3
        sta sp
        lda tp + 1
        adc #0
        sta sp + 1
        jsr puts
        sec                             ; past the text's 0
        tya
        adc sp
        sta tp
        lda sp + 1
        adc #0
        sta tp + 1
        jmp @txt

; The page's lines: the chosen one bright, with a mark, and their values.
lines:  ldy page
        ldx pg_hi,y
@line:  stx t
        lda line_row,x
        tax
        lda #9
        jsr at
        ldx t
        lda #' '
        cpx sel
        bne :+
        lda #'>'
:       ldy #0
        sta (ptr),y
        lda #C_TEXT
        cpx sel
        bne :+
        lda #C_SEL
:       ldy #22
:       sta (cp),y
        dey
        bpl :-
        ldy page
        lda t
        cmp pg_lo,y
        beq @vals
        tax
        dex
        jmp @line
@vals:  lda page
        bne @mpv
        ldx #R_SKILL                    ; the skill's name, padded
        lda #COL_SK
        jsr at
        ldx sk
        lda sk_lo,x
        sta sp
        lda sk_hi,x
        sta sp + 1
        ldy #0
:       lda (sp),y
        beq :+
        and #$3F
        sta (ptr),y
        iny
        bne :-
:       lda #' '
:       cpy #SK_W
        bcs :+
        sta (ptr),y
        iny
        bne :-
:
.ifdef DUME_RELEASE
        rts
.else
        ldx line_row + L_EP             ; the values
        lda #27
        jsr at
        lda ep
        ora #'0'
        ldy #0
        sta (ptr),y
        ldx line_row + L_MAP
        lda #27
        jsr at
        lda map
        ora #'0'
        ldy #0
        sta (ptr),y
        ldx line_row + L_KIT
        lda #26
        jsr at
        ldx #<m_no
        ldy #>m_no
        lda kit_on
        beq :+
        ldx #<m_yes
        ldy #>m_yes
:       stx sp
        sty sp + 1
        lda #$FF                        ; (puts keeps the colours)
        sta col
        jmp puts
.endif
@mpv:   ldx line_row + L_NAME           ; the name and the group, a cursor on the one chosen
        ldy #0
        lda #8
        jsr field
        ldx line_row + L_GROUP
        ldy #8
        lda #4
        jsr field
        ldx line_row + L_LEVEL          ; MULTIPLAYER's level: EXMY
        lda #COL_VAL + 2
        jsr at
        ldy nlv
        lda MP_LV,y
        lsr
        lsr
        lsr
        lsr
        ora #'0'
        ldy #1
        sta (ptr),y
        ldy nlv
        lda MP_LV,y
        and #$0F
        ora #'0'
        ldy #3
        sta (ptr),y
        lda #$05                        ; E
        ldy #0
        sta (ptr),y
        lda #$0D                        ; M
        ldy #2
        sta (ptr),y
        rts

; A text field, at row X, COL_VAL: nf from Y (0 the name, 8 the group), A
; long, its length in nl (Y / 8); a cursor after it when its line is chosen
; and it is not full.
field:  sty fo
        sta fn
        lda #COL_VAL
        jsr at
        ldx fo
        ldy #0
@c:     lda nf,x
        bne :+
        lda #' '
:       and #$3F
        sta (ptr),y
        inx
        iny
        cpy fn
        bne @c
        lda fo                          ; its line: L_NAME + fo / 8
        lsr
        lsr
        lsr
        tax
        clc
        adc #L_NAME
        cmp sel
        bne @r
        ldy nl,x
        cpy fn
        bcs @r
        lda #$A0
        sta (ptr),y
@r:     rts

; The picture: its palette (entries 0-15) and bitmap to VIC-X, layer 0 on
; behind the text screen (the VIC-II's black background transparent; entry
; 0 shows it).
picture:
        sei
        VICX_UNLOCK_SEQ
        VICX_P0_SET VICX_PALETTE, VICX_STEP_1
        ldx #0
:       lda pic,x
        sta VICX_P0_DATA
        inx
        cpx #64
        bne :-
        DMA_DESC 0, VICX_DMA_COPY, VICX_DMA_SRC_C64 | VICX_DMA_DST_VRAM, pic + 64, PIC, 16000, 0, 0, 0, 0, 0, VICX_DMA_NONE
        lda #0
        sta VICX_DMA_CMD
        DMA_WAIT
        LAYER_SET VICX_LAYER0, VICX_LMODE_BITMAP4 | VICX_LMODE_DOUBLE, 0, PIC, 0, 0, 0, 80, 0
        lda #VICX_CTRL_L0 | VICX_CTRL_BGTRANS
        sta VICX_CTRL
        VICX_LOCK_SEQ
        cli
        rts

; ptr to row X, column A on the screen, cp to the same in colour RAM.
at:     clc
        adc row_lo,x
        sta ptr
        sta cp
        lda row_hi,x
        adc #0
        sta ptr + 1
        adc #>(COLOUR - SCREEN)
        sta cp + 1
        rts

; The text at sp to ptr, in screen codes, coloured col (not if $FF); Y its
; length.
puts:   ldy #0
:       lda (sp),y
        beq @end
        and #$3F
        sta (ptr),y
        lda col
        bmi :+
        sta (cp),y
:       iny
        bne :--
@end:   rts

; The text at Y:X on the status row, centred, in colour A.
status: stx sp
        sty sp + 1
        sta col
        ldx #ROW_STATUS
        lda #0
        jsr at
        ldy #39
        lda #' '
:       sta (ptr),y
        dey
        bpl :-
        iny                             ; its length (40 at most)
:       lda (sp),y
        beq :+
        iny
        cpy #40
        bne :-
:       tya
        eor #$FF                        ; (40 - length) / 2
        sec
        adc #40
        lsr
        ldx #ROW_STATUS
        jsr at
        jmp puts

; --- QUICK MATCH and ROOM ----------------------------------------------------
; ROOM's level, once the name and the code are there; QUICK MATCH, once the
; name is: no group (the relay's quick match, its first public lobby with
; room) and the first co-op level, which every quick-match player starts at.
; VICX.ID saved if the name is new, NB made, the image loaded and started as
; any level's.
quick_play:
        lda #1
        .byte $2C                       ; (bit abs: skips the lda #0)
mp_play:
        lda #0
        sta quick
        jsr id_load
        ldx #L_NAME                     ; a name (and a room's code) first: their lines
        lda nl
        beq @need
        lda quick
        bne @go
        ldx #L_GROUP
        lda nl + 1
        bne @go
@need:  stx sel
        jsr lines
        jsr hint
        jmp loop
@go:    jsr id_save
        jsr nb_make
        ldx nlv
        lda quick
        beq @lv
        lda #0                          ; quick match: no group, the first level
        ldx #3
@g0:    sta NB_HELLO + 14,x
        dex
        bpl @g0
        inx
@lv:    lda #0                          ; a new game (START gives every player the pistol)
        sta CARRY
        sta NCARRY
        sta SKILL                       ; at skill 3 on every machine of the match
        lda MP_LV,x
        and #$0F
        sta pm
        lda MP_LV,x
        lsr
        lsr
        lsr
        lsr
        sta pe
        lda #1
        sta mp
        jmp ld

; The group and the level from the NB a match before left (a game quit
; back to here), if there is one.
nb_read:
        lda NB
        cmp #'M'
        bne @r
        lda NB + 1
        cmp #'P'
        bne @r
        lda #1                          ; a match before: MULTIPLAYER's page, on its line
        sta page
        ldx #L_QUICK
        lda NB_HELLO + 14
        beq :+
        ldx #L_MP
:       stx sel
        lda NB_HELLO + 14               ; (none: a quick match; the code typed stays)
        beq @lv
        ldx #3
:       lda NB_HELLO + 14,x
        sta nf + 8,x
        dex
        bpl :-
        ldx #0
:       lda nf + 8,x
        beq :+
        inx
        cpx #4
        bne :-
:       stx nl + 1
@lv:    lda NB_LV
        cmp #MP_NLV
        bcs @r
        sta nlv
@r:     rts

; NB for the level: "MP", HELLO (the name, the group, VICX.ID's token if the
; name is VICX.ID's, no cookie), OPEN_UDP to the relay, the level.
nb_make:
        ldx #5
:       lda m_hello,x                   ; "H", 4, "DUME"
        sta NB_HELLO,x
        dex
        bpl :-
        ldx #11
:       lda nf,x                        ; the name, the group
        sta NB_HELLO + 6,x
        dex
        bpl :-
        ldx #15
        lda #0
:       sta NB_HELLO + 18,x             ; no token, no cookie
        dex
        bpl :-
        ldx #7
:       lda nf,x
        cmp oname,x
        bne @open
        dex
        bpl :-
        ldx #7
:       lda ftok,x
        sta NB_HELLO + 18,x
        dex
        bpl :-
@open:  jsr host_at                     ; length, target, command, port, the host, 0
        sta fn
        clc
        adc #5
        sta NB_OPEN
        lda #NET_T
        sta NB_OPEN + 1
        lda #N_UDP
        sta NB_OPEN + 2
        lda tw
        sta NB_OPEN + 3
        lda tw + 1
        sta NB_OPEN + 4
        ldy #0
:       lda (tp),y
        sta NB_OPEN + 5,y
        iny
        cpy fn
        bne :-
        lda #0
        sta NB_OPEN + 5,y
        lda nlv
        sta NB_LV
        lda #'M'
        sta NB
        lda #'P'
        sta NB + 1
        rts

; The relay: tp at its host, A its length, tw its port (VICX.RLY's, else
; the build's).
host_at:
        lda rhlen
        beq @def
        lda #<rhost
        sta tp
        lda #>rhost
        sta tp + 1
        lda rport
        sta tw
        lda rport + 1
        sta tw + 1
        lda rhlen
        rts
@def:   lda #<RELAY_DEF
        sta tp
        lda #>RELAY_DEF
        sta tp + 1
        lda #<RELAY_DEF_PORT
        sta tw
        lda #>RELAY_DEF_PORT
        sta tw + 1
        lda #RELAY_DEF_LEN
        rts

; The status line for the line chosen: on QUICK MATCH's and ROOM's, what to
; type, or the relay (VICX.ID and VICX.RLY read the first time).
hint:   lda sel
        cmp #L_QUICK
        bcc @plain
        cmp #L_LEVEL + 1
        bcs @plain
        jsr id_load
        lda sel
        ldx #<m_hname
        ldy #>m_hname
        cmp #L_NAME
        beq @st
        ldx #<m_hgroup
        ldy #>m_hgroup
        cmp #L_GROUP
        beq @st
        ldx #5                          ; "RELAY " and its host, 30 at most, centred
:       lda m_relay,x
        sta sbuf,x
        dex
        bpl :-
        jsr host_at
        cmp #30
        bcc :+
        lda #30
:       sta fn
        ldy #0
        ldx #6
@h:     cpy fn
        beq @hd
        lda (tp),y                      ; ASCII: lower case as upper
        cmp #$60
        bcc :+
        and #$1F
:       sta sbuf,x
        iny
        inx
        bne @h
@hd:    lda #0
        sta sbuf,x
        ldx #<sbuf
        ldy #>sbuf
        lda #C_DIM
        jmp status
@plain: ldx #<m_none
        ldy #>m_none
        lda UCI_CMD
        cmp #UCI_ID
        beq @st
        ldx #<m_nouci
        ldy #>m_nouci
@st:    lda #C_DIM
        jmp status

; A key typed on the name's line (A-Z, 0-9, -) or the group's (A-Z, 0-9);
; DEL deletes.  A: the key (0 none).
type:   tay
        beq @r
        ldx #0                          ; fo: its place in nf, fn its size, fi its nl
        stx fi
        lda #8
        sta fn
        lda sel
        cmp #L_NAME
        beq :+
        ldx #8
        lda #4
        sta fn
        inc fi
:       stx fo
        tya
        cmp #$14                        ; DEL
        beq @del
        cmp #'-'
        bne :+
        ldx fi                          ; (in a name only)
        beq @add
        rts
:       cmp #'0'
        bcc @r
        cmp #'9' + 1
        bcc @add
        cmp #'A'
        bcc @r
        cmp #'Z' + 1
        bcs @r
@add:   ldx fi
        ldy nl,x
        cpy fn
        bcs @r                          ; full
        pha
        tya
        clc
        adc fo
        tax
        pla
        sta nf,x
        ldx fi
        inc nl,x
        jmp lines
@del:   ldx fi
        ldy nl,x
        beq @r
        dec nl,x
        dey
        tya
        clc
        adc fo
        tax
        lda #0
        sta nf,x
        jmp lines
@r:     rts

; --- VICX.ID and VICX.RLY, every VIC-X game's ---------------------------------
; Read once, the first time a MULTIPLAYER line is chosen; the folder on
; show (where the levels load from first) put back after.
id_load:
        lda idone
        bne @r
        inc idone
        lda UCI_CMD
        cmp #UCI_ID
        bne @r
        ldx #<m_read
        ldy #>m_read
        lda #C_DIM
        jsr status
        jsr u_idle
        jsr path_get
        lda #C_IDR_LEN
        ldx #<c_idr
        ldy #>c_idr
        jsr f_open
        bcs @rly
        jsr f_read
        lda rlen                        ; (judged by its bytes: a read has no "00")
        cmp #16
        bcc :+
        jsr id_take
:       jsr f_close
@rly:   lda #C_RLR_LEN
        ldx #<c_rlr
        ldy #>c_rlr
        jsr f_open
        bcs @back
        jsr f_read
        jsr rly_parse
        jsr f_close
@back:  jsr path_put
        jmp lines                       ; (VICX.ID's name on its line)
@r:     rts

; VICX.ID's 16 bytes (rbuf): the name (A-Z 0-9 -, then $00s) and its
; token ($00s: a guest's); anything else is not taken.
id_take:
        ldx #0
@c:     lda rbuf,x
        beq @pad
        cmp #'-'
        beq @ok
        cmp #'0'
        bcc @r
        cmp #'9' + 1
        bcc @ok
        cmp #'A'
        bcc @r
        cmp #'Z' + 1
        bcs @r
@ok:    inx
        cpx #8
        bne @c
        stx fn
        beq @tk
@pad:   stx fn
        txa
        beq @r                          ; (no name)
:       lda rbuf,x
        bne @r
        inx
        cpx #8
        bne :-
@tk:    ldx #7
:       lda rbuf,x
        sta nf,x
        sta oname,x
        lda rbuf + 8,x
        sta ftok,x
        ora reg
        sta reg
        dex
        bpl :-
        lda fn
        sta nl
@r:     rts

; A new name saved, as a guest's: not over a registered name's file (a
; name of a profile is changed with its token, in Arena or X-Racer; here
; a new one plays as a guest).
id_save:
        ldx #7
:       lda nf,x
        cmp oname,x
        bne :+
        dex
        bpl :-
        rts                             ; (VICX.ID's)
:       lda reg
        bne @r
        lda UCI_CMD
        cmp #UCI_ID
        bne @r
        jsr path_get
        lda #C_IDR_LEN
        ldx #<c_idw
        ldy #>c_idw
        jsr f_open
        bcs @back
        ldx #7
:       lda nf,x
        sta wbuf + 4,x
        sta oname,x
        dex
        bpl :-
        lda #4 + 16
        ldx #<wbuf
        ldy #>wbuf
        jsr uci_get
        jsr f_close
@back:  jmp path_put
@r:     rts

; The file the open command at Y:X (A long) names, in /SD, else /Usb0,
; else /Usb1, else the home folder: the first that has it (or takes it).
; Carry set: none.
f_open: stx fo_p
        sty fo_p + 1
        sta fo_l
        lda #0
        sta fo_i
@dir:   ldx fo_i
        lda pl_n,x
        ldy pl_h,x
        pha
        lda pl_l,x
        tax
        pla
        jsr uci_get
        bcs @next
        lda fo_l
        ldx fo_p
        ldy fo_p + 1
        jsr uci_get
        bcc @r
@next:  inc fo_i
        lda fo_i
        cmp #4                          ; (carry set at the end)
        bcc @dir
@r:     rts
f_read: lda #4                          ; RLY_MAX bytes at most, into rbuf
        ldx #<c_rd
        ldy #>c_rd
        jmp uci_get
f_close:
        lda #2
        ldx #<uci_c_close
        ldy #>uci_c_close
        jmp uci_get

; The folder on show into opath (GET_PATH), and back (CHANGE_DIR to it);
; a path too long to keep is not put back.
path_get:
        lda #0
        sta olen
        lda #2
        ldx #<c_gp
        ldy #>c_gp
        jsr uci_get
        bcc :+
        lda #2                          ; (once more)
        ldx #<c_gp
        ldy #>c_gp
        jsr uci_get
        bcs @r
:
        ldx rlen
        beq @r
        cpx #RBUF
        bcs @r
        stx olen
        dex
:       lda rbuf,x
        sta opath,x
        dex
        cpx #$FF
        bne :-
@r:     rts
path_put:
        lda olen
        beq @r
        clc
        adc #2
        ldx #<opath_c
        ldy #>opath_c
        jmp uci_get
@r:     rts

; VICX.RLY's line (rbuf, rlen bytes), host[:port], into rhost, rhlen and
; rport: a host of 1-63 characters to ":", a space or the end, a port of
; 1-65535 (none: the build's).  Anything else leaves the build's relay.
rly_parse:
        ldx #0
        lda rlen                        ; (a UTF-8 mark at the start: passed)
        cmp #3
        bcc @sp
        lda rbuf
        cmp #$EF
        bne @sp
        ldx #3
@sp:    cpx rlen                        ; spaces and tabs before it: passed
        bcs @no
        lda rbuf,x
        cmp #' '
        beq :+
        cmp #9
        bne @host
:       inx
        bne @sp
@host:  ldy #0
@hc:    cpx rlen
        bcs @hend
        lda rbuf,x
        cmp #':'
        beq @hend
        cmp #'!'
        bcc @hend
        cmp #$7F
        bcs @no
        cpy #63
        bcs @no
        sta rhost,y
        iny
        inx
        bne @hc
@no:    rts
@hend:  sty fn
        tya
        beq @no
        lda #<RELAY_DEF_PORT
        sta rport
        lda #>RELAY_DEF_PORT
        sta rport + 1
        cpx rlen
        bcs :+
        lda rbuf,x
        cmp #':'
        beq @port
:       jmp @ok
@port:  lda #0                          ; the port: digits, to a space or the end
        sta rport
        sta rport + 1
        ldy #0
@pd:    inx
        cpx rlen
        bcs @pend
        lda rbuf,x
        cmp #'!'
        bcc @pend
        sec
        sbc #'0'
        cmp #10
        bcs @x
        sta dig
        lda rport                       ; rport * 10 + the digit, 65535 at most
        sta tw
        lda rport + 1
        sta tw + 1
        asl rport
        rol rport + 1
        bcs @x
        asl rport
        rol rport + 1
        bcs @x
        lda rport
        adc tw
        sta rport
        lda rport + 1
        adc tw + 1
        sta rport + 1
        bcs @x
        asl rport
        rol rport + 1
        bcs @x
        lda rport
        adc dig
        sta rport
        lda rport + 1
        adc #0
        sta rport + 1
        bcs @x
        iny
        bne @pd
@pend:  tya
        beq @x
        lda rport
        ora rport + 1
        beq @x
@ok:    lda fn
        sta rhlen
@x:     rts

; Anything pending aborted, its error cleared, and the interface idle
; (as X-Racer does: the first command after an abort that is still
; going fails, as GET_PATH did on the board).
u_idle: lda #$0C
        sta UCI_CTRL
        ldx #0
        ldy #0
:       lda UCI_CTRL
        and #$30
        beq :+
        dex
        bne :-
        dey
        bne :-
:       rts

; The command A bytes at Y:X to its end, as uci.inc's uci_exec, but its
; reply kept: rbuf, rlen bytes (RBUF at most, the rest dropped), and its
; reply and status waited for (at 64 MHz the state can say done before
; their bits are up, as the game's u_collect found).  Carry clear for the
; status "00".  uci_run: the command already sent with uci_send (the
; menu's every command goes through it).
uci_get:
        jsr uci_send
uci_run:
        lda #$01                        ; push
        sta UCI_CTRL
        lda #0
        sta rlen
        sta ld_cnt
        sta ld_cnt + 1
        lda #UCI_PATIENCE
        sta uci_t
@wait:  lda UCI_CTRL
        and #$31                        ; busy bit, or state "processing"
        cmp #$10
        beq @tick
        and #$01
        beq @done
@tick:  inc ld_cnt
        bne @wait
        inc ld_cnt + 1
        bne @wait
        dec uci_t
        bne @wait
        lda #$04                        ; timed out: abort
        sta UCI_CTRL
        sec
        rts
@done:  ldx #0                          ; at 64 MHz the state can say done before the
        ldy #16                         ; data and status bits are up: wait for one
@up:    lda UCI_CTRL                    ; (4096 reads at most, as the game's u_collect)
        and #$C0
        bne @got
        dex
        bne @up
        dey
        bne @up
@got:   lda #0
        sta uci_st
        sta uci_st + 1
@rep:   lda UCI_CTRL                    ; the reply
        bpl @st
        lda UCI_RESP
        ldx rlen
        cpx #RBUF
        bcs @rep
        sta rbuf,x
        inc rlen
        bcc @rep
@st:    ldx #0
@s:     lda UCI_CTRL                    ; the status, e.g. "00,OK"
        and #$40
        beq @ack
        lda UCI_STAT
        cpx #2
        bcs @s
        sta uci_st,x
        inx
        bne @s
@ack:   lda UCI_CTRL
        tax
        and #$30                        ; data state: acknowledge it
        beq :+
        lda #$02
        sta UCI_CTRL
:       txa
        and #$08                        ; error bit
        beq :+
        lda #$08
        sta UCI_CTRL
        sec
        rts
:       ldx #0                          ; wait for the acknowledge to land
:       lda UCI_CTRL
        and #$02
        beq :+
        dex
        bne :-
:       lda uci_st
        cmp #'0'
        bne :+
        lda uci_st + 1
        cmp #'0'
        bne :+
        clc
        rts
:       sec
        rts

UCI_PATIENCE = 255                      ; a 16 MB image takes seconds, and after a game the turbo is on
.include "uci.inc"

.rodata
.include "dume_menu.inc"                ; GO_DIR, GO_DIR_LEN, GO_E1M1, GO_E1M1_LEN (build.py)
; the fixed texts: row, column, colour, then the text (a row of $FF ends them)
.macro TEXT row, colour, str                ; centred
        .byte row, (40 - .strlen(str)) / 2, colour, str, 0
.endmacro
texts:  .byte 12, 11, 0, "NEW GAME", 0      ; the main page
        .byte 14, 11, 0, "MULTIPLAYER", 0
.ifndef DUME_RELEASE                    ; (the debug lines, in orange, over the keys' line)
        .byte 19, 11, C_DEBUG, "EPISODE      <     >", 0
        .byte 20, 11, C_DEBUG, "MAP          <     >", 0
        .byte 21, 11, C_DEBUG, "FULL KIT     <     >", 0
.else
        TEXT 21, C_DIM, "UP, DOWN: CHOOSE   LEFT, RIGHT: CHANGE"
.endif
        TEXT 22, C_DIM, "FIRE OR RETURN: PLAY"
        TEXT 24, C_DIM, "FOR THE C64 WITH VIC-X"
        .byte $FF
texts1: .byte 12, 11, 0, "QUICK MATCH", 0   ; MULTIPLAYER's page
        .byte 13, 11, 0, "ROOM", 0
        .byte 14, 13, 0, "NAME", 0
        .byte 15, 13, 0, "CODE", 0
        .byte 16, 13, 0, "LEVEL      <      >", 0
        .byte 18, 11, 0, "BACK", 0
        TEXT 21, C_DIM, "UP, DOWN: CHOOSE   LEFT, RIGHT: CHANGE"
        TEXT 22, C_DIM, "FIRE OR RETURN: PLAY   RUN/STOP: BACK"
        TEXT 24, C_DIM, "FOR THE C64 WITH VIC-X"
        .byte $FF
tx_lo:  .byte <texts, <texts1
tx_hi:  .byte >texts, >texts1
pg_lo:  .byte 0, NMAIN                  ; the pages' first and last lines
pg_hi:  .byte NMAIN - 1, NLINES - 1
line_row: .byte 12, R_SKILL, 14         ; the main page's rows,
.ifndef DUME_RELEASE
        .byte 19, 20, 21
.endif
        .byte 12, 13, 14, 15, 16, 18    ; MULTIPLAYER's
.assert * - line_row = NLINES, error, "a row for every line"
.assert R_SKILL = 13, error, "the skill's row"
sk_of:   .byte 3, 4, 5, 1, 2            ; the game's skill (SKILL) to sk, 1 to 5
skill_of = * - 1                        ; and back, from sk
         .byte 3, 4, 0, 1, 2
sk_lo:   .byte 0, <m_sk1, <m_sk2, <m_sk3, <m_sk4, <m_sk5
sk_hi:   .byte 0, >m_sk1, >m_sk2, >m_sk3, >m_sk4, >m_sk5
m_sk1:   .byte "PLEASE DON'T KILL ME!", 0    ; Freedoom's names
m_sk2:   .byte "WILL THIS HURT?", 0
m_sk3:   .byte "BRING ON THE PAIN.", 0
m_sk4:   .byte "EXTREME CARNAGE.", 0
m_sk5:   .byte "MAYHEM!", 0
pic:    .incbin "dume_title.bin"        ; 16 palette entries, then the bitmap (tools/dume_title.py)
row_lo: .repeat 25, r
        .byte <(SCREEN + 40 * r)
        .endrepeat
row_hi: .repeat 25, r
        .byte >(SCREEN + 40 * r)
        .endrepeat
m_yes:   .byte "YES", 0
m_no:    .byte " NO", 0
m_dume:  .byte "DUME"
sys:     .byte $9E, "2061"
m_load:  .byte "LOADING", 0
m_fail:  .byte "THAT LEVEL'S IMAGE DID NOT LOAD", 0
m_bad:   .byte "THE REU HOLDS NO DUME LEVEL", 0
m_nouci: .byte "NO COMMAND INTERFACE: THE REU'S LEVEL", 0
m_hname: .byte "TYPE YOUR NAME: A-Z, 0-9 AND -", 0
m_hgroup: .byte "ALL PLAYERS TYPE THE SAME ROOM CODE", 0
m_relay: .byte "RELAY ", 0
m_read:  .byte "READING VICX.ID AND VICX.RLY", 0
m_none:  .byte 0
m_hello: .byte "H", 4, "DUME"           ; HELLO, protocol 4, the game
c_idr:   .byte $01, $02, $01, "VICX.ID" ; DOS1, OPEN_FILE: to read
C_IDR_LEN = * - c_idr
c_idw:   .byte $01, $02, $0A, "VICX.ID" ; to write, anew
c_rlr:   .byte $01, $02, $01, "VICX.RLY"
C_RLR_LEN = * - c_rlr
c_rd:    .byte $01, $04, 80, 0          ; READ_DATA, 80 bytes at most
c_gp:    .byte $01, $12                 ; GET_PATH
c_sd:    .byte $01, $11, "/SD"          ; CHANGE_DIR
c_u0:    .byte $01, $11, "/Usb0"
c_u1:    .byte $01, $11, "/Usb1"
pl_l:    .byte <c_sd, <c_u0, <c_u1, <uci_c_home   ; where VICX.ID is, in order
pl_h:    .byte >c_sd, >c_u0, >c_u1, >uci_c_home
pl_n:    .byte 5, 7, 7, 2
kit:     .byte $A5                      ; CARRY_MAGIC, then dume_game.s's pstat:
         .byte 200, 200, 250, 100       ;   health, armour, bullets, shells (the most, with the backpack)
         .byte 0, $9F, 2                ;   no keys; every weapon and the backpack; the shotgun in hand
         .byte 100                      ;   rockets
c_cd:    .byte $01, $11                 ; DOS1, CHANGE_DIR

.data
name:    .byte "dume-e1m1.reu"
e1m1_b:  .byte "dume.reu"               ; E1M1's image as the build names it (GO_E1M1 first)
E1M1_B_LEN = * - e1m1_b
NAME_LEN = * - name
mpname:  .byte "dume-mp-e2m2.reu"       ; MULTIPLAYER's
MPNAME_LEN = * - mpname
nf:      .res 8, 0                      ; the name (ASCII, $00s after it): VICX.ID's or typed
         .byte "COOP"                   ; the group code
nl:      .byte 0, 4                     ; their lengths
nlv:     .byte 0                        ; MULTIPLAYER's level, in MP_LV
idone:   .byte 0                        ; 1: VICX.ID and VICX.RLY read
oname:   .res 8, 0                      ; VICX.ID's name,
ftok:    .res 8, 0                      ; its token
reg:     .byte 0                        ; not 0: a token (a registered name)
rhlen:   .byte 0                        ; VICX.RLY's host's length (0: the build's relay)
olen:    .byte 0                        ; opath's length (0: nothing to put back)
opath_c: .byte $01, $11                 ; CHANGE_DIR to the folder on show:
opath:   .res RBUF
wbuf:    .byte $01, $05, 0, 0           ; WRITE_DATA: VICX.ID's 16 bytes
         .res 16, 0
c_mb:    .byte $01, $21                 ; DOS1, LOAD_REU: to this REU address,
         .dword 0, $100000              ;   a megabyte

.bss
fname:   .res 2
flen:    .res 1
len:     .res 2 + 9                     ; the program's length, then its first bytes
sig:     .res 4
sel:     .res 1                         ; the chosen line
page:    .res 1                         ; 0 the main page, 1 MULTIPLAYER's
ep:      .res 1
map:     .res 1
kit_on:  .res 1
jold:    .res 1                         ; the joystick as last taken
jraw:    .res 1                         ; as last read
jcnt:    .res 1                         ; frames it has read the same since
jtime:   .res 1                         ; the clock at the last read
sk:      .res 1                         ; the skill, 1 to 5
ltry:    .res 1                         ; load's tries left
dir:     .res 1
hi:      .res 1
col:     .res 1
dots:    .res 1
t:       .res 2
tmp:     .res 1
pe:      .res 1                         ; the level played: its episode, map
pm:      .res 1
mp:      .res 1                         ; 1: QUICK MATCH's or ROOM's
quick:   .res 1                         ; 1: QUICK MATCH's
fo:      .res 1                         ; scratch: a field's place, size, which
fn:      .res 1
fi:      .res 1
fo_p:    .res 2                         ; f_open's command, its length, the place tried
fo_l:    .res 1
fo_i:    .res 1
tw:      .res 2
dig:     .res 1
sbuf:    .res 40                        ; the relay's status line, made
rhost:   .res 63                        ; VICX.RLY's host
rport:   .res 2                         ;   and port
rlen:    .res 1                         ; uci_get's reply
rbuf:    .res RBUF
