; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; dume_level.s - the start and the end of a level (included by dume_zone.s,
; in the overlay): run once a level, so they are kept out of program space
; and fetched from XRAM with the zone code (ovl_init, ovl_done).

; --- a new game --------------------------------------------------------------------
game_init:
        ldx #MAP_NMOVERS - 1
        lda #MS_REST
:       sta mv_st,x
        dex
        bpl :-
.ifdef DUME_REPLAY                      ; the random generator's seed: the level's own
        lda #$E1                        ; (a replay test's: always the same; over the relay,
        ldx #$AC                        ; START's)
.else
        lda $D012
        ldx VICX_FRAME
.endif
        ora #1                          ; (never 0)
        sta seed
        stx seed + 1
        lda #100
        sta health
        lda #0
        sta armour
        sta shells
        sta rockets
        sta suit
        sta pkeys
        sta gstate
        sta msgt
        sta gt_fr
        sta gt_sec
        sta gt_min
        sta kdown
        sta wtime
        sta wlate
        sta gatk
        sta gclk
        sta dmgt
        sta kf3
        sta kf5
        sta ktest
        sta dcnt
        sta kills
        sta flasht
        sta $D020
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
.ifdef DUME_NET                         ; a match: skill 3 on every machine (dume_menu.s), and
        sta skf                         ; no room for the others' effects in the overlay
        sta sk2
        lda #MAP_NMONS0
        sta nmons
        lda #BOSS_N0
        sta bossn
        ldx #PK_N - 1                   ; what pick-ups give
:       lda pk_add0,x
        sta pk_add,x
        dex
        bpl :-
.else
        ldx SKILL                       ; the skill: what it changes,
        cpx #NSKILL
        bcc :+
        ldx #0
:       lda skf_sk,x
        sta skf
        lda sk2_sk,x
        sta sk2
.ifdef DUME_RISE
        lda #$2C                        ; game_tick's rsp_op: a bit (no corpse rises),
        bit sk2                         ; an inc at skill 5 (sk2 bit 6)
        bvc :+
        lda #$EE
:       sta rsp_op
.endif
        lda nmons_sk,x                  ; and how many monsters there are
        sta nmons
.ifndef DUME_PROF
.ifdef TEST_BOSS
        lda #0                          ; (a test: the boss lines at once)
.else
        lda bossn_sk,x
.endif
        sta bossn
.endif
        ldx #PK_N - 1                   ; what pick-ups give: twice the ammunition at skills 1, 5
:       lda pk_add0,x
        ldy pk_stat,x
        cpy #2
        bcc @pk
        bit skf
        bpl @pk
        asl
@pk:    sta pk_add,x
        dex
        bpl :-
        ldx #MON_N - 1                  ; the monsters' steps: twice as long at skill 5
:       lda mon_speed0,x
        bit sk2
        bvc @ms
        asl
@ms:    sta mon_speed,x
        dex
        bpl :-
.endif
        lda #50
        sta bullets
        lda #3                          ; fist and pistol
        sta wowned
        lda #1
        sta weapon
.ifdef TEST_KIT                         ; (a test build: every weapon, the launcher in hand)
        lda #$9F
        sta wowned
        lda #4
        sta weapon
        lda #100
        sta rockets
        sta shells
        sta bullets
.endif
        lda carry_buf                   ; brought from the level before: health, armour,
        cmp #CARRY_MAGIC                ; ammunition, weapons (not the key), rockets
        bne :++
        ldx #7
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
.if NPL > 1
        ldx #NPL * RECL - 1             ; the players: the local one alone, in slot 0
        lda #0
:       sta pl_rec,x
        dex
        bpl :-
        ldx #NPL - 1
:       sta pl_on,x
        sta pl_inp,x
        sta pl_th,x
        dex
        bpl :-
        sta me
        sta cur
        sta tgt
        lda #1
        sta pl_on
        sta npl_on
.ifdef DUME_P2TEST                      ; (a test: a second player, its input from a script)
        sta pl_on + 1
        inc npl_on
        ldx #0
        jsr pl_out
        ldx #1
        jsr respawn_ovl
        ldx #0
        jsr pl_in
.ifdef TEST_ME                          ; (a test: slot TEST_ME the local player, set up as net_go
        ldx #TEST_ME                    ; does: every player at its own start, then the local one)
        stx me
        ldx #0
        jsr respawn_ovl
        ldx #1
        jsr respawn_ovl
        ldx me
        jsr pl_in
.endif
.endif
        ldx npl_on                      ; co-op: a match of two or more, even when
        dex                             ; the others have left: a death respawns
        stx coop
.endif
        jmp hud

.if .defined(DUME_PROF) .or .defined(TEST_TEXTLESS)                        ; (a profiling build is short of room: no texts)
msg_hint: .byte 0
.else
msg_hint: .byte "SPACE OPENS DOORS AND WORKS SWITCHES", 0
.endif
hud_val: .byte " HEALTH      ARMOUR      AMMO     KEY   "
hud_wpn: .byte "1FIST 2PISTOL 3SHOTGUN 4CHAINGUN 5ROCKET"   ; (wpn_col, wpn_len)
; by SKILL (skills 3, 4, 5, 1, 2): the things' monsters (the converter's
; sets: 0 medium, 1 easy), bosses, and what else the skill changes
.ifndef DUME_NET
nmons_sk:  .byte MAP_NMONS0, MAP_NMONS0, MAP_NMONS0, MAP_NMONS1, MAP_NMONS1
bossn_sk:  .byte BOSS_N0, BOSS_N0, BOSS_N0, BOSS_N1, BOSS_N1
skf_sk:    .byte 0, $40, $C0, $80, 0  ; skf: bit 7 twice the ammunition (skills 1, 5), 6 attacks twice as often (4, 5)
sk2_sk:    .byte 0, 0, $40, $80, 0    ; sk2: bit 7 half the damage (1), 6 monsters walk twice as fast (5)
.endif
pk_add0:   .byte 1, 1, 10, 25, 10, 50, 4, 20, 8, 100, 200, 0, 100, 0, 0, 20, 2, 1, 5   ; pk_add's, at skills 2-4
.assert * - pk_add0 = PK_N, error, "pk_add0 is not pk_add"
.ifndef DUME_NET
mon_speed0: .byte 1 * STEP_DT, 1 * STEP_DT, 1 * STEP_DT, 1 * STEP_DT, 1 * STEP_DT, 1 * STEP_DT, 1 * STEP_DT, 3 * STEP_DT, 3 * STEP_DT, 3 * STEP_DT   ; and mon_speed
.assert * - mon_speed0 = MON_N, error, "mon_speed0 is not mon_speed"
.endif

; --- the end of the level ---------------------------------------------------------------------
; The exit switch: the lists run out, the picture goes, the time comes up;
; fire starts the level again.
level_done:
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
:       sta t0                          ; centred
        sty t1
        ldy #$FF
:       iny
        lda (t0),y
        bne :-
        tya
        eor #$FF
        sec
        adc #40
        lsr
        tax
        ldy #0
:       lda (t0),y
        beq :+
        and #$3F
        sta $0400 + 9 * 40,x
        inx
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
        sta $0400 + 16 * 40 + (40 - 10) / 2,x   ; (PRESS FIRE, centred)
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
.ifdef DUME_NET
        lda NCARRY                      ; a match goes on: fire, or 5 s (the others load
        and #NC_JOIN                    ; the next level meanwhile)
        cmp #NC_JOIN
        bne @fire
        ldx #0
        ldy #2                          ; 512 times raster line 0 or 256: 256 frames
@t:     lda $DC00
        and #$10
        beq @go
:       lda $D012
        bne :-
:       lda $D012
        beq :-
        dex
        bne @t
        dey
        bne @t
@go:    rts
@fire:
.endif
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

.ifdef DUME_RISE
; Carry clear where A:X (high, low) is within 64 map units of 0.
near:   sta t0
        txa
        clc
        adc #64
        tax
        lda t0
        adc #0
        bne :+
        txa
        asl
        rts
:       sec
        rts

; A monster's health as it rises (dume_conv.py's MONSTERS, in TK order).
mon_hp0: .byte 20, 30, 94, 60, 100, 125, 125, 150, 150, 100
.assert TK_LOST - TK_TROOPER + 1 = 10, error, "mon_hp0: one for each monster"
.endif

msg_done: .byte "LEVEL COMPLETE", 0
msg_dead: .byte "YOU DIED", 0
msg_kills: .byte "KILLS", 0
msg_time: .byte "TIME", 0
msg_fire: .byte "PRESS FIRE", 0
.assert * - msg_fire = 11, error, "PRESS FIRE's column"

; --- the detail keys ---------------------------------------------------------------------------
; X, + and -, F, F3, F5 and F1, when one is pressed (dume_game.s, detail_tick).
detail_keys:
.ifdef DUME_RISE
        lda rsp                         ; skill 5: a 4.3 s round (game_tick) for the corpses
        beq @keys
        lda #0
        sta rsp
        ldy #MAP_MAXTH - 1
@rl:    lda th_kind,y
        cmp #TK_CORPSE
        bne @rn
        lda th_tm,y                     ; its rounds dead, from 7 (mon_tick): about 12 s
        cmp #7 + 3                      ; at the least, as in the original
        bcs @try
        adc #1
        sta th_tm,y
        bcc @rn
@try:   jsr rnd                         ; then one in four a round: about 17 s more on average
        and #3
        bne @rn
        sec                             ; not under the viewer
        lda px
        sbc th_x,y
        tax
        lda px + 1
        sbc th_x + MAP_MAXTH,y
        jsr near
        bcs @rise
        sec
        lda py
        sbc th_y,y
        tax
        lda py + 1
        sbc th_y + MAP_MAXTH,y
        jsr near
        bcc @rn
@rise:  lda th_hp,y                     ; the monster it was (mon_tick), where it fell, asleep
        sta th_kind,y                   ; (the original's rise at the map's spot, which no
        tax                             ; record keeps: the zone's corpses alone rise)
        lda mon_hp0 - TK_TROOPER,x
        sta th_hp,y
        lda #0
        sta th_st,y
        sta th_frame,y
        sta th_tm,y
        cpx #BOSS_TK                    ; a boss: one more left (not once the boss lines have run:
        bne @rn                         ; bossn 255 then, and the kills take it down from there)
        ldx bossn
        inx
        beq @rn
        stx bossn
@rn:    dey
        cpy #$FF                        ; (more than 128 slots)
        bne @rl
@keys:
.endif
        bit ktedge                      ; run/stop: quit to the menu?
        bvc :+
        jmp quit_ask
:       lda ktedge                      ; X: monsters in full detail always, or as the walls
        bpl :+
        lda sprfull
        eor #1
        sta sprfull
        tax
        lda smsg_lo,x
        ldy smsg_hi,x
        jsr message
:       lda ktedge                      ; + and -: the frame rate automatic detail goes low at
        and #$12
        beq @nodl
        ldx dlow
        and #2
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
        lda ktedge                      ; F: the frame rate on the top row, or not
        and #$20
        beq @nof
        ldx #0
        stx fps_on                      ; (the first readout after 16 frames, from now)
        lda showfps
        eor #1
        sta showfps
        bne @nof
        lda #' '
        ldx #7
:       sta CPU_TEXT,x
        dex
        bpl :-
@nof:   lda kf3                         ; F3: the window, narrow or full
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
        beq @out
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
@out:   rts

wmsg_lo: .byte <wmsg_full, <wmsg_narrow
wmsg_hi: .byte >wmsg_full, >wmsg_narrow
fmsg_lo: .byte <fmsg_tex, <fmsg_flat
fmsg_hi: .byte >fmsg_tex, >fmsg_flat
.if .defined(DUME_PROF) .or .defined(TEST_TEXTLESS)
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
.if .defined(DUME_PROF) .or .defined(TEST_TEXTLESS)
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
.if .not (.defined(DUME_PROF) .or .defined(TEST_TEXTLESS))
dmsg_auto: .byte "DETAIL: AUTOMATIC", 0
dmsg_high: .byte "DETAIL: HIGH", 0
dmsg_low:  .byte "DETAIL: LOW", 0
.endif

; --- names (dume_game.s, keymsg) -------------------------------------------------------------
; The message "YOU HAVE THE" (A = 0) or "YOU NEED THE" (A = kp_need - kp_have) and name X
; (kn_at: keys, weapons, power-ups).
keymsg_ovl:
        stx t2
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
:       stx mw
        lda #$20
:       cpx #38
        bcs :+
        sta HUD_MSG + 1,x
        inx
        bne :-
:       ldx mw
        jsr msg_ctr
        lda #200
        sta msgt
        rts
.if .defined(DUME_PROF) .or .defined(TEST_TEXTLESS)                        ; (a profiling build is short of room: no texts)
kp_have:
kp_need:
kn_blue:
kn_yellow:
kn_red:  .byte 0
kn_at:   .res 8, 0
.else
kp_have: .byte "YOU HAVE THE ", 0
kp_need: .byte "YOU NEED THE ", 0
kn_at:   .byte 0, kn_yellow - kn_blue, kn_red - kn_blue, kn_shot - kn_blue, kn_chain - kn_blue
         .byte kn_rl - kn_blue, kn_pack - kn_blue, kn_suit - kn_blue
kn_blue:   .byte "BLUE KEY", 0          ; keys 0-2, weapons 2-4 at 3-5, the backpack, the suit
kn_yellow: .byte "YELLOW KEY", 0
kn_red:    .byte "RED KEY", 0
kn_shot:   .byte "SHOTGUN", 0
kn_chain:  .byte "CHAINGUN", 0
kn_rl:     .byte "ROCKET LAUNCHER", 0
kn_pack:   .byte "BACKPACK", 0
kn_suit:   .byte "RADIATION SUIT", 0
.endif

; --- run/stop ----------------------------------------------------------------------
; The game waits, quiet, and asks.  Y starts the menu, which each level's
; image holds at MENU_X (its length, then its bytes from $0801, as at
; PRG_X): copied over the program from here, the overlay, which it does not
; reach.  N or run/stop again goes on where it was, the time spent waiting
; not played.
quit_ask:
        lda #0
        sta $D418
        lda #<q_ask
        ldy #>q_ask
        jsr message
.ifdef DUME_QUITTEST                    ; (a test build quits at once: VICE has no one at the keys)
        jmp @yes
.endif
        jsr @up                         ; run/stop let go first
@key:   lda #$F7                        ; Y: column 3, row 1
        sta $DC00
        lda $DC01
        and #$02
        beq @yes
        lda #$EF                        ; N: column 4, row 7
        sta $DC00
        lda $DC01
        bpl @no
        lda #$7F                        ; run/stop: column 7, row 7
        sta $DC00
        lda $DC01
        bmi @key
@no:    jsr @up
        lda #$FF
        sta $DC00
        lda #$1F
        sta $D418
        lda #<q_none
        ldy #>q_none
        jsr message
        jmp time_now
@up:    lda #$7F
        sta $DC00
:       lda $DC01
        bpl :-
        rts
@yes:   lda #<recb                      ; its length: none, or too long, and the game goes on
        sta REU_C64
        lda #>recb
        sta REU_C64 + 1
        lda #<MENU_X
        sta REU_ADDR
        lda #>MENU_X
        sta REU_ADDR + 1
        lda #^MENU_X
        sta REU_ADDR + 2
        lda #2
        sta REU_LEN
        lda #0
        sta REU_LEN + 1
        sta REU_CTRL
        lda #$91
        sta REU_CMD
        lda recb
        ora recb + 1
        beq @no
        lda recb
        cmp #<(OVL_RUN - $0801)
        lda recb + 1
        sbc #>(OVL_RUN - $0801)
        bcs @no
.if .defined(DUME_NET) .and .not .defined(DUME_NETTEST)
        jsr net_bye                     ; BYE to the relay, the socket closed, NCARRY cleared
.endif
        lda #0                          ; a new game: no kit carried
        sta CARRY
        sei
        lda #$37
        sta $01
        lda #<$0801
        sta REU_C64
        lda #>$0801
        sta REU_C64 + 1
        lda #<(MENU_X + 2)
        sta REU_ADDR
        lda #>(MENU_X + 2)
        sta REU_ADDR + 1
        lda #^(MENU_X + 2)
        sta REU_ADDR + 2
        lda recb
        sta REU_LEN
        lda recb + 1
        sta REU_LEN + 1
        lda #0
        sta REU_CTRL
        lda #$91
        sta REU_CMD
        jmp $080D                       ; its start-up, as from SYS 2061
q_ask:  .byte "QUIT TO THE MENU?  Y OR N", 0
q_none: .byte 0

; --- the game's rare events (resident stubs: rocket_new, boom, boss_go, activate) ----------
; The viewer fires a rocket: a spare thing at the viewer, 8 units a step
; along the view.
rocket_ovl:
        jsr spare_find                  ; (cosv, sinv: the step's, game_tick)
        bcs @out
        lda px
        sta th_x,x
        lda px + 1
        sta th_x + MAP_MAXTH,x
        lda py
        sta th_y,x
        lda py + 1
        sta th_y + MAP_MAXTH,x
        lda #TK_BALL
        sta th_kind,x
        lda #OWN_VIEWER
        sta th_hp,x
.ifdef DUME_NET
        lda cur                         ; (whose rocket: its kills are that player's)
        sta bown - MAP_NTHINGS,x
.endif
        lda #240
        sta th_tm,x
        lda cosv + 1                    ; (64 units along the view) / 8
        jsr @s8
        sta bvx - MAP_NTHINGS,x
        lda sinv + 1
        jsr @s8
        sta bvy - MAP_NTHINGS,x
        stx thi
        jmp th_locate
@s8:    ldy #3
:       cmp #$80
        ror a
        dey
        bne :-
@out:   rts

; Thing thi bursts: each monster within 128 takes 128 less its distance
; (about), and so does the viewer; not a cyberdemon.
boom_ovl:
        ldy #MAP_NTHINGS - 1
@l:     lda th_kind,y
        cmp #TK_TROOPER
        bcc @n
        cmp #TK_CYBER
        beq @n
        sty bi
        jsr tdelta
        jsr near128
        bcs @n0
        eor #$7F
        jsr mon_hurt
@n0:    ldy bi
@n:     dey
        cpy #$FF
        bne @l
        jsr mon_delta
        lda mdist + 1
        bne @out
        lda mdist
        bmi @out
        eor #$7F
        jmp hurt
@out:   rts

; The last boss is dead: the level ends (E2M8, E3M8), or the boss lines (the
; first BOSS_LINES of every zone, at no place) do what they do: the floors
; tagged 666 go down.
.ifndef DUME_PROF
boss_ovl:
.if BOSS_EXIT
        lda #1
        sta gstate
.endif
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
        jsr activate_ovl                ; (here in the overlay already)
        ldx lnx
        jmp @l
@out:   rts
.endif
activate_ovl:
        ACTIVATE

; --- the players ---------------------------------------------------------------------------
.if NPL > 1
; Player X back at its start, as at a co-op respawn: the pistol, 100
; health, nothing else.
respawn_ovl:
        txa
        pha
        jsr pl_in
        pla
        tax
        lda rs_xl,x
        sta px
        lda rs_xh,x
        sta px + 1
        lda rs_yl,x
        sta py
        lda rs_yh,x
        sta py + 1
        lda rs_ah,x
        sta ang + 1
        lda #0
        sta ang
        sta pxf
        sta pyf
        sta armour
        sta shells
        sta pkeys
        sta rockets
        sta wtime
        sta wlate
        sta flasht
        sta suit
        sta dmgt
        lda #100
        sta health
        lda #50
        sta bullets
        lda #3                          ; fist and pistol
        sta wowned
        lda #1
        sta weapon
        jsr rs_here
        ldx cur
        jmp pl_out
; Its sector at the start, if the start is home in the zone loaded; else
; (the others have gone on to another zone) the place of the first other
; player alive.  With nobody alive: the start, as it was.
rs_here:
        jsr cell_here
        lda cellv
        cmp #$FF
        beq @mate
        tax
        lda sec_flags,x
        lsr
        bne @mate
        stx vsec
        rts
@mate:  ldy #NPL - 1
@l:     cpy cur
        beq @n
        lda pl_on,y
        beq @n
        ldx pl_ofs,y
        lda pl_rec + F_HEALTH,x
        beq @n
        lda pl_rec,x
        sta px
        lda pl_rec + 1,x
        sta px + 1
        lda pl_rec + 2,x
        sta py
        lda pl_rec + 3,x
        sta py + 1
        jsr cell_here
        jmp @set
@n:     dey
        bpl @l
@set:   lda cellv
        cmp #$FF
        bne :+
        lda #0
:       sta vsec
        rts
.ifdef MAP_START2_X                     ; (a co-op build's starts; else all at the first)
S2X = MAP_START2_X
S2Y = MAP_START2_Y
S2A = MAP_START2_ANG
S3X = MAP_START3_X
S3Y = MAP_START3_Y
S3A = MAP_START3_ANG
S4X = MAP_START4_X
S4Y = MAP_START4_Y
S4A = MAP_START4_ANG
.else
S2X = START_X
S2Y = START_Y
S2A = START_ANG
S3X = START_X
S3Y = START_Y
S3A = START_ANG
S4X = START_X
S4Y = START_Y
S4A = START_ANG
.endif
rs_xl:  .byte <START_X, <S2X, <S3X, <S4X
rs_xh:  .byte >START_X, >S2X, >S3X, >S4X
rs_yl:  .byte <START_Y, <S2Y, <S3Y, <S4Y
rs_yh:  .byte >START_Y, >S2Y, >S3Y, >S4Y
rs_ah:  .byte >START_ANG, >S2A, >S3A, >S4A
.endif

; --- pick-ups (resident stub: pick) ------------------------------------------------------------
; what kinds 1-19 give: the count (pstat's: 0 health, 1 armour, 2 bullets,
; 3 shells, 7 rockets), how much, and the most it can bring it to (twice
; that for ammunition with the backpack, 250 at most)
pk_stat: .byte 0, 1, 0, 0, 2, 2, 3, 3, 3, 1, 1, 0, 0, 0, 0, 2, 7, 7, 7
PK_N = * - pk_stat
.pushseg
.segment "BSS"
pk_add:  .res PK_N                       ; (game_init writes it from pk_add0, by the skill: the
.popseg                                 ; overlay is fetched afresh from XRAM, so not in it)
pk_max:  .byte 200, 200, 100, 100, 200, 200, 50, 50, 50, 100, 200, 0, 200, 0, 0, 200, 50, 50, 50

; The viewer is on pickup Y.
pick_ovl:
        ldx th_kind,y
        cpx #TK_BLUEKEY
        beq @key
        cpx #TK_YELKEY
        bcc @nokey
        cpx #TK_REDKEY + 1
        bcs @nokey
@key:   txa                             ; a key: blue 12, yellow 14, red 15 -> 0, 1, 2
        sec
        sbc #13
        bcs @k
        lda #0
@k:     tax
        lda kbits,x
.if NPL > 1                             ; co-op: as Doom's, a key stays where it is for every
        and pkeys                       ; player (one who dies comes back without it); held
        beq :+                          ; already: nothing
        rts
:       lda kbits,x
.endif
        ora pkeys
        sta pkeys
.if NPL > 1
        lda #0                          ; "YOU HAVE THE ...", the sound and the blink, but not taken
        jsr keymsg
        jmp @fx
.else
        jmp @msg
.endif
@nokey: cpx #TK_SUIT
        bne :+
        lda #SUIT_T                     ; the radiation suit: a minute
        sta suit
        ldx #7
        bne @msg
:       cpx #TK_BACKPACK
        bne @wpn
        lda wowned                      ; the backpack: twice the ammunition, and some of each
        ora #$80
        sta wowned
        ldx #TK_CLIP
        jsr pgive0
        ldx #TK_SHELLS
        jsr pgive0
        ldx #TK_ROCKET
        jsr pgive0
        ldx #6
        bne @msg
@wpn:   ldy #2                          ; a weapon (shotgun, chaingun, launcher: 2-4) new to the viewer:
:       txa                             ; in hand, and taken even with its ammunition full
        cmp wkind,y
        beq @new
        dey
        bpl :-
        bmi @have
@new:   iny
        iny
        lda bits,y
        and wowned
        bne @have
        lda bits,y
        ora wowned
        sta wowned
        sty weapon
        jsr pgive0
        ldx weapon
        inx
@msg:   lda #0                          ; "YOU HAVE THE ..." (keymsg's names)
        jsr keymsg
        jmp @take
@have:  lda #1
        jsr pgive
        bcc @out
@take:  ldy thi
        jsr th_unlink
        ldy thi
        lda #TK_NONE
        sta th_kind,y
@fx:    lda #SND_ITEM
        jsr snd_play
        lda #4                          ; a blink of the border
        sta flasht
        lda #7
        sta $D020
@out:   rts
wkind:  .byte TK_SHOTGUN, TK_CHAINGUN, TK_LAUNCHER

; What pickup kind X gives, to its most; at pgive with A = 1 left when that
; count is full already.  Carry set: taken.
pgive0: lda #0
pgive:  sta t2
        lda pk_max - 1,x
        ldy pk_stat - 1,x
        cpy #2                          ; ammunition: twice as much with the backpack
        bcc :+
        bit wowned
        bpl :+
        asl
        bcc :+
        lda #250
:       sta t3
        lda pstat,y
        cmp t3
        bcc @add
        lda t2                          ; full: taken if it has to be
        eor #1
        lsr
        rts
@add:   adc pk_add - 1,x
        bcs @max
        cmp t3
        bcc :+
@max:   lda t3
:       sta pstat,y
        sec
        rts

