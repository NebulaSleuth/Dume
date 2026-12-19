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
; it at $02B0 from level to level (dume_zone.s's SKILL).  Unless DUME_RELEASE is defined (build.py
; defines it unless DUME_MENU_DEBUG=1), debug lines follow: the level by its episode and map,
; and the full kit (200 health and armour, the most bullets, shells and
; rockets, every weapon).  Multiplayer is to come (notes/dume-multiplayer.md).
; Up and down (cursor keys or a joystick in port 2) choose a line, left and
; right change it, and fire, return or space on NEW GAME or FULL KIT
; plays: the level's REU image is loaded through the Ultimate's command
; interface (from the folder on show, else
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
PRG_END  = $7600                        ; its overlay loads after ONCE, up to $7600 (dume.cfg): nothing past that
SIG_X    = $FFFFF0                      ; the image's signature: "DUME" first (vicx-kit's pack)
CARRY    = $02A7                        ; what a level brings to the next (dume_zone.s)
SKILL    = $02B0                        ; the skill, as the game has it: 0-4 for skills 3, 4, 5, 1, 2 (dume_zone.s)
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
L_PLAY = 0
L_SKILL = 1
.ifndef DUME_RELEASE
L_EP   = 2                              ; the debug lines
L_MAP  = 3
L_KIT  = 4
NLINES = 5
.else
NLINES = 2
.endif
ROW_STATUS = 23
JSTILL     = 2                      ; the joystick taken after 3 frames the same (switch bounce)
ROW_LOAD   = 17                     ; the loading line, in the dark below the logo
COL_LOAD   = (40 - 8 - 16) / 2      ; its text and bar centred: "LOADING " (8)
COL_LOAD_AT = (40 - 13 - 16) / 2    ; or "LOADING EXMY " (13), the debug lines' other levels
C_DIM  = 12                             ; mid grey
C_TEXT = 15                             ; light grey
C_SEL  = 7                              ; yellow
C_DEBUG = 8                             ; orange: the debug lines' heading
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
        lda #$80                        ; upper case, and no switching it
        sta $0291
        jsr draw
        jsr picture
        lda UCI_CMD                     ; no command interface (VICE, MiSTer): the level the REU holds
        cmp #UCI_ID
        beq loop
        ldx #<m_nouci
        ldy #>m_nouci
        lda #C_DIM
        jsr status

; --- the keys ---------------------------------------------------------------------
loop:   jsr GETIN
        cmp #$91                        ; cursor up
        beq up
        cmp #$11                        ; down
        beq down
        cmp #$9D                        ; left
        beq left
        cmp #$1D                        ; right
        beq right
        cmp #13                         ; return
        beq @play
        cmp #' '
        beq @play
        lda $A2                         ; the joystick in port 2, once a frame (the KERNAL's clock),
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
        bcs up
        lsr
        bcs down
        lsr
        bcs left
        lsr
        bcs right
        lsr
        bcs @play
@idle:  jmp loop
@play:  jmp fire


up:     ldx sel
        dex
        bpl :+
        ldx #NLINES - 1
:       stx sel
        jmp redraw
down:   ldx sel
        inx
        cpx #NLINES
        bcc :+
        ldx #0
:       stx sel
        jmp redraw
left:   lda #$FF
        bne change
right:  lda #1
change: sta dir
        ldx sel
        cpx #L_SKILL
        bne :+
        lda sk
        ldy #5
        jsr step
        sta sk
        jmp redraw
:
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
fire:   ldx sel                         ; only NEW GAME and FULL KIT play
        beq :+
.ifndef DUME_RELEASE
        cpx #L_KIT
        beq :+
.endif
        jmp loop
:
play:   ldx sk                          ; the skill, as the game has it
        lda skill_of,x
        sta SKILL
        lda kit_on                      ; the full kit, as if brought from the level before,
        beq :+                          ; or a new game's
        ldx #8
@kit:   lda kit,x
        sta CARRY,x
        dex
        bpl @kit
        bmi :++
:       sta CARRY
:       lda UCI_CMD
        cmp #UCI_ID
        beq :+
        jmp go
:       lda ep                          ; the image's name: dume-eXmY.reu, or GO_E1M1
        ora #'0'
        sta name + 6
        lda map
        ora #'0'
        sta name + 8
        lda ep                          ; tmp: 0 for E1M1
        eor #1
        sta tmp
        lda map
        eor #1
        ora tmp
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
        lda ep
        cmp #1
        bne :+
        lda map
        cmp #1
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
        bcc go
        jsr draw                        ; the menu back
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
@load:  lda #0                          ; a megabyte at a time, a block of the bar for each
        sta c_mb + 4
@mb:    ldx #<c_mb
        ldy #>c_mb
        lda #10
        jsr uci_send
        jsr uci_exec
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
        jmp uci_exec
close:  ldx #<uci_c_close
        ldy #>uci_c_close
        lda #2
        jsr uci_send
        jmp uci_exec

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
        lda #<texts                     ; the fixed texts: row, column, colour, text
        sta tp
        lda #>texts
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

; The lines, each centred on its row: its name and value, the chosen one
; bright between marks ("> MAYHEM! <").
lines:  ldx #NLINES - 1
@line:  stx t
        lda #' '                        ; the mark, or room for it
        cpx sel
        bne :+
        lda #'>'
:       sta buf
        lda #' '
        sta buf + 1
        lda #2
        sta bl
        lda lab_lo,x                    ; the name
        sta sp
        lda lab_hi,x
        sta sp + 1
        jsr app
        jsr value                       ; the value
        bcs :+
        jsr app
:       ldy bl
        lda #' '
        sta buf,y
        iny
        ldx t
        cpx sel
        bne :+
        lda #'<'
:       sta buf,y
        iny
        sty bl
        lda #0
        sta buf,y
        lda #<buf
        sta sp
        lda #>buf
        sta sp + 1
        ldx t
        lda #C_TEXT
        cpx sel
        bne :+
        lda #C_SEL
:       sta col
        lda line_row,x
        jsr centre
        ldx t
        dex
        bpl @line
        rts

; The text at sp after buf's bl bytes.
app:    ldy #0
        ldx bl
:       lda (sp),y
        beq :+
        sta buf,x
        inx
        iny
        bne :-
:       stx bl
        rts

; sp to line t's value; carry set if it has none.
value:  ldx t
        cpx #L_SKILL
        bne :+
        ldx sk
        lda sk_lo,x
        sta sp
        lda sk_hi,x
        sta sp + 1
        clc
        rts
.ifndef DUME_RELEASE
:       lda ep
        cpx #L_EP
        beq @dig
        lda map
        cpx #L_MAP
        beq @dig
        cpx #L_KIT
        bne :+
        ldx #<m_no
        ldy #>m_no
        lda kit_on
        beq @sp
        ldx #<m_yes
        ldy #>m_yes
@sp:    stx sp
        sty sp + 1
        clc
        rts
@dig:   ora #'0'
        sta dig
        lda #0
        sta dig + 1
        ldx #<dig
        ldy #>dig
        bne @sp
.endif
:       sec
        rts

; Row A cleared, and the text at sp (in colour col) centred on it.
centre: tax
        stx t + 1
        lda #0
        jsr at
        ldy #39
        lda #' '
:       sta (ptr),y
        dey
        bpl :-
        ldy #0                          ; its length
:       lda (sp),y
        beq :+
        iny
        bne :-
:       sty bl
        sec
        lda #40
        sbc bl
        lsr
        ldx t + 1
        jsr at
        jmp puts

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

; The text at Y:X on the status row, in colour A; ptr and Y left at its end.
status: stx sp
        sty sp + 1
        sta col
        lda #ROW_STATUS
        jmp centre

UCI_PATIENCE = 255                      ; a 16 MB image takes seconds, and after a game the turbo is on
.include "uci.inc"

.rodata
.include "dume_menu.inc"                ; GO_DIR, GO_DIR_LEN, GO_E1M1, GO_E1M1_LEN (build.py)
; the fixed texts: row, column, colour, then the text (a row of $FF ends them)
.macro TEXT row, colour, str                ; centred
        .byte row, (40 - .strlen(str)) / 2, colour, str, 0
.endmacro
texts:
.ifndef DUME_RELEASE
        TEXT 15, C_DEBUG, "DEBUG"
        TEXT 20, C_DIM, "MULTIPLAYER: TO COME"
.else
        TEXT 15, C_DIM, "MULTIPLAYER: TO COME"
.endif
        TEXT 21, C_DIM, "UP, DOWN: CHOOSE   LEFT, RIGHT: CHANGE"
        TEXT 22, C_DIM, "FIRE OR RETURN: PLAY"
        TEXT 24, C_DIM, "FOR THE C64 WITH VIC-X"
        .byte $FF
lab_lo:  .byte <m_new, <m_skill         ; the lines' names
.ifndef DUME_RELEASE
         .byte <m_ep, <m_map, <m_kit
.endif
lab_hi:  .byte >m_new, >m_skill
.ifndef DUME_RELEASE
         .byte >m_ep, >m_map, >m_kit
.endif
m_new:   .byte "NEW GAME", 0
m_skill: .byte 0                       ; (the skill line is its name alone)
m_ep:    .byte "EPISODE: ", 0
m_map:   .byte "MAP: ", 0
m_kit:   .byte "FULL KIT: ", 0
.ifndef DUME_RELEASE
line_row: .byte 12, 13, 16, 17, 18
.else
line_row: .byte 12, 13
.endif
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
m_no:    .byte "NO", 0
m_dume:  .byte "DUME"
sys:     .byte $9E, "2061"
m_load:  .byte "LOADING", 0
m_fail:  .byte "THAT LEVEL'S IMAGE DID NOT LOAD", 0
m_bad:   .byte "THE REU HOLDS NO DUME LEVEL", 0
m_nouci: .byte "NO COMMAND INTERFACE: THE REU'S LEVEL", 0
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
len:     .res 2 + 9                     ; the program's length, then its first bytes
sig:     .res 4
sel:     .res 1                         ; the chosen line
sk:      .res 1                         ; the skill, 1 to 5
buf:     .res 40                        ; a line, as it is drawn
bl:      .res 1                         ; its length
dig:     .res 2                         ; a digit, as a text
ep:      .res 1
map:     .res 1
kit_on:  .res 1
jold:    .res 1                         ; the joystick as last taken
jraw:    .res 1                         ; as last read
jcnt:    .res 1                         ; frames it has read the same since
jtime:   .res 1                         ; the clock at the last read
dir:     .res 1
hi:      .res 1
col:     .res 1
dots:    .res 1
t:       .res 2
tmp:     .res 1
