; A7R4: failed track stays selected and the jukebox remains armed.
; Caller supplies message address. The current path remains in $4fcf.
ntp_juke_pause:
    jsr $652a
@key:
    jsr $4901
    cmp #$0d
    bne @not_enter
    jmp NTP_RESTART
@not_enter:
    cmp #$1b
    bne @key
    jmp NTP_STOP_TO_PICKER

; Direct-start F0: existing bounded restage allowance.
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

; Demand cache: a failed read leaves the victim tag invalid.
; $4f58 recalculates the requested pattern; $581e reconstructs
; its source offset. Retry whole demand loads, never partial data.
ntp_cache_retry:
    lda #6                ; initial try plus at most five retries
    sta ntp_retry_left
@again:
    jsr $4f58
    bcc @done
    dec ntp_retry_left
    bne @again
@done:
    rts
ntp_retry_left: .byte 0
