; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; dume_game.s - the game on top of Dume's renderer (included by dume.s):
; the keyboard, the use key and the map's line specials (doors, lifts, the
; exit switch), the status bar and the end of the level.
;
; The converter (../tools/dume_conv.py, specials()) writes two tables into
; C64 RAM: the movers, sectors whose floor or ceiling travels between its
; height in the WAD ("rest") and another ("act"), and the game lines, each
; a line with what it does and the mover it starts.  The renderer reads
; sector heights from RAM every frame, so moving a sector is writing its
; height.

; keys held (kdown) and newly pressed (kedge)
K_1     = $01
K_F1    = $04
K_3     = $02
K_2     = $08
K_USE   = $10                   ; space
K_CBM   = $20
K_LEFT  = $40                   ; ,
K_RIGHT = $80                   ; .

; game line kinds (dume_conv.py, LN_*)
LN_DOOR = 0
LN_STAY = 1
LN_LIFT = 2
LN_EXIT = 3
LN_TELE = 4                     ; to a place: ln_mv is its number (tp_x, tp_y, tp_a, tp_z)
LN_ONCE = 8
LN_WALK = 16
LN_KEYS = $E0                   ; the keys it needs: blue 32, yellow 64, red 128 (pkeys has the same bits)

; mover states
MS_REST = 0
MS_GO   = 1                     ; to the other end, then wait and come back
MS_WAIT = 2
MS_BACK = 3
MS_HELD = 4                     ; at the other end for good
MS_GOST = 5                     ; to the other end, to stay

HUD_LINE = $0400 + 21 * 40      ; the status bar: a rule, values, weapons, messages
HUD_VAL  = $0400 + 22 * 40
HUD_WPN  = $0400 + 23 * 40
HUD_MSG  = $0400 + 24 * 40
HUD_COL  = $D800 - $0400        ; colour RAM from screen RAM

; --- the keyboard ----------------------------------------------------------------
; Three columns of the matrix a frame.  The joystick in port 2 shares the
; column lines; it can only add columns, so it presses no key by itself.
keys:   lda kdown
        sta kprev
        lda #$7F                        ; column 7: 1, 2, space, C=
        sta $DC00
        lda $DC01
        eor #$FF
        and #K_1 | K_2 | K_USE | K_CBM
        sta kdown
        lda #$FE                        ; column 0: F1, F3
        sta $DC00
        lda $DC01
        tax
        and #$10
        bne :+
        lda kdown
        ora #K_F1
        sta kdown
:       lda kf3                         ; F3 has a byte of its own: bit 0 down, bit 1 newly
        and #1
        sta t0
        txa
        and #$20
        bne :+
        lda #1
        ldx t0
        bne @f3
        lda #3
        bne @f3
:       lda #0
@f3:    sta kf3
        lda kf5                         ; F5 the same
        and #1
        tax
        lda $DC01
        and #$40
        bne :+
        lda #1
        cpx #0
        bne @f5
        lda #3
        bne @f5
:       lda #0
@f5:    sta kf5
        lda #$FD                        ; column 1: 3
        sta $DC00
        lda $DC01
        lsr
        bcs :+
        lda kdown
        ora #K_3
        sta kdown
:       lda #$DF                        ; column 5: . and ,
        sta $DC00
        lda $DC01
        eor #$FF
        sta t0
        and #$80
        beq :+
        lda kdown
        ora #K_LEFT
        sta kdown
:       lda t0
        and #$10
        beq :+
        lda kdown
        ora #K_RIGHT
        sta kdown
:       lda t0                          ; the test keys: + and - (column 5), X (column 2)
        and #$09
        sta t1
        lda #$FB
        sta $DC00
        lda $DC01
        bmi :+
        lda t1
        ora #$80
        sta t1
:       lda ktest
        eor #$FF
        and t1
        sta ktedge
        lda t1
        sta ktest
        lda #$FF                        ; no column: the joystick reads clean
        sta $DC00
        lda kprev
        eor #$FF
        and kdown
        sta kedge
        rts

; --- a new game --------------------------------------------------------------------
game_init:
        ldx #MAP_NMOVERS - 1
        lda #MS_REST
:       sta mv_st,x
        dex
        bpl :-
        lda #100
        sta health
        lda #0
        sta armour
        sta shells
        sta pkeys
        sta gstate
        sta msgt
        sta gt_fr
        sta gt_sec
        sta gt_min
        sta kdown
        sta wtime
        sta gatk
        sta kf3
        sta kf5
        sta ktest
        sta dcnt
.ifdef DUME_LOW                         ; (builds that stay in low or in high detail: to time
        lda #2                          ; and to look at them; VICE at 1 MHz is always "slow")
        sta detail
        lda #1
.elseif .defined(DUME_HIGH)
        lda #1
        sta detail
        lda #0
.else
        sta detail
.endif
        sta lowd_next
        sta kills
        sta flasht
        sta $D020
        lda #MAP_NMONS                  ; how many monsters there are
        sta nmons
.ifndef DUME_PROF
.ifdef TEST_BOSS
        lda #0                          ; (a test: the boss lines at once)
.else
        lda #BOSS_N
.endif
        sta bossn
.endif
        lda #50
        sta bullets
        lda #3                          ; fist and pistol
        sta wowned
        lda #1
        sta weapon
        lda carry_buf                   ; brought from the level before: health, armour,
        cmp #CARRY_MAGIC                ; ammunition, weapons (not the key)
        bne :++
        ldx #6
:       lda carry_buf + 1,x
        sta health,x
        dex
        bpl :-
:
        ; the status bar
        ldx #39
:       lda #$43                        ; a rule
        sta HUD_LINE,x
        lda #11
        sta HUD_LINE + HUD_COL,x
        lda hud_val,x
        and #$3F
        sta HUD_VAL,x
        lda hud_wpn,x
        and #$3F
        sta HUD_WPN,x
        lda #$20
        sta HUD_MSG,x
        lda #15
        sta HUD_VAL + HUD_COL,x
        lda #7
        sta HUD_MSG + HUD_COL,x
        dex
        bpl :-
        ldx #2
:       lda #10                         ; health red, armour green, ammo yellow
        sta HUD_VAL + HUD_COL + 8,x
        lda #13
        sta HUD_VAL + HUD_COL + 20,x
        lda #7
        sta HUD_VAL + HUD_COL + 30,x
        dex
        bpl :-
        lda #<msg_hint                  ; what nobody guesses
        ldy #>msg_hint
        jsr message
        jmp hud

.ifdef DUME_PROF                        ; (a profiling build is short of room: no texts)
msg_hint: .byte 0
.else
msg_hint: .byte "SPACE OPENS DOORS AND WORKS SWITCHES", 0
.endif
hud_val: .byte " HEALTH      ARMOUR      AMMO     KEY   "
hud_wpn: .byte " 1 FIST   2 PISTOL   3 SHOTGUN          "
WPN_COL = 1                     ; columns of the weapon names: 1, 10, 21
wpn_col: .byte 1, 10, 21
wpn_len: .byte 6, 8, 9

; --- once a frame, after the move ------------------------------------------------------
game_tick:
        clc
        lda gclk
        adc dt
        sta gclk
        lda flasht                      ; the border back to black
        beq :+
        sec
        sbc dt
        bcs @f
        lda #0
@f:     sta flasht
        bne :+
        sta $D020
:       jsr pickups
        jsr weapon_tick
        jsr things_tick
        jsr detail_tick
        ; the clock
        clc
        lda gt_fr
        adc dt
        sta gt_fr
        cmp #60
        bcc :+
        sbc #60
        sta gt_fr
        inc gt_sec
        lda gt_sec
        cmp #60
        bcc :+
        lda #0
        sta gt_sec
        inc gt_min
:       ; weapons by number
        lda kedge
        and #K_1
        beq :+
        ldx #0
        jsr wpn_pick
:       lda kedge
        and #K_2
        beq :+
        ldx #1
        jsr wpn_pick
:       lda kedge
        and #K_3
        beq :+
        ldx #2
        jsr wpn_pick
:       ; lines walked over: the step from (opx, opy) to here
        sec
        lda px
        sbc opx
        sta sgdx
        lda px + 1
        sbc opx + 1
        sta sgdx + 1
        sec
        lda py
        sbc opy
        sta sgdy
        lda py + 1
        sbc opy + 1
        sta sgdy + 1
        lda sgdx
        ora sgdx + 1
        ora sgdy
        ora sgdy + 1
        beq @use
        MOV16 opx, sgx
        MOV16 opy, sgy
        lda #LN_WALK
        jsr lines_hit
@use:   lda kedge
        and #K_USE
        beq @mv
        ; lines within reach in front: 64 units along the view
        MOV16 px, sgx
        MOV16 py, sgy
        ldx #0
        lda cosv + 1
        sta sgdx
        bpl :+
        dex
:       stx sgdx + 1
        ldx #0
        lda sinv + 1
        sta sgdy
        bpl :+
        dex
:       stx sgdy + 1
        lda #0
        jsr lines_hit
@mv:
.ifndef DUME_PROF
        lda bossn                       ; the last baron is dead: once, the boss lines
        bne :+
        dec bossn
        jsr boss_go
:
.endif
        jsr movers
        ; the message runs out
        lda msgt
        beq :+
        sec
        sbc dt
        bcs @t
        lda #0
@t:     sta msgt
        bne :+
        ldx #39
        lda #$20
@c:     sta HUD_MSG,x
        dex
        bpl @c
:       jmp hud

; Detail: F1 steps through automatic, high and low.  Automatic goes to low
; only where a view is really heavy: after three frames in a row of 8.5 a
; second or fewer (seven VIC-X frames and more each), and back to high after
; eight in a row of 15 and more (four and fewer): high detail then runs at
; 12 or so, which does not send it back.  (At 12 a second it switched in the
; first room, which looked worse and was fast enough.)
; The + and - keys move the seven (dlow), and the four with it; it starts at
; ten now, low at 6 a second and under and high again at 8.5: the engine has
; got faster since, and low detail is for the heaviest views only.
detail_tick:
        lda ktedge                      ; X: monsters in full detail always, or as the walls
        bpl :+
        lda sprfull
        eor #1
        sta sprfull
        tax
        lda smsg_lo,x
        ldy smsg_hi,x
        jsr message
:       lda ktedge                      ; + and -: the frame rate automatic detail goes low at
        and #$09
        beq @nodl
        ldx dlow
        and #1
        beq @dminus
        cpx #20                         ; +: high detail down to a lower rate
        bcs @dshow
        inx
        bne @dshow
@dminus:
        cpx #4
        bcc @dshow
        dex
@dshow: stx dlow
        stx t0                          ; in frames a second: 60 / dlow
        lda #60
        ldx #0
:       cmp t0
        bcc :+
        sbc t0
        inx
        bne :-
:       txa
        ldx #$30
:       cmp #10
        bcc :+
        sbc #10
        inx
        bne :-
:       ora #$30
        sta rmsg_n + 1
        stx rmsg_n
        lda #<rmsg
        ldy #>rmsg
        jsr message
@nodl:
        lda kf3                         ; F3: the window, narrow or full
        and #2
        beq :+
        lda narrow
        eor #1
        sta narrow
        tax
        lda wmsg_lo,x
        ldy wmsg_hi,x
        jsr message
:       lda kf5                         ; F5: far walls, flat or textured
        and #2
        beq :+
        lda farflat
        eor #1
        sta farflat
        tax
        lda fmsg_lo,x
        ldy fmsg_hi,x
        jsr message
:       lda kedge
        and #K_F1
        beq @auto
        ldx detail
        inx
        cpx #3
        bcc :+
        ldx #0
:       stx detail
        lda #0
        sta dcnt
        lda dmsg_lo,x
        ldy dmsg_hi,x
        jsr message
@auto:  ldx detail
        beq :+
        dex                             ; 1 high, 2 low
        stx lowd_next
        rts
:       lda lowd_next
        bne @low
        lda dt
        cmp dlow
        bcc @reset
        inc dcnt
        lda dcnt
        cmp #3
        bcc @out
        lda #1
        bne @set
@low:   clc                             ; back to high two VIC-X frames under that
        lda dt
        adc #2
        cmp dlow
        bcs @reset
        inc dcnt
        lda dcnt
        cmp #8
        bcc @out
        lda #0
@set:   sta lowd_next
@reset: lda #0
        sta dcnt
@out:   rts

wmsg_lo: .byte <wmsg_full, <wmsg_narrow
wmsg_hi: .byte >wmsg_full, >wmsg_narrow
fmsg_lo: .byte <fmsg_tex, <fmsg_flat
fmsg_hi: .byte >fmsg_tex, >fmsg_flat
.ifdef DUME_PROF
fmsg_tex:
fmsg_flat:
wmsg_full:
wmsg_narrow:
dmsg_auto:
dmsg_high:
dmsg_low: .byte 0
.else
fmsg_tex:    .byte "FAR WALLS: TEXTURED", 0
fmsg_flat:   .byte "FAR WALLS: FLAT", 0
wmsg_full:   .byte "WINDOW: FULL", 0
wmsg_narrow: .byte "WINDOW: NARROW", 0
.endif
smsg_lo: .byte <smsg_wall, <smsg_full
smsg_hi: .byte >smsg_wall, >smsg_full
.ifdef DUME_PROF
smsg_wall:
smsg_full:
rmsg:
rmsg_n:  .byte 0, 0, 0
.else
smsg_wall: .byte "MONSTERS: DETAIL AS THE WALLS", 0
smsg_full: .byte "MONSTERS: FULL DETAIL", 0
rmsg:    .byte "LOW DETAIL UNDER "
rmsg_n:  .byte "00 FRAMES A SECOND", 0
.endif
dmsg_lo: .byte <dmsg_auto, <dmsg_high, <dmsg_low
dmsg_hi: .byte >dmsg_auto, >dmsg_high, >dmsg_low
.ifndef DUME_PROF
dmsg_auto: .byte "DETAIL: AUTOMATIC", 0
dmsg_high: .byte "DETAIL: HIGH", 0
dmsg_low:  .byte "DETAIL: LOW", 0
.endif

; Weapon X (0-2), if owned.
wpn_pick:
        lda bits,x
        and wowned
        beq :+
        stx weapon
:       rts
bits:   .byte 1, 2, 4, 8, 16, 32, 64, 128

; Every game line of the kind in A (LN_WALK, or 0 for use) that the segment
; (sgx, sgy) + (sgdx, sgdy) crosses does what it does.
lines_hit:
        sta lnwant
        ldx #MAP_NMOVERS - 1            ; a mover is started once, however many of its lines are crossed:
        lda #0                          ; a door is thinner than the reach, and its far side's line
:       sta mv_hit,x                    ; would turn it straight back
        dex
        bpl :-
        ldx #MAP_NLINES - 1
@l:     stx lnx
        lda ln_kind,x
        cmp #$FF                        ; done for good
        beq @next
        and #LN_WALK
        cmp lnwant
        bne @next
        jsr ln_cross
        bcc @next
        ldx lnx
        jsr activate
@next:  ldx lnx
        dex
        bpl @l
        rts

; The boss lines (the first BOSS_LINES of every zone, at no place) do what
; they do: the floors tagged 666 go down.
.ifndef DUME_PROF
boss_go:
        ldx #BOSS_LINES
@l:     dex
        bmi @out
        stx lnx
        lda ln_kind,x
        cmp #$FF                        ; (done before)
        beq @l
        ldy ln_mv,x
        lda #0
        sta mv_hit,y
        jsr activate
        ldx lnx
        jmp @l
@out:   rts
.endif

; Game line X does what it does.
activate:
        lda ln_kind,x
        sta t0
        and #LN_KEYS
        beq :+
        and pkeys
        bne :+
        lda #SND_NOWAY
        jsr snd_play
        ldx #0                          ; which key: blue, yellow, red
        lda t0
        and #$C0
        beq @need
        inx
        cmp #$40
        beq @need
        inx
@need:  lda #kp_need - kp_have
        jmp keymsg
:       lda t0
        and #LN_ONCE
        beq :+
        lda #$FF
        sta ln_kind,x
:       lda t0
        and #7
        cmp #LN_EXIT
        bne :+
        lda #SND_SWITCH
        jsr snd_play
        lda #1
        sta gstate
        rts
:       cmp #LN_TELE
        bne :+
        ldy ln_mv,x                     ; a teleporter: to its place, in the zone that is home to it
        lda tp_x,y
        sta px
        lda tp_x + MAP_NTP,y
        sta px + 1
        lda tp_y,y
        sta py
        lda tp_y + MAP_NTP,y
        sta py + 1
        lda tp_a,y
        sta ang + 1
        lda #0
        sta ang
        sta pxf
        sta pyf
        lda tp_z,y
        cmp zcur
        beq @here
        clc
        adc #1
        jsr zone_go
@here:  jsr cell_here
        lda cellv
        cmp #$FF
        beq @tout
        sta vsec
@tout:  lda #0                          ; (the lines are another zone's now: no more of them this frame)
        sta lnx
        lda #4                          ; a blink of the border, as for a pick-up
        sta flasht
        lda #7
        sta $D020
        lda #SND_ITEM
        jmp snd_play
:       ldy ln_mv,x
        ldx mv_hit,y
        bne @out
        tax
        lda #1
        sta mv_hit,y
        txa
        cmp #LN_DOOR
        bne @other
        lda mv_st,y                     ; a door: open it, or turn it round
        cmp #MS_HELD
        bcs @out
        cmp #MS_GO
        beq @back
        cmp #MS_WAIT
        beq @back
        lda #MS_GO
        bne @set
@back:  lda #MS_BACK
        bne @set
@other: cmp #LN_STAY
        beq :+
        lda #MS_GO                      ; a lift
        bne @rest
:       lda #MS_GOST
@rest:  ldx mv_st,y                     ; only from rest
        bne @out
@set:   sta mv_st,y
        lda t0                          ; a door's sound, or a lift's
        and #7
        cmp #LN_DOOR
        beq :+
        lda #SND_LIFT
        .byte $2C
:       lda #SND_DOROPN
        jsr snd_play
@out:   rts

; The message "YOU HAVE THE" (A = 0) or "YOU NEED THE" (A = kp_need - kp_have) and key X's name.
keymsg: stx t2
        tay
        ldx #0
:       lda kp_have,y
        beq :+
        and #$3F
        sta HUD_MSG + 1,x
        iny
        inx
        bne :-
:       ldy t2
        lda kn_at,y
        tay
:       lda kn_blue,y
        beq :+
        and #$3F
        sta HUD_MSG + 1,x
        iny
        inx
        bne :-
:       lda #$20
:       cpx #38
        bcs :+
        sta HUD_MSG + 1,x
        inx
        bne :-
:       lda #200
        sta msgt
        rts
.ifdef DUME_PROF                        ; (a profiling build is short of room: no texts)
kp_have:
kp_need:
kn_blue:
kn_yellow:
kn_red:  .byte 0
kn_at:   .byte 0, 0, 0
.else
kp_have: .byte "YOU HAVE THE ", 0
kp_need: .byte "YOU NEED THE ", 0
kn_at:   .byte 0, kn_yellow - kn_blue, kn_red - kn_blue
kn_blue:   .byte "BLUE KEY", 0
kn_yellow: .byte "YELLOW KEY", 0
kn_red:    .byte "RED KEY", 0
.endif
kbits:   .byte $20, $40, $80
kch:     .byte $02, $19, $12             ; B, Y, R
kcol:    .byte 6, 7, 2

; Show the message at A (low), Y (high) for a few seconds.
message:
        sta t0
        sty t1
        ldy #0
:       lda (t0),y
        beq :+
        and #$3F
        sta HUD_MSG + 1,y
        iny
        bne :-
:       lda #$20
        cpy #38
        bcs :+
        sta HUD_MSG + 1,y
        iny
        bne :-
:       lda #200
        sta msgt
        rts

; Carry set: game line lnx and the segment (sgx, sgy) + (sgdx, sgdy) cross.
ln_cross:
        ldx lnx
        lda ln_x1,x
        sta lax
        lda ln_x1 + MAP_NLINES,x
        sta lax + 1
        lda ln_y1,x
        sta lay
        lda ln_y1 + MAP_NLINES,x
        sta lay + 1
        lda ln_x2,x
        sta lbx
        lda ln_x2 + MAP_NLINES,x
        sta lbx + 1
        lda ln_y2,x
        sta lby
        lda ln_y2 + MAP_NLINES,x
        sta lby + 1
        ; the segment's ends either side of the line
        MOV16 lax, lox
        MOV16 lay, loy
        sec
        lda lbx
        sbc lax
        sta lvx
        lda lbx + 1
        sbc lax + 1
        sta lvx + 1
        sec
        lda lby
        sbc lay
        sta lvy
        lda lby + 1
        sbc lay + 1
        sta lvy + 1
        MOV16 sgx, qx
        MOV16 sgy, qy
        jsr lside
        sta lsa
        clc
        lda sgx
        adc sgdx
        sta qx
        lda sgx + 1
        adc sgdx + 1
        sta qx + 1
        clc
        lda sgy
        adc sgdy
        sta qy
        lda sgy + 1
        adc sgdy + 1
        sta qy + 1
        jsr lside
        cmp lsa
        beq @no
        ; the line's ends either side of the segment
        MOV16 sgx, lox
        MOV16 sgy, loy
        MOV16 sgdx, lvx
        MOV16 sgdy, lvy
        MOV16 lax, qx
        MOV16 lay, qy
        jsr lside
        sta lsa
        MOV16 lbx, qx
        MOV16 lby, qy
        jsr lside
        cmp lsa
        beq @no
        sec
        rts
@no:    clc
        rts

; Which side of the line through (lox, loy) along (lvx, lvy) the point
; (qx, qy) is on: A = 0 if (qy - loy) * lvx < lvy * (qx - lox), else 1.
lside:  MOV16 lvy, ma
        sec
        lda qx
        sbc lox
        sta mb
        lda qx + 1
        sbc lox + 1
        sta mb + 1
        jsr smul16
        ldx #3
:       lda mr,x
        sta tmp32,x
        dex
        bpl :-
        MOV16 lvx, mb
        sec
        lda qy
        sbc loy
        sta ma
        lda qy + 1
        sbc loy + 1
        sta ma + 1
        jsr smul16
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
:       bmi :+
        lda #1
        rts
:       lda #0
        rts

; --- moving sectors -------------------------------------------------------------------
; Each mover on its way goes speed * dt map units towards its end.
movers: ldx #MAP_NMOVERS - 1
@l:     lda mv_st,x
        beq @next
        cmp #MS_HELD
        beq @next
        cmp #MS_WAIT
        bne @move
        sec                             ; waiting at the other end
        lda mv_tm,x
        sbc dt
        sta mv_tm,x
        bcs @next
        lda #MS_BACK
        sta mv_st,x
        bne @next
@move:  stx mvi
        jsr mv_step
        ldx mvi
@next:  dex
        bpl @l
        rts

mv_step:
        ldy mv_sec,x
        lda mv_kind,x
        sta mvk
        ; a door coming down on the viewer goes up again
        bne :+
        lda mv_st,x
        cmp #MS_BACK
        bne :+
        cpy vsec
        bne :+
        lda #MS_GO
        sta mv_st,x
:       ; where to, and where from
        lda mv_st,x
        cmp #MS_BACK
        beq :+
        lda mv_act,x
        sta t2
        lda mv_act + MAP_NMOVERS,x
        sta t3
        jmp @cur
:       lda mv_rest,x
        sta t2
        lda mv_rest + MAP_NMOVERS,x
        sta t3
@cur:   lda mvk
        bne :+
        lda ce_lo,y
        sta t0
        lda ce_hi,y
        sta t1
        jmp @step
:       lda fl_lo,y
        sta t0
        lda fl_hi,y
        sta t1
@step:  lda #0                          ; t4 = speed * dt
        ldy dt
        clc
:       adc mv_speed,x
        dey
        bne :-
        sta t4
        sec                             ; above or below the end?
        lda t0
        sbc t2
        lda t1
        sbc t3
        bvc :+
        eor #$80
:       bmi @up
        sec                             ; down, not past the end
        lda t0
        sbc t4
        sta t0
        bcs :+
        dec t1
:       sec
        lda t2
        sbc t0
        lda t3
        sbc t1
        bvc :+
        eor #$80
:       bmi @put                        ; end < height: still on the way
        bpl @there
@up:    clc
        lda t0
        adc t4
        sta t0
        bcc :+
        inc t1
:       sec
        lda t0
        sbc t2
        lda t1
        sbc t3
        bvc :+
        eor #$80
:       bmi @put
@there: lda t2
        sta t0
        lda t3
        sta t1
        lda mv_st,x                     ; arrived: what next
        cmp #MS_GO
        bne :+
        lda #250                        ; a door waits 4 s, a lift 3
        ldy mvk
        beq @w
        lda #180
@w:     sta mv_tm,x
        lda #MS_WAIT
        bne @st
:       cmp #MS_GOST
        bne :+
        lda #MS_HELD
        bne @st
:       lda #MS_REST
@st:    sta mv_st,x
@put:   ldy mv_sec,x
        lda mvk
        bne :+
        lda t0
        sta ce_lo,y
        lda t1
        sta ce_hi,y
        rts
:       lda t0
        sta fl_lo,y
        lda t1
        sta fl_hi,y
        rts

; --- walls next to a moving sector -------------------------------------------------------
; The texel at the top of the seg's walls (SG_TT0-2), which the converter
; worked out for the heights in the WAD, from the heights now:
;   one-sided   lower unpegged: yoff - (ceiling - floor), else yoff
;   upper       upper unpegged: yoff, else yoff - (ceiling - back ceiling)
;   lower       lower unpegged: yoff + ceiling - back floor, else yoff
; each modulo the texture's height.
dyn_tt: ldx fsec
        ldy #SG_YOFF
        lda (ssp),y
        sta dyo
        lda bsec
        cmp #$FF
        bne @two
        lda dyo
        sta t0
        lda #0
        sta t1
        lda sflags
        and #1
        beq :+
        sec                             ; - (ceiling - floor)
        lda t0
        sbc ce_lo,x
        sta t0
        lda t1
        sbc ce_hi,x
        sta t1
        clc
        lda t0
        adc fl_lo,x
        sta t0
        lda t1
        adc fl_hi,x
        sta t1
:       ldy #SG_TM
        jsr dyn_mod
        ldy #SG_TT0
        sta (ssp),y
        rts
@two:   lda dyo                         ; upper
        sta t0
        lda #0
        sta t1
        lda sflags
        and #2
        bne :+
        ldy bsec
        sec
        lda t0
        sbc ce_lo,x
        sta t0
        lda t1
        sbc ce_hi,x
        sta t1
        clc
        lda t0
        adc ce_lo,y
        sta t0
        lda t1
        adc ce_hi,y
        sta t1
:       ldy #SG_TU
        jsr dyn_mod
        ldy #SG_TT1
        sta (ssp),y
        ldx fsec                        ; lower
        lda dyo
        sta t0
        lda #0
        sta t1
        lda sflags
        and #1
        beq :+
        ldy bsec
        clc
        lda t0
        adc ce_lo,x
        sta t0
        lda t1
        adc ce_hi,x
        sta t1
        sec
        lda t0
        sbc fl_lo,y
        sta t0
        lda t1
        sbc fl_hi,y
        sta t1
:       ldy #SG_TL
        jsr dyn_mod
        ldy #SG_TT2
        sta (ssp),y
        rts

; A = t1:t0 (signed) modulo the height of the seg's texture at field Y.
dyn_mod:
        lda (ssp),y
        beq @out
        tay
        lda tx_H0,y
        sta t2
        lda tx_H1,y
        sta t3
        ora t2
        beq @out
:       lda t1                          ; below 0: add
        bpl :+
        clc
        lda t0
        adc t2
        sta t0
        lda t1
        adc t3
        sta t1
        jmp :-
:       sec                             ; while >= height: subtract
        lda t0
        sbc t2
        tay
        lda t1
        sbc t3
        bcc :+
        sta t1
        sty t0
        bcs :-
:       lda t0
@out:   rts

; --- the weapon in hand ---------------------------------------------------------------------
; --- the status bar -----------------------------------------------------------------------
hud:    lda health
        ldx #8
        jsr put3
        lda armour
        ldx #20
        jsr put3
        ldy weapon                      ; ammo: the weapon's
        lda #$20
        cpy #0
        bne :+
        sta HUD_VAL + 30                ; the fist has none
        sta HUD_VAL + 31
        sta HUD_VAL + 32
        beq @keys
:       lda bullets
        cpy #1
        beq :+
        lda shells
:       ldx #30
        jsr put3
@keys:  ldx #2                          ; the keys: B, Y, R in their colours
@kl:    lda kbits,x
        and pkeys
        beq @kd
        lda kch,x
        ldy kcol,x
        bne @kp
@kd:    lda #$2D
        ldy #11
@kp:    sta HUD_VAL + 37,x
        tya
        sta HUD_VAL + HUD_COL + 37,x
        dex
        bpl @kl
        ; the weapons: in hand yellow, owned white, the others dark
        ldx #2
@w:     lda #11
        sta t0
        lda bits,x
        and wowned
        beq :+
        lda #1
        sta t0
        cpx weapon
        bne :+
        lda #7
        sta t0
:       ldy wpn_col,x
        lda wpn_len,x
        sta t1
        lda t0
:       sta HUD_WPN + HUD_COL,y
        iny
        dec t1
        bne :-
        dex
        bpl @w
        rts

; A as three digits at column X of the values row.
put3:   ldy #$30
:       cmp #100
        bcc :+
        sbc #100
        iny
        bne :-
:       pha
        tya
        sta HUD_VAL,x
        pla
        ldy #$30
:       cmp #10
        bcc :+
        sbc #10
        iny
        bne :-
:       ora #$30
        sta HUD_VAL + 2,x
        tya
        sta HUD_VAL + 1,x
        rts

; --- the end of the level ---------------------------------------------------------------------
; The exit switch: the lists run out, the picture goes, the time comes up;
; fire starts the level again.
level_done:
        jsr dma_drain
        sei
        lda #0
        sta VICX_IRQ_EN
        lda #VICX_CTRL_BGTRANS          ; no layer: the text screen on black
        sta VICX_CTRL
        ldx #0
        lda #$20
:       sta $0400,x
        sta $0500,x
        sta $0600,x
        sta $06E8,x
        inx
        bne :-
        lda #<msg_done
        ldy #>msg_done
        ldx gstate
        cpx #2
        bne :+
        lda #<msg_dead
        ldy #>msg_dead
:       sta t0
        sty t1
        ldy #0
:       lda (t0),y
        beq :+
        and #$3F
        sta $0400 + 9 * 40 + 13,y
        iny
        bne :-
:       ldx #0
:       lda msg_kills,x
        beq :+
        and #$3F
        sta $0400 + 14 * 40 + 13,x
        inx
        bne :-
:       lda kills                       ; (a level may have 100 monsters and more)
        ldx #80
        jsr put2h
        lda #$2F
        sta $0400 + 14 * 40 + 22
        lda nmons
        ldx #84
        jsr put2h
        lda #0
        sta $D020
        ldx #0
:       lda msg_time,x
        beq :+
        and #$3F
        sta $0400 + 12 * 40 + 13,x
        inx
        bne :-
:       ldx #0
:       lda msg_fire,x
        beq :+
        and #$3F
        sta $0400 + 16 * 40 + 13,x
        inx
        bne :-
:       lda gt_min
        ldx #0
        jsr put2
        lda #$3A
        sta $0400 + 12 * 40 + 22
        lda gt_sec
        ldx #3
        jsr put2
:       lda $DC00                       ; fire up, then down
        and #$10
        beq :-
:       lda $DC00
        and #$10
        bne :-
        rts

; A as two digits at column 20 + X of the time's row (X + 80: two rows down);
; at put2h the hundreds before them, if any.
put2h:
.ifndef DUME_PROF                       ; (a profiling build is short of room)
        ldy #$20
        cmp #100
        bcc @lt
        ldy #$30
:       iny
        sbc #100
        cmp #100
        bcs :-
@lt:    pha
        tya
        sta $0400 + 12 * 40 + 19,x
        pla
.endif
put2:   ldy #$30
:       cmp #10
        bcc :+
        sbc #10
        iny
        bne :-
:       ora #$30
        sta $0400 + 12 * 40 + 21,x
        tya
        sta $0400 + 12 * 40 + 20,x
        rts

msg_done: .byte "LEVEL COMPLETE", 0
msg_dead: .byte "YOU DIED", 0
msg_kills: .byte "KILLS", 0
msg_time: .byte "TIME", 0
msg_fire: .byte "PRESS FIRE", 0

.bss
kdown:    .res 1
kprev:    .res 1
kedge:    .res 1
gstate:   .res 1                ; 1: the level is done
pstat:                          ; the counts pickups add to: health, armour, bullets, shells
health:   .res 1
armour:   .res 1
bullets:  .res 1
shells:   .res 1
pkeys:    .res 1                ; the keys held: blue $20, yellow $40, red $80
wowned:   .res 1                ; bit 0 fist, 1 pistol, 2 shotgun
weapon:   .res 1
msgt:     .res 1
detail:   .res 1                ; 0 automatic, 1 high, 2 low
kf3:      .res 1                ; F3: bit 0 held, bit 1 newly pressed
kf5:      .res 1                ; F5 the same
dlow:     .res 1                ; automatic detail: low at this many VIC-X frames a frame (+ and -)
ktest:    .res 1                ; the test keys held: 1 +, 8 -, $80 X
ktedge:   .res 1                ; and newly pressed
dcnt:     .res 1                ; frames in a row that say "change"
gt_fr:    .res 1                ; the clock: frames, seconds, minutes
gt_sec:   .res 1
gt_min:   .res 1
opx:      .res 2                ; where the viewer was before the move
opy:      .res 2
sgx:      .res 2                ; a segment: start and step
sgy:      .res 2
sgdx:     .res 2
sgdy:     .res 2
lax:      .res 2                ; a game line's ends
lay:      .res 2
lbx:      .res 2
lby:      .res 2
lox:      .res 2                ; lside: the line and the point
loy:      .res 2
lvx:      .res 2
lvy:      .res 2
qx:       .res 2
qy:       .res 2
lsa:      .res 1
lnx:      .res 1
lnwant:   .res 1
mvi:      .res 1
mvk:      .res 1
dyo:      .res 1
mv_st:    .res MAP_NMOVERS
mv_tm:    .res MAP_NMOVERS
mv_hit:   .res MAP_NMOVERS      ; started by this use or step already
.code
