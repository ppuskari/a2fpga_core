; R7: after bounded failure retries, stop auto-advance and return to picker.
; Index $6589 is untouched; successful completion still takes original path.
ntp_juke_pause:
    lda #0
    sta $658e
    lda #$f0
    ldx #$65
    jsr $652a
    rts
