; A2RADIO A5, NMOS 6502, ProDOS SYS at $2000.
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
    lda #1
    sta display_ready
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
    ldx #31
:   lda reply+8,x
    sta identity,x
    dex
    bpl :-
    jsr profile_load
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
    lda $bf98
    bpl :+
    lda #$8c
    jsr out
    PRINT banner
    PRINT gateway
    ldx #0
@show_gateway:
    lda identity,x
    jsr out
    inx
    cpx #32
    bne @show_gateway
    jsr nl
:   lda offset
    sta screen_base
    lda offset+1
    sta screen_base+1
    lda #0
    sta page_count
fetch_batch:
    lda #0
    sta count
    lda view
    cmp #$25
    jne browse_local
    sta op
    lda offset+1
    sta req
    lda offset
    sta req+1
    ldy #2
    lda provider
    beq copyquery
    lda #'@'
    sta req+2
    lda provider
    sta req+3
    lda #':'
    sta req+4
    ldy #5
copyquery:
    ldx #0
:   cpx querylen
    beq :+
    cpy #66
    beq :+
    lda query,x
    sta req,y
    inx
    iny
    bne :-
:   sty req_len
    jsr rpc
    bcc :+
    jmp failed
:   lda provider
    beq parse_page
    lda reply_len
    cmp #5
    bne parse_page
    lda reply+2
    cmp #$ff
    bne parse_page
    lda reply+3
    cmp #$ff
    beq dirpending
    cmp #$fe
    bne parse_page
    PRINT dirfailed
    jmp abandon_screen
dirpending:
    PRINT dirwaiting
    jmp abandon_screen
parse_page:
    lda reply_len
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
    lda page_count
    bne :+
    PRINT listmsg
:   ldy #0
render:
    cpy count
    jeq batch_done
    sty row_index
    ldx starts,y
    lda page_count
    asl
    asl
    tay
    lda #4
    sta chars
:   lda reply,x
    sta page_ids,y
    inx
    iny
    dec chars
    bne :-
    ldy row_index
    lda page_count
    inc page_count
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
batch_done:
    lda page_count
    cmp #9
    bcs finish_screen
    lda count
    cmp #3
    bne finish_screen
    clc
    lda offset
    adc #3
    tax
    lda offset+1
    adc #0
    bcs finish_screen
    cmp total+1
    bcc more_batch
    bne finish_screen
    cpx total
    bcs finish_screen
more_batch:
    sta offset+1
    stx offset
    jmp fetch_batch
finish_screen:
    lda page_count
    sta count
    jmp restore_base
failed:
    PRINT err
abandon_screen:
    lda #0
    sta count
restore_base:
    lda screen_base
    sta offset
    lda screen_base+1
    sta offset+1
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
    sta provider
    lda #$25
    jmp setview
:   cmp #'B'
    bne :+
    lda #'B'
    jmp liveview
:   cmp #'E'
    bne :+
    lda #'I'
    jmp liveview
:   cmp #'U'
    bne :+
    jmp browse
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
    cmp #'9'+1
    jcs choose
    sec
    sbc #'1'
    cmp count
    jcs choose
    asl
    asl
    tax
    ldy #0
:   lda page_ids,x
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
    jsr note_history
    jmp browse
selbad:
    PRINT err
    jmp browse
liveview:
    pha
    lda features
    bmi :+
    pla
    PRINT nodirectory
    jmp menu
:   pla
    sta provider
    lda #$25
    jmp setview
profileview:
    pha
    lda features
    and #$20
    bne :+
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
    lda count
    jeq choose
    PRINT favprompt
    jsr key
    sec
    sbc #'1'
    cmp count
    jcs menu
    asl
    asl
    tax
    ldy #0
:   lda page_ids,x
    sta req,y
    inx
    iny
    cpy #4
    bne :-
    lda #0
    jsr select_list
    jsr find_id
    lda favval
    beq fav_delete
    bcc fav_done
    lda listcount
    cmp #12
    jcs fav_full
    ldx listend
    ldy #0
:   lda req,y
    sta profile_ids,x
    inx
    iny
    cpy #4
    bne :-
    inc listcount
    jmp fav_changed
fav_delete:
    bcs fav_done
    jsr delete_id
fav_changed:
    jsr store_count
    jsr profile_save
fav_done:
    PRINT saved
    jmp resetpage
fav_full:
    PRINT fullmsg
    jmp menu
unsupported:
    PRINT oldgateway
    jmp menu

; Local lists hold up to 12 IDs each. Gateway LOOKUP resolves names only.
select_list:
    sta listwhich
    tax
    lda profile_counts,x
    sta listcount
    lda listbases,x
    sta listbase
    jsr calc_end
    rts
calc_end:
    lda listcount
    asl
    asl
    clc
    adc listbase
    sta listend
    rts
store_count:
    ldx listwhich
    lda listcount
    sta profile_counts,x
    rts
find_id:
    ldx listbase
find_next:
    cpx listend
    beq find_missing
    lda profile_ids,x
    cmp req
    bne find_skip
    lda profile_ids+1,x
    cmp req+1
    bne find_skip
    lda profile_ids+2,x
    cmp req+2
    bne find_skip
    lda profile_ids+3,x
    cmp req+3
    bne find_skip
    clc
    rts
find_skip:
    inx
    inx
    inx
    inx
    bne find_next
find_missing:
    sec
    rts
delete_id:
    ; X points to matching ID. Shift only bytes within this list.
    stx listpos
    txa
    clc
    adc #4
    tay
:   cpy listend
    beq :+
    lda profile_ids,y
    sta profile_ids,x
    iny
    inx
    bne :-
:   dec listcount
    jsr calc_end
    rts
note_history:
    ; History records an accepted local play request, not verified sound.
    lda #1
    jsr select_list
    jsr find_id
    bcs :+
    jsr delete_id
:   lda listcount
    cmp #12
    bcc :+
    dec listcount
    jsr calc_end
:   ldx listend
history_shift:
    cpx listbase
    beq history_insert
    dex
    lda profile_ids,x
    sta profile_ids+4,x
    jmp history_shift
history_insert:
    ldx listbase
    ldy #0
:   lda req,y
    sta profile_ids,x
    inx
    iny
    cpy #4
    bne :-
    inc listcount
    jsr store_count
    jsr profile_save
    rts

browse_local:
    lda view
    sec
    sbc #$26
    jsr select_list
    lda offset+1
    jne failed
    lda offset
    cmp listcount
    jcs empty_local
    lda listcount
    sec
    sbc offset
    cmp #4
    bcc :+
    lda #3
:   sta local_count
    asl
    asl
    sta req_len
    lda offset
    asl
    asl
    clc
    adc listbase
    tax
    ldy #0
:   lda profile_ids,x
    sta req,y
    inx
    iny
    cpy req_len
    bne :-
    lda #$2b
    sta op
    jsr rpc
    jcs failed
    lda reply+4
    cmp local_count
    jne failed
    tax
    lda lengths,x
    cmp reply_len
    jne failed
    ; Validate all returned IDs before allowing selection.
    ldx #0
    ldy #0
lookup_check:
    cpx local_count
    beq local_header
    stx listpos
    lda starts,x
    tax
:   lda reply,x
    cmp req,y
    jne failed
    inx
    iny
    tya
    and #3
    bne :-
    ldx listpos
    inx
    bne lookup_check
empty_local:
    lda #5
    sta reply_len
    lda #0
    sta reply+4
local_header:
    lda #0
    sta reply
    sta reply+2
    lda offset
    sta reply+1
    lda listcount
    sta reply+3
    jmp parse_page

; Relative file in current ProDOS prefix. Never overwrite an invalid
; or differently named gateway's existing profile. Read-only uses RAM.
profile_load:
    jsr MLI
    .byte $c8
    .word open_pb
    bcc profile_read
    cmp #$46
    jeq new_profile
    jmp profile_invalid
profile_read:
    lda open_ref
    sta read_ref
    sta close_ref
    jsr MLI
    .byte $ca
    .word read_pb
    php
    jsr MLI
    .byte $cc
    .word close_pb
    plp
    jcs profile_invalid
    lda read_actual
    cmp #<PROFILE_SIZE
    jne profile_invalid
    lda read_actual+1
    cmp #>PROFILE_SIZE
    bne profile_invalid
    ldx #3
:   lda profile,x
    cmp profile_magic,x
    bne profile_invalid
    dex
    bpl :-
    ldx #31
:   lda profile_gateway,x
    cmp identity,x
    bne profile_invalid
    dex
    bpl :-
    lda profile_counts
    cmp #13
    bcs profile_invalid
    lda profile_counts+1
    cmp #13
    bcs profile_invalid
    lda #1
    sta profile_exists
    rts
profile_invalid:
    lda #0
    sta profile_writable
    PRINT prefsbad
new_profile:
    ldx #3
:   lda profile_magic,x
    sta profile,x
    dex
    bpl :-
    ldx #31
:   lda identity,x
    sta profile_gateway,x
    dex
    bpl :-
    lda #0
    sta profile_counts
    sta profile_counts+1
    rts
profile_save:
    lda profile_writable
    jeq prefs_unsaved
    lda profile_exists
    bne save_open
    jsr MLI
    .byte $c0
    .word create_pb
    jcs prefs_unsaved
    lda #1
    sta profile_exists
save_open:
    jsr MLI
    .byte $c8
    .word open_pb
    bcs prefs_unsaved
    lda open_ref
    sta write_ref
    sta close_ref
    jsr MLI
    .byte $cb
    .word write_pb
    php
    jsr MLI
    .byte $cc
    .word close_pb
    bcs close_error
    plp
    bcs prefs_unsaved
    lda write_actual
    cmp #<PROFILE_SIZE
    jne prefs_unsaved
    lda write_actual+1
    cmp #>PROFILE_SIZE
    bne prefs_unsaved
    rts
close_error:
    plp
prefs_unsaved:
    PRINT prefswarn
    rts
previous:
    lda offset
    ora offset+1
    jeq choose
    sec
    lda offset
    sbc #9
    sta offset
    lda offset+1
    sbc #0
    sta offset+1
    jmp browse
nextpage:
    lda count
    cmp #9
    jne choose
    clc
    lda offset
    adc #9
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
    cpx #61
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
    ; The compact search alias fits the existing MCU allowlist and buffer.
    lda #$25
    sta op
    lda #0
    sta req
    sta req+1
    lda #'@'
    sta req+2
    lda #'N'
    sta req+3
    lda #':'
    sta req+4
    lda #5
    sta req_len
    jsr rpc
    bcs no_title
    lda reply_len
    cmp #71
    bne no_title
    lda reply+4
    cmp #1
    bne no_title
    PRINT titlemsg
    ldx #11
:   lda reply,x
    jsr out
    inx
    cpx #71
    bne :-
    jsr nl
no_title:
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
    lda display_ready
    beq :+
    lda $0103,x
    jsr native_out
    jmp @restore
:   lda $0103,x
    jsr COUT
@restore:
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
slotmsg: .byte 13,"A2RADIO A5 - MAILBOX SLOT (1-7)? ",0
missing: .byte 13,"M10 RESOURCE MAILBOX NOT FOUND.",13,0
banner: .byte 13,"A2RADIO A7R2 / A2XBUS RESOURCE CLIENT",13,0
gateway: .byte "GATEWAY: ",0
listmsg: .byte 13,"STATION                                  GENRE",13,0
menumsg: .byte "1-9 PLAY S SEARCH C CATALOG F/G PAGE I INFO K STOP Q QUIT",13,"B RADIO BROWSER E INTERNET-RADIO U REFRESH",13,"V FAVORITES H HISTORY A ADD FAVORITE D REMOVE FAVORITE",13,0
dirwaiting: .byte "LIVE DIRECTORY FETCHING. U REFRESH.",13,0
dirfailed: .byte "LIVE DIRECTORY FAILED. TRY AGAIN AFTER CACHE EXPIRES.",13,0
nodirectory: .byte "LIVE DIRECTORY NOT ENABLED.",13,0
favprompt: .byte "FAVORITE STATION (1-9, ESC CANCEL)? ",0
saved: .byte "LOCAL FAVORITES UPDATED.",13,0
fullmsg: .byte "12 FAVORITES MAXIMUM.",13,0
prefsbad: .byte "PROFILE UNAVAILABLE OR DIFFERENT GATEWAY; RAM ONLY.",13,0
prefswarn: .byte "LOCAL PROFILE NOT SAVED; RAM ONLY.",13,0
oldgateway: .byte "GATEWAY DOES NOT SUPPORT STATION LOOKUP.",13,0
searchmsg: .byte "SEARCH: ",0
err: .byte 13,"RESOURCE ERROR / BUSY / NO GATEWAY.",13,0
queued: .byte "PLAY REQUESTED. I = GATEWAY STATUS.",13,0
stopping: .byte "STOP REQUESTED.",13,0
selmsg: .byte "SELECTED ID: ",0
activemsg: .byte " ACTIVE ID: ",0
titlemsg: .byte "NOW: ",0
starts: .byte 5,71,137
lengths: .byte 5,71,137,203
display_ready: .byte 0
provider: .byte 0
view: .byte $25
features: .byte 0
favval: .byte 0
count: .byte 0
page_count: .byte 0
row_index: .byte 0
screen_base: .word 0
page_ids: .res 36,0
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

listbases: .byte 0,48
listwhich: .byte 0
listcount: .byte 0
listbase: .byte 0
listend: .byte 0
listpos: .byte 0
local_count: .byte 0
identity: .res 32,0
profile_writable: .byte 1
profile_exists: .byte 0
profile_magic: .byte "AR3",1
profile:
    .byte "AR3",1
profile_gateway: .res 32,0
profile_counts: .byte 0,0
profile_ids: .res 96,0
PROFILE_SIZE=*-profile
profile_path: .byte 12,"A2RADIO.PREF"
create_pb: .byte 7
    .word profile_path
    .byte $c3,$06
    .word 0
    .byte 1
    .word 0,0
open_pb: .byte 3
    .word profile_path,io_buffer
open_ref: .byte 0
read_pb: .byte 4
read_ref: .byte 0
    .word profile,PROFILE_SIZE
read_actual: .word 0
write_pb: .byte 4
write_ref: .byte 0
    .word profile,PROFILE_SIZE
write_actual: .word 0
close_pb: .byte 1
close_ref: .byte 0
.align $100
io_buffer: .res 1024,0

.include "native_text.inc"
