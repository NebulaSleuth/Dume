; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; dume_spr.s - Dume's sprites (included by dume.s): the map's things and
; the weapon in hand.
;
; A sprite is drawn like a wall: one scaled copy a screen column, from a
; column of its frame in XRAM (pre-shaded, like the textures;
; the scaled copy leaves MAP_TRANS alone, so the frame's shape masks it).
;
; What hides a sprite is every wall nearer than it.  The BSP walk comes to
; subsectors front to back, so when it reaches a thing's subsector the clip
; arrays (ccbuf, fcbuf) hold exactly what the nearer walls have left open in
; each column: the thing's columns are cut to that there and then.  But a
; sprite must be drawn after the walls behind it, and after the sprites
; behind it.  So sprite records are kept apart from the walls' and made
; from the top of their room down (MAXS of them at most): at the end of the
; frame they are scattered into the list after the walls', lowest address
; first, which is the last made, the farthest.  Their room is the RAM under
; the I/O at $D000 (the DMA engine reads C64 RAM there, never the I/O; the
; 6502 switches the I/O out for the few stores of a record).  The weapon
; is made first of all, and so drawn last.
;
; Things are found by subsector: sshead is a 256-entry hash on the low byte
; of the subsector's number, th_next chains the things in a bucket.

; the frame record (dume_conv.py, Sprites)
SF_ADDR = 0
SF_W    = 3
SF_H    = 4
SF_LEFT = 5
SF_TOP  = 6
SF_FLAG = 7                     ; shades | $80 mirrored

; --- the things into their buckets -------------------------------------------------
things_init:
        ldx #0
        lda #$FF
:       sta sshead,x
        inx
        bne :-
        ldy #MAP_MAXTH - 1
@l:     lda th_kind,y
        beq :+
        jsr th_link
:       dey
        cpy #$FF
        bne @l
        rts

; Thing Y into its subsector's bucket / out of it.  Keep Y.
th_link:
        ldx th_ss,y
        lda sshead,x
        sta th_next,y
        tya
        sta sshead,x
        rts

th_unlink:
        sty t0
        ldx th_ss,y
        lda sshead,x
        cmp t0
        bne :+
        lda th_next,y                   ; the first of its bucket
        sta sshead,x
        rts
:       tax                             ; find the one before it
        cpx #$FF
        beq @out
        lda th_next,x
        cmp t0
        bne :-
        lda th_next,y
        sta th_next,x
@out:   rts

; --- the things of the subsector just fetched (nid, ssbuf) ----------------------------
ss_things:
        ldx nid
        ldy sshead,x
        cpy #$FF
        beq @out
@l:     lda th_ss + MAP_MAXTH,y
        cmp nid + 1
        bne @n
        lda th_kind,y
        beq @n
        sty thi
        jsr spr_thing
        ldy thi
@n:     lda th_next,y
        tay
        cpy #$FF
        bne @l
        lda #<(ssbuf + 2)               ; the seg pointer back
        sta ssp
        lda #>(ssbuf + 2)
        sta ssp + 1
@out:   rts

; --- one thing (thi) ----------------------------------------------------------------------
spr_thing:
        ldy thi
        lda th_x,y
        sta spxy
        lda th_x + MAP_MAXTH,y
        sta spxy + 1
        lda th_y,y
        sta spxy + 2
        lda th_y + MAP_MAXTH,y
        sta spxy + 3
        lda #<spxy
        sta ssp
        lda #>spxy
        sta ssp + 1
        ldy #0
        jsr view_vertex
        ; in front, and not on top of the eye: Z >= 24 map units (12.4)
        lda vz + 2
        bmi @gone
        bne @ok
        lda vz + 1
        beq @gone
        cmp #2
        bcs @ok
        lda vz
        bmi @ok
@gone:  rts
@ok:    ldx #vx
        jsr project                     ; t0-t2 = screen x (8.8), lgZ
        lda t0
        sta sp_sx
        lda t1
        sta sp_sx + 1
        lda t2
        sta sp_sx + 2
        jsr scale_z
        stx sp_S
        sta sp_S + 1
        ; the frame: a monster's turns with where it is seen from
        ldy thi
        lda th_frame,y
        sta sp_frame
        ldx lowd                        ; its detail: the walls', or full for a monster (X)
        lda th_kind,y
        cmp #TK_PLAYER                  ; (another player is drawn as a monster is)
        bcc :+
        lda sprfull
        beq :+
        ldx #0
:       stx sp_low
        lda th_kind,y
        cmp #TK_PLAYER
        bcc @fetch
        tax
        lda sp_frame
        cmp #M_ATTACK
        bcs :+
        MOV16 dvx, pdx                  ; the direction the eye sees it in
        MOV16 dvy, pdy
        jsr point_angle
        ldy thi
        sec
        lda pang + 1
        sbc th_ang,y
        clc
        adc #$90
        lsr
        lsr
        lsr
        lsr
        lsr
        clc
        adc sp_frame
        sta sp_frame
        ldx th_kind,y
:
.if .defined(MAP_PLAYERS) .and NPL > 1  ; (a co-op build: the players' blocks in a row, by slot)
        cpx #TK_PLAYER                  ; another player: its slot's colours, the slot the one
        bne @blk                        ; whose thing this is (dume_conv.py, translation)
        ldy #NPL - 1
@ps:    lda pl_on,y
        beq @pn
        lda pl_th,y
        cmp thi
        beq @pf
@pn:    dey
        bpl @ps
        bmi @blk                        ; (none: slot 0's)
@pf:    lda sp_frame                    ; + slot * M_FRAMES (at most 3 * 41 + 40)
:       dey
        bmi :+
        clc
        adc #M_FRAMES
        bne :-                          ; (always)
:       sta sp_frame
.endif
@blk:   lda mon_frh - TK_TROOPER,x      ; its block of records (a number of 16 bits)
        sta t1
        clc
        lda sp_frame
        adc mon_fr - TK_TROOPER,x
        bcc @f1
        inc t1
        bcs @f1                         ; (always)
@fetch: lda #0
        sta t1
        lda sp_frame
@f1:    jsr spr_fetch1
        ; its feet on the subsector's floor: the top's height from the eye
        ldx ssbuf
        stx sp_sec
.ifndef DUME_PROF
        ldy thi                         ; a monster stands on the higher of its point's floor and
        lda th_kind,y                   ; its cell's (the grid it walks by): at a ledge's edge its
        cmp #TK_TROOPER                 ; point can be over the floor below while it is on top
        bcc @floor
        lda th_x,y
        sta nx
        lda th_x + MAP_MAXTH,y
        sta nx + 1
        lda th_y,y
        sta ny
        lda th_y + MAP_MAXTH,y
        sta ny + 1
        jsr cell_at
        ldx cellv
        cpx #$FF
        beq @own
        ldy ssbuf
        lda fl_lo,y                     ; its point's floor below the cell's?
        cmp fl_lo,x
        lda fl_hi,y
        sbc fl_hi,x
        bvc @sign
        eor #$80
@sign:  bmi @floor                      ; (then the cell's: X)
@own:   ldx ssbuf
@floor:
.endif
        lda #0
        sta t1
        lda sfr + SF_TOP                ; 2 * top (signed)
        bpl :+
        dec t1
:       asl
        rol t1
        clc
        adc fl_lo,x
        sta t0
        lda t1
        adc fl_hi,x
        sta t1
        ldy thi                         ; a fireball flies at chest height, and so do a
        lda th_kind,y                   ; cacodemon and a lost soul (they float)
        cmp #TK_BALL
.ifndef DUME_PROF
        beq @up
        cmp #TK_CACO
        beq @up
        cmp #TK_LOST
.endif
        bne :+
@up:    clc
        lda t0
        adc #32
        sta t0
        bcc :+
        inc t1
:       sec
        lda t0
        sbc viewz
        sta sp_relz
        lda t1
        sbc viewz + 1
        sta sp_relz + 1
        jmp spr_world                   ; (what is seen and aimed at is the game's: mon_sees, aim)

; the monsters' first frames (trooper, sergeant, imp, cacodemon, baron, demon,
; spectre, lost soul) and their corpses'
.byte <FR_PLAY                          ; (TK_PLAYER, just before the monsters)
mon_fr:  .byte <FR_POSS, <FR_SPOS, <FR_SPID, <FR_TROO, <FR_HEAD, <FR_BOSS, <FR_CYBR, <FR_SARG, <FR_SARG, <FR_SKUL
.byte >FR_PLAY
mon_frh: .byte >FR_POSS, >FR_SPOS, >FR_SPID, >FR_TROO, >FR_HEAD, >FR_BOSS, >FR_CYBR, >FR_SARG, >FR_SARG, >FR_SKUL
mon_fc:  .byte FR_C_POSS, FR_C_SPOS, FR_C_SPID, FR_C_TROO, FR_C_HEAD, FR_C_BOSS, FR_C_CYBR, FR_C_SARG, FR_C_SARG, FR_C_SKUL

; Frame A's record into sfr; at spr_fetch1, frame t1:A.
spr_fetch:
        ldx #0
        stx t1
spr_fetch1:
        asl
        rol t1
        asl
        rol t1
        asl
        rol t1
        clc
        adc #<SPRTAB_X
        sta REU_ADDR
        lda t1
        adc #>SPRTAB_X
        sta REU_ADDR + 1
        lda #^SPRTAB_X
        adc #0
        sta REU_ADDR + 2
        lda #<sfr
        sta REU_C64
        lda #>sfr
        sta REU_C64 + 1
        lda #8
        sta REU_LEN
        lda #0
        sta REU_LEN + 1
        sta REU_CTRL
        lda #$91
        sta REU_CMD
        rts

; mr (32 bits) >> 4, unsigned / signed
mr_lsr4:
        ldx #4
:       lsr mr + 3
        ror mr + 2
        ror mr + 1
        ror mr
        dex
        bne :-
        rts
mr_asr4:
        ldx #4
:       lda mr + 3
        cmp #$80
        ror mr + 3
        ror mr + 2
        ror mr + 1
        ror mr
        dex
        bne :-
        rts

; sp_base = the frame's pixels in shade A: address + A * columns * rows
spr_shade:
        sta t7
        lda sfr + SF_ADDR
        sta sp_base
        lda sfr + SF_ADDR + 1
        sta sp_base + 1
        lda sfr + SF_ADDR + 2
        sta sp_base + 2
        lda t7
        beq @out
        lda sfr + SF_W
        jsr mset
        ldy sfr + SF_H
        jsr mby                         ; X low, A high
        stx t0
        sta t1
:       clc
        lda sp_base
        adc t0
        sta sp_base
        lda sp_base + 1
        adc t1
        sta sp_base + 1
        bcc :+
        inc sp_base + 2
:       dec t7
        bne :--
@out:   rts

; A sprite in the world: frame record in sfr, screen x sp_sx (8.8), scale
; sp_S (4.12 rows a map unit, under $8000), its top sp_relz map units above
; the eye, in sector sp_sec.
spr_world:
        ; shade: lighttab[light][min(63, S >> 8)], or the only one
        lda #0
        sta t7
        lda sfr + SF_FLAG
        and #$7F
        cmp #2
        bcc @sh
        ldx sp_sec
        lda sec_light,x
        and #$0F                        ; (bits 4-5: the floor's damage)
        ldx #0
        stx t1
        lsr                             ; * 64
        ror t1
        lsr
        ror t1
        clc
        adc #>lighttab
        sta t2
        clc
        lda t1
        adc #<lighttab
        sta t1
        bcc :+
        inc t2
:       ldy sp_S + 1
        cpy #64
        bcc :+
        ldy #63
:       lda (t1),y
        sta t7
@sh:    lda t7
        jsr spr_shade
        ; columns: a pixel of the frame is S / 8192 columns wide (left is halved)
        lda sfr + SF_LEFT               ; left edge = x - left * S / 4096
        sta t7
        bpl :+
        eor #$FF
        clc
        adc #1
:       sta ma
        MOV16 sp_S, mb
        jsr mul8x16
        lda #0
        sta mr + 3
        jsr mr_lsr4                     ; 8.8 columns
        lda t7
        bmi @ladd
        sec
        lda sp_sx
        sbc mr
        sta sp_xl
        lda sp_sx + 1
        sbc mr + 1
        sta sp_xl + 1
        lda sp_sx + 2
        sbc mr + 2
        sta sp_xl + 2
        jmp @wid
@ladd:  clc
        lda sp_sx
        adc mr
        sta sp_xl
        lda sp_sx + 1
        adc mr + 1
        sta sp_xl + 1
        lda sp_sx + 2
        adc mr + 2
        sta sp_xl + 2
@wid:   lda sfr + SF_W                  ; right edge: a pixel is S / 8192 columns
        sta ma
        jsr mul8x16
        lda #0
        sta mr + 3
        jsr mr_lsr4
        lsr mr + 2
        ror mr + 1
        ror mr
        clc
        lda sp_xl
        adc mr
        sta t0
        lda sp_xl + 1
        adc mr + 1
        sta t1
        lda sp_xl + 2
        adc mr + 2
        sta t2
        ; last column: the one before round(right)
        clc
        lda t0
        adc #$80
        lda t1
        adc #0
        sta t1
        lda t2
        adc #0
        sta t2
        bmi @gone                       ; all left of the screen
        lda t1
        bne :+
        lda t2
        beq @gone                       ; round(right) = 0
:       sec
        lda t1
        sbc #1
        sta sp_c2
        lda t2
        sbc #0
        bne @c2max
        lda sp_c2
        cmp #160
        bcc :+
@c2max: lda #159
        sta sp_c2
:       ; first column: round(left), not under 0
        clc
        lda sp_xl
        adc #$80
        lda sp_xl + 1
        adc #0
        sta sp_c1
        lda sp_xl + 2
        adc #0
        bmi @c1min
        bne @gone                       ; right of the screen
        lda sp_c1
        cmp #160
        bcc :+
@gone:  rts
@c1min: lda #0
        sta sp_c1
:       lda sp_c2
        cmp sp_c1
        bcc @gone
        ; du: pixels of the frame a column, 8.8 = 2^21 / S
        MOV16 sp_S, lv
        lda #0
        sta lv + 2
        sta lv + 3
        jsr lg
        sec
        lda #<21504
        sbc lr
        sta ex
        lda #>21504
        sbc lr + 1
        sta ex + 1
        jsr exp
        MOV16 er, sp_du
        lda er + 1                      ; and a row: half of that
        lsr
        sta sp_istep + 1
        lda er
        ror a
        sta sp_istep
        ; u at the first column's centre: (c1 + 0.5 - left) * du
        sec
        lda #$80
        sbc sp_xl
        sta mr
        lda sp_c1
        sbc sp_xl + 1
        sta mr + 1
        lda #0
        sbc sp_xl + 2
        sta mr + 2
        lda #0
        sta mr + 3
        jsr mr_lsr4                     ; 12.4 columns
        MOV16 mr, ma
        MOV16 sp_du, mb
        jsr mul16
        jsr mr_lsr4
        lda mr
        sta sp_u
        lda mr + 1
        sta sp_u + 1
        lda mr + 2
        sta sp_u + 2
        ; rows: top = centre - relz * S / 4096, a pixel S / 4096 rows
        MOV16 sp_relz, ma
        MOV16 sp_S, mb
        jsr smul16
        jsr mr_asr4                     ; 8.8 rows
        sec
        lda #0
        sbc mr
        sta sp_yt
        lda #VIEWC
        sbc mr + 1
        sta sp_yt + 1
        lda #0
        sbc mr + 2
        sta sp_yt + 2
        lda sfr + SF_H
        sta ma
        MOV16 sp_S, mb
        jsr mul8x16
        lda #0
        sta mr + 3
        jsr mr_lsr4                     ; a pixel is S / 4096 rows
        clc
        lda sp_yt
        adc mr
        sta t0
        lda sp_yt + 1
        adc mr + 1
        sta t1
        lda sp_yt + 2
        adc mr + 2
        sta t2
        ; fall through

; The rows: top sp_yt (8.8, 24 bits signed), bottom t0-t2; then the columns.
spr_rows:
        clc                             ; last row: the one before round(bottom)
        lda t0
        adc #$80
        lda t1
        adc #0
        sta t1
        lda t2
        adc #0
        bmi @gone
        bne @r2max
        lda t1
        beq @gone
        sbc #0                          ; (carry clear: - 1)
        cmp #VIEWH
        bcc :+
@r2max: lda #VIEWH - 1
:       sta sp_r2
        clc                             ; first row: round(top), not under 0
        lda sp_yt
        adc #$80
        lda sp_yt + 1
        adc #0
        sta sp_rt
        lda sp_yt + 2
        adc #0
        bmi @rtmin
        bne @gone
        lda sp_rt
        cmp #VIEWH
        bcc :+
@gone:  rts
@rtmin: lda #0
        sta sp_rt
:       lda sp_r2
        cmp sp_rt
        bcc @gone
        ; the frame's row at that row's centre: (rt + 0.5 - top) * istep
        sec
        lda #$80
        sbc sp_yt
        sta mr
        lda sp_rt
        sbc sp_yt + 1
        sta mr + 1
        lda #0
        sbc sp_yt + 2
        sta mr + 2
        lda #0
        sta mr + 3
        jsr mr_lsr4
        MOV16 mr, ma
        MOV16 sp_istep, mb
        jsr mul16
        jsr mr_lsr4
        MOV16 mr, sp_tt
        ; fall through

; The columns sp_c1-sp_c2: the frame's column sp_u (16.8) at the first,
; sp_du more each; rows sp_rt-sp_r2, the frame's row sp_tt (8.8) at sp_rt,
; sp_istep more each; pixels at sp_base.
spr_cols:
        ldx sp_c1
@col:   stx cc
        lda sp_u + 2                    ; past the frame's last column?
        bne @done
        lda sp_u + 1
        cmp sfr + SF_W
        bcs @done
        lda sp_low                      ; low detail: the even columns, two wide
        beq :+
        txa
        lsr
        bcs @next
:       lda sp_u + 1                    ; the frame's column
        bit sfr + SF_FLAG
        bpl :+
        sec                             ; mirrored
        lda sfr + SF_W
        sbc #1
        sbc sp_u + 1
:       sta sp_idx
        lda sp_rt                       ; rows left open by the nearer walls
        cmp ccbuf,x
        bcs :+
        lda ccbuf,x
:       sta py1
        lda fcbuf,x
        sec
        sbc #2
        bcc @next
        cmp sp_r2
        bcc :+
        lda sp_r2
:       sta py2
        cmp py1
        bcc @next
        jsr spr_emit
        bcs @done                       ; no room for more
@next:  clc
        lda sp_u
        adc sp_du
        sta sp_u
        lda sp_u + 1
        adc sp_du + 1
        sta sp_u + 1
        bcc :+
        inc sp_u + 2
:       ldx cc
        cpx sp_c2
        beq @done
        inx
        bne @col
@done:  rts

; One record: column cc, rows py1-py2, the frame's column sp_idx.  Carry
; set: the buffer is full.
spr_emit:
        lda nsp
        cmp #MAXS
        bcc :+
        rts                             ; (carry set)
:       sec
        lda sprp
        sbc #11
        sta sprp
        bcs :+
        dec sprp + 1
:       sec
        lda spsp
        sbc #3
        sta spsp
        bcs :+
        dec spsp + 1
:       inc nsp
        ; the frame's row at py1
        lda sp_tt
        sta t2
        lda sp_tt + 1
        sta t3
        sec
        lda py1
        sbc sp_rt
        beq :+
        sta ma
        MOV16 sp_istep, mb
        jsr mul8x16
        clc
        lda mr
        adc sp_tt
        sta t2
        lda mr + 1
        adc sp_tt + 1
        sta t3
:       lda t3                          ; not past the column's end
        cmp sfr + SF_H
        bcc :+
        ldx sfr + SF_H
        dex
        stx t3
:       ; source: base + column * rows + row
        lda sfr + SF_H
        jsr mset
        ldy sp_idx
        jsr mby
        sta t1
        txa
        clc
        adc t3
        sta t0
        bcc :+
        inc t1
:       dec $01                         ; the record: in the RAM under the I/O
        ldy #0
        clc
        lda t0
        adc sp_base
        sta (sprp),y
        iny
        lda t1
        adc sp_base + 1
        sta (sprp),y
        iny
        lda #0
        adc sp_base + 2
        sta (sprp),y
        iny
        lda #0
        sta (sprp),y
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
        sta (sprp),y
        lda t1
        adc bufb + 1
        iny
        sta (sprp),y
        lda bufb2
        iny
        sta (sprp),y
        lda #0
        iny
        sta (sprp),y
        iny
        clc
        lda sp_low
        adc #1
        sta (sprp),y                    ; width
        iny
        lda #0
        sta (sprp),y
        iny
        sec
        lda py2                         ; height
        sbc py1
        adc #0
        sta (sprp),y
        ldy #0
        lda sp_istep
        sta (spsp),y
        iny
        lda sp_istep + 1
        sta (spsp),y
        iny
        lda t2
        and fracmask
        sta (spsp),y
        inc $01
        clc
        rts

; --- a frame on the screen, not in the world (the weapon) ---------------------------------------
; Frame A as the game's 320x200 screen has it: a pixel of the frame is half
; a column and one row; left edge at column -left, top at row 32 - 2 top + Y
; (left and top are the frame's offsets halved).
spr_screen:
        sty t6
        ldx lowd
        stx sp_low
        jsr spr_fetch
        lda #0
        jsr spr_shade
        lda #0                          ; the first column's centre: a pixel in
        sta sp_u
        sta sp_u + 2
        sta sp_du
        sta sp_istep
        lda #1
        sta sp_u + 1
        sta sp_istep + 1
        lda #2                          ; two pixels a column, one a row
        sta sp_du + 1
        sec                             ; columns from -left
        lda #0
        sbc sfr + SF_LEFT
        bpl :+
        lda #0                          ; (frames that start left of the screen are not used)
:       sta sp_c1
        lda sfr + SF_W                  ; (width + 1) / 2 columns
        clc
        adc #1
        ror a
        clc
        adc sp_c1
        sec
        sbc #1
        cmp #160
        bcc :+
        lda #159
:       sta sp_c2
        sec                             ; top row = 32 - 2 * top + Y
        lda #0
        sbc sfr + SF_TOP
        asl
        clc
        adc #32
        clc
        adc t6
        cmp #VIEWH
        bcs @out
        sta sp_rt
        lda sfr + SF_H                  ; rows: one a pixel
        clc
        adc sp_rt
        bcs @full
        sbc #0                          ; (carry clear: - 1)
        cmp #VIEWH
        bcc :+
@full:  lda #VIEWH - 1
:       sta sp_r2
        lda #$80                        ; half into the first pixel
        sta sp_tt
        lda #0
        sta sp_tt + 1
        jmp spr_cols
@out:   rts

.bss
sshead:   .res 256              ; subsector buckets: the first thing, $FF none
thi:      .res 1                ; the thing being drawn
spxy:     .res 4
sfr:      .res 8                ; its frame record
sp_frame: .res 1
sp_sec:   .res 1
sp_sx:    .res 3
sp_S:     .res 2
sp_relz:  .res 2
sp_base:  .res 3
sp_xl:    .res 3
sp_yt:    .res 3
sp_c1:    .res 1
sp_c2:    .res 1
sp_rt:    .res 1
sp_r2:    .res 1
sp_u:     .res 3
sp_du:    .res 2
sp_tt:    .res 2
sp_istep: .res 2
sp_idx:   .res 1
sp_low:   .res 1                ; 1: this sprite in the even columns, two wide
nsp:      .res 2                ; sprite records this frame
.code
