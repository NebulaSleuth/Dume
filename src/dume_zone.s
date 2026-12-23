; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; dume_zone.s - Dume's zones and levels (included by dume.s).
;
; A sector is a byte, so Dume holds at most 254 of a map's sectors at a time:
; the converter (../tools/dume_conv.py, with dume_zones.py) cuts a bigger map
; into zones and writes each its own data set in XRAM: a RAM image (the
; tables, and the zone's sectors and textures numbered from 0), the game's
; tables (its movers and game lines), its subsectors and BSP (node and
; subsector numbers count from the zone's base), and its collision grid.
; The zone table (ZT_X) says where, 32 bytes a zone.  Bits 1-7 of a
; sector's flags are 0 where it is home in the zone, else the zone it is home
; in + 1: the viewer stepping there loads that zone (zone_go).  A sector at
; a zone's edge is home in both, so stepping back does not change zones
; again.
;
; What play changes is kept for the whole level in XRAM (LV_X): for each of
; the level's things its place, kind (0 once taken), frame, angle, health,
; state and timer, and whether it has moved; for each mover its state and
; height; for each game line whether it is done for good.  A switch writes
; the zone's part of it back and reads the new zone's: its movers and lines
; by the level numbers the zone lists, its things by going through all of
; the level's: a thing that has not moved is in the zone if the zone's
; table gives its subsector, one that has moved if the grid has its place.
; A mover whose sector the zone does not hold moves a sector of its own
; (MAP_SCRATCH) and is saved at the end it was going to.
;
; The code that does it runs where the piece records are ($7600), which is
; free between frames: the overlay (segment OVL) is loaded behind the program
; after ONCE (up to $7600), kept in XRAM at OVL_X from the start, and fetched when needed.
; Program space is too short for it otherwise.
;
; At the exit the next level's REU image is loaded through the Ultimate's
; command interface, and its program (each image holds its own, at PRG_X:
; the map's addresses and counts are assemble-time constants) copied over
; this one and started, with the player's health, armour, ammunition and
; weapons in CARRY.  Without the command interface (VICE) the level starts
; again.

CARRY       = $02A7             ; what the player brings to the next level: a magic byte, then pstat's 8
                                ; (health, armour, bullets, shells, keys, weapons, weapon, rockets)
CARRY_MAGIC = $A5
SKILL       = $02F2             ; the skill the menu chose, kept from level to level: 0-4 for skills 3,
                                ; (after dume.s's NCARRY block, $02B0-$02F1)
                                ; 4, 5 (the medium things), 1, 2 (the easy things); anything else is 0
NSKILL      = 5
.ifdef NC_SOCK
.assert NC_SOCK < SKILL, error, "SKILL is in dume.s's NCARRY block"
.endif
.assert SKILL < $0300, error, "SKILL is in the KERNAL's vectors"
.import __OVL_LOAD__, __OVL_SIZE__
.import __HICODE_LOAD__, __HICODE_RUN__, __HICODE_SIZE__
.assert __HICODE_SIZE__ > 0 .and __HICODE_SIZE__ < 256, lderror, "HICODE: 1 to 255 bytes (zone_once's copy)"
.if NPL > 1
.import __KCODE_LOAD__, __KCODE_RUN__, __KCODE_SIZE__, __GCODE_LOAD__, __GCODE_RUN__, __GCODE_SIZE__
FILE_END = __GCODE_LOAD__ + __GCODE_SIZE__      ; (the program file's last segment: dume.cfg)
.assert __KCODE_SIZE__ > 0 .and __KCODE_SIZE__ <= 128, lderror, "KCODE: 1 to 128 bytes (zone_once's copy)"
.assert __KCODE_RUN__ >= vc_yl + 64 .and __KCODE_RUN__ + __KCODE_SIZE__ <= $FFFA, lderror, "KCODE: between the vertex cache and the vectors"
.assert __GCODE_SIZE__ > 0 .and __GCODE_SIZE__ <= 128, lderror, "GCODE: 1 to 128 bytes (zone_once's copy)"
.assert __GCODE_RUN__ >= vc_yh + 64 .and __GCODE_RUN__ + __GCODE_SIZE__ <= MAP_RAM0_C64, lderror, "GCODE: between the node cache and the RAM image"
.else
FILE_END = __MATHHW_LOAD__ + __MATHHW_SIZE__
.endif
.ifdef DUME_PROF
.assert __HICODE_RUN__ + __HICODE_SIZE__ <= PROF, lderror, "HICODE runs into the profile"
.else
.assert __HICODE_RUN__ + __HICODE_SIZE__ <= RESULTS, lderror, "HICODE runs into the results"
.endif
.import __MATHHW_LOAD__, __MATHHW_SIZE__
.ifndef DUME_PROF
.assert __MATHHW_SIZE__ <= smul16 - mul16, lderror, "MATHHW is copied over mul16: it must end before smul16"
.assert mul16 - mul8x16 >= 3 .and smul16 - mul16 >= 3, lderror, "no room for the JMPs to MATHHW"
.endif
OVL_LOAD    = __OVL_LOAD__      ; where the overlay lands when the program is loaded: after ONCE (dume.cfg)
OVL_RUN     = PREC              ; where it runs
OVL_ROOM    = $12C0             ; (dume.cfg's OVLMEM: its buffers, SCR, end under the node cache)
; Loaded, the overlay reaches into where it runs ($7600, the records' room):
; nothing is there until zone_once has copied it to XRAM, the first thing
; `once' does.  It must end below the kit loader's buffers.
.assert OVL_LOAD + __OVL_SIZE__ <= LD_IN, lderror, "the overlay loads over the loader's buffers"

ovl_zone  = OVL_RUN             ; A = a zone: save this one's state, load that one
ovl_level = OVL_RUN + 3         ; the level from the start
ovl_next  = OVL_RUN + 6         ; the next level, if there is one to load
ovl_init  = OVL_RUN + 9         ; a new game (dume_level.s)
ovl_done  = OVL_RUN + 12        ; the end screen (dume_level.s)
ovl_keys  = OVL_RUN + 15        ; the detail keys (dume_level.s)
ovl_keymsg = OVL_RUN + 18       ; a key's, weapon's or power-up's message (dume_level.s)
ovl_rocket = OVL_RUN + 21       ; the viewer fires a rocket (dume_level.s)
ovl_boom  = OVL_RUN + 24        ; a rocket bursts
ovl_activate = OVL_RUN + 27     ; game line X does what it does
ovl_respawn = OVL_RUN + 30      ; player X back at its start (co-op)
ovl_boss  = OVL_RUN + 33        ; the last boss is dead (not in a profiling build)
ovl_pick  = OVL_RUN + 36        ; touching thing thi (dume_level.s)
ovl_netend = OVL_RUN + 39       ; a match's level end: RESULT, END, the kits (dume.s)
ovl_kits  = OVL_RUN + 42        ; START: the kits from the match before (dume.s)
ovl_quit  = OVL_RUN + 45        ; RUN/STOP in the lobby: quit to the menu? (dume_level.s)

; --- resident ------------------------------------------------------------------
; The viewer is in a sector the zone is not home to: A = the zone to load + 1.
zone_go:
        sec
        sbc #1
        pha
        jsr ovl_fetch
        pla
.ifdef DUME_JOYTEST                     ; (a test build shows the zone, top row)
        pha
        jsr ovl_zone
        pla
        ora #$30
        sta $0400 + 8
        rts
.else
        jmp ovl_zone
.endif

.if NPL > 1
; Zones by agreement (notes/dume-multiplayer.md, stage 7): after a step, the
; zone changes only when every living player is out of this zone's home
; sectors and in the same zone's.  Until then one who goes on stands at the
; edge of what is loaded (a cell of no sector stops a move).  The dead do
; not count: they come back beside the living (rs_here).  Every machine of
; a match sees the same records, so all switch at the same step.
.pushseg
.segment "KCODE"                        ; (under the KERNAL, after the vertex cache: dume.cfg)
zn_agree:
        lda #0
        sta t5
        ldx #NPL - 1
@l:     lda pl_on,x
        beq @n
        ldy pl_ofs,x
        lda pl_rec + F_HEALTH,y
        beq @n
        lda pl_rec + F_VSEC,y
        tay
        lda sec_flags,y                 ; the zone it is home in + 1, 0 for this one
        lsr
        beq @no                         ; one is still here
        ldy t5                          ; (t5: the zone so far + 1)
        beq @s
        cmp t5
        bne @no                         ; two go different ways
@s:     sta t5
@n:     dex
        bpl @l
        lda t5
        beq @no                         ; (nobody alive)
        jsr zone_go
        jmp time_now                    ; (the time the switch took is not played)
@no:    rts
.popseg

; A teleporter into zone A (the working set is the one who used it, at its
; place already): in co-op every other player goes with it, then the zone.
.pushseg
.segment "GCODE"                        ; (below the RAM image, after the node cache: dume.cfg)
tp_all: pha
        ldx cur
        jsr pl_out
        ldy #NPL - 1
@p:     lda pl_on,y
        beq @n
        cpy cur
        beq @n
        tya
        pha
        ldx pl_ofs,y
        ldy #0
:       lda px,y                        ; x, y, the angle (px-ang + 1: in a row)
        sta pl_rec,x
        inx
        iny
        cpy #6
        bne :-
        lda #0                          ; (pxf, pyf)
        sta pl_rec,x
        sta pl_rec + 1,x
        pla
        tay
@n:     dey
        bpl @p
        pla
        clc
        adc #1
        jmp zone_go
.assert ang + 1 = px + 5 .and py = px + 2, error, "tp_all copies px to ang + 1 as a row"
.popseg
.endif

; The overlay, once the lists in the records' room have run out.
ovl_fetch:
        jsr dma_drain
; The overlay from XRAM into the records' room, by the REU.
ovl_get:
        lda #<OVL_RUN
        sta REU_C64
        lda #>OVL_RUN
        sta REU_C64 + 1
        lda #<OVL_X
        sta REU_ADDR
        lda #>OVL_X
        sta REU_ADDR + 1
        lda #^OVL_X
        sta REU_ADDR + 2
        lda #<__OVL_SIZE__
        sta REU_LEN
        lda #>__OVL_SIZE__
        sta REU_LEN + 1
        lda #0
        sta REU_CTRL
        lda #$91                        ; REU to C64
        sta REU_CMD
        rts

.segment "ONCE"
; At the start: the overlay into XRAM before the game's tables cover it,
; and what the level before left, if a program before this one left it.
zone_once:
        ldx #0                          ; HICODE to where it runs, after the variables (dume.cfg)
:       lda __HICODE_LOAD__,x
        sta __HICODE_RUN__,x
        inx
        cpx #<__HICODE_SIZE__
        bne :-
.if NPL > 1
        ldx #<(__KCODE_SIZE__ - 1)      ; KCODE under the KERNAL, GCODE below the RAM image (dume.cfg)
:       lda __KCODE_LOAD__,x
        sta __KCODE_RUN__,x
        dex
        bpl :-
        ldx #<(__GCODE_SIZE__ - 1)
:       lda __GCODE_LOAD__,x
        sta __GCODE_RUN__,x
        dex
        bpl :-
.endif
        ; The VIC-X maths unit, by what it does rather than by CAP_FEAT2 (a
        ; core can have it with CAP_FEAT bit 7 clear): $1234 * $5678, its busy
        ; bit given 256 reads (v1 reads $FF there: busy, never done).  If the
        ; product is right: MATHHW over the table mul16, mul8x16 and smul16 a
        ; JMP into it, and the frame rate reads "FPS*".  (DUME_NOMATH, a test,
        ; and a profiling build, whose smul16 is laid out otherwise: the
        ; tables whatever the machine has.)
.if .not (.defined(DUME_NOMATH) .or .defined(DUME_PROF))
        ldx #0                          ; (low bytes first, A then B)
:       lda @mt_ab,x
        sta MATH_A,x
        inx
        cpx #4
        bne :-
        lda #0
        sta MATH_OP
        tax                             ; (256 reads)
:       bit MATH_OP
        bpl :+
        dex
        bne :-
        beq @nomath
:       ldx #3
:       lda MATH_R,x
        cmp @mt_p,x
        bne @nomath
        dex
        bpl :-
        ldx #0
:       lda __MATHHW_LOAD__,x
        sta mul16,x
        inx
        cpx #<__MATHHW_SIZE__
        bne :-
        ldx #2
:       lda @mt_j,x
        sta smul16,x
        lda @mt_j + 3,x
        sta mul8x16,x
        dex
        bpl :-
        lda #$2A                        ; "*"
        sta fps_label + 3
        jmp @nomath
@mt_ab: .byte $34, $12, $78, $56
@mt_p:  .byte $60, $00, $26, $06        ; $06260060
@mt_j:  .byte $4C, <(mul16 + hw_smul16 - hw_mul16), >(mul16 + hw_smul16 - hw_mul16)
        .byte $4C, <(mul16 + hw_mul8x16 - hw_mul16), >(mul16 + hw_mul8x16 - hw_mul16)
@nomath:
.endif
        lda #<OVL_LOAD
        sta REU_C64
        lda #>OVL_LOAD
        sta REU_C64 + 1
        lda #<OVL_X
        sta REU_ADDR
        lda #>OVL_X
        sta REU_ADDR + 1
        lda #^OVL_X
        sta REU_ADDR + 2
        lda #<__OVL_SIZE__
        sta REU_LEN
        lda #>__OVL_SIZE__
        sta REU_LEN + 1
        lda #0
        sta REU_CTRL
        lda #$90                        ; C64 to REU
        sta REU_CMD
        ldx #8
:       lda CARRY,x
        sta carry_buf,x
        dex
        bpl :-
        lda #0
        sta CARRY
        rts

; --- the overlay ---------------------------------------------------------------------
.segment "OVL"
        jmp zn_switch
        jmp zn_level
        jmp zn_next
        jmp game_init
        jmp level_done
        jmp detail_keys
        jmp keymsg_ovl
        jmp rocket_ovl
        jmp boom_ovl
        jmp activate_ovl
.if NPL > 1
        jmp respawn_ovl
.else
        rts
        .byte 0, 0
.endif
.ifndef DUME_PROF
        jmp boss_ovl
.else
        rts
        .byte 0, 0
.endif
        jmp pick_ovl
.if .defined(DUME_NET) .and .not .defined(DUME_NETTEST)
        jmp netend_ovl
        jmp kits_ovl
        jmp quit_ask
.endif

.include "dume_level.s"
.segment "OVL"

SCR     = OVL_RUN + OVL_ROOM    ; its buffers and variables, in the records' room too
zhdr    = SCR                   ; the zone's entry in the zone table (32)
recb    = SCR + 32              ; a level thing (16)
idb     = SCR + 48              ; the zone's movers' and lines' level numbers (256 + 256)
lidb    = SCR + 560             ; the zone's things' level numbers, low and high (256 + 256)
lnb     = SCR + 1072            ; the level's game lines (256)
mvb     = SCR + 1328            ; the level's movers, 4 bytes each (1024)
ov_k    = SCR + 2352
ov_id   = SCR + 2353            ; (2)
ov_n    = SCR + 2355
ov_z    = SCR + 2356
rx_c    = SCR + 2357            ; rx: C64 address (2), XRAM address (3), length (2)
rx_x    = SCR + 2359
rx_n    = SCR + 2362
CHUNK   = SCR + 32              ; zn_level's buffer (over the others)
CHUNKSZ = 2048
MVLEN   = LV_LN - LV_MV
LNLEN   = LV_LEN - LV_LN
.assert rx_n + 2 <= NCACHE1, error, "the overlay's buffers run into the node cache"
.assert CHUNK + CHUNKSZ <= NCACHE1, error, "the overlay's buffers run into the node cache"
.assert MVLEN <= 1024 && LNLEN <= 256, error, "too many movers or game lines in the level"

.macro RXSET c64, n
        lda #<(c64)
        sta rx_c
        lda #>(c64)
        sta rx_c + 1
        lda #<(n)
        sta rx_n
        lda #>(n)
        sta rx_n + 1
.endmacro
.macro RXX xa
        lda #<(xa)
        sta rx_x
        lda #>(xa)
        sta rx_x + 1
        lda #^(xa)
        sta rx_x + 2
.endmacro

; An REU transfer of rx_n bytes between rx_c and rx_x: A = $91 to C64 RAM,
; $90 to XRAM.  Keeps A and Y.
rx:     ldx rx_c
        stx REU_C64
        ldx rx_c + 1
        stx REU_C64 + 1
        ldx rx_x
        stx REU_ADDR
        ldx rx_x + 1
        stx REU_ADDR + 1
        ldx rx_x + 2
        stx REU_ADDR + 2
        ldx rx_n
        stx REU_LEN
        ldx rx_n + 1
        stx REU_LEN + 1
        ldx #0
        stx REU_CTRL
        sta REU_CMD
        rts
.assert rx >= FILE_END, lderror, "the next level's program is copied over rx while it runs"   ; (zn_next's last copy)

; --- a switch: this zone's state into the level's, then zone A ---------------------
zn_switch:
        sta ov_z
        jsr zn_save
        lda ov_z
.if NPL > 1
        jsr zn_load
; Every player's sector as this zone numbers it (zn_load did the working
; set's): the working set is put back as it was.
zn_fix: lda cur
        pha
        tax
        jsr pl_out
        ldx #NPL - 1
@f:     lda pl_on,x
        beq @n
        jsr pl_in
        jsr cell_here
        lda cellv
        cmp #$FF
        beq :+
        sta vsec
:       ldx cur
        jsr pl_out
        ldx cur
@n:     dex
        bpl @f
        pla
        tax
        jmp pl_in

.else
        jmp zn_load
.endif

; --- the level from the start: its state as it was, the start zone -------------------
zn_level:
        ldx SKILL                       ; the skill's start state: its things' (lv0_hi, lv0_bk)
        cpx #NSKILL
        bcc :+
        ldx #0
:       lda lv0_hi,x
        sta @hi + 1
        lda lv0_bk,x
        sta @bk + 1
        ldx #0
@c:     stx ov_k
        lda #0
        sta t0
        txa                             ; the chunk's offset: X * 2048
        asl
        asl
        asl
        sta t1
        ldy #<CHUNKSZ
        lda #>CHUNKSZ
        cpx #LV_LEN / CHUNKSZ
        bcc :+
        ldy #<(LV_LEN .mod CHUNKSZ)     ; the last
        lda #>(LV_LEN .mod CHUNKSZ)
:       sty rx_n
        sta rx_n + 1
        ora rx_n
        beq @done
        lda #<CHUNK
        sta rx_c
        lda #>CHUNK
        sta rx_c + 1
        clc
        lda #<LV0_X
        adc t0
        sta rx_x
@hi:    lda #>LV0_X                     ; (set above)
        adc t1
        sta rx_x + 1
@bk:    lda #^LV0_X
        adc #0
        sta rx_x + 2
        lda #$91
        jsr rx
        clc
        lda #<LV_X
        adc t0
        sta rx_x
        lda #>LV_X
        adc t1
        sta rx_x + 1
        lda #^LV_X
        adc #0
        sta rx_x + 2
        lda #$90
        jsr rx
        ldx ov_k
        inx
        cpx #LV_LEN / CHUNKSZ + 1
        bcc @c
@done:  lda #0
        sta zthn
.ifdef TEST_Z                           ; (a test build's start zone)
        lda #TEST_Z
.else
        lda #MAP_ZSTART
.endif
        ; fall through

; --- zone A in: its RAM image, its movers', lines' and things' state ----------------
zn_load:
        sta zcur
        jsr zhdr_get
        ldx #2                          ; the RAM image's three parts
:       lda zhdr,x
        sta rx_x,x
        dex
        bpl :-
        RXSET MAP_RAM0_C64, MAP_RAM0_LEN
        lda #$91
        jsr rx
        ldx #2
:       lda zhdr + 3,x
        sta rx_x,x
        dex
        bpl :-
        RXSET MAP_RAM1_C64, MAP_RAM1_LEN
        lda #$91
        jsr rx
        ldx #2
:       lda zhdr + 6,x
        sta rx_x,x
        dex
        bpl :-
        RXSET MAP_RAM2_C64, MAP_RAM2_LEN
        lda #$91
        jsr rx
        lda zhdr + 10                   ; its base, root and grid
        sta zbase
        lda zhdr + 11
        sta zbase + 1
        lda zhdr + 12
        sta zroot
        lda zhdr + 13
        sta zroot + 1
        lda zhdr + 14
        sta zgrid
        lda zhdr + 15
        sta zgrid + 1
        lda zhdr + 16
        sta zgrid + 2
        ldx #127                        ; the node cache empty: node numbers are the zone's own
        lda #$FF
:       sta nc_th,x
        dex
        bpl :-
        ; the movers: state, and height where the zone holds the sector
        jsr ids_get
        lda #$91
        jsr lvml
        ldx #0
@m:     cpx zhdr + 26
        bcs @mp
        jsr mvptr
        ldy #0
        lda (t0),y
        sta mv_st,x
        iny
        lda (t0),y
        sta mv_tm,x
        iny
        lda (t0),y
        sta t2
        iny
        lda (t0),y
        sta t3
        ldy mv_sec,x
        cpy #MAP_SCRATCH
        beq @mn
        lda mv_kind,x
        bne @f
        lda t2
        sta ce_lo,y
        lda t3
        sta ce_hi,y
        jmp @mn
@f:     lda t2
        sta fl_lo,y
        lda t3
        sta fl_hi,y
@mn:    inx
        bne @m
@mp:    cpx #MAP_NMOVERS                ; the rest (padding) at rest
        bcs @l0
        lda #MS_REST
        sta mv_st,x
        inx
        bne @mp
@l0:    ldx #0                          ; the game lines done for good
@l:     cpx zhdr + 27
        bcs @t0
        ldy idb + 256,x
        lda lnb,y
        beq :+
        lda #$FF
        sta ln_kind,x
:       inx
        bne @l
        ; the things: all of the level's that are here, in the order they come
@t0:    jsr things_init                 ; (every bucket empty: no slot holds a thing yet)
        lda #0
        sta ov_n
        sta ov_id
        sta ov_id + 1
@t:     jsr lvrec
        lda #$91
        jsr rx
        lda recb + 4                    ; gone
        bne :+
        jmp @tn
:       lda recb + 10
        bne @tm
        lda ov_id                       ; where it started: its subsector here, from the table
        asl
        sta t0
        lda ov_id + 1
        rol
        sta t1
        clc
        lda zhdr + 23
        adc t0
        sta rx_x
        lda zhdr + 24
        adc t1
        sta rx_x + 1
        lda zhdr + 25
        adc #0
        sta rx_x + 2
        RXSET recb + 14, 2
        lda #$91
        jsr rx
        lda recb + 14
        ora recb + 15
        beq @tn                         ; not in this zone
        jsr th_put
        lda recb + 14
        sta th_ss,y
        lda recb + 15
        sta th_ss + MAP_MAXTH,y
        jsr th_link
        jmp @tk
@tm:    lda recb                        ; moved: where the grid has its place here
        sta nx
        lda recb + 1
        sta nx + 1
        lda recb + 2
        sta ny
        lda recb + 3
        sta ny + 1
        jsr cell_at
        lda cellv
        cmp #$FF
        beq @tn
        jsr th_put
        sty thi
        jsr th_locate
@tk:    ldx ov_n
        lda ov_id
        sta lidb,x
        lda ov_id + 1
        sta lidb + 256,x
        inx
        stx ov_n
        cpx #MAP_NTHINGS
        beq @td                         ; no room for more
@tn:    inc ov_id
        bne :+
        inc ov_id + 1
:       lda ov_id
        cmp #<LV_N
        bne :+
        lda ov_id + 1
        cmp #>LV_N
        beq @td
:       jmp @t
@td:    lda ov_n
        sta zthn
        RXX LIDS_X                      ; their level numbers, for the save
        RXSET lidb, 512
        lda #$90
        jsr rx
        jsr cell_here                   ; the viewer's sector, as this zone numbers it
        lda cellv
        cmp #$FF
        beq :+
        sta vsec
:       rts

; --- the zone's state into the level's -------------------------------------------------
zn_save:
        jsr zhdr_get
        RXX LIDS_X                      ; the things
        RXSET lidb, 512
        lda #$91
        jsr rx
        lda #0
        sta ov_k
@s:     ldx ov_k
        cpx zthn
        bcs @sd
        lda lidb,x
        sta ov_id
        lda lidb + 256,x
        sta ov_id + 1
        jsr lvrec
        lda #$91
        jsr rx
        ldx ov_k
        lda th_x,x                      ; moved?
        cmp recb
        bne @mv
        lda th_x + MAP_MAXTH,x
        cmp recb + 1
        bne @mv
        lda th_y,x
        cmp recb + 2
        bne @mv
        lda th_y + MAP_MAXTH,x
        cmp recb + 3
        beq :+
@mv:    lda #1
        sta recb + 10
:       jsr th_get
        lda #$90
        jsr rx
        inc ov_k
        bne @s
@sd:    ldx #MAP_NTHINGS                ; what the dead dropped: into the level's free drop records
@dr:    stx ov_k
        lda th_kind,x
        cmp #TK_CLIP
        beq :+
        cmp #TK_SHOTGUN
        bne @dn
:       lda #<(LV_N - LV_NDROP)
        sta ov_id
        lda #>(LV_N - LV_NDROP)
        sta ov_id + 1
@df:    jsr lvrec
        lda #$91
        jsr rx
        lda recb + 4
        beq @dp
        inc ov_id
        bne :+
        inc ov_id + 1
:       lda ov_id
        cmp #<LV_N
        bne @df
        lda ov_id + 1
        cmp #>LV_N
        bne @df
        beq @dn                         ; none free: it is lost
@dp:    ldx ov_k
        jsr th_get
        lda #1
        sta recb + 10
        lda #$90
        jsr rx
@dn:    ldx ov_k
        inx
        cpx #MAP_MAXTH
        bne @dr
        ; the movers
        jsr ids_get
        lda #$91
        jsr lvml
        ldx #0
@ms:    cpx zhdr + 26
        bcs @msd
        jsr mvptr
        ldy mv_sec,x
        cpy #MAP_SCRATCH
        beq @mz
        lda mv_kind,x
        bne :+
        lda ce_lo,y
        sta t2
        lda ce_hi,y
        sta t3
        jmp @mw
:       lda fl_lo,y
        sta t2
        lda fl_hi,y
        sta t3
@mw:    lda mv_st,x
        ldy #0
        sta (t0),y
        lda mv_tm,x
        iny
        sta (t0),y
        jmp @mh2
@mz:    lda mv_st,x                     ; not held here: saved at the end it was going to
        cmp #MS_GOST
        beq :+
        cmp #MS_HELD
        beq :+
        lda mv_rest,x
        sta t2
        lda mv_rest + MAP_NMOVERS,x
        sta t3
        lda #MS_REST
        bpl @mh
:       lda mv_act,x
        sta t2
        lda mv_act + MAP_NMOVERS,x
        sta t3
        lda #MS_HELD
@mh:    ldy #0
        sta (t0),y
        tya
        iny
        sta (t0),y
@mh2:   lda t2
        iny
        sta (t0),y
        lda t3
        iny
        sta (t0),y
        inx
        bne @ms
@msd:   ldx #0                          ; the game lines done for good
@ls:    cpx zhdr + 27
        bcs @lsd
        lda ln_kind,x
        cmp #$FF
        bne :+
        ldy idb + 256,x
        sta lnb,y
:       inx
        bne @ls
@lsd:   lda #$90
        ; fall through

; The level's movers and game lines between XRAM and mvb, lnb: A = $91 in, $90 out.
lvml:   tay
.if MVLEN > 0
        RXX LV_X + LV_MV
        RXSET mvb, MVLEN
        tya
        jsr rx
.endif
.if LNLEN > 0
        RXX LV_X + LV_LN
        RXSET lnb, LNLEN
        tya
        jsr rx
.endif
        rts

; t0 = mvb + 4 * the level number of the zone's mover X.  Keeps X.
mvptr:  lda idb,x
        sta t0
        lda #0
        sta t1
        asl t0
        rol t1
        asl t0
        rol t1
        clc
        lda t0
        adc #<mvb
        sta t0
        lda t1
        adc #>mvb
        sta t1
        rts

; The zone's movers' and lines' level numbers into idb.
ids_get:
        ldx #2
:       lda zhdr + 17,x
        sta rx_x,x
        dex
        bpl :-
        RXSET idb, 512
        lda #$91
        jmp rx

; Zone zcur's entry in the zone table into zhdr.
zhdr_get:
        lda zcur
        sta t0
        lda #0
        sta t1
        ldx #5
:       asl t0
        rol t1
        dex
        bne :-
        clc
        lda t0
        adc #<ZT_X
        sta rx_x
        lda t1
        adc #>ZT_X
        sta rx_x + 1
        lda #^ZT_X
        adc #0
        sta rx_x + 2
        RXSET zhdr, 32
        lda #$91
        jmp rx

; Each skill's start state (zn_level), by SKILL: its address's top two
; bytes.  The converter writes one for each set of things (dume_conv.py's
; SKILL_BITS): the medium things' at LV0_X, the easy things' LV0_STEP on.
.assert <LV0_STEP = 0, error, "a skill's start state is not 256-aligned"
LV0_MED  = LV0_X
LV0_EASY = LV0_X + LV0_STEP
lv0_hi: .byte >LV0_MED, >LV0_MED, >LV0_MED, >LV0_EASY, >LV0_EASY
lv0_bk: .byte ^LV0_MED, ^LV0_MED, ^LV0_MED, ^LV0_EASY, ^LV0_EASY

; rx set for level thing ov_id's record and recb.
lvrec:  lda ov_id
        sta t0
        lda ov_id + 1
        sta t1
        lda #0
        sta t2
        ldx #4
:       asl t0
        rol t1
        rol t2
        dex
        bne :-
        clc
        lda t0
        adc #<LV_X
        sta rx_x
        lda t1
        adc #>LV_X
        sta rx_x + 1
        lda t2
        adc #^LV_X
        sta rx_x + 2
        RXSET recb, 16
        rts

; The record in recb into slot ov_n (Y).
th_put: ldy ov_n
        lda recb
        sta th_x,y
        lda recb + 1
        sta th_x + MAP_MAXTH,y
        lda recb + 2
        sta th_y,y
        lda recb + 3
        sta th_y + MAP_MAXTH,y
        lda recb + 4
        sta th_kind,y
        lda recb + 5
        sta th_frame,y
        lda recb + 6
        sta th_ang,y
        lda recb + 7
        sta th_hp,y
        lda recb + 8
        sta th_st,y
        lda recb + 9
        sta th_tm,y
        rts

; Slot X into recb.
th_get: lda th_x,x
        sta recb
        lda th_x + MAP_MAXTH,x
        sta recb + 1
        lda th_y,x
        sta recb + 2
        lda th_y + MAP_MAXTH,x
        sta recb + 3
        lda th_kind,x
        sta recb + 4
        lda th_frame,x
        sta recb + 5
        lda th_ang,x
        sta recb + 6
        lda th_hp,x
        sta recb + 7
        lda th_st,x
        sta recb + 8
        lda th_tm,x
        sta recb + 9
        rts

; --- the next level ------------------------------------------------------------------
; Its REU image through the Ultimate's command interface, then its program
; over this one.  Back (carry clear or set, nothing loaded) where there is no
; command interface or no image.
zn_next:
.if NEXT_LEN > 0
.ifdef DUME_NET
        jsr net_quiet                   ; (the IRQ's relay commands stop)
.endif
        lda UCI_CMD
        cmp #UCI_ID
        beq :+
        jmp @no
:
        lda #CARRY_MAGIC                ; what the player brings: health, armour, ammunition,
        sta CARRY                       ; the weapons (not the key)
        ldx #7
:       lda health,x
        sta CARRY + 1,x
        dex
        bpl :-
        lda #0
        sta CARRY + 1 + (pkeys - health)
        lda #$0C                        ; abort anything pending
        sta UCI_CTRL
        jsr @open
        bcc @load
        ldx #<uci_c_home                ; not here: the home directory
        ldy #>uci_c_home
        lda #2
        jsr uci_send
        jsr uci_exec
        jsr @open
        bcc @load
        ldx #<zn_c_cd                   ; nor there: the folder the build names (NEXT_DIR)
        ldy #>zn_c_cd
        lda #2
        jsr uci_send
        ldx #<next_dir
        ldy #>next_dir
        lda #NEXT_DIR_LEN
        jsr uci_send
        jsr uci_exec
        jsr @open
        bcc @load
        jmp @no
@load:  lda #<zn_loading                ; the image a megabyte at a time (the file reads on from
        ldy #>zn_loading                ; where the last one ended), a block of the bar for each,
        ldx #ZN_BAR_W                   ; the text and the bar centred together
        jsr message_w
        lda #0
        sta zn_c_mb + 4
@mb:    ldx #<zn_c_mb
        ldy #>zn_c_mb
        lda #10
        jsr uci_send
        jsr uci_exec
        bcs @bad
        lda zn_c_mb + 4                 ; megabyte k: REU address k << 20
        lsr
        lsr
        lsr
        lsr
        tax
        lda #$A0
        sta HUD_MSG + ZN_BAR,x
        clc
        lda zn_c_mb + 4
        adc #$10
        sta zn_c_mb + 4
        bcc @mb
        ldx #<uci_c_close
        ldy #>uci_c_close
        lda #2
        jsr uci_send
        jsr uci_exec
        jmp @got
@bad:   lda #<zn_failed                 ; part of another level is in XRAM now: nothing to go on with
        ldy #>zn_failed
        jsr message
:       jmp :-
@got:
        RXX PRG_X                       ; the program's length, then the program from $0801
        RXSET recb, 2
        lda #$91
        jsr rx
        lda recb
        sta rx_n
        lda recb + 1
        sta rx_n + 1
        RXX PRG_X + 2
        lda #<$0801
        sta rx_c
        lda #>$0801
        sta rx_c + 1
        sei
        lda #$37
        sta $01
        lda #$91
        jsr rx
        jmp $080D                       ; its start-up, as from SYS 2061
.assert * >= FILE_END, lderror, "the next level's program is copied over zn_next while it runs"
@open:  ldx #<uci_c_open
        ldy #>uci_c_open
        lda #3
        jsr uci_send
        ldx #<next_reu
        ldy #>next_reu
        lda #NEXT_LEN
        jsr uci_send
        jmp uci_exec
@no:    lda #0
        sta CARRY
.endif
        rts
zn_c_cd: .byte $01, $11                  ; DOS1, CHANGE_DIR
zn_c_mb: .byte $01, $21                  ; DOS1, LOAD_REU: to this REU address,
        .dword 0, $100000               ;   a megabyte
.define ZN_LOADING "LOADING LEVEL"
zn_loading: .byte ZN_LOADING, 0
ZN_BAR_W = 1 + 16                       ; a space, 16 blocks
ZN_BAR   = (40 - .strlen(ZN_LOADING) - ZN_BAR_W) / 2 + .strlen(ZN_LOADING) + 1
zn_failed:  .byte "THE NEXT LEVEL DID NOT LOAD", 0

.code
.bss
zcur:      .res 1               ; the zone loaded
zbase:     .res 2               ; its base in XRAM, bits 8-23 (node and subsector numbers count from it)
zroot:     .res 2               ; its root node
zgrid:     .res 3               ; its collision grid
zthn:      .res 1               ; things it took from the level's
carry_buf: .res 9               ; CARRY, as the program found it
.code
