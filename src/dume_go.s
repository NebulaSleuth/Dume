; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; dume_go.s - start Dume at any level, on an Ultimate.
;
; Asks for an episode and a map, loads that level's REU image through the
; Ultimate's command interface (from the folder on show, else the home
; directory, else the folder the build names), then copies the level's own
; program from the image (at PRG_X) over this one and starts it, as the
; game does at an exit.  The player starts with a full kit: 200 health and
; armour, the most bullets and shells, and every weapon the game has.
; Without the command interface (VICE, MiSTer) it starts whatever level
; the REU holds already.
; The names are the ones on the board: E1M1's image is GO_E1M1 (dume_go.inc,
; written by build.py), the others dume-eXmY.reu.

PRG_X    = $FE0000                      ; the level's program: its length, then its bytes from $0801
PRG_END  = $6880 + $0D80                ; its overlay loads at $6880 (dume.cfg): nothing past that
CARRY    = $02A7                        ; what a level brings to the next (dume_zone.s)
TRAMP    = $0340                        ; the last steps, out of the program's way
REU_CMD  = $DF01
REU_C64  = $DF02
REU_ADDR = $DF04
REU_LEN  = $DF07
REU_CTRL = $DF0A
CHROUT   = $FFD2
GETIN    = $FFE4

ld_src = $FB                            ; uci.inc's zero page
ld_cnt = $FD

; uci.inc's own loader (uci_load) is not used here: what it would need
.macro XRAM_TO_C64 xa, c64, n
.endmacro
SIG_XRAM      = 0
REU_IMAGE_LEN = 0
REU_NAME_LEN  = 0
demo_sig      = 0
reu_name      = 0
ld_sig        = 0

.segment "LOADADDR"
        .word $0801

.segment "EXEHDR"
        .word @next
        .word 10                        ; 10 SYS 2061
        .byte $9E, "2061", 0
@next:  .word 0

.code
start:  cld
        ldx #8                          ; a full kit, as if brought from the level before
:       lda kit,x
        sta CARRY,x
        dex
        bpl :-
        lda #$93                        ; clear the screen
        jsr CHROUT
        ldx #<m_title
        ldy #>m_title
        jsr print
        lda UCI_CMD                     ; no command interface (VICE, MiSTer): the level the
        cmp #UCI_ID                     ; REU holds already
        beq ask
        ldx #<m_nouci
        ldy #>m_nouci
        jsr print
        jmp go
ask:    ldx #<m_ep
        ldy #>m_ep
        jsr print
        lda #'1'
        ldx #'4'
        jsr key
        sta name + 6
        ldx #<m_map
        ldy #>m_map
        jsr print
        lda #'1'
        ldx #'9'
        jsr key
        sta name + 8
        ldx #<m_load
        ldy #>m_load
        jsr print
        lda name + 6                    ; E1M1 is the one image named otherwise
        cmp #'1'
        bne :+
        lda name + 8
        cmp #'1'
        bne :+
        lda #<GO_E1M1
        sta fname
        lda #>GO_E1M1
        sta fname + 1
        lda #GO_E1M1_LEN
        bne :++
:       lda #<name
        sta fname
        lda #>name
        sta fname + 1
        lda #NAME_LEN
:       sta flen
        jsr load
        bcs :+
        jmp go
:       ldx #<m_fail
        ldy #>m_fail
        jsr print
        jmp ask

; --- the image ---------------------------------------------------------------
; Carry clear when it is in the REU.
load:   lda #$0C                        ; abort anything pending
        sta UCI_CTRL
        jsr open
        bcc @load
        ldx #<uci_c_home                ; not here: the home directory
        ldy #>uci_c_home
        lda #2
        jsr uci_send
        jsr uci_exec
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
        jsr uci_exec
        jsr open
        bcc @load
        rts
@load:  lda #0                          ; a megabyte at a time, a dot for each
        sta c_mb + 4
@mb:    ldx #<c_mb
        ldy #>c_mb
        lda #10
        jsr uci_send
        jsr uci_exec
        bcs @bad
        lda #'.'
        jsr CHROUT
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
        jmp uci_exec
close:  ldx #<uci_c_close
        ldy #>uci_c_close
        lda #2
        jsr uci_send
        jmp uci_exec

; --- its program over this one -----------------------------------------------
go:     lda #<len                       ; its length
        sta REU_C64
        lda #>len
        sta REU_C64 + 1
        lda #<PRG_X
        sta REU_ADDR
        lda #>PRG_X
        sta REU_ADDR + 1
        lda #^PRG_X
        sta REU_ADDR + 2
        lda #2
        sta REU_LEN
        lda #0
        sta REU_LEN + 1
        sta REU_CTRL
        lda #$91
        sta REU_CMD
        lda len                         ; none, or more than it can be: not a level's image
        ora len + 1
        beq @bad
        lda len
        cmp #<(PRG_END - $0801 + 1)
        lda len + 1
        sbc #>(PRG_END - $0801 + 1)
        bcc :+
@bad:   ldx #<m_bad
        ldy #>m_bad
        jsr print
        jmp ask
:       ldx #tramp_end - tramp - 1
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
        lda #$37
        sta $01
        jmp TRAMP
tramp:  lda #$91                        ; (runs at TRAMP: the copy lands where this program was)
        sta REU_CMD
        jmp $080D                       ; its start-up, as from SYS 2061
tramp_end:

; --- the keyboard and the screen ---------------------------------------------
; A key from A to X (shown), in A.
key:    sta lo
        inx
        stx hi
:       jsr GETIN
        cmp lo
        bcc :-
        cmp hi
        bcs :-
        pha
        jsr CHROUT
        pla
        rts

; The text at Y:X, to a 0.
print:  stx ld_src
        sty ld_src + 1
        ldy #0
:       lda (ld_src),y
        beq :+
        jsr CHROUT
        iny
        bne :-
:       rts

UCI_PATIENCE = 16
.include "uci.inc"

.rodata
.include "dume_go.inc"                  ; GO_DIR, GO_DIR_LEN, GO_E1M1, GO_E1M1_LEN (build.py)
m_title: .byte $8E, "DUME: START AT ANY LEVEL", 13, 0
m_ep:    .byte 13, "EPISODE (1-4): ", 0
m_map:   .byte 13, "MAP (1-9): ", 0
m_load:  .byte 13, "LOADING ", 0
m_fail:  .byte 13, "THAT LEVEL'S IMAGE DID NOT LOAD.", 13, 0
m_bad:   .byte 13, "THAT IS NOT A DUME LEVEL'S IMAGE.", 13, 0
m_nouci: .byte 13, "NO COMMAND INTERFACE: THE LEVEL", 13, "IN THE REU.", 13, 0
kit:     .byte $A5                      ; CARRY_MAGIC, then dume_game.s's pstat:
         .byte 200, 200, 250, 100       ;   health, armour, bullets, shells (the most, with the backpack)
         .byte 0, $9F, 2                ;   no keys; every weapon and the backpack; the shotgun in hand
         .byte 100                      ;   rockets
c_cd:    .byte $01, $11                 ; DOS1, CHANGE_DIR

.data
name:    .byte "dume-e1m1.reu"
NAME_LEN = * - name
c_mb:    .byte $01, $21                 ; DOS1, LOAD_REU: to this REU address,
         .dword 0, $100000              ;   a megabyte

.bss
fname:   .res 2
flen:    .res 1
len:     .res 2
lo:      .res 1
hi:      .res 1
