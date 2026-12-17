; Exact known overlay ABI; redraw each native directory from home.
radio_browse:
    lda $bf98
    bpl @resume
    lda #$8c
    jsr native_out
    lda #$36
    ldx #$2a
    jsr $294c
    lda #$5b
    ldx #$2a
    jsr $294c
    ldx #0
:   lda $2eb7,x
    jsr $2933
    inx
    cpx #32
    bne :-
    jsr $2947
@resume:
    lda $2d3f
    jmp $20ec
