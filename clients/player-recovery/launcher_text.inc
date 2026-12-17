; Resident launcher already preserves A/X/Y around this call.
; Keep its original 6-page relocation, and leave Videx/40-column alone.
native_out:
    pha
    lda $bf98
    bpl @pass
    pla
    cmp #$8c
    beq @clear
    cmp #$8d
    beq @line
    jmp $fded
@pass:
    pla
    jmp $fded
@clear:
    lda #0
    sta row
    lda #$8c
    jsr $fded
    lda #$99
    jmp $fded
@line:
    inc row
    lda row
    cmp #24
    bcs @clear
    lda #$99
    jsr $fded
    lda row
    sta count
:   lda #$8a
    jsr $fded
    dec count
    bne :-
    rts
row: .byte 0
count: .byte 0
