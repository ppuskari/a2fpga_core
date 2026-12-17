; Native IIe/IIgs BASICOUT screen discipline, based on working MOD controls.
; II/II+ retains original COUT and PRBYTE behavior. No direct AUX writes.
native_out:
    php
    pha
    txa
    pha
    tya
    pha
    tsx
    lda $0103,x
    sta nt_char
    lda $bf98
    bpl nt_pass
    lda nt_char
    and #$7f
    cmp #$0c
    beq nt_clear_cmd
    cmp #$0d
    beq nt_cr
    cmp #$08
    beq nt_back
    cmp #$20
    bcc nt_pass
    jsr nt_init
    lda nt_col
    cmp #79
    bcc :+
    jsr nt_line
:   lda nt_char
    ora #$80
    jsr $fded
    inc nt_col
    jmp nt_restore
nt_cr:
    jsr nt_init
    jsr nt_line
    jmp nt_restore
nt_clear_cmd:
    jsr nt_clear
    jmp nt_restore
nt_back:
    lda nt_col
    beq nt_restore
    dec nt_col
nt_pass:
    lda nt_char
    jsr $fded
nt_restore:
    pla
    tay
    pla
    tax
    pla
    plp
    rts
nt_init:
    lda nt_ready
    bne :+
    jsr nt_clear
:   rts
nt_clear:
    lda #1
    sta nt_ready
    lda #0
    sta nt_row
    sta nt_col
    lda #$8c
    jsr $fded
    lda #$99
    jmp $fded
nt_line:
    lda #0
    sta nt_col
    inc nt_row
    lda nt_row
    cmp #24
    bcc :+
    jmp nt_clear
:   lda #$99
    jsr $fded
    lda nt_row
    sta nt_count
:   lda #$8a
    jsr $fded
    dec nt_count
    bne :-
    rts
native_hex:
    pha
    lda $bf98
    bmi :+
    pla
    jmp $fdda
:   pla
    pha
    lsr
    lsr
    lsr
    lsr
    jsr nt_nibble
    pla
    pha
    and #$0f
    jsr nt_nibble
    pla
    rts
nt_nibble:
    cmp #10
    bcc :+
    adc #6
:   adc #$b0
    jmp native_out
nt_char: .byte 0
nt_ready: .byte 0
nt_row: .byte 0
nt_col: .byte 0
nt_count: .byte 0
