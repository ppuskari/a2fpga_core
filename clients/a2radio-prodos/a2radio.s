; A2RADIO A2, NMOS 6502, ProDOS SYS at $2000.
; Uses existing ROMless mailbox. No Apple-side network stack or audio decode.
.setcpu "6502"
.macpack longbranch
.segment "CODE"
COUT=$FDED
MLI=$BF00
KBD=$C000
STROBE=$C010
MB_ARM=$21 ; MEDIA_CMD_M2_ARM (not CAPS $20)
.macro PRINT label
    lda #<label
    ldx #>label
    jsr print
.endmacro
entry:
    cld
    PRINT slotmsg
    jsr key
    cmp #'1'
    jcc quitjump
    cmp #'8'
    jcs quitjump
    sec
    sbc #'0'
    asl
    asl
    asl
    asl
    ora #$80
    sta rd+1
    sta wr+1
    ldx #0
    jsr rd
    cmp #'M'
    jne nomail
    ldx #1
    jsr rd
    cmp #'B'
    jne nomail
    ldx #2
    jsr rd
    cmp #1
    jne nomail
    ldx #15
    jsr rd
    cmp #$a5
    jne nomail
    lda #$50
    jsr cmd
    jcs nomail
    cmp #$5b
    jne nomail
    ; Same explicit Videx/native 80-column path as NTPDIAG.SYSTEM.
    lda $bf98
    jpl videx
    sta $c00a
    jsr $c300
    lda #$92
    jsr out
    jmp start
videx:
    bit $cfff
    lda #$8c
    jsr $c300
start:
    PRINT banner
    lda #$24
    sta op
    lda #0
    sta req_len
    jsr rpc
    jcs offline
    lda reply_len
    cmp #40
    jne offline
    lda reply
    cmp #1
    jne offline
    lda reply+1
    cmp #1
    jne offline
    lda reply+3
    cmp #3
    jne offline
    lda reply+2
    sta features
    PRINT gateway
    ldx #8
:   lda reply,x
    jsr out
    inx
    cpx #40
    bne :-
    jsr nl
    jmp resetpage
nomail:
    PRINT missing
quitjump:
    jmp quit
offline:
    PRINT err
    jmp quit
resetpage:
    lda #0
    sta offset
    sta offset+1
browse:
    lda #0
    sta count
    lda view
    sta op
    lda offset+1
    sta req
    lda offset
    sta req+1
    ldx #0
:   cpx querylen
    beq :+
    lda query,x
    sta req+2,x
    inx
    bne :-
:   txa
    clc
    adc #2
    sta req_len
    jsr rpc
    bcc :+
    jmp failed
:   lda reply_len
    cmp #5
    bcs :+
    jmp failed
:   lda reply
    cmp offset+1
    jne failed
    lda reply+1
    cmp offset
    jne failed
    lda reply+4
    cmp #4
    jcs failed
    tax
    lda lengths,x
    cmp reply_len
    jne failed
    stx count
    lda reply+2
    sta total+1
    lda reply+3
    sta total
    PRINT listmsg
    ldy #0
render:
    cpy count
    jeq menu
    tya
    clc
    adc #'1'
    jsr out
    lda #' '
    jsr out
    ldx starts,y
    txa
    clc
    adc #6
    tax
    lda #40
    sta chars
:   lda reply,x
    jsr out
    inx
    dec chars
    bne :-
    lda #' '
    jsr out
    lda #20
    sta chars
:   lda reply,x
    jsr out
    inx
    dec chars
    bne :-
    jsr nl
    iny
    jmp render
failed:
    lda #0
    sta count
    PRINT err
menu:
    PRINT menumsg
choose:
    jsr key
    cmp #'Q'
    bne :+
    jmp quit
:   cmp #$1b
    bne :+
    jmp quit
:   cmp #'S'
    bne :+
    jmp search
:   cmp #'C'
    bne :+
    lda #0
    sta querylen
    jmp resetpage
:   cmp #'V'
    bne :+
    lda #$26
    jmp profileview
:   cmp #'H'
    bne :+
    lda #$27
    jmp profileview
:   cmp #'A'
    bne :+
    lda #1
    jmp favorite
:   cmp #'D'
    bne :+
    lda #0
    jmp favorite
:   cmp #'F'
    bne :+
    jmp previous
:   cmp #'G'
    bne :+
    jmp nextpage
:   cmp #'K'
    bne :+
    lda #$54
    jsr cmd
    jcs failed
    cmp #0
    jne failed
    PRINT stopping
    jmp menu
:   cmp #'I'
    bne :+
    jmp info
:   cmp #'1'
    jcc choose
    cmp #'4'
    jcs choose
    sec
    sbc #'1'
    cmp count
    jcs choose
    tay
    ldx starts,y
    ldy #0
:   lda reply,x
    sta req,y
    inx
    iny
    cpy #4
    bne :-
    lda #$22
    sta op
    lda #4
    sta req_len
    jsr rpc
    jcs selbad
    lda reply_len
    cmp #4
    jne selbad
    ldx #3
:   lda reply,x
    cmp req,x
    jne selbad
    dex
    bpl :-
    lda #$53
    jsr cmd
    jcs selbad
    cmp #0
    jne selbad
    PRINT queued
    jmp browse
selbad:
    PRINT err
    jmp browse
profileview:
    pha
    lda features
    and #$18
    cmp #$18
    beq :+
    pla
    jmp unsupported
:   pla
setview:
    sta view
    lda #0
    sta querylen
    jmp resetpage
favorite:
    sta favval
    lda features
    and #8
    jeq unsupported
    lda count
    jeq choose
    PRINT favprompt
    jsr key
    sec
    sbc #'1'
    cmp count
    jcs menu
    tay
    ldx starts,y
    ldy #0
:   lda reply,x
    sta req,y
    inx
    iny
    cpy #4
    bne :-
    lda favval
    sta req+4
    lda #5
    sta req_len
    lda #$28
    sta op
    jsr rpc
    jcs selbad
    lda reply_len
    cmp #5
    jne selbad
    ldx #4
:   lda reply,x
    cmp req,x
    jne selbad
    dex
    bpl :-
    PRINT saved
    jmp resetpage
unsupported:
    PRINT oldgateway
    jmp menu
previous:
    lda offset
    ora offset+1
    jeq choose
    sec
    lda offset
    sbc #3
    sta offset
    lda offset+1
    sbc #0
    sta offset+1
    jmp browse
nextpage:
    lda count
    cmp #3
    jne choose
    clc
    lda offset
    adc #3
    tax
    lda offset+1
    adc #0
    jcs choose
    cmp total+1
    jcc advance
    jne choose
    cpx total
    jcs choose
advance:
    sta offset+1
    stx offset
    jmp browse
search:
    lda #$25
    sta view
    PRINT searchmsg
    lda #0
    sta querylen
type:
    jsr key
    cmp #13
    bne :+
    jsr nl
    jmp resetpage
:   cmp #$1b
    bne :+
    lda #0
    sta querylen
    jmp resetpage
:   cmp #8
    bne :+
    ldx querylen
    jeq type
    dec querylen
    jsr out
    lda #' '
    jsr out
    lda #8
    jsr out
    jmp type
:   cmp #32
    jcc type
    cmp #127
    jcs type
    ldx querylen
    cpx #64
    jcs type
    sta query,x
    inc querylen
    jsr out
    jmp type
info:
    lda #$23
    sta op
    lda #0
    sta req_len
    jsr rpc
    jcs infobad
    lda reply_len
    cmp #8
    jne infobad
    PRINT selmsg
    ldx #0
:   lda reply,x
    jsr hex
    inx
    cpx #4
    bne :-
    PRINT activemsg
    ldx #4
:   lda reply,x
    jsr hex
    inx
    cpx #8
    bne :-
    jsr nl
    jmp browse
infobad:
    PRINT err
    jmp browse
; RPC uses ARM and bounded submit/poll. Never claim success before reply.
rpc:
    lda #MB_ARM
    jsr cmd
    jcs rpcbad
    cmp #0
    jne rpcbad
    ldx #5
    lda op
    jsr wr
    ldy #0
:   cpy req_len
    beq :+
    lda req,y
    jsr wr
    iny
    bne :-
:   lda #$51
    jsr cmd
    jcs rpcbad
    cmp #0
    jne rpcbad
    lda #0
    sta polls
    lda #4
    sta polls+1
poll:
    lda #$52
    jsr cmd
    jcs rpcbad
    cmp #$f0
    jne got
    dec polls
    jne poll
    dec polls+1
    jne poll
rpcbad:
    sec
    rts
got:
    cmp #0
    jne rpcbad
    ldx #3
    jsr rd
    jpl rpcbad
    ldx #5
    jsr rd
    cmp #225
    jcs rpcbad
    sta reply_len
    jeq rpcbad
    ldy #0
:   ldx #3
    jsr rd
    jpl rpcbad
    ldx #5
    jsr rd
    sta reply,y
    iny
    cpy reply_len
    bne :-
    clc
    rts
cmd:
    pha
    jsr idle
    bcc :+
    pla
    sec
    rts
:   ldx #10
    jsr rd
    clc
    adc #1
    sta seq
    pla
    ldx #4
    jsr wr
    jsr idle
    jcs rpcbad
    ldx #11
    jsr rd
    cmp seq
    jne rpcbad
    ldx #12
    jsr rd
    clc
    rts
idle:
    lda #0
    sta waitlo
    sta waithi
:   ldx #3
    jsr rd
    and #4
    beq :+
    dec waitlo
    bne :-
    dec waithi
    bne :-
    sec
    rts
:   clc
    rts
rd: lda $c0b0,x
    rts
wr: sta $c0b0,x
    rts
key:
    lda KBD
    jpl key
    bit STROBE
    and #$7f
    cmp #'a'
    bcc :+
    cmp #'z'+1
    bcs :+
    and #$df
:   rts
out:
    ; preserve index registers across native and Videx COUT.
    ora #$80
    pha
    txa
    pha
    tya
    pha
    tsx
    lda $0103,x
    jsr COUT
    pla
    tay
    pla
    tax
    pla
    rts
nl: lda #13
    jmp out
print:
    sta pchar+1
    stx pchar+2
pchar:
    lda $ffff
    beq :+
    jsr out
    inc pchar+1
    jne pchar
    inc pchar+2
    jmp pchar
:   rts
hex:
    pha
    lsr
    lsr
    lsr
    lsr
    jsr nibble
    pla
    and #15
nibble:
    cmp #10
    bcc :+
    adc #6
:   adc #'0'
    jmp out
quit:
    jsr MLI
    .byte $65
    .word qp
    jmp $ff69
qp: .byte 4,0
    .word 0
    .byte 0
    .word 0
slotmsg: .byte 13,"A2RADIO A2 - MAILBOX SLOT (1-7)? ",0
missing: .byte 13,"M10 RESOURCE MAILBOX NOT FOUND.",13,0
banner: .byte 13,"A2RADIO A2 / A2XBUS RESOURCE CLIENT",13,0
gateway: .byte "GATEWAY: ",0
listmsg: .byte 13,"STATION                                  GENRE",13,0
menumsg: .byte "1-3 PLAY S SEARCH C CATALOG F/G PAGE I INFO K STOP Q QUIT",13,"V FAVORITES H HISTORY A ADD FAVORITE D REMOVE FAVORITE",13,0
favprompt: .byte "FAVORITE STATION (1-3, ESC CANCEL)? ",0
saved: .byte "FAVORITES UPDATED.",13,0
oldgateway: .byte "GATEWAY DOES NOT SUPPORT PROFILES.",13,0
searchmsg: .byte "SEARCH: ",0
err: .byte 13,"RESOURCE ERROR / BUSY / NO GATEWAY.",13,0
queued: .byte "PLAY REQUESTED. I = GATEWAY STATUS.",13,0
stopping: .byte "STOP REQUESTED.",13,0
selmsg: .byte "SELECTED ID: ",0
activemsg: .byte " ACTIVE ID: ",0
starts: .byte 5,71,137
lengths: .byte 5,71,137,203
view: .byte $25
features: .byte 0
favval: .byte 0
count: .byte 0
offset: .word 0
total: .word 0
querylen: .byte 0
query: .res 64,0
op: .byte 0
req_len: .byte 0
req: .res 66,0
reply_len: .byte 0
reply: .res 224,0
seq: .byte 0
polls: .word 0
waitlo: .byte 0
waithi: .byte 0
chars: .byte 0
