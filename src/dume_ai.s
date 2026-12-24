; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; dume_ai.s - Dume's things that do something (included by dume.s): what
; the viewer picks up, the weapons, the monsters and their fireballs.
;
; A monster sleeps until it sees a player (mon_sees: in the player's view
; and nothing between) or a shot is fired nearby.  Awake it walks at the
; nearest player alive (mon_delta), the collision grid deciding where it
; can go, and attacks when its timer runs out: troopers and sergeants shoot
; if they see, imps throw a fireball or claw, demons bite.  A shot hits the
; nearest monster on the view's line that the shooter sees (aim).  All of
; it is worked out in the game's steps, never from a drawn frame.

; monster states (th_st)
MO_SLEEP = 0
MO_CHASE = 1
MO_ATTACK = 2
MO_PAIN  = 3
MO_DYING = 4                    ; 4-8: the death frames

; --- pickups -----------------------------------------------------------------------
pickups:
        ldy #MAP_MAXTH - 1
@l:     lda th_kind,y
        beq @n
        cmp #TK_DECOR
        bcs @n
        sec
        lda th_x,y
        sbc px
        sta t0
        lda th_x + MAP_MAXTH,y
        sbc px + 1
        jsr near24
        bcc @n
        sec
        lda th_y,y
        sbc py
        sta t0
        lda th_y + MAP_MAXTH,y
        sbc py + 1
        jsr near24
        bcc @n
        sty thi
        jsr pick
        ldy thi
@n:     dey
        cpy #$FF
        bne @l
        rts

; Carry set: A (high), t0 (low) is within 24 of 0.
near24: beq @pos
        cmp #$FF
        bne @no
        lda t0
        cmp #$E9
        rts
@pos:   lda t0
        cmp #24
        bcs @no
        sec
        rts
@no:    clc
        rts

; What touching thing thi gives (pick_ovl, in the overlay: wanted at a
; pick-up only).
pick:   jsr ovl_fetch
        ldy thi
        jmp ovl_pick

; --- the weapon in hand ----------------------------------------------------------------
; a firing sequence: wtime runs down from the first entry; each entry is the
; frame while wtime is above the next entry's time
wseq_lo: .byte <wseq_fist, <wseq_pistol, <wseq_shot, <wseq_chain, <wseq_rl
wseq_hi: .byte >wseq_fist, >wseq_pistol, >wseq_shot, >wseq_chain, >wseq_rl
wseq_fist:   .byte 20, FR_FIST2, 14, FR_FIST3, 6, FR_FIST2, 0, FR_FIST
wseq_pistol: .byte 20, FR_PISTOL2, 14, FR_PISTOL3, 8, FR_PISTOL2, 0, FR_PISTOL
wseq_shot:   .byte 36, FR_SHOTGUN, 30, FR_SHOTGUN2, 24, FR_SHOTGUN3, 16, FR_SHOTGUN4
             .byte 8, FR_SHOTGUN3, 3, FR_SHOTGUN2, 0, FR_SHOTGUN        ; 0.6 s a shot
wseq_chain:  .byte 8, FR_CHAIN, 4, FR_CHAIN2, 0, FR_CHAIN                ; 7.5 shots a second
wseq_rl:     .byte 34, FR_LAUNCH2, 26, FR_LAUNCH, 0, FR_LAUNCH            ; 0.57 s a rocket
wflash:  .byte 0, FR_PISTOLF, FR_SHOTGUNF, FR_CHAINF, FR_LAUNCHF
wflasht: .byte 255, 14, 30, 4, 26   ; the flash shows while wtime is above this
wammo:   .byte 0, 2, 3, 2, 7    ; the weapon's ammunition: pstat's count
wraise:  .byte 0, 0, 0, $F0, $F0    ; rows up (Freedoom's chaingun and launcher sit low in the window)

weapon_draw:
        ldx weapon
        lda wseq_lo,x
        sta t0
        lda wseq_hi,x
        sta t1
        ldy #0                          ; the entry wtime has come down to
:       iny
        iny
        lda (t0),y
        beq @zero
        cmp wtime
        bcs :-
@prev:  dey
        bne @got
@zero:  lda wtime
        bne @prev
        iny
@got:   lda (t0),y
        ldy wraise,x
        jsr spr_screen
        ldx weapon                      ; the flash, behind the weapon
        lda wtime
        cmp wflasht,x
        bcc :+
        beq :+
        lda wflash,x
        ldy wraise,x
        jmp spr_screen
:       rts

; Once a step: the sequence runs down; fire starts one.  The time it ran
; over is owed to the next shot, so that a sequence that is not a whole
; number of steps does not slow the fire.
weapon_tick:
.ifndef DUME_PROF
        ldx #0
        sec
        lda wtime
        beq @rest                       ; at rest already: nothing owed
        sbc #STEP_DT
        bcs @set
        eor #$FF                        ; ran over: by STEP_DT - wtime
        tax
        inx
        lda #0
@set:   sta wtime
@rest:  stx wlate
        lda wtime
.else
        sec
        lda wtime
        sbc #STEP_DT
        bcs :+
        lda #0
:       sta wtime
.endif
        bne @ret
        lda joy
        and #$10
        bne @ret
        ldx weapon
        beq @go                         ; the fist needs nothing
        ldy #1                          ; (a round a shot)
        lda wammo,x
        tax
        lda pstat,x
        bne @am
        ldx #1                          ; none left: the pistol if it has bullets, else the fist
        lda bullets
        bne @fall
        dex
@fall:  stx weapon
@ret:   rts
@am:    dec pstat,x                     ; a round for each shot of the burst
        beq :+
        dey
        bne @am
:       ldx weapon
        lda wsnd - 1,x
        jsr snd_play
        jsr noise
@go:    ldx weapon
        lda wseq_lo,x
        sta t0
        lda wseq_hi,x
        sta t1
        ldy #0
        lda (t0),y
.ifndef DUME_PROF
        sec                             ; less what is owed (one VIC-X frame at least)
        sbc wlate
        beq :+
        bcs :++
:       lda #1
:
.endif
        sta wtime
        lda weapon                      ; the launcher: a rocket
        cmp #4
        bne :+
        jmp rocket_new
:       jsr aim                         ; what is on the view's line
        ldy aim_th
        cpy #$FF
        beq @out
        ldx weapon
        bne :+
        lda aim_d + 1                   ; the fist: within 64 units
        bne @out
        lda aim_d
        cmp #64
        bcs @out
        lda #SND_PUNCH
        jsr snd_play
:       ldy #1                          ; (one shot: the damage loop is for a burst)
        lda #0
        sta t3
@dm:    jsr rnd
        and wdmg_and,x
        clc
        adc wdmg_add,x
        adc t3
        bcc :+
        lda #255
:       sta t3
        dey
        bne @dm
        ldy aim_th
        jmp mon_hurt
@out:   rts

; (A shot starts in a step, and a step is shorter than the chaingun's 8
; VIC-X frames a shot: no weapon fires more than once a step.)
.assert STEP_DT <= 8, error, "a step longer than the chaingun's shot: it needs bursts again"

wdmg_and: .byte 15, 7, 31, 7    ; fist 2-17, pistol 8-15, shotgun 60-91 (an imp has 60), chaingun 8-15
wdmg_add: .byte 2, 8, 60, 8

; A shot: monsters asleep within 512 units (along x and along y) wake.  It
; goes through walls, so it is kept short: at 1024 a few shots in the first
; rooms brought half the level to the first door.
noise:  ldy #MAP_NTHINGS - 1
@l:     lda th_kind,y
        cmp #TK_TROOPER
        bcc @n
        lda th_st,y
        and #$7F
        bne @n
        sec
        lda th_x,y
        sbc px
        lda th_x + MAP_MAXTH,y
        sbc px + 1
        jsr @near
        bcs @n
        sec
        lda th_y,y
        sbc py
        lda th_y + MAP_MAXTH,y
        sbc py + 1
        jsr @near
        bcs @n
        lda #MO_CHASE
        sta th_st,y
@n:     dey
        cpy #$FF
        bne @l
        rts
@near:  clc                             ; carry clear: high byte -2 .. 1
        adc #2
        cmp #4
        rts

; A pseudo-random byte: a 16-bit xorshift (7, 9, 8), seeded once a level
; (game_init), and called by the game's steps only, so that the same seed
; and steps give the same game.  seed is never 0.
rnd:    lda seed + 1
        lsr
        lda seed
        ror
        eor seed + 1
        sta seed + 1
        ror
        eor seed
        sta seed
        eor seed + 1
        sta seed + 1
        rts

; --- damage -------------------------------------------------------------------------------
; Monster Y takes A.
mon_hurt:
        sta t0
.ifndef DUME_PROF
        ldx th_kind,y                   ; health in quarters, eighths or 32nds (mshift): a shotgun blast
        lda mshift - TK_TROOPER,x       ; does a cacodemon 15-23, a baron 8-12, a boss 2-3
        beq @whole
        tax
        lda t0
:       lsr
        dex
        bne :-
        adc #1
        sta t0
@whole:
.endif
        lda th_st,y
        and #$7F
        cmp #MO_DYING
        bcs @out
        sec
        lda th_hp,y
        sbc t0
        beq @die
        bcc @die
        sta th_hp,y
.ifndef DUME_PROF
        ldx th_kind,y                   ; some flinch only now and then (mpain: in 256; 0 always)
        lda mpain - TK_TROOPER,x
        beq :+
        sta t1
        jsr rnd
        cmp t1
        bcs @out
:
.endif
        lda #MO_PAIN                    ; awake now, and hurting for a moment
        sta th_st,y
        lda #M_PAIN
        sta th_frame,y
        lda #10
        sta th_tm,y
        lda #SND_POPAIN
        jsr snd_play
@out:   rts
@die:   ldx th_kind,y
        lda dsnd - TK_TROOPER,x
        jsr snd_play
        lda #MO_DYING
        sta th_st,y
        lda #M_DEATH
        sta th_frame,y
        lda #7
        sta th_tm,y
        inc kills
.ifdef DUME_NET
        txa                             ; whose kill (RESULT)
        ldx ksrc
        inc pkill,x
        tax
.endif
.ifndef DUME_PROF
        cpx #BOSS_TK                    ; the bosses that are left (the level's: BOSSES in dume_conv.py)
        bne :+
        dec bossn
:
.endif
        rts

; The viewer takes A (half of it at skill 1); armour takes a quarter of it
; while it lasts.
player_hurt:
.ifndef DUME_PROF                       ; (a profiling build is short of room: no skills' effects)
        bit sk2
        bpl :+
        lsr
:
.endif
        sta t0
        lsr
        lsr
        cmp armour
        bcc :+
        lda armour
:       sta t1
        sec
        lda armour
        sbc t1
        sta armour
        sec
        lda t0
        sbc t1
        sta t0
        sec
        lda health
        sbc t0
        beq @dead
        bcs :+
@dead:
.ifdef DUME_NET
        lda health                      ; a death for RESULT (not again while dead)
        beq @was
        ldx cur
        inc pdeath,x
@was:
.endif
        lda #SND_PLDETH
        jsr snd_play
.if NPL > 1
        lda coop                        ; co-op: back at its start at the step's end (pl_after),
        bne @zero                       ; to the level's end, even when alone now
.endif
        lda #2
        sta gstate
@zero:  lda #0
:       sta health
        lda #SND_PLPAIN
        jsr snd_play
        lda #6                          ; the border red for a moment
        sta flasht
        lda #2
        sta $D020
        rts

; Player tgt (mon_delta's) takes A: through its record when it is not the
; one in the working set.
.if NPL > 1
hurt:   ldx tgt
        cpx cur
        bne :+
        jsr player_hurt                 ; the one in the working set: its record too, at once, so
        ldx cur                         ; that the monsters after this one see its health there as
        jmp pl_out                      ; every machine does (mon_delta reads the records)
:       sta hurt_n
        lda cur
        pha
        tax
        jsr pl_out
        ldx tgt
        jsr pl_in
        lda hurt_n
        jsr player_hurt
        ldx cur
        jsr pl_out
        pla
        tax
        jmp pl_in
.else
hurt = player_hurt
.endif

; --- the floor --------------------------------------------------------------------------------
; Once a frame.  Every 55 frames (32 of Freedoom's tics) a damaging floor
; hurts the viewer, unless the radiation suit is on (it lasts SUIT_T of
; those, and the 20 floors burn through it one time in twenty); the border
; is green while it is on.
SUIT_T = 66
floor_tick:
        lda flasht
        bne :+
        ldx #0
        lda suit
        beq @b
        ldx #5
@b:     stx $D020
:       sec
        lda dmgt
        sbc #STEP_DT
        sta dmgt
        bcs @out
        adc #55
        sta dmgt
        lda suit
        beq :+
        dec suit
:       ldx vsec
        lda sec_light,x
        and #$30
        beq @out
        lsr
        lsr
        lsr
        lsr
        tax
        lda suit
        beq @hurt
        cpx #3
        bne @out
        jsr rnd
        cmp #13
        bcs @out
@hurt:  lda fdmg - 1,x
        jmp player_hurt
@out:
.ifndef DUME_PROF
        ldx vsec                        ; a crusher or a rising floor on the viewer: crushed, 1 a VIC-X frame
        sec
        lda ce_lo,x
        sbc fl_lo,x
        tay
        lda ce_hi,x
        sbc fl_hi,x
        bne :+
        cpy #48
        bcs :+
        lda #STEP_DT
        jmp player_hurt
:
.endif
        rts
fdmg:   .byte 5, 10, 20

; --- monsters and fireballs, once a step ----------------------------------------------------
things_tick:
        sec
        lda gatk
        sbc #STEP_DT
        bcs :+
        lda #0
:       sta gatk
        ldy #MAP_MAXTH - 1
@l:     lda th_kind,y
        cmp #TK_BALL
        bcc @n
        sty thi
        bne :+
        jsr ball_tick
        jmp @b
:       cmp #TK_TROOPER
        bcc @n
        jsr mon_tick
@b:     ldy thi
@n:     dey
        cpy #$FF
        bne @l
        rts

; th_tm of thing Y runs down by a step; Z set when it is out.
tm_dec: sec
        lda th_tm,y
        sbc #STEP_DT
        bcs :+
        lda #0
:       sta th_tm,y
        rts

mon_tick:
        lda th_st,y
        bne :+
        lda gclk                        ; asleep: it looks every fourth step (a quarter of them a step)
        lsr
        lsr
        eor thi
        and #3
        bne @out
        jsr mon_delta
        jsr mon_sees
        bcc @out
        ldy thi
        lda #MO_CHASE
        sta th_st,y
        lda #60                         ; a second before its first attack
        sta th_tm,y
        ldx th_kind,y
        lda ssnd - TK_TROOPER,x
        jsr snd_play
@out:   rts
:       cmp #MO_DYING
        bcc :+
        jsr tm_dec                      ; dying: the next frame, and a corpse at the end
        bne @out
        lda #7
        sta th_tm,y
        lda th_st,y
        clc
        adc #1
        sta th_st,y
        lda th_frame,y
        clc
        adc #1
        sta th_frame,y
        cmp #M_DEATH + 4
        bcc @out
        ldx th_kind,y                   ; a thing like any other now
.ifndef DUME_PROF
        cpx #TK_LOST                    ; (a lost soul leaves nothing: its burst is gone)
        bne @body
        jsr th_unlink
        lda #TK_NONE
        sta th_kind,y
        rts
@body:
.endif
        stx mkind
        lda mon_fc - TK_TROOPER,x
        sta th_frame,y
        lda #TK_CORPSE
        sta th_kind,y
.ifdef DUME_RISE
        txa                             ; (its health: the monster it was, to rise at skill 5)
        sta th_hp,y
.endif
        cpx #TK_SPIDER                  ; a trooper leaves a clip, a sergeant its shotgun
        bcs @nodrop
        jsr spare_new
        bcs @nodrop
        ldy mkind
        cpy #TK_SERGEANT
        beq @sg
        lda #TK_CLIP
        sta th_kind,x
        lda #FR_DROP_CLIP
        bne @drop
@sg:    lda #TK_SHOTGUN
        sta th_kind,x
        lda #FR_DROP_SHOT
@drop:  sta th_frame,x
        txa
        tay
        jmp th_link
@nodrop: rts
:       cmp #MO_PAIN
        bne :+
        jsr tm_dec
        bne @out
        lda #MO_CHASE
        sta th_st,y
        rts
:       jsr mon_delta
        ldy thi
        lda th_st,y
        cmp #MO_ATTACK
        bne @chase
        jsr tm_dec
        bne :+
        lda #MO_CHASE                   ; done
        sta th_st,y
        jsr rnd                         ; the next attack in 1.2 to 2.2 s (half that at skills 4, 5)
        and #63
        adc #70
.ifndef DUME_PROF
        bit skf
        bvc @soon
        lsr
.endif
@soon:  sta th_tm,y
        rts
:       cmp #9                          ; half way: it strikes
        bcs @out2
        lda th_frame,y
        cmp #M_ATTACK + 1
        bcs @out2
        lda #M_ATTACK + 1
        sta th_frame,y
        jmp mon_strike
@out2:  rts
@chase: lda gclk                        ; walking: four frames
        lsr
        lsr
        lsr
        and #3
        asl
        asl
        asl
        sta th_frame,y
        jsr tm_dec
        bne @walk
        ; time to attack: in reach, or (not a demon) in view
        ldx th_kind,y
        lda mdist + 1
        bne :+
        lda mdist
        cmp #72
        bcc @att
:       cpx #TK_DEMON
        bcs @later
        jsr mon_sees
        ldy thi
        bcc @later
        lda gatk                        ; from afar they take turns: one shot or fireball
        bne @later                      ; starts every three quarters of a second at most
        lda #45
        sta gatk
@att:   lda #MO_ATTACK
        sta th_st,y
        lda #M_ATTACK
        sta th_frame,y
        lda #18
        sta th_tm,y
        jsr mon_face
        rts
@later: lda #20
        sta th_tm,y
@walk:  jmp mon_walk

; Monster thi strikes: by its kind.
; the monsters' sounds (trooper, sergeant, spider, imp, cacodemon, baron, cyberdemon, demon, spectre,
; lost soul) and the weapons'
.if .defined(DUME_PROF) .or .defined(DUME_BENCH) .or .defined(DUME_JOYTEST)
ssnd = mon_speed                        ; (no sounds there: what these read does not matter)
dsnd = mon_speed
asnd = mon_speed
.else
ssnd:   .byte SND_POSIT, SND_POSIT, SND_BGSIT, SND_BGSIT, SND_BGSIT, SND_BGSIT, SND_BGSIT, SND_SGTSIT, SND_SGTSIT, SND_SGTSIT
dsnd:   .byte SND_PODTH, SND_PODTH, SND_BGDTH, SND_BGDTH, SND_BGDTH, SND_BGDTH, SND_BGDTH, SND_SGTDTH, SND_SGTDTH, SND_SGTDTH
asnd:   .byte SND_PISTOL, SND_SHOTGN, SND_SHOTGN, SND_CLAW, SND_CLAW, SND_CLAW, SND_FIRSHT, SND_SGTATK, SND_SGTATK, SND_SGTATK
.endif
wsnd:   .byte SND_PISTOL, SND_SHOTGN, SND_PISTOL, SND_FIRSHT
mon_strike:
        ldx th_kind,y
        cpx #TK_IMP
        bcc @shoot
.ifndef DUME_PROF
        cpx #TK_CYBER                   ; the cyberdemon: rockets only
        beq @far
.endif
        lda mdist + 1                   ; imp or demon: in reach?
        bne @far
        lda mdist
        cmp #80
        bcs @far
        jsr los                         ; not through a wall or a closed door
        bcc @out
        ldy thi
        ldx th_kind,y
        lda asnd - TK_TROOPER,x
        jsr snd_play
        jsr rnd                         ; claws 3-10, a cacodemon's or baron's 10-66, a demon's or lost soul's bite 4-18
        and #7
        cpx #TK_IMP
        beq @cl
        asl
.ifndef DUME_PROF                       ; (a profiling build is short of room: barons as imps, no boss lines)
        cpx #TK_DEMON
        bcs @bite                       ; (carry set: +1)
        asl
        asl
        adc #7
@bite:  adc #0
.else
        adc #1
.endif
@cl:    clc
        adc #3
        jmp hurt
@far:   cpx #TK_DEMON                   ; imp, cacodemon or baron: a fireball; the cyberdemon a rocket
        bcs @out
        jsr mon_sees                    ; a fireball: only at what it sees
        bcc @out
        lda #SND_FIRSHT
        jsr snd_play
        jmp ball_new
@shoot: jsr mon_sees                    ; a shot: only at what it sees, and not every one hits
        bcc @out
        ldy thi
        ldx th_kind,y
        lda asnd - TK_TROOPER,x
        jsr snd_play
.ifndef DUME_PROF
        cpx #TK_SPIDER                  ; the spider: a burst that hits, 10-25
        bne :+
        jsr rnd
        and #15
        adc #10
        jmp hurt
:
.endif
        jsr rnd                         ; half of them: 3-10, a sergeant's 6-13
        bmi @out
        jsr rnd
        and #7
        cpx #TK_SERGEANT
        bne :+
        adc #3
:       clc
        adc #3
        jmp hurt
@out:   rts

; mdx, mdy = the player in the working set - thing thi (md_self), or the
; nearest player alive - thing thi (mon_delta: its slot tgt); mdist about
; the distance, tang the player's view.
.if NPL > 1
mon_delta:
        lda #$FF
        sta mbest
        sta mbest + 1
        ldx #NPL - 1
@p:     lda pl_on,x
        beq @n
        stx md_p
        ldy pl_ofs,x
        lda pl_rec + F_HEALTH,y
        beq @n
        ldx #0                          ; its x and y
:       lda pl_rec,y
        sta tpx,x
        iny
        inx
        cpx #4
        bne :-
        jsr md_one
        lda mdist
        cmp mbest
        lda mdist + 1
        sbc mbest + 1
        bcs @n2
        MOV16 mdist, mbest
        lda md_p
        sta tgt
        ldx #9
:       lda mdx,x
        sta msave,x
        dex
        bpl :-
@n2:    ldx md_p
@n:     dex
        bpl @p
        ldx #9
:       lda msave,x
        sta mdx,x
        dex
        bpl :-
        ldx tgt
        ldy pl_ofs,x
        lda pl_rec + 4,y
        sta tang
        lda pl_rec + 5,y
        sta tang + 1
        rts
.else
mon_delta:
.endif
md_self:
        ldx #3
:       lda px,x
        sta tpx,x
        dex
        bpl :-
        MOV16 ang, tang
md_one:
        ldy thi
        sec
        lda tpx
        sbc th_x,y
        sta mdx
        lda tpx + 1
        sbc th_x + MAP_MAXTH,y
        sta mdx + 1
        sec
        lda tpy
        sbc th_y,y
        sta mdy
        lda tpy + 1
        sbc th_y + MAP_MAXTH,y
        sta mdy + 1
        ldx #0
        jsr @abs
        ldx #2
        jsr @abs
        ; the longer plus half the shorter
        lda mabs
        cmp mabs + 2
        lda mabs + 1
        sbc mabs + 3
        bcs :+
        ldx #2                          ; y is the longer
        ldy #0
        beq @sum
:       ldx #0
        ldy #2
@sum:   lda mabs + 1,y
        lsr
        sta t1
        lda mabs,y
        ror a
        clc
        adc mabs,x
        sta mdist
        lda t1
        adc mabs + 1,x
        sta mdist + 1
        rts
@abs:   lda mdx + 1,x
        bmi :+
        sta mabs + 1,x
        lda mdx,x
        sta mabs,x
        rts
:       sec
        lda #0
        sbc mdx,x
        sta mabs,x
        lda #0
        sbc mdx + 1,x
        sta mabs + 1,x
        rts

; The step towards the viewer along x (X = 0) or y (X = 2), A units long:
; -A, 0 or A in A, by the sign of mdx / mdy (0 within 12 units).
mon_dir:
        sta t0
        lda mabs + 1,x
        bne :++
        lda mabs,x
        cmp #12
        bcs :+
        lda #0
        rts
:
.ifndef DUME_PROF
        cmp t0                          ; no further than the viewer is: a long step at a slow
        bcs :+                          ; frame went past and turned it round (front, back, front)
        sta t0
.endif
:       lda mdx + 1,x
        bmi :+
        lda t0
        rts
:       sec
        lda #0
        sbc t0
        rts

; Monster thi faces the viewer (eight ways).
mon_face:
        lda #1
        ldx #0
        jsr mon_dir
        sta msx
        lda #1
        ldx #2
        jsr mon_dir
        sta msy
mon_face2:                              ; ... or the way (msx, msy) points
        ldx #1
        lda msx
        beq :+
        ldx #2
        bpl :+
        ldx #0
:       stx t0
        ldx #3
        lda msy
        beq :+
        ldx #6
        bpl :+
        ldx #0
:       txa
        clc
        adc t0
        tax
        lda face8,x
        cmp #1                          ; (no direction: as it was)
        beq :+
        ldy thi
        sta th_ang,y
:       rts
; by (y sign + 1) * 3 + (x sign + 1): angle / 256
face8:  .byte 160, 192, 224, 128, 1, 0, 96, 64, 32

mon_speed: .byte 1 * STEP_DT, 1 * STEP_DT, 1 * STEP_DT, 1 * STEP_DT, 1 * STEP_DT, 1 * STEP_DT, 1 * STEP_DT, 3 * STEP_DT, 3 * STEP_DT, 3 * STEP_DT ; map units a step (in TK order: trooper ... lost soul)   ; (game_init writes it: mon_speed0)
MON_N = * - mon_speed
.ifndef DUME_PROF
mshift:    .byte 0, 0, 5, 0, 2, 3, 5, 0, 0, 0   ; health kept in 2^n ths (cacodemon 4, baron 8, bosses 32)
mpain:     .byte 0, 0, 40, 0, 0, 50, 20, 0, 0, 0 ; flinches when rnd is under this (0: always)
.endif

; Monster thi walks at the viewer: both ways, else along x, else along y.
mon_walk:
        ldy thi
        lda mdist + 1                   ; close enough already
        bne :+
        lda mdist
        cmp #48
        bcs :+
        jmp mon_face
:       ldx th_kind,y
        lda mon_speed - TK_TROOPER,x    ; a step's
        sta t4
.ifndef DUME_PROF
        lda mdist + 1                   ; and stop 40 short of the viewer
        bne :+
        lda mdist
        sec
        sbc #40
        cmp t4
        bcs :+
        sta t4
:
.endif
        ldx #0
        jsr mon_dir
        sta msx
        lda t4
        ldx #2
        jsr mon_dir
        sta msy
        ; the floor it stands on
        ldy thi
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
        bne :+
        ldx #0
:       lda fl_lo,x
        sta mfl
        lda fl_hi,x
        sta mfl + 1
        jsr mon_try
        bcs @moved
        lda msy                         ; along x alone
        pha
        lda #0
        sta msy
        jsr mon_try
        pla
        bcs @moved
        sta msy                         ; along y alone
        lda #0
        sta msx
        jsr mon_try
        bcs @moved
.ifndef DUME_PROF
        jmp mon_face                    ; nowhere to go: it faces the viewer (not the way it last went)
.else
        rts
.endif
@moved: ldy thi
        lda nx
        sta th_x,y
        lda nx + 1
        sta th_x + MAP_MAXTH,y
        lda ny
        sta th_y,y
        lda ny + 1
        sta th_y + MAP_MAXTH,y
        jsr mon_face2
        jmp th_locate

; Carry set: thing thi can stand at its place + (msx, msy), left in (nx, ny):
; open in the collision grid, a step of 24 at most up or down, room to stand.
mon_try:
        ldy thi
        ldx #0
        lda msx
        bpl :+
        dex
:       clc
        adc th_x,y
        sta nx
        txa
        adc th_x + MAP_MAXTH,y
        sta nx + 1
        ldx #0
        lda msy
        bpl :+
        dex
:       clc
        adc th_y,y
        sta ny
        txa
        adc th_y + MAP_MAXTH,y
        sta ny + 1
        lda msx
        ora msy
        beq @no
        jsr cell_at
        ldx cellv
        cpx #$FF
        beq @no
        sec
        lda fl_lo,x
        sbc mfl
        tay
        lda fl_hi,x
        sbc mfl + 1
        beq @up
        cmp #$FF
        bne @no
        cpy #$E8                        ; down: 24 at most
        bcc @no
        bcs @room
@up:    cpy #25
        bcs @no
@room:  sec
        lda ce_lo,x
        sbc fl_lo,x
        tay
        lda ce_hi,x
        sbc fl_hi,x
        bmi @no
        bne :+
        cpy #56
        bcc @no
:       jmp mon_clear
@no:    clc
        rts

.pushseg
.segment "HICODE"                       ; (MAIN is full in a network build)
; Carry set: (nx, ny), thing thi's place + (msx, msy), is clear of every
; other monster alive (32 units each way), or no nearer to it than thi is
; now.  Monsters do not walk into one another (Doom's do not, and here
; they gathered on one spot, killed by one shot after another); a pair too
; close already can part.
mon_clear:
        ldx #MAP_NTHINGS - 1
@l:     cpx thi
        beq @n
        lda th_kind,x
        cmp #TK_TROOPER
        bcc @n
        lda th_st,x
        cmp #MO_DYING
        bcs @n
        sec                             ; x: there, and now (there - the step)
        lda nx
        sbc th_x,x
        sta mc_d
        lda nx + 1
        sbc th_x + MAP_MAXTH,x
        jsr mc_near
        bcs @n
        sta mc_new
        lda mc_d
        sec
        sbc msx
        jsr mc_abs
        sta mc_old
        sec                             ; y
        lda ny
        sbc th_y,x
        sta mc_d
        lda ny + 1
        sbc th_y + MAP_MAXTH,x
        jsr mc_near
        bcs @n
        clc
        adc mc_new
        sta mc_new
        lda mc_d
        sec
        sbc msy
        jsr mc_abs
        clc
        adc mc_old
        cmp mc_new                      ; now further than there: not that way
        beq @n
        bcs @no
@n:     dex
        bpl @l
        sec
        rts
@no:    clc
        rts
; A (high), mc_d (low): carry clear if under 32 either way, A its size.
mc_near:
        tay
        beq @pos
        iny
        bne @far
        lda mc_d
        bpl @far
        bmi mc_abs
@pos:   lda mc_d
        bmi @far
        cmp #32
        rts
@far:   sec
        rts
; A = |A|, a signed byte (carry left as cmp #32 leaves it).
mc_abs: bpl :+
        eor #$FF
        clc
        adc #1
:       cmp #32
        rts
.popseg

; Thing thi has moved: its subsector by the BSP, and its bucket.
th_locate:
        ldy thi
        jsr th_unlink
        ldx #3                          ; node_side looks from (px, py)
:       lda px,x
        pha
        dex
        bpl :-
        ldy thi
        lda th_x,y
        sta px
        lda th_x + MAP_MAXTH,y
        sta px + 1
        lda th_y,y
        sta py
        lda th_y + MAP_MAXTH,y
        sta py + 1
        lda zroot
        sta nid
        lda zroot + 1
        sta nid + 1
@l:     jsr node_get
        jsr node_side
        pha
        clc
        adc #12
        tay
        lda (node),y                    ; the child's seg count: 0 for a node
        tax
        pla
        asl
        adc #8
        tay
        lda (node),y
        sta nid
        iny
        lda (node),y
        sta nid + 1
        txa
        beq @l
        ldx #0
:       pla
        sta px,x
        inx
        cpx #4
        bne :-
        ldy thi
        lda nid
        sta th_ss,y
        lda nid + 1
        sta th_ss + MAP_MAXTH,y
        jmp th_link

; --- fireballs ----------------------------------------------------------------------------------
; Monster thi throws one at the viewer: a spare thing, its step a frame the
; direction (mdx, mdy) halved until it is 6 units or less.
ball_new:
        jsr spare_new
        bcc :+
        rts                             ; all in use
:
        lda th_kind,y                   ; who threw it (Y: thi), for what it does
        sta th_hp,x
        lda #TK_BALL
        sta th_kind,x
        lda #FR_BALL
        sta th_frame,x
        lda #240                        ; it goes out in the end
        sta th_tm,x
        MOV16 mdx, t0
        MOV16 mdy, t2
        jmp ball_aim

; A free spare thing X (carry set: none).
spare_find:
        ldx #MAP_NTHINGS
:       lda th_kind,x
        beq :+
        inx
        cpx #MAP_MAXTH
        bne :-
        sec
        rts
:       clc
        rts

; A spare thing X where thing thi is (carry set: none free); not yet in a
; bucket, its kind still to be set.
spare_new:
        jsr spare_find
        bcc :+
        rts
:       ldy thi
        lda th_x,y
        sta th_x,x
        lda th_x + MAP_MAXTH,y
        sta th_x + MAP_MAXTH,x
        lda th_y,y
        sta th_y,x
        lda th_y + MAP_MAXTH,y
        sta th_y + MAP_MAXTH,x
        lda th_ss,y
        sta th_ss,x
        lda th_ss + MAP_MAXTH,y
        sta th_ss + MAP_MAXTH,x
        clc
        rts

ball_aim:
@half:  lda t0                          ; both within -6 .. 6?
        ldy t1
        jsr @small
        bcs @more
        lda t2
        ldy t3
        jsr @small
        bcc @set
@more:  lda t1
        cmp #$80
        ror t1
        ror t0
        lda t3
        cmp #$80
        ror t3
        ror t2
        jmp @half
@set:   lda t0
        sta bvx - MAP_NTHINGS,x
        lda t2
        sta bvy - MAP_NTHINGS,x
        txa
        tay
        jmp th_link
@small: cpy #0                          ; carry clear: Y:A is -6 .. 6
        bne :+
        cmp #7
        rts
:       cpy #$FF
        bne :+
        cmp #$FA
        bcc :+
        clc
        rts
:       sec
        rts

ball_tick:
        lda th_hp,y                     ; (who threw it, or a burst)
        cmp #OWN_BOOM
        bne @fly
        jsr tm_dec                      ; a rocket's burst: three frames, then gone
        bne :+
        jmp @gone
:       lda th_tm,y
        lsr
        lsr
        eor #$FF
        sec
        adc #FR_BOOM + 2
        sta th_frame,y
        rts
@fly:
.ifdef DUME_NET
        tax                             ; what it hits or bursts on is its player's kill
        lda bown - MAP_NTHINGS,y
        sta ksrc
        txa
.endif
        ldx #FR_ROCKETB                 ; the viewer's rocket, seen from behind
        cmp #OWN_VIEWER
        beq @fr
.ifndef DUME_PROF
        ldx #FR_ROCKET                  ; the cyberdemon's, coming
        cmp #TK_CYBER
        beq @fr
.endif
        lda gclk                        ; a fireball: it flickers
        lsr
        lsr
        and #1
        clc
        adc #FR_BALL
        tax
@fr:    txa
        sta th_frame,y
        jsr tm_dec
        bne :+
        jmp @gone
:       lda #STEP_DT                    ; a VIC-X frame's move at a time: a long one would cross a door
        sta bstep
@sub:   ldy thi
        ldx #0
        lda bvx - MAP_NTHINGS,y
        bpl :+
        dex
:       clc
        adc th_x,y
        sta nx
        txa
        adc th_x + MAP_MAXTH,y
        sta nx + 1
        ldx #0
        lda bvy - MAP_NTHINGS,y
        bpl :+
        dex
:       clc
        adc th_y,y
        sta ny
        txa
        adc th_y + MAP_MAXTH,y
        sta ny + 1
        jsr cell_at                     ; a wall or a closed door: out (where it was)
        ldx cellv
        cpx #$FF
        beq @wall
        jsr sec_open
        bcc @wall
        ldy thi
        lda nx
        sta th_x,y
        lda nx + 1
        sta th_x + MAP_MAXTH,y
        lda ny
        sta th_y,y
        lda ny + 1
        sta th_y + MAP_MAXTH,y
        lda th_hp,y
        cmp #OWN_VIEWER
        bne @pl
        jsr rk_hit                      ; the viewer's rocket: into a monster?
        bcc @next
        jsr rnd                         ; 20-147 to the one it hits, then the burst
        and #127
        adc #20
        jsr mon_hurt
        jmp @burst
@pl:    jsr mon_delta                   ; the nearest player: hit
        lda mdist + 1
        bne @next
        lda mdist
        cmp #24
        bcs @next
.ifndef DUME_PROF
        ldy thi                         ; the cyberdemon's rocket bursts
        lda th_hp,y
        cmp #TK_CYBER
        beq @burst
.endif
        jsr rnd                         ; a fireball: 3-10, a baron's 8-64
        and #7
.ifndef DUME_PROF
        ldy thi
        ldx th_hp,y
        cpx #TK_BARON
        bne @bd
        asl
        asl
        asl
        adc #5
@bd:
.endif
        adc #3
        jsr hurt
        jmp @gone
@next:  dec bstep
        beq :+
        jmp @sub
:       jmp th_locate
@wall:  ldy thi
        lda th_hp,y
        cmp #OWN_VIEWER
        beq @burst
.ifndef DUME_PROF
        cmp #TK_CYBER
.endif
        bne @gone
@burst: jsr boom                        ; a rocket bursts where it is
        ldy thi
        lda #OWN_BOOM
        sta th_hp,y
        lda #11
        sta th_tm,y
        lda #FR_BOOM
        sta th_frame,y
        lda #SND_SHOTGN
        jsr snd_play
        jmp th_locate
@gone:  ldy thi
        jsr th_unlink
        ldy thi
        lda #TK_NONE
        sta th_kind,y
        rts

; --- rockets ------------------------------------------------------------------------------------
OWN_VIEWER = 1                  ; a ball's th_hp: the viewer's rocket (else who threw it)
OWN_BOOM   = 2                  ; a rocket's burst

; The viewer fires a rocket; a rocket bursts (rocket_ovl, boom_ovl: in the
; overlay, as they are wanted only then).
rocket_new:
        jsr ovl_fetch
        jmp ovl_rocket
boom:   jsr ovl_fetch
        jmp ovl_boom

; Carry set: a monster alive within 24 of thing thi (Y: it).
rk_hit: ldy #MAP_NTHINGS - 1
@l:     lda th_kind,y
        cmp #TK_TROOPER
        bcc @n
        lda th_st,y
        and #$7F
        cmp #MO_DYING
        bcs @n
        jsr tdelta
        jsr near128
        bcs @n
        cmp #24
        bcs @n
        sec
        rts
@n:     dey
        cpy #$FF
        bne @l
        clc
        rts

; t0-t3 = thing Y's place - thing thi's (x, y).
tdelta: ldx thi
        sec
        lda th_x,y
        sbc th_x,x
        sta t0
        lda th_x + MAP_MAXTH,y
        sbc th_x + MAP_MAXTH,x
        sta t1
        sec
        lda th_y,y
        sbc th_y,x
        sta t2
        lda th_y + MAP_MAXTH,y
        sbc th_y + MAP_MAXTH,x
        sta t3
        rts

; Carry clear: (t0-t1, t2-t3) is within 128 on both axes, and A about its
; length (the longer and half the shorter) is under 128.  Keeps Y.
near128:
        ldx #2
@ax:    lda t1,x
        bpl @p
        cmp #$FF
        bne @far
        lda t0,x                        ; - d - 1
        eor #$FF
        bpl @s
        bmi @far
@p:     bne @far
        lda t0,x
        bmi @far
@s:     sta t4,x
        dex
        dex
        bpl @ax
        lda t4
        cmp t6
        bcs :+
        ldx t6                          ; t4 the longer
        sta t6
        stx t4
:       lda t6
        lsr
        clc
        adc t4
        cmp #128
        rts
@far:   sec
        rts

; Carry set: sector X has room in it (32 units and more from floor to
; ceiling): not a closed door.
sec_open:
        sec
        lda ce_lo,x
        sbc fl_lo,x
        tay
        lda ce_hi,x
        sbc fl_hi,x
        bmi @no
        bne @yes
        cpy #32
        rts
@yes:   sec
        rts
@no:    clc
        rts

; --- sight and aim, the step's own (not the drawn frame's) ---------------------------------
; pang = |the angle from the player to thing thi - the player's view|
; (mdx, mdy and tang from mon_delta or md_self: player - thing).
view_ang:
        ldx #2
:       sec
        lda #0
        sbc mdx,x
        sta pdx,x
        lda #0
        sbc mdx + 1,x
        sta pdx + 1,x
        dex
        dex
        bpl :-
        jsr point_angle
        sec
        lda pang
        sbc tang
        sta pang
        lda pang + 1
        sbc tang + 1
        bpl :+
        tax
        sec
        lda #0
        sbc pang
        sta pang
        txa
        eor #$FF
        adc #0
:       sta pang + 1
        rts

; Carry set: thing thi (mon_delta done) sees the viewer.  It stands for
; "it was drawn": within 45 degrees of the view, and nothing between (los).
mon_sees:
        jsr view_ang
        lda pang + 1
        cmp #$20
        bcc los
        clc
        rts

; Carry set: nothing stands between thing thi and the viewer (mdx, mdy from
; mon_delta): the places along the line, under 24 units apart (127 at
; most: past about 3000 units nothing is seen), are no wall's and no closed
; door's.
los:
        ldx #3
:       lda mdx,x
        sta lq,x
        dex
        bpl :-
        lda #1
        sta lqn
@half:  ldx #0                          ; halve the step until it is short on both axes
        jsr @big
        bcs @div
        ldx #2
        jsr @big
        bcc @go
@div:   asl lqn
        bcs @no
        ldx #2
:       lda lq + 1,x
        cmp #$80
        ror lq + 1,x
        ror lq,x
        dex
        dex
        bpl :-
        bmi @half
@go:    ldy thi
        lda th_x,y
        sta nx
        lda th_x + MAP_MAXTH,y
        sta nx + 1
        lda th_y,y
        sta ny
        lda th_y + MAP_MAXTH,y
        sta ny + 1
        dec lqn                         ; (the last place is the viewer's)
        beq @yes
@l:     clc
        lda nx
        adc lq
        sta nx
        lda nx + 1
        adc lq + 1
        sta nx + 1
        clc
        lda ny
        adc lq + 2
        sta ny
        lda ny + 1
        adc lq + 3
        sta ny + 1
        jsr cell_at
        ldx cellv
        cpx #$FF
        beq @no
        jsr sec_open
        bcc @no
        dec lqn
        bne @l
@yes:   sec
        rts
@no:    clc
        rts
@big:   clc                             ; carry set: |lq,x| is 24 or more
        lda lq,x
        adc #24
        tay
        lda lq + 1,x
        adc #0
        bne :+
        cpy #48
        rts
:       sec
        rts

; aim_th: the nearest monster alive within 24 units of the view's line
; (its distance times the angle off it under 24 x 10430), or within half a
; step's turn of it (768: a monster far off is narrower than a turn, and
; could sit between two views), that the viewer sees (los), $FF none;
; aim_d how far.  What a shot hits.
aim:    lda #$FF
        sta aim_th
        sta aim_d
        sta aim_d + 1
        ldy #MAP_NTHINGS - 1
@l:     lda th_kind,y
        cmp #TK_TROOPER
        bcc @n
        lda th_st,y
        cmp #MO_DYING
        bcs @n
        sty thi
        jsr md_self
        lda mdist                       ; nearer than the one found
        cmp aim_d
        lda mdist + 1
        sbc aim_d + 1
        bcs @nx
        jsr view_ang
        lda pang + 1
        cmp #$20
        bcs @nx
        cmp #>768                       ; within half a turn: in
        bcc @in
        MOV16 mdist, ma
        MOV16 pang, mb
        jsr mul16
        lda mr
        cmp #<(24 * 10430)
        lda mr + 1
        sbc #>(24 * 10430)
        lda mr + 2
        sbc #^(24 * 10430)
        lda mr + 3
        sbc #0
        bcs @nx
@in:    jsr los
        bcc @nx
        ldy thi
        sty aim_th
        MOV16 mdist, aim_d
@nx:    ldy thi
@n:     dey
        cpy #$FF
        bne @l
        rts

.bss
wtime:    .res 1                ; the weapon's firing sequence, frames left
wlate:    .res 1                ; the time the last sequence ran over by
aim_th:   .res 1                ; the monster a shot hits (aim), $FF none
aim_d:    .res 2                ; and how far
seed:     .res 2
kills:    .res 1
bossn:    .res 1                ; bosses left before the boss lines or the end (0: now, then 255)
nmons:    .res 1
flasht:   .res 1                ; frames until the border is black again
suit:     .res 1                ; the radiation suit: floor_tick's steps left
dmgt:     .res 1                ; frames to floor_tick's next step
gclk:     .res 1                ; frames, for animations
mkind:    .res 1
gatk:     .res 1                ; frames until the next attack from afar may start
bstep:    .res 1                ; a fireball's steps left this frame
bi:      .res 1                 ; boom's thing
lq:       .res 4                ; los: the step along the line (x, y), places left
lqn:      .res 1
mdx:      .res 2                ; mon_delta's: viewer - thing, sizes, distance
mdy:      .res 2
mabs:     .res 4
mdist:    .res 2
msx:      .res 1                ; a step
msy:      .res 1
mfl:      .res 2
mc_d:     .res 1                ; mon_clear's: a difference's low byte, the sums there and now
mc_new:   .res 1
mc_old:   .res 1
bvx:      .res MAP_MAXTH - MAP_NTHINGS  ; the fireballs' steps a frame
bvy:      .res MAP_MAXTH - MAP_NTHINGS
.code
