; R7: after bounded failure retries, stop auto-advance and return to picker.
; Index $6589 is untouched; successful completion still takes original path.
ntp_juke_pause:
    lda #0
    sta $658e
    lda #$f0
    ldx #$65
    jsr $652a
    rts

; Direct-start F0 denotes busy, not an invalid file. It has the same
; bounded restage allowance as F2 verification failure.
ntp_start_result:
    cmp #0
    beq start_ok
    cmp #$f0
    bne start_error
    lda $6595
    cmp #5
    bcs start_error
    lda #1
    sta $6594
start_error:
    sec
    rts
start_ok:
    jmp $5fd2
