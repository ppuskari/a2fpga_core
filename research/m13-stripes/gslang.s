; GSLANG.SYSTEM - Apple IIgs only, P8 SYS $2000. No disk writes.
; Draw both text banks through 80STORE, preserving screen holes.
.setcpu "6502"
.segment "CODE"
start:
    cld
    sec
    jsr $fe1f           ; IIgs identification
    bcs quit
    lda $c02b
    sta saved
    and #$17            ; retain video standard and reserved bits
    ora #8
    sta lang
    lda $c018
    sta wasstore
    lda $c01e
    sta wasalt
    lda $c01f
    sta waswide
    sta $c001
    bit $c051
    bit $c054
    ldy #0
    jsr paint
    bit $c055
    iny
    jsr paint
    bit $c054
    sta $c00f
    sta $c00c
    bit $c010
    lda lang
    jmp update
done:
    lda saved
    sta $c02b
    lda waswide
    bpl :+
    sta $c00d
:
    lda wasalt
    bmi :+
    sta $c00e
:
    lda wasstore
    bmi quit
    sta $c000
quit:
    jsr $bf00
    .byte $65
    .word qp
    jmp $ff69
qp: .byte 4,0,0,0,0,0,0
waitkey:
    lda $c000
    bpl waitkey
    bit $c010
    and #$7f
    cmp #27
    beq done
    cmp #' '
    beq toggle
    sta scratch
    and #$5f
    cmp #'R'
    bne :+
    jsr ruler
    jmp waitkey
:
    cmp #'W'
    beq wide
    cmp #'M'
    beq mouse
    lda scratch
    sec
    sbc #'0'
    cmp #8
    bcs waitkey
    asl
    asl
    asl
    asl
    asl
    sta scratch
    lda lang
    and #$17
    ora scratch
    ora #8
    bne update
toggle:
    lda lang
    eor #8
update:
    sta lang
    sta $c02b
    lsr
    lsr
    lsr
    lsr
    tax
    lda hex,x
    ora #$80
    sta $0488
    lda lang
    and #15
    tax
    lda hex,x
    ora #$80
    sta $0489
    jmp waitkey
wide:
    bit $c01f
    bmi :+
    sta $c00d
    jmp waitkey
:
    sta $c00c
    jmp waitkey
mouse:
    bit $c01e
    bmi :+
    sta $c00f
    jmp waitkey
:
    sta $c00e
    jmp waitkey
paint:
    ldx #119
    lda #$a0
:
    .repeat 8,I
    sta $400+I*$80,x
    .endrepeat
    dex
    bpl :-
    cpy #0
    bne patterns
    ldx #39
:
    lda title,x
    ora #$80
    sta $0400,x
    lda bank,x
    ora #$80
    sta $0480,x
    lda names,x
    ora #$80
    sta $0500,x
    lda more,x
    ora #$80
    sta $0580,x
    lda keys,x
    ora #$80
    sta $07d0,x
    lda bars,x
    ora #$80
    sta $0750,x
    dex
    bpl :-
patterns:
    ldx #31
:
    txa
    ora #$40
    sta $042c,x
    lda #$47
    sta $052c,x
    dex
    bpl :-
    ldx #11
:
    lda symbols,x
    ora #$80
    sta $060e,x
    and #$7f
    cmp #$60
    bcs :+
    and #$3f
:
    sta $068e,x
    dex
    bpl :--
    rts
.macro line40 data
    .byte data
    .res 40-.strlen(data),$20
.endmacro
title: line40 "        IIgs R5 CHARACTER TEST"
bank:  line40 "  C02B $00    SPACE TOGGLES BIT 3"
names: line40 "  0 US  1 UK  2 FRENCH   3 DANISH"
more:  line40 "  4 ES  5 IT  6 GERMAN   7 SWEDISH"
keys:  line40 " W 40/80   M MOUSETEXT/FLASH   ESC QUIT"
symbols: .byte $23,$40,$5b,$5c,$5d,$5e,$60,$7b,$7c,$7d,$7e,$47
hex: .byte "0123456789ABCDEF"
saved: .byte 0
lang: .byte 0
scratch: .byte 0
waswide: .byte 0
wasalt: .byte 0
wasstore: .byte 0

; A separate static raster ruler. $C02E increments once per two
; physical rows. Move the pattern manually so frame lag can settle.
; Keep keyboard polling live even if vertical counting stops.
ruler:
    lda $c022
    sta oldtext
    and #$f0
    sta fg
    lda $c034
    and #$0f
    sta oldborder
    lda #0
    sta phase
    sta borderonly
    lda #$ff
    sta last
poll:
    lda $c000
    bmi command
    lda $c02e
    clc
    adc phase
    and #15
    cmp last
    beq poll
    sta last
    tax
    lda levels,x
    sta $c034
    ldx borderonly
    bne poll
    ora fg
    sta $c022
    jmp poll
command:
    bit $c010
    and #$7f
    cmp #27
    beq leave
    and #$5f
    cmp #'I'
    bne :+
    inc phase
    jmp poll
:
    cmp #'K'
    bne :+
    dec phase
    jmp poll
:
    cmp #'B'
    bne poll
    lda borderonly
    eor #1
    sta borderonly
    lda oldtext
    sta $c022
    lda #$ff
    sta last
    jmp poll
leave:
    lda oldtext
    sta $c022
    lda oldborder
    sta $c034
    rts
levels: .byte 1,1,7,7,2,2,0,0,0,0,0,0,0,0,0,0
bars: line40 " R RULER   I/K STEP   B BORDER ONLY"
oldtext: .byte 0
oldborder: .byte 0
fg: .byte 0
phase: .byte 0
borderonly: .byte 0
last: .byte 0
