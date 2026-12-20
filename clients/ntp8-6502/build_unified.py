#!/usr/bin/env python3
"""Build the recovered NMOS player and replace just the two NTP files in A7R6."""
import hashlib, subprocess, sys, tempfile
from pathlib import Path
HERE=Path(__file__).resolve().parent
REC=HERE.parent/"player-recovery"
sys.path.insert(0,str(REC))
import patch_native as disk

def replace(s,a,b):
    assert s.count(a)==1,repr(a)
    return s.replace(a,b,1)
def span(s,a,b,body):
    assert s.count(a)==s.count(b)==1,(a,b)
    l=s.index(a); r=s.index(b,l)
    return s[:l]+body+s[r:]
def header(label,mode):
    return f'.include "abi.inc"\n    jmp {label}\n    .byte "A2U1",{mode}\n{label}:\n'
def overlay(s):
    # Replace only setup and return plumbing. Preserve all playback code.
    s=span(s,'entry:\n','setup_start:\n',header('entry',1)+'''    cld
    lda U_MEDIA
    asl
    asl
    asl
    asl
    sta mailbox_offset
    ora #$80
    sta mb_base
    jsr patch_mailbox
    lda U_DOC
    asl
    asl
    asl
    asl
    sta slot_offset
    lda U_COPY
    sta mcu_copy
    lda U_STALE
    sta stale_allowed
    lda U_CACHE
    beq setup_start
    cmp #2
    beq :+
    lda #0
    beq :++
:   lda #1
:   sta aux_prefetch_enabled
    jsr aux_consent
    jmp setup_start
choose:
    jsr key
    jmp quit
''')
    s=span(s,'mailbox_choose:\n','mb_patch_loop:\n','patch_mailbox:\n    ldx #0\n')
    s=replace(s,'mb_choice_done:\n    jmp setup_show','    rts')
    s=span(s,'    jsr MLI\n    .byte $65\n    .word quit_params\n','; Y=DOC register, A=value.', '    jmp U_RETURN\n')
    return s

def compatibility(s):
    # 34 records fit in a one-byte normalized-header offset even for eight
    # tracks (9 + 8 + 34*7 = 255). Keep the ceiling explicit; no wraparound.
    for name in ('inst_page','inst_vol','inst_fine','inst_len_lo','inst_len_hi',
                 'inst_rts','inst_ctl','inst_mask','inst_kind','inst_partner',
                 'stream_len_hi','stream_pos_lo','stream_pos_mid','stream_pos_hi',
                 'stream_end_lo','stream_end_mid','stream_end_hi','stream_loop_lo',
                 'stream_loop_mid','stream_loop_hi'):
        s=replace(s,name+': .res 32,0',name+': .res 35,0')
    s=replace(s,'    lda song+6\n    bne :+\n    jmp score_invalid\n:\n    cmp #32',
                '    lda song+6\n    bne :+\n    jmp score_invalid\n:\n    cmp #35')
    s=replace(s,'    lda song+6\n    bne :+\n    jmp invalid\n:\n    cmp #32',
                '    lda song+6\n    bne :+\n    jmp invalid\n:\n    cmp #35')
    s=replace(s,'    ldx #31\nreset_lengths:\n    sta stream_len_hi,x\n    sta played_orders,x',
                '    ldx #34\nreset_lengths:\n    sta stream_len_hi,x\n    cpx #32\n    bcs :+\n    sta played_orders,x\n:')
    # The player always emits to canonical hardware pairs (2*track).
    # Validate the source allocation but keep the per-track single/pair flag.
    # Reuse inst_mask as a 32-entry occupancy map only during normalization.
    s=replace(s,'norm_tracks:\n    lda #0\n    sta norm_index','''norm_tracks:
    lda #0
    sta norm_index
    ldy #31
norm_clear_osc:
    sta inst_mask,y
    dey
    bpl norm_clear_osc''')
    s=span(s,'    ; Resident preview preserves canonical oscillator mapping,','next_norm_track:\n','''    ; Allocate independent canonical pairs, preserving single/paired intent.
    ; Source oscillator identities must be in range, non-overlapping,
    ; and paired bases must be even on the DOC.
    lda STAGE+2
    and #$7f
    cmp #32
    bcs norm_map_bad
    tay
    lda inst_mask,y
    bne norm_map_bad
    lda #1
    sta inst_mask,y
    lda STAGE+2
    asl
    lda #0
    rol
    sta track_pair,x
    beq next_norm_track
    tya
    and #1
    bne norm_map_bad
    iny
    lda inst_mask,y
    bne norm_map_bad
    lda #1
    sta inst_mask,y
    bne next_norm_track
norm_map_bad:
    jmp norm_error_near
''')
    # Format diagnostics specify the preflight region without changing the
    # mailbox error capture. 01=header/count, 02=track map, 03=instrument
    # records, 04=extent/orders, 05=pattern, 06=sample verification.
    s=replace(s,'    ; Read the fixed header, then only instrument/order/pattern data.',
                '    lda #1\n    sta fmt_rule\n    ; Read the fixed header, then only instrument/order/pattern data.')
    s=replace(s,'norm_tracks:\n    lda #0','norm_tracks:\n    lda #2\n    sta fmt_rule\n    lda #0')
    s=replace(s,'    lda #0\n    sta norm_index\n    lda song+5\n    clc\n    adc #9\n    sta norm_dest',
                '    lda #3\n    sta fmt_rule\n    lda #0\n    sta norm_index\n    lda song+5\n    clc\n    adc #9\n    sta norm_dest')
    s=replace(s,'    ; Existing record operands use song+13; offset by 4 for eight tracks.',
                '    lda #3\n    sta fmt_rule\n    ; Existing record operands use song+13; offset by 4 for eight tracks.')
    s=replace(s,'extent_check:\n    ; 24-bit exact EOF',
                'extent_check:\n    lda #4\n    sta fmt_rule\n    ; 24-bit exact EOF')
    s=replace(s,'    lda #12\n    jsr phase_marker\n    lda cache_mode',
                '    lda #5\n    sta fmt_rule\n    lda #12\n    jsr phase_marker\n    lda cache_mode')
    s=replace(s,'    jsr validate_sample_stream\n    bcc :+',
                '    lda #6\n    sta fmt_rule\n    jsr validate_sample_stream\n    bcc :+')
    s=replace(s,'fmt_diag_msg: .byte "EOF(HML)/INST: ",0',
                'fmt_rule: .byte 0\nfmt_diag_msg: .byte "EOF/INST/RULE: ",0')
    s=replace(s,'    lda upload_inst\n    jsr native_hex\n    lda #$8d\n    jmp COUT',
                '    lda upload_inst\n    jsr native_hex\n    lda #$a0\n    jsr COUT\n    lda fmt_rule\n    jsr native_hex\n    lda #$8d\n    jmp COUT')
    s=replace(s,'norm_tmp: .byte 0\n','')
    # inst_mask is used only in loader preflight. STAGE+$100 is an already
    # checked free page, and all STAGE reads stop at STAGE+$FF.
    s=replace(s,'inst_mask: .res 35,0','inst_mask = STAGE+$100')
    s=replace(s,'expected_header: .byte "nfc!",0,4,1,0,0','expected_header: .byte "nfc!",0')
    # Recover executable room without changing memory ownership or controls.
    for a,b in (
        ('SLOTS MUST DIFFER.','USE DIFFERENT SLOTS.'),
        ('MEDIA SLOT NOT ACTIVE.','MEDIA SLOT OFF.'),
        ('T1 BUSY. CHECK MB IOSEL.','T1 BUSY: IOSEL?'),
        ('T1 CLEANUP TIMEOUT; IRQ OFF.','T1 TIMEOUT; IRQ OFF.'),
        ('IRQ ALLOC FAILED.','IRQ ALLOC FAIL.'),
        ('VIA TIMEOUT: SHARED/IOSEL.','VIA TIMEOUT.'),
        ('DOC E1 READBACK FAILED.','DOC E1 FAIL.'),
        ('ARPEGGIO OUT OF RANGE.','ARP RANGE.'),
        ('NTP VALIDATED.','NTP VALID.'),
        ('BAD/UNSUPPORTED NTP.','BAD NTP.'),
        ('PRODOS MLI $','MLI $'),
        ('DOC VERIFY FAILED.','DOC VERIFY FAIL.'),
        ('STAGE/BIND FAILED.','STAGE/BIND FAIL.'),
        ('CMD/FLAGS/SEQ/ACK/RC/CAP: ','CMD/FLG/SEQ/ACK/RC/CAP: '),
        ('PATH TOO LONG.','PATH LONG.'),
        ('SD VERIFY. ESC ABORT.','SD VERIFY. ESC.'),
        ('NEED M6C STREAM.','NEED M6C.'),
        ('LEGACY DOC NO VERIFY.','DOC NO VERIFY.'),
        ('STAGE/RC: ','ST/RC: '),
        ('AUX HITS=
        ('RELEASE FAIL: R/RESET.','RELEASE R/RESET.'),
        ('BANKS 1-8 OVERWRITTEN. Y=ENABLE: ','AUX BANKS 1-8 USED. Y? '),
        ('IIE ONLY. BANK 0; NO AUX RAMDISKS.','IIE BANK 0; NO AUX DISK.')):
        s=s.replace(a,b)
    return s

def revised(s):
    s=replace(s,'COUT = $FDED','COUT = native_out').replace('jsr $fdda','jsr native_hex').replace('jmp $fdda','jmp native_hex')
    # Register-preserving console adapter (both native and Videx).
    shim=(REC/'native_text.inc').read_text()
    shim=replace(shim,'    php\n    pha\n    txa\n    pha\n    tya\n    pha\n    tsx\n    lda $0103,x\n    sta nt_char','    php\n    sta nt_char\n    pha\n    txa\n    pha\n    tya\n    pha')
    s=replace(s,'    stx print_index\n    jsr COUT\n    ldx print_index\n    inx\n    bne print_z_load','    jsr COUT\n    inx\n    bne print_z_load')
    # Preserve R6 recovery policies in source, not binary-address patches.
    # Do not let anonymous labels in the new pause handler capture the
    # branches for a successful finish, manual next, or cancelled jukebox.
    s=replace(s,'''    lda browser_juke
    beq :+
    lda play_finished
    bne :+
    PRINT juke_skip_msg
:
    jmp browser_resume''','''    lda browser_juke
    beq juke_resume
    lda play_finished
    bne juke_resume
    PRINT juke_skip_msg
pause_key:
    jsr key
    cmp #13
    bne :+
    jmp play_selected
:
    cmp #$1b
    bne :+
    lda #0
    sta browser_juke
    jmp browser_resume
:
    and #$df
    cmp #'N'
    bne pause_key
juke_resume:
    jmp browser_resume''')
    s=replace(s,'    lda #$3d\n    jsr stream_cmd\n    bcs direct_open_bad\n    cmp #0\n    bne direct_open_bad','''    lda #$3d
    jsr stream_cmd
    bcs direct_open_bad
    cmp #0
    beq :+
    cmp #$f0
    bne direct_open_bad
    lda copy_retry_used
    cmp #5
    bcs direct_open_bad
    lda #1
    sta copy_retry_pending
    bne direct_open_bad
:''')
    assert s.count('jsr select_pattern\n')==2
    s=s.replace('jsr select_pattern\n','jsr select_pattern_retry\n')
    s=replace(s,'    jsr pf_slice\n    bcc :+\n    lda #1\n    sta stream_fault','    jsr pf_slice\n    bcc :+\n    lda #$ff\n    sta pf_target')
    s=replace(s,'    cmp #$08\n    bne :+\n    jmp browser_parent\n:','    cmp #$08\n    beq browser_up\n    cmp #$15\n    beq browser_down')
    s=replace(s,'    jsr reset_song\n    PRINT chosen_msg\n    jsr print_path','    jsr reset_song\n    jsr ui_head\n    PRINT chosen_msg\n    jsr print_path\n    jsr ui_retry')
    s=replace(s,'    PRINT playing_msg\n    inc diag_stage','    jsr ui_play\n    inc diag_stage')
    # Retry accounting remains unchanged; the next framed page displays counts.
    s=replace(s,'    PRINT copy_retry_msg\n    lda copy_retry_used\n    jmp retry_count','    jmp play_attempt')
    s=replace(s,'    PRINT stage_retry_msg\n    lda stage_retry_used\nretry_count:\n    ora #$b0\n    jsr COUT\n    PRINT retry_suffix','')
    s=replace(s,'browser_draw:\n    lda #$8c\n    jsr COUT\n    PRINT picker_title','browser_draw:\n    jsr ui_head\n    PRINT picker_title')
    s=replace(s,'browser_dir_done:\n    jsr browser_cr','browser_dir_done:\n    jsr browser_cr\n    jsr ui_rule')
    s=replace(s,'    PRINT picker_empty\n    jmp browser_draw_done','    PRINT picker_empty\n    inc browser_idx\n    jmp browser_blank')
    s=replace(s,'    ldy browser_len\n    jsr browser_read_byte\n    beq browser_print_end','    ldy browser_len\n    cpy #70\n    bcs browser_print_end\n    jsr browser_read_byte\n    beq browser_print_end')
    s=replace(s,'    bne browser_draw_row\n    jmp browser_draw_done','''    bne browser_draw_row
browser_blank:
    lda browser_idx
    cmp #BROWSE_N
    bcs browser_draw_done
    jsr browser_cr
    inc browser_idx
    bne browser_blank''')
    s=replace(s,'browser_draw_done:\n    PRINT picker_help','browser_draw_done:\n    jsr ui_rule\n    PRINT picker_help')
    s=replace(s,'picker_title: .byte "NINJAPLAY SD LIBRARY",13,"FOLDER: /",0','picker_title: .byte "FOLDER: /",0')
    s=replace(s,'picker_help: .byte 13,"U/D OR ARROWS  RETURN PLAY/OPEN",13,"J JUKE ONCE  R JUKE LOOP  N NEXT",13,"F/G PAGE  B PARENT  L RELOAD  Q QUIT",13,0','picker_help: .byte "U/D OR ARROWS  RETURN PLAY/OPEN",13,"J JUKE ONCE  R LOOP  F/G PAGE",13,"B PARENT  L RELOAD  Q MENU",13,0')
    s=replace(s,'chosen_msg: .byte 13,"LOADING /",0','chosen_msg: .byte "LOADING: /",0')
    s=replace(s,'playing_msg: .byte "PLAYING. ESC/S STOP, N NEXT (JUKE).",13,0','playing_msg: .byte "NOW PLAYING: ",0')
    s=replace(s,'juke_skip_msg: .byte "SKIP FAILED SONG. CHECK FTP GUARD.",13,0','juke_skip_msg: .byte "JUKE PAUSED: ENTER RETRY N NEXT ESC",13,0')
    s=replace(s,'copy_retry_msg: .byte "COPY VERIFY FAILED. RESTAGING ",0','copy_retry_msg: .byte "RETRY COPY ",0')
    s=replace(s,'stage_retry_msg: .byte "STAGING RETRY ",0','stage_retry_msg: .byte "/5 STAGE ",0')
    # Shorten verbose prose, retaining numeric diagnostic fields and outcomes.
    for a,b in [
        ('NTP A6R6 SETUP','NTP SETUP'),('DOC REPLACED','DOC'),('T1 OVERRIDE: TIMER FREE ONLY.','T1 FREE ONLY.'),
        ('IRQ DEALLOC FAIL. RESET REQUIRED.','IRQ FREE FAIL. RESET.'),('NO DOC V1 MIRROR IN SHARED MODE.','NO DOC V1 MIRROR (SHARED).'),
        ('RELEASE FAILED. R RETRY IF BUSY; ELSE RESET.','RELEASE FAIL. R RETRY OR RESET.'),
        ('RETRY SOURCE CHANGED. STOPPED.','RETRY SOURCE CHANGED.'),
        ('LAST TICK PEAK/LATE/SAT/MISS: ','TICK PEAK/LATE/SAT/MISS: '),
        ('MCU SD VERIFY. ESC=ABORT.','SD VERIFY. ESC ABORT.'),
        ('LEGACY DOC: NO VERIFY.','LEGACY DOC NO VERIFY.'),
        ('MEDIA MCU CHECK FAILED.','MEDIA CHECK FAILED.'),
        ('BAD/UNSUPPORTED NTP.','BAD/UNSUPPORTED NTP.')]:
        s=s.replace(a,b)
    # Compact length-prefixed paths use the register-preserving COUT wrapper.
    s=replace(s,'    lda #0\n    sta browser_pos\nbrowser_print_dir:\n    ldx browser_pos','    ldx #0\nbrowser_print_dir:')
    s=replace(s,'    inx\n    stx browser_pos\n    lda browser_dir,x','    inx\n    lda browser_dir,x')
    s=replace(s,'print_path:\n    lda #0\n    sta browser_pos\nprint_path_loop:\n    ldx browser_pos','print_path:\n    ldx #0\nprint_path_loop:')
    s=replace(s,'    inx\n    stx browser_pos\n    lda path,x','    inx\n    lda path,x')
    # Keep the actionable part of diagnostics and the full byte fields.
    for a,b in [
        ('IIE ONLY. BANK ZERO AT ENTRY; NO AUX RAMDISKS.','IIE ONLY. BANK 0; NO AUX RAMDISKS.'),
        ('BANKS 1-8 MAY BE OVERWRITTEN. Y TO ENABLE: ','BANKS 1-8 OVERWRITTEN. Y=ENABLE: '),
        ('AUX PROBE FAIL; USE DISK.','AUX FAIL; USE DISK.'),
        ('VERIFYING AUX PATTERNS.','VERIFY AUX.'),
        ('NEEDS DOC DIRECT A2.','NEED DOC DIRECT.'),
        ('DOC RETARGET FAILED.','DOC RETARGET FAIL.'),
        ('STREAMING NEEDS M6C.','NEED M6C STREAM.'),
        ('CACHE READ FAILED.','CACHE READ FAIL.'),
        ('DOC READBACK PASS.','DOC VERIFY PASS.'),
        ('MAIN RAM NOT FREE.','MAIN RAM BUSY.'),
        ('LAST ERROR STAGE/RC: ','STAGE/RC: '),
        ('DIR ERROR. L RELOAD / B PARENT.','DIR ERROR. L/B RETRY/BACK.'),
        ('(NO NTP FILES/FOLDERS)','(EMPTY)'),
        ('READING DIRECTORY...','READ DIR...'),
        ('RELEASE FAIL. R RETRY OR RESET.','RELEASE FAIL: R/RESET.'),
        ('RETRY SOURCE CHANGED.','SOURCE CHANGED.'),
        ('DOC STREAM READY.','STREAM READY.'),
        ('U/D OR ARROWS  RETURN PLAY/OPEN','U/D ARROWS  RETURN PLAY/OPEN'),
        ('B PARENT  L RELOAD  Q MENU','B PARENT  L RELOAD  Q EXIT')]:
        s=s.replace(a,b)
    # More compact rule, and fixed presentation before the timer is armed.
    s=compatibility(s)
    return s+shim+'''
select_pattern_retry:
    lda #6
    sta retry_left
@again:
    jsr select_pattern
    bcc @done
    dec retry_left
    bne @again
@done:
    rts
retry_left: .byte 0
.export browser_draw,browser_keys,ui_play,path,browser_count,browser_sel,browser_dir,browser_juke,browser_page,browser_resume,pause_key,play_selected,select_pattern_retry,select_pattern,pf_idle,pf_slice,pf_target,stream_fault,play_finished,song_cancelled,cleanup_timeout,no_copy_retry,wait_one_tick,song_finished,stop,browser_fetch,pending,load_song,reset_song,direct_open,read_exact,direct_seek,phase_marker,validate_sample_stream,check_memory,file_pos,read_addr,request,eof_size,track_pair,inst_kind,inst_partner,stream_len_hi,stream_pos_lo,stream_pos_mid,stream_pos_hi,fmt_rule,slot_offset,source_version

ui_head:
    lda #$8c
    jsr COUT
    PRINT ui_title
ui_rule:
    ldx #76
@dash:
    lda #$ad
    jsr COUT
    dex
    bne @dash
    jmp browser_cr
ui_title: .byte "A2MEDIA UNIVERSAL / NTP",13,0
ui_play:
    jsr ui_head
    PRINT playing_msg
    lda song+5
    ora #$b0
    jsr COUT
    PRINT ui_ch
    jsr print_path
    jsr ui_rule
    PRINT ui_controls
    lda browser_juke
    beq @done
    ora #$b0
    jsr COUT
    PRINT ui_juke
@done:
    rts
ui_ch: .byte "CH",13,"/",0
ui_controls: .byte "ESC/S STOP  N NEXT (JUKE)",13,0
ui_juke: .byte " JUKE (1 ONCE 2 LOOP)",13,0
ui_retry:
    lda copy_retry_used
    ora stage_retry_used
    beq @done
    PRINT copy_retry_msg
    lda copy_retry_used
    ora #$b0
    jsr COUT
    PRINT stage_retry_msg
    lda stage_retry_used
    ora #$b0
    jsr COUT
    PRINT retry_suffix
    rts
@done:
    rts
'''
def assemble(work,s,stem,cfg):
    (work/(stem+'.s')).write_text(s)
    subprocess.run(['ca65','-g','--cpu','6502','-I',str(HERE),'-o',stem+'.o',stem+'.s'],cwd=work,check=True)
    subprocess.run(['ld65','-C',str(HERE/cfg),'-Ln',stem+'.lbl','-m',stem+'.map','-o',stem+'.bin',stem+'.o'],cwd=work,check=True)
    result=(work/(stem+'.bin')).read_bytes()
    print(stem,len(result),'bytes',hashlib.sha256(result).hexdigest(),flush=True)
    return result

def main():
    baseline,out=map(Path,sys.argv[1:])
    img=bytearray(baseline.read_bytes())
    original=(HERE/'player.s').read_text()
    with tempfile.TemporaryDirectory() as td:
        w=Path(td)
        subprocess.run([sys.executable,str(HERE/'prepare.py'),str(w)],check=True)
        for name,transform,cfg,expected in [
             ('NTPDIAG.SYSTEM',lambda s:s,'system.cfg','6ff30d90d34b3a912680797a4be589a6561eb81bac9395e0e3ab913c74179533'),
             ('A2NTP.BIN',overlay,'module.cfg','8d9e2ed9e78fd0f8a02ec83419aea8dfe2edffd5b1e314b236f7212f51efa8aa')]:
            stem=name.split('.')[0]
            old=assemble(w,transform(original),stem+'-original',cfg)
            assert hashlib.sha256(old).hexdigest()==expected, 'Imported source does not match original volume: '+name
            data=assemble(w,revised(transform(original)),stem,cfg)
            assert len(data)<=0x4e00
            if name.endswith('.BIN'):assert data[3:8]==b'A2U1\x01'
            _,_,ents,_,_=disk.root(img)
            oldlen=len(disk.extract(img,ents[name]))
            disk.replace_sapling(img,name,data.ljust(oldlen,b'\0'))
            (out.parent/name).write_bytes(data)
            (out.parent/(stem+'.lbl')).write_bytes((w/(stem+'.lbl')).read_bytes())
        assert len(img)==8388608
        out.write_bytes(img)
        print('PASS',out.name,hashlib.sha256(img).hexdigest(),flush=True)

if __name__=='__main__':main()
,'AUX H=
        ('RELEASE FAIL: R/RESET.','RELEASE R/RESET.'),
        ('BANKS 1-8 OVERWRITTEN. Y=ENABLE: ','AUX BANKS 1-8 USED. Y? '),
        ('IIE ONLY. BANK 0; NO AUX RAMDISKS.','IIE BANK 0; NO AUX DISK.')):
        s=s.replace(a,b)
    return s

def revised(s):
    s=replace(s,'COUT = $FDED','COUT = native_out').replace('jsr $fdda','jsr native_hex').replace('jmp $fdda','jmp native_hex')
    # Register-preserving console adapter (both native and Videx).
    shim=(REC/'native_text.inc').read_text()
    shim=replace(shim,'    php\n    pha\n    txa\n    pha\n    tya\n    pha\n    tsx\n    lda $0103,x\n    sta nt_char','    php\n    sta nt_char\n    pha\n    txa\n    pha\n    tya\n    pha')
    s=replace(s,'    stx print_index\n    jsr COUT\n    ldx print_index\n    inx\n    bne print_z_load','    jsr COUT\n    inx\n    bne print_z_load')
    # Preserve R6 recovery policies in source, not binary-address patches.
    # Do not let anonymous labels in the new pause handler capture the
    # branches for a successful finish, manual next, or cancelled jukebox.
    s=replace(s,'''    lda browser_juke
    beq :+
    lda play_finished
    bne :+
    PRINT juke_skip_msg
:
    jmp browser_resume''','''    lda browser_juke
    beq juke_resume
    lda play_finished
    bne juke_resume
    PRINT juke_skip_msg
pause_key:
    jsr key
    cmp #13
    bne :+
    jmp play_selected
:
    cmp #$1b
    bne :+
    lda #0
    sta browser_juke
    jmp browser_resume
:
    and #$df
    cmp #'N'
    bne pause_key
juke_resume:
    jmp browser_resume''')
    s=replace(s,'    lda #$3d\n    jsr stream_cmd\n    bcs direct_open_bad\n    cmp #0\n    bne direct_open_bad','''    lda #$3d
    jsr stream_cmd
    bcs direct_open_bad
    cmp #0
    beq :+
    cmp #$f0
    bne direct_open_bad
    lda copy_retry_used
    cmp #5
    bcs direct_open_bad
    lda #1
    sta copy_retry_pending
    bne direct_open_bad
:''')
    assert s.count('jsr select_pattern\n')==2
    s=s.replace('jsr select_pattern\n','jsr select_pattern_retry\n')
    s=replace(s,'    jsr pf_slice\n    bcc :+\n    lda #1\n    sta stream_fault','    jsr pf_slice\n    bcc :+\n    lda #$ff\n    sta pf_target')
    s=replace(s,'    cmp #$08\n    bne :+\n    jmp browser_parent\n:','    cmp #$08\n    beq browser_up\n    cmp #$15\n    beq browser_down')
    s=replace(s,'    jsr reset_song\n    PRINT chosen_msg\n    jsr print_path','    jsr reset_song\n    jsr ui_head\n    PRINT chosen_msg\n    jsr print_path\n    jsr ui_retry')
    s=replace(s,'    PRINT playing_msg\n    inc diag_stage','    jsr ui_play\n    inc diag_stage')
    # Retry accounting remains unchanged; the next framed page displays counts.
    s=replace(s,'    PRINT copy_retry_msg\n    lda copy_retry_used\n    jmp retry_count','    jmp play_attempt')
    s=replace(s,'    PRINT stage_retry_msg\n    lda stage_retry_used\nretry_count:\n    ora #$b0\n    jsr COUT\n    PRINT retry_suffix','')
    s=replace(s,'browser_draw:\n    lda #$8c\n    jsr COUT\n    PRINT picker_title','browser_draw:\n    jsr ui_head\n    PRINT picker_title')
    s=replace(s,'browser_dir_done:\n    jsr browser_cr','browser_dir_done:\n    jsr browser_cr\n    jsr ui_rule')
    s=replace(s,'    PRINT picker_empty\n    jmp browser_draw_done','    PRINT picker_empty\n    inc browser_idx\n    jmp browser_blank')
    s=replace(s,'    ldy browser_len\n    jsr browser_read_byte\n    beq browser_print_end','    ldy browser_len\n    cpy #70\n    bcs browser_print_end\n    jsr browser_read_byte\n    beq browser_print_end')
    s=replace(s,'    bne browser_draw_row\n    jmp browser_draw_done','''    bne browser_draw_row
browser_blank:
    lda browser_idx
    cmp #BROWSE_N
    bcs browser_draw_done
    jsr browser_cr
    inc browser_idx
    bne browser_blank''')
    s=replace(s,'browser_draw_done:\n    PRINT picker_help','browser_draw_done:\n    jsr ui_rule\n    PRINT picker_help')
    s=replace(s,'picker_title: .byte "NINJAPLAY SD LIBRARY",13,"FOLDER: /",0','picker_title: .byte "FOLDER: /",0')
    s=replace(s,'picker_help: .byte 13,"U/D OR ARROWS  RETURN PLAY/OPEN",13,"J JUKE ONCE  R JUKE LOOP  N NEXT",13,"F/G PAGE  B PARENT  L RELOAD  Q QUIT",13,0','picker_help: .byte "U/D OR ARROWS  RETURN PLAY/OPEN",13,"J JUKE ONCE  R LOOP  F/G PAGE",13,"B PARENT  L RELOAD  Q MENU",13,0')
    s=replace(s,'chosen_msg: .byte 13,"LOADING /",0','chosen_msg: .byte "LOADING: /",0')
    s=replace(s,'playing_msg: .byte "PLAYING. ESC/S STOP, N NEXT (JUKE).",13,0','playing_msg: .byte "NOW PLAYING: ",0')
    s=replace(s,'juke_skip_msg: .byte "SKIP FAILED SONG. CHECK FTP GUARD.",13,0','juke_skip_msg: .byte "JUKE PAUSED: ENTER RETRY N NEXT ESC",13,0')
    s=replace(s,'copy_retry_msg: .byte "COPY VERIFY FAILED. RESTAGING ",0','copy_retry_msg: .byte "RETRY COPY ",0')
    s=replace(s,'stage_retry_msg: .byte "STAGING RETRY ",0','stage_retry_msg: .byte "/5 STAGE ",0')
    # Shorten verbose prose, retaining numeric diagnostic fields and outcomes.
    for a,b in [
        ('NTP A6R6 SETUP','NTP SETUP'),('DOC REPLACED','DOC'),('T1 OVERRIDE: TIMER FREE ONLY.','T1 FREE ONLY.'),
        ('IRQ DEALLOC FAIL. RESET REQUIRED.','IRQ FREE FAIL. RESET.'),('NO DOC V1 MIRROR IN SHARED MODE.','NO DOC V1 MIRROR (SHARED).'),
        ('RELEASE FAILED. R RETRY IF BUSY; ELSE RESET.','RELEASE FAIL. R RETRY OR RESET.'),
        ('RETRY SOURCE CHANGED. STOPPED.','RETRY SOURCE CHANGED.'),
        ('LAST TICK PEAK/LATE/SAT/MISS: ','TICK PEAK/LATE/SAT/MISS: '),
        ('MCU SD VERIFY. ESC=ABORT.','SD VERIFY. ESC ABORT.'),
        ('LEGACY DOC: NO VERIFY.','LEGACY DOC NO VERIFY.'),
        ('MEDIA MCU CHECK FAILED.','MEDIA CHECK FAILED.'),
        ('BAD/UNSUPPORTED NTP.','BAD/UNSUPPORTED NTP.')]:
        s=s.replace(a,b)
    # Compact length-prefixed paths use the register-preserving COUT wrapper.
    s=replace(s,'    lda #0\n    sta browser_pos\nbrowser_print_dir:\n    ldx browser_pos','    ldx #0\nbrowser_print_dir:')
    s=replace(s,'    inx\n    stx browser_pos\n    lda browser_dir,x','    inx\n    lda browser_dir,x')
    s=replace(s,'print_path:\n    lda #0\n    sta browser_pos\nprint_path_loop:\n    ldx browser_pos','print_path:\n    ldx #0\nprint_path_loop:')
    s=replace(s,'    inx\n    stx browser_pos\n    lda path,x','    inx\n    lda path,x')
    # Keep the actionable part of diagnostics and the full byte fields.
    for a,b in [
        ('IIE ONLY. BANK ZERO AT ENTRY; NO AUX RAMDISKS.','IIE ONLY. BANK 0; NO AUX RAMDISKS.'),
        ('BANKS 1-8 MAY BE OVERWRITTEN. Y TO ENABLE: ','BANKS 1-8 OVERWRITTEN. Y=ENABLE: '),
        ('AUX PROBE FAIL; USE DISK.','AUX FAIL; USE DISK.'),
        ('VERIFYING AUX PATTERNS.','VERIFY AUX.'),
        ('NEEDS DOC DIRECT A2.','NEED DOC DIRECT.'),
        ('DOC RETARGET FAILED.','DOC RETARGET FAIL.'),
        ('STREAMING NEEDS M6C.','NEED M6C STREAM.'),
        ('CACHE READ FAILED.','CACHE READ FAIL.'),
        ('DOC READBACK PASS.','DOC VERIFY PASS.'),
        ('MAIN RAM NOT FREE.','MAIN RAM BUSY.'),
        ('LAST ERROR STAGE/RC: ','STAGE/RC: '),
        ('DIR ERROR. L RELOAD / B PARENT.','DIR ERROR. L/B RETRY/BACK.'),
        ('(NO NTP FILES/FOLDERS)','(EMPTY)'),
        ('READING DIRECTORY...','READ DIR...'),
        ('RELEASE FAIL. R RETRY OR RESET.','RELEASE FAIL: R/RESET.'),
        ('RETRY SOURCE CHANGED.','SOURCE CHANGED.'),
        ('DOC STREAM READY.','STREAM READY.'),
        ('U/D OR ARROWS  RETURN PLAY/OPEN','U/D ARROWS  RETURN PLAY/OPEN'),
        ('B PARENT  L RELOAD  Q MENU','B PARENT  L RELOAD  Q EXIT')]:
        s=s.replace(a,b)
    # More compact rule, and fixed presentation before the timer is armed.
    s=compatibility(s)
    return s+shim+'''
select_pattern_retry:
    lda #6
    sta retry_left
@again:
    jsr select_pattern
    bcc @done
    dec retry_left
    bne @again
@done:
    rts
retry_left: .byte 0
.export browser_draw,browser_keys,ui_play,path,browser_count,browser_sel,browser_dir,browser_juke,browser_page,browser_resume,pause_key,play_selected,select_pattern_retry,select_pattern,pf_idle,pf_slice,pf_target,stream_fault,play_finished,song_cancelled,cleanup_timeout,no_copy_retry,wait_one_tick,song_finished,stop,browser_fetch,pending,load_song,reset_song,direct_open,read_exact,direct_seek,phase_marker,validate_sample_stream,check_memory,file_pos,read_addr,request,eof_size,track_pair,inst_kind,inst_partner,stream_len_hi,stream_pos_lo,stream_pos_mid,stream_pos_hi,fmt_rule,slot_offset,source_version

ui_head:
    lda #$8c
    jsr COUT
    PRINT ui_title
ui_rule:
    ldx #76
@dash:
    lda #$ad
    jsr COUT
    dex
    bne @dash
    jmp browser_cr
ui_title: .byte "A2MEDIA UNIVERSAL / NTP",13,0
ui_play:
    jsr ui_head
    PRINT playing_msg
    lda song+5
    ora #$b0
    jsr COUT
    PRINT ui_ch
    jsr print_path
    jsr ui_rule
    PRINT ui_controls
    lda browser_juke
    beq @done
    ora #$b0
    jsr COUT
    PRINT ui_juke
@done:
    rts
ui_ch: .byte "CH",13,"/",0
ui_controls: .byte "ESC/S STOP  N NEXT (JUKE)",13,0
ui_juke: .byte " JUKE (1 ONCE 2 LOOP)",13,0
ui_retry:
    lda copy_retry_used
    ora stage_retry_used
    beq @done
    PRINT copy_retry_msg
    lda copy_retry_used
    ora #$b0
    jsr COUT
    PRINT stage_retry_msg
    lda stage_retry_used
    ora #$b0
    jsr COUT
    PRINT retry_suffix
    rts
@done:
    rts
'''
def assemble(work,s,stem,cfg):
    (work/(stem+'.s')).write_text(s)
    subprocess.run(['ca65','-g','--cpu','6502','-I',str(HERE),'-o',stem+'.o',stem+'.s'],cwd=work,check=True)
    subprocess.run(['ld65','-C',str(HERE/cfg),'-Ln',stem+'.lbl','-m',stem+'.map','-o',stem+'.bin',stem+'.o'],cwd=work,check=True)
    result=(work/(stem+'.bin')).read_bytes()
    print(stem,len(result),'bytes',hashlib.sha256(result).hexdigest(),flush=True)
    return result

def main():
    baseline,out=map(Path,sys.argv[1:])
    img=bytearray(baseline.read_bytes())
    original=(HERE/'player.s').read_text()
    with tempfile.TemporaryDirectory() as td:
        w=Path(td)
        subprocess.run([sys.executable,str(HERE/'prepare.py'),str(w)],check=True)
        for name,transform,cfg,expected in [
             ('NTPDIAG.SYSTEM',lambda s:s,'system.cfg','6ff30d90d34b3a912680797a4be589a6561eb81bac9395e0e3ab913c74179533'),
             ('A2NTP.BIN',overlay,'module.cfg','8d9e2ed9e78fd0f8a02ec83419aea8dfe2edffd5b1e314b236f7212f51efa8aa')]:
            stem=name.split('.')[0]
            old=assemble(w,transform(original),stem+'-original',cfg)
            assert hashlib.sha256(old).hexdigest()==expected, 'Imported source does not match original volume: '+name
            data=assemble(w,revised(transform(original)),stem,cfg)
            assert len(data)<=0x4e00
            if name.endswith('.BIN'):assert data[3:8]==b'A2U1\x01'
            _,_,ents,_,_=disk.root(img)
            oldlen=len(disk.extract(img,ents[name]))
            disk.replace_sapling(img,name,data.ljust(oldlen,b'\0'))
            (out.parent/name).write_bytes(data)
            (out.parent/(stem+'.lbl')).write_bytes((w/(stem+'.lbl')).read_bytes())
        assert len(img)==8388608
        out.write_bytes(img)
        print('PASS',out.name,hashlib.sha256(img).hexdigest(),flush=True)

if __name__=='__main__':main()
),(' MISS=
        ('RELEASE FAIL: R/RESET.','RELEASE R/RESET.'),
        ('BANKS 1-8 OVERWRITTEN. Y=ENABLE: ','AUX BANKS 1-8 USED. Y? '),
        ('IIE ONLY. BANK 0; NO AUX RAMDISKS.','IIE BANK 0; NO AUX DISK.')):
        s=s.replace(a,b)
    return s

def revised(s):
    s=replace(s,'COUT = $FDED','COUT = native_out').replace('jsr $fdda','jsr native_hex').replace('jmp $fdda','jmp native_hex')
    # Register-preserving console adapter (both native and Videx).
    shim=(REC/'native_text.inc').read_text()
    shim=replace(shim,'    php\n    pha\n    txa\n    pha\n    tya\n    pha\n    tsx\n    lda $0103,x\n    sta nt_char','    php\n    sta nt_char\n    pha\n    txa\n    pha\n    tya\n    pha')
    s=replace(s,'    stx print_index\n    jsr COUT\n    ldx print_index\n    inx\n    bne print_z_load','    jsr COUT\n    inx\n    bne print_z_load')
    # Preserve R6 recovery policies in source, not binary-address patches.
    # Do not let anonymous labels in the new pause handler capture the
    # branches for a successful finish, manual next, or cancelled jukebox.
    s=replace(s,'''    lda browser_juke
    beq :+
    lda play_finished
    bne :+
    PRINT juke_skip_msg
:
    jmp browser_resume''','''    lda browser_juke
    beq juke_resume
    lda play_finished
    bne juke_resume
    PRINT juke_skip_msg
pause_key:
    jsr key
    cmp #13
    bne :+
    jmp play_selected
:
    cmp #$1b
    bne :+
    lda #0
    sta browser_juke
    jmp browser_resume
:
    and #$df
    cmp #'N'
    bne pause_key
juke_resume:
    jmp browser_resume''')
    s=replace(s,'    lda #$3d\n    jsr stream_cmd\n    bcs direct_open_bad\n    cmp #0\n    bne direct_open_bad','''    lda #$3d
    jsr stream_cmd
    bcs direct_open_bad
    cmp #0
    beq :+
    cmp #$f0
    bne direct_open_bad
    lda copy_retry_used
    cmp #5
    bcs direct_open_bad
    lda #1
    sta copy_retry_pending
    bne direct_open_bad
:''')
    assert s.count('jsr select_pattern\n')==2
    s=s.replace('jsr select_pattern\n','jsr select_pattern_retry\n')
    s=replace(s,'    jsr pf_slice\n    bcc :+\n    lda #1\n    sta stream_fault','    jsr pf_slice\n    bcc :+\n    lda #$ff\n    sta pf_target')
    s=replace(s,'    cmp #$08\n    bne :+\n    jmp browser_parent\n:','    cmp #$08\n    beq browser_up\n    cmp #$15\n    beq browser_down')
    s=replace(s,'    jsr reset_song\n    PRINT chosen_msg\n    jsr print_path','    jsr reset_song\n    jsr ui_head\n    PRINT chosen_msg\n    jsr print_path\n    jsr ui_retry')
    s=replace(s,'    PRINT playing_msg\n    inc diag_stage','    jsr ui_play\n    inc diag_stage')
    # Retry accounting remains unchanged; the next framed page displays counts.
    s=replace(s,'    PRINT copy_retry_msg\n    lda copy_retry_used\n    jmp retry_count','    jmp play_attempt')
    s=replace(s,'    PRINT stage_retry_msg\n    lda stage_retry_used\nretry_count:\n    ora #$b0\n    jsr COUT\n    PRINT retry_suffix','')
    s=replace(s,'browser_draw:\n    lda #$8c\n    jsr COUT\n    PRINT picker_title','browser_draw:\n    jsr ui_head\n    PRINT picker_title')
    s=replace(s,'browser_dir_done:\n    jsr browser_cr','browser_dir_done:\n    jsr browser_cr\n    jsr ui_rule')
    s=replace(s,'    PRINT picker_empty\n    jmp browser_draw_done','    PRINT picker_empty\n    inc browser_idx\n    jmp browser_blank')
    s=replace(s,'    ldy browser_len\n    jsr browser_read_byte\n    beq browser_print_end','    ldy browser_len\n    cpy #70\n    bcs browser_print_end\n    jsr browser_read_byte\n    beq browser_print_end')
    s=replace(s,'    bne browser_draw_row\n    jmp browser_draw_done','''    bne browser_draw_row
browser_blank:
    lda browser_idx
    cmp #BROWSE_N
    bcs browser_draw_done
    jsr browser_cr
    inc browser_idx
    bne browser_blank''')
    s=replace(s,'browser_draw_done:\n    PRINT picker_help','browser_draw_done:\n    jsr ui_rule\n    PRINT picker_help')
    s=replace(s,'picker_title: .byte "NINJAPLAY SD LIBRARY",13,"FOLDER: /",0','picker_title: .byte "FOLDER: /",0')
    s=replace(s,'picker_help: .byte 13,"U/D OR ARROWS  RETURN PLAY/OPEN",13,"J JUKE ONCE  R JUKE LOOP  N NEXT",13,"F/G PAGE  B PARENT  L RELOAD  Q QUIT",13,0','picker_help: .byte "U/D OR ARROWS  RETURN PLAY/OPEN",13,"J JUKE ONCE  R LOOP  F/G PAGE",13,"B PARENT  L RELOAD  Q MENU",13,0')
    s=replace(s,'chosen_msg: .byte 13,"LOADING /",0','chosen_msg: .byte "LOADING: /",0')
    s=replace(s,'playing_msg: .byte "PLAYING. ESC/S STOP, N NEXT (JUKE).",13,0','playing_msg: .byte "NOW PLAYING: ",0')
    s=replace(s,'juke_skip_msg: .byte "SKIP FAILED SONG. CHECK FTP GUARD.",13,0','juke_skip_msg: .byte "JUKE PAUSED: ENTER RETRY N NEXT ESC",13,0')
    s=replace(s,'copy_retry_msg: .byte "COPY VERIFY FAILED. RESTAGING ",0','copy_retry_msg: .byte "RETRY COPY ",0')
    s=replace(s,'stage_retry_msg: .byte "STAGING RETRY ",0','stage_retry_msg: .byte "/5 STAGE ",0')
    # Shorten verbose prose, retaining numeric diagnostic fields and outcomes.
    for a,b in [
        ('NTP A6R6 SETUP','NTP SETUP'),('DOC REPLACED','DOC'),('T1 OVERRIDE: TIMER FREE ONLY.','T1 FREE ONLY.'),
        ('IRQ DEALLOC FAIL. RESET REQUIRED.','IRQ FREE FAIL. RESET.'),('NO DOC V1 MIRROR IN SHARED MODE.','NO DOC V1 MIRROR (SHARED).'),
        ('RELEASE FAILED. R RETRY IF BUSY; ELSE RESET.','RELEASE FAIL. R RETRY OR RESET.'),
        ('RETRY SOURCE CHANGED. STOPPED.','RETRY SOURCE CHANGED.'),
        ('LAST TICK PEAK/LATE/SAT/MISS: ','TICK PEAK/LATE/SAT/MISS: '),
        ('MCU SD VERIFY. ESC=ABORT.','SD VERIFY. ESC ABORT.'),
        ('LEGACY DOC: NO VERIFY.','LEGACY DOC NO VERIFY.'),
        ('MEDIA MCU CHECK FAILED.','MEDIA CHECK FAILED.'),
        ('BAD/UNSUPPORTED NTP.','BAD/UNSUPPORTED NTP.')]:
        s=s.replace(a,b)
    # Compact length-prefixed paths use the register-preserving COUT wrapper.
    s=replace(s,'    lda #0\n    sta browser_pos\nbrowser_print_dir:\n    ldx browser_pos','    ldx #0\nbrowser_print_dir:')
    s=replace(s,'    inx\n    stx browser_pos\n    lda browser_dir,x','    inx\n    lda browser_dir,x')
    s=replace(s,'print_path:\n    lda #0\n    sta browser_pos\nprint_path_loop:\n    ldx browser_pos','print_path:\n    ldx #0\nprint_path_loop:')
    s=replace(s,'    inx\n    stx browser_pos\n    lda path,x','    inx\n    lda path,x')
    # Keep the actionable part of diagnostics and the full byte fields.
    for a,b in [
        ('IIE ONLY. BANK ZERO AT ENTRY; NO AUX RAMDISKS.','IIE ONLY. BANK 0; NO AUX RAMDISKS.'),
        ('BANKS 1-8 MAY BE OVERWRITTEN. Y TO ENABLE: ','BANKS 1-8 OVERWRITTEN. Y=ENABLE: '),
        ('AUX PROBE FAIL; USE DISK.','AUX FAIL; USE DISK.'),
        ('VERIFYING AUX PATTERNS.','VERIFY AUX.'),
        ('NEEDS DOC DIRECT A2.','NEED DOC DIRECT.'),
        ('DOC RETARGET FAILED.','DOC RETARGET FAIL.'),
        ('STREAMING NEEDS M6C.','NEED M6C STREAM.'),
        ('CACHE READ FAILED.','CACHE READ FAIL.'),
        ('DOC READBACK PASS.','DOC VERIFY PASS.'),
        ('MAIN RAM NOT FREE.','MAIN RAM BUSY.'),
        ('LAST ERROR STAGE/RC: ','STAGE/RC: '),
        ('DIR ERROR. L RELOAD / B PARENT.','DIR ERROR. L/B RETRY/BACK.'),
        ('(NO NTP FILES/FOLDERS)','(EMPTY)'),
        ('READING DIRECTORY...','READ DIR...'),
        ('RELEASE FAIL. R RETRY OR RESET.','RELEASE FAIL: R/RESET.'),
        ('RETRY SOURCE CHANGED.','SOURCE CHANGED.'),
        ('DOC STREAM READY.','STREAM READY.'),
        ('U/D OR ARROWS  RETURN PLAY/OPEN','U/D ARROWS  RETURN PLAY/OPEN'),
        ('B PARENT  L RELOAD  Q MENU','B PARENT  L RELOAD  Q EXIT')]:
        s=s.replace(a,b)
    # More compact rule, and fixed presentation before the timer is armed.
    s=compatibility(s)
    return s+shim+'''
select_pattern_retry:
    lda #6
    sta retry_left
@again:
    jsr select_pattern
    bcc @done
    dec retry_left
    bne @again
@done:
    rts
retry_left: .byte 0
.export browser_draw,browser_keys,ui_play,path,browser_count,browser_sel,browser_dir,browser_juke,browser_page,browser_resume,pause_key,play_selected,select_pattern_retry,select_pattern,pf_idle,pf_slice,pf_target,stream_fault,play_finished,song_cancelled,cleanup_timeout,no_copy_retry,wait_one_tick,song_finished,stop,browser_fetch,pending,load_song,reset_song,direct_open,read_exact,direct_seek,phase_marker,validate_sample_stream,check_memory,file_pos,read_addr,request,eof_size,track_pair,inst_kind,inst_partner,stream_len_hi,stream_pos_lo,stream_pos_mid,stream_pos_hi,fmt_rule,slot_offset,source_version

ui_head:
    lda #$8c
    jsr COUT
    PRINT ui_title
ui_rule:
    ldx #76
@dash:
    lda #$ad
    jsr COUT
    dex
    bne @dash
    jmp browser_cr
ui_title: .byte "A2MEDIA UNIVERSAL / NTP",13,0
ui_play:
    jsr ui_head
    PRINT playing_msg
    lda song+5
    ora #$b0
    jsr COUT
    PRINT ui_ch
    jsr print_path
    jsr ui_rule
    PRINT ui_controls
    lda browser_juke
    beq @done
    ora #$b0
    jsr COUT
    PRINT ui_juke
@done:
    rts
ui_ch: .byte "CH",13,"/",0
ui_controls: .byte "ESC/S STOP  N NEXT (JUKE)",13,0
ui_juke: .byte " JUKE (1 ONCE 2 LOOP)",13,0
ui_retry:
    lda copy_retry_used
    ora stage_retry_used
    beq @done
    PRINT copy_retry_msg
    lda copy_retry_used
    ora #$b0
    jsr COUT
    PRINT stage_retry_msg
    lda stage_retry_used
    ora #$b0
    jsr COUT
    PRINT retry_suffix
    rts
@done:
    rts
'''
def assemble(work,s,stem,cfg):
    (work/(stem+'.s')).write_text(s)
    subprocess.run(['ca65','-g','--cpu','6502','-I',str(HERE),'-o',stem+'.o',stem+'.s'],cwd=work,check=True)
    subprocess.run(['ld65','-C',str(HERE/cfg),'-Ln',stem+'.lbl','-m',stem+'.map','-o',stem+'.bin',stem+'.o'],cwd=work,check=True)
    result=(work/(stem+'.bin')).read_bytes()
    print(stem,len(result),'bytes',hashlib.sha256(result).hexdigest(),flush=True)
    return result

def main():
    baseline,out=map(Path,sys.argv[1:])
    img=bytearray(baseline.read_bytes())
    original=(HERE/'player.s').read_text()
    with tempfile.TemporaryDirectory() as td:
        w=Path(td)
        subprocess.run([sys.executable,str(HERE/'prepare.py'),str(w)],check=True)
        for name,transform,cfg,expected in [
             ('NTPDIAG.SYSTEM',lambda s:s,'system.cfg','6ff30d90d34b3a912680797a4be589a6561eb81bac9395e0e3ab913c74179533'),
             ('A2NTP.BIN',overlay,'module.cfg','8d9e2ed9e78fd0f8a02ec83419aea8dfe2edffd5b1e314b236f7212f51efa8aa')]:
            stem=name.split('.')[0]
            old=assemble(w,transform(original),stem+'-original',cfg)
            assert hashlib.sha256(old).hexdigest()==expected, 'Imported source does not match original volume: '+name
            data=assemble(w,revised(transform(original)),stem,cfg)
            assert len(data)<=0x4e00
            if name.endswith('.BIN'):assert data[3:8]==b'A2U1\x01'
            _,_,ents,_,_=disk.root(img)
            oldlen=len(disk.extract(img,ents[name]))
            disk.replace_sapling(img,name,data.ljust(oldlen,b'\0'))
            (out.parent/name).write_bytes(data)
            (out.parent/(stem+'.lbl')).write_bytes((w/(stem+'.lbl')).read_bytes())
        assert len(img)==8388608
        out.write_bytes(img)
        print('PASS',out.name,hashlib.sha256(img).hexdigest(),flush=True)

if __name__=='__main__':main()
,' M=
        ('RELEASE FAIL: R/RESET.','RELEASE R/RESET.'),
        ('BANKS 1-8 OVERWRITTEN. Y=ENABLE: ','AUX BANKS 1-8 USED. Y? '),
        ('IIE ONLY. BANK 0; NO AUX RAMDISKS.','IIE BANK 0; NO AUX DISK.')):
        s=s.replace(a,b)
    return s

def revised(s):
    s=replace(s,'COUT = $FDED','COUT = native_out').replace('jsr $fdda','jsr native_hex').replace('jmp $fdda','jmp native_hex')
    # Register-preserving console adapter (both native and Videx).
    shim=(REC/'native_text.inc').read_text()
    shim=replace(shim,'    php\n    pha\n    txa\n    pha\n    tya\n    pha\n    tsx\n    lda $0103,x\n    sta nt_char','    php\n    sta nt_char\n    pha\n    txa\n    pha\n    tya\n    pha')
    s=replace(s,'    stx print_index\n    jsr COUT\n    ldx print_index\n    inx\n    bne print_z_load','    jsr COUT\n    inx\n    bne print_z_load')
    # Preserve R6 recovery policies in source, not binary-address patches.
    # Do not let anonymous labels in the new pause handler capture the
    # branches for a successful finish, manual next, or cancelled jukebox.
    s=replace(s,'''    lda browser_juke
    beq :+
    lda play_finished
    bne :+
    PRINT juke_skip_msg
:
    jmp browser_resume''','''    lda browser_juke
    beq juke_resume
    lda play_finished
    bne juke_resume
    PRINT juke_skip_msg
pause_key:
    jsr key
    cmp #13
    bne :+
    jmp play_selected
:
    cmp #$1b
    bne :+
    lda #0
    sta browser_juke
    jmp browser_resume
:
    and #$df
    cmp #'N'
    bne pause_key
juke_resume:
    jmp browser_resume''')
    s=replace(s,'    lda #$3d\n    jsr stream_cmd\n    bcs direct_open_bad\n    cmp #0\n    bne direct_open_bad','''    lda #$3d
    jsr stream_cmd
    bcs direct_open_bad
    cmp #0
    beq :+
    cmp #$f0
    bne direct_open_bad
    lda copy_retry_used
    cmp #5
    bcs direct_open_bad
    lda #1
    sta copy_retry_pending
    bne direct_open_bad
:''')
    assert s.count('jsr select_pattern\n')==2
    s=s.replace('jsr select_pattern\n','jsr select_pattern_retry\n')
    s=replace(s,'    jsr pf_slice\n    bcc :+\n    lda #1\n    sta stream_fault','    jsr pf_slice\n    bcc :+\n    lda #$ff\n    sta pf_target')
    s=replace(s,'    cmp #$08\n    bne :+\n    jmp browser_parent\n:','    cmp #$08\n    beq browser_up\n    cmp #$15\n    beq browser_down')
    s=replace(s,'    jsr reset_song\n    PRINT chosen_msg\n    jsr print_path','    jsr reset_song\n    jsr ui_head\n    PRINT chosen_msg\n    jsr print_path\n    jsr ui_retry')
    s=replace(s,'    PRINT playing_msg\n    inc diag_stage','    jsr ui_play\n    inc diag_stage')
    # Retry accounting remains unchanged; the next framed page displays counts.
    s=replace(s,'    PRINT copy_retry_msg\n    lda copy_retry_used\n    jmp retry_count','    jmp play_attempt')
    s=replace(s,'    PRINT stage_retry_msg\n    lda stage_retry_used\nretry_count:\n    ora #$b0\n    jsr COUT\n    PRINT retry_suffix','')
    s=replace(s,'browser_draw:\n    lda #$8c\n    jsr COUT\n    PRINT picker_title','browser_draw:\n    jsr ui_head\n    PRINT picker_title')
    s=replace(s,'browser_dir_done:\n    jsr browser_cr','browser_dir_done:\n    jsr browser_cr\n    jsr ui_rule')
    s=replace(s,'    PRINT picker_empty\n    jmp browser_draw_done','    PRINT picker_empty\n    inc browser_idx\n    jmp browser_blank')
    s=replace(s,'    ldy browser_len\n    jsr browser_read_byte\n    beq browser_print_end','    ldy browser_len\n    cpy #70\n    bcs browser_print_end\n    jsr browser_read_byte\n    beq browser_print_end')
    s=replace(s,'    bne browser_draw_row\n    jmp browser_draw_done','''    bne browser_draw_row
browser_blank:
    lda browser_idx
    cmp #BROWSE_N
    bcs browser_draw_done
    jsr browser_cr
    inc browser_idx
    bne browser_blank''')
    s=replace(s,'browser_draw_done:\n    PRINT picker_help','browser_draw_done:\n    jsr ui_rule\n    PRINT picker_help')
    s=replace(s,'picker_title: .byte "NINJAPLAY SD LIBRARY",13,"FOLDER: /",0','picker_title: .byte "FOLDER: /",0')
    s=replace(s,'picker_help: .byte 13,"U/D OR ARROWS  RETURN PLAY/OPEN",13,"J JUKE ONCE  R JUKE LOOP  N NEXT",13,"F/G PAGE  B PARENT  L RELOAD  Q QUIT",13,0','picker_help: .byte "U/D OR ARROWS  RETURN PLAY/OPEN",13,"J JUKE ONCE  R LOOP  F/G PAGE",13,"B PARENT  L RELOAD  Q MENU",13,0')
    s=replace(s,'chosen_msg: .byte 13,"LOADING /",0','chosen_msg: .byte "LOADING: /",0')
    s=replace(s,'playing_msg: .byte "PLAYING. ESC/S STOP, N NEXT (JUKE).",13,0','playing_msg: .byte "NOW PLAYING: ",0')
    s=replace(s,'juke_skip_msg: .byte "SKIP FAILED SONG. CHECK FTP GUARD.",13,0','juke_skip_msg: .byte "JUKE PAUSED: ENTER RETRY N NEXT ESC",13,0')
    s=replace(s,'copy_retry_msg: .byte "COPY VERIFY FAILED. RESTAGING ",0','copy_retry_msg: .byte "RETRY COPY ",0')
    s=replace(s,'stage_retry_msg: .byte "STAGING RETRY ",0','stage_retry_msg: .byte "/5 STAGE ",0')
    # Shorten verbose prose, retaining numeric diagnostic fields and outcomes.
    for a,b in [
        ('NTP A6R6 SETUP','NTP SETUP'),('DOC REPLACED','DOC'),('T1 OVERRIDE: TIMER FREE ONLY.','T1 FREE ONLY.'),
        ('IRQ DEALLOC FAIL. RESET REQUIRED.','IRQ FREE FAIL. RESET.'),('NO DOC V1 MIRROR IN SHARED MODE.','NO DOC V1 MIRROR (SHARED).'),
        ('RELEASE FAILED. R RETRY IF BUSY; ELSE RESET.','RELEASE FAIL. R RETRY OR RESET.'),
        ('RETRY SOURCE CHANGED. STOPPED.','RETRY SOURCE CHANGED.'),
        ('LAST TICK PEAK/LATE/SAT/MISS: ','TICK PEAK/LATE/SAT/MISS: '),
        ('MCU SD VERIFY. ESC=ABORT.','SD VERIFY. ESC ABORT.'),
        ('LEGACY DOC: NO VERIFY.','LEGACY DOC NO VERIFY.'),
        ('MEDIA MCU CHECK FAILED.','MEDIA CHECK FAILED.'),
        ('BAD/UNSUPPORTED NTP.','BAD/UNSUPPORTED NTP.')]:
        s=s.replace(a,b)
    # Compact length-prefixed paths use the register-preserving COUT wrapper.
    s=replace(s,'    lda #0\n    sta browser_pos\nbrowser_print_dir:\n    ldx browser_pos','    ldx #0\nbrowser_print_dir:')
    s=replace(s,'    inx\n    stx browser_pos\n    lda browser_dir,x','    inx\n    lda browser_dir,x')
    s=replace(s,'print_path:\n    lda #0\n    sta browser_pos\nprint_path_loop:\n    ldx browser_pos','print_path:\n    ldx #0\nprint_path_loop:')
    s=replace(s,'    inx\n    stx browser_pos\n    lda path,x','    inx\n    lda path,x')
    # Keep the actionable part of diagnostics and the full byte fields.
    for a,b in [
        ('IIE ONLY. BANK ZERO AT ENTRY; NO AUX RAMDISKS.','IIE ONLY. BANK 0; NO AUX RAMDISKS.'),
        ('BANKS 1-8 MAY BE OVERWRITTEN. Y TO ENABLE: ','BANKS 1-8 OVERWRITTEN. Y=ENABLE: '),
        ('AUX PROBE FAIL; USE DISK.','AUX FAIL; USE DISK.'),
        ('VERIFYING AUX PATTERNS.','VERIFY AUX.'),
        ('NEEDS DOC DIRECT A2.','NEED DOC DIRECT.'),
        ('DOC RETARGET FAILED.','DOC RETARGET FAIL.'),
        ('STREAMING NEEDS M6C.','NEED M6C STREAM.'),
        ('CACHE READ FAILED.','CACHE READ FAIL.'),
        ('DOC READBACK PASS.','DOC VERIFY PASS.'),
        ('MAIN RAM NOT FREE.','MAIN RAM BUSY.'),
        ('LAST ERROR STAGE/RC: ','STAGE/RC: '),
        ('DIR ERROR. L RELOAD / B PARENT.','DIR ERROR. L/B RETRY/BACK.'),
        ('(NO NTP FILES/FOLDERS)','(EMPTY)'),
        ('READING DIRECTORY...','READ DIR...'),
        ('RELEASE FAIL. R RETRY OR RESET.','RELEASE FAIL: R/RESET.'),
        ('RETRY SOURCE CHANGED.','SOURCE CHANGED.'),
        ('DOC STREAM READY.','STREAM READY.'),
        ('U/D OR ARROWS  RETURN PLAY/OPEN','U/D ARROWS  RETURN PLAY/OPEN'),
        ('B PARENT  L RELOAD  Q MENU','B PARENT  L RELOAD  Q EXIT')]:
        s=s.replace(a,b)
    # More compact rule, and fixed presentation before the timer is armed.
    s=compatibility(s)
    return s+shim+'''
select_pattern_retry:
    lda #6
    sta retry_left
@again:
    jsr select_pattern
    bcc @done
    dec retry_left
    bne @again
@done:
    rts
retry_left: .byte 0
.export browser_draw,browser_keys,ui_play,path,browser_count,browser_sel,browser_dir,browser_juke,browser_page,browser_resume,pause_key,play_selected,select_pattern_retry,select_pattern,pf_idle,pf_slice,pf_target,stream_fault,play_finished,song_cancelled,cleanup_timeout,no_copy_retry,wait_one_tick,song_finished,stop,browser_fetch,pending,load_song,reset_song,direct_open,read_exact,direct_seek,phase_marker,validate_sample_stream,check_memory,file_pos,read_addr,request,eof_size,track_pair,inst_kind,inst_partner,stream_len_hi,stream_pos_lo,stream_pos_mid,stream_pos_hi,fmt_rule,slot_offset,source_version

ui_head:
    lda #$8c
    jsr COUT
    PRINT ui_title
ui_rule:
    ldx #76
@dash:
    lda #$ad
    jsr COUT
    dex
    bne @dash
    jmp browser_cr
ui_title: .byte "A2MEDIA UNIVERSAL / NTP",13,0
ui_play:
    jsr ui_head
    PRINT playing_msg
    lda song+5
    ora #$b0
    jsr COUT
    PRINT ui_ch
    jsr print_path
    jsr ui_rule
    PRINT ui_controls
    lda browser_juke
    beq @done
    ora #$b0
    jsr COUT
    PRINT ui_juke
@done:
    rts
ui_ch: .byte "CH",13,"/",0
ui_controls: .byte "ESC/S STOP  N NEXT (JUKE)",13,0
ui_juke: .byte " JUKE (1 ONCE 2 LOOP)",13,0
ui_retry:
    lda copy_retry_used
    ora stage_retry_used
    beq @done
    PRINT copy_retry_msg
    lda copy_retry_used
    ora #$b0
    jsr COUT
    PRINT stage_retry_msg
    lda stage_retry_used
    ora #$b0
    jsr COUT
    PRINT retry_suffix
    rts
@done:
    rts
'''
def assemble(work,s,stem,cfg):
    (work/(stem+'.s')).write_text(s)
    subprocess.run(['ca65','-g','--cpu','6502','-I',str(HERE),'-o',stem+'.o',stem+'.s'],cwd=work,check=True)
    subprocess.run(['ld65','-C',str(HERE/cfg),'-Ln',stem+'.lbl','-m',stem+'.map','-o',stem+'.bin',stem+'.o'],cwd=work,check=True)
    result=(work/(stem+'.bin')).read_bytes()
    print(stem,len(result),'bytes',hashlib.sha256(result).hexdigest(),flush=True)
    return result

def main():
    baseline,out=map(Path,sys.argv[1:])
    img=bytearray(baseline.read_bytes())
    original=(HERE/'player.s').read_text()
    with tempfile.TemporaryDirectory() as td:
        w=Path(td)
        subprocess.run([sys.executable,str(HERE/'prepare.py'),str(w)],check=True)
        for name,transform,cfg,expected in [
             ('NTPDIAG.SYSTEM',lambda s:s,'system.cfg','6ff30d90d34b3a912680797a4be589a6561eb81bac9395e0e3ab913c74179533'),
             ('A2NTP.BIN',overlay,'module.cfg','8d9e2ed9e78fd0f8a02ec83419aea8dfe2edffd5b1e314b236f7212f51efa8aa')]:
            stem=name.split('.')[0]
            old=assemble(w,transform(original),stem+'-original',cfg)
            assert hashlib.sha256(old).hexdigest()==expected, 'Imported source does not match original volume: '+name
            data=assemble(w,revised(transform(original)),stem,cfg)
            assert len(data)<=0x4e00
            if name.endswith('.BIN'):assert data[3:8]==b'A2U1\x01'
            _,_,ents,_,_=disk.root(img)
            oldlen=len(disk.extract(img,ents[name]))
            disk.replace_sapling(img,name,data.ljust(oldlen,b'\0'))
            (out.parent/name).write_bytes(data)
            (out.parent/(stem+'.lbl')).write_bytes((w/(stem+'.lbl')).read_bytes())
        assert len(img)==8388608
        out.write_bytes(img)
        print('PASS',out.name,hashlib.sha256(img).hexdigest(),flush=True)

if __name__=='__main__':main()
),(' BACKLOG=
        ('RELEASE FAIL: R/RESET.','RELEASE R/RESET.'),
        ('BANKS 1-8 OVERWRITTEN. Y=ENABLE: ','AUX BANKS 1-8 USED. Y? '),
        ('IIE ONLY. BANK 0; NO AUX RAMDISKS.','IIE BANK 0; NO AUX DISK.')):
        s=s.replace(a,b)
    return s

def revised(s):
    s=replace(s,'COUT = $FDED','COUT = native_out').replace('jsr $fdda','jsr native_hex').replace('jmp $fdda','jmp native_hex')
    # Register-preserving console adapter (both native and Videx).
    shim=(REC/'native_text.inc').read_text()
    shim=replace(shim,'    php\n    pha\n    txa\n    pha\n    tya\n    pha\n    tsx\n    lda $0103,x\n    sta nt_char','    php\n    sta nt_char\n    pha\n    txa\n    pha\n    tya\n    pha')
    s=replace(s,'    stx print_index\n    jsr COUT\n    ldx print_index\n    inx\n    bne print_z_load','    jsr COUT\n    inx\n    bne print_z_load')
    # Preserve R6 recovery policies in source, not binary-address patches.
    # Do not let anonymous labels in the new pause handler capture the
    # branches for a successful finish, manual next, or cancelled jukebox.
    s=replace(s,'''    lda browser_juke
    beq :+
    lda play_finished
    bne :+
    PRINT juke_skip_msg
:
    jmp browser_resume''','''    lda browser_juke
    beq juke_resume
    lda play_finished
    bne juke_resume
    PRINT juke_skip_msg
pause_key:
    jsr key
    cmp #13
    bne :+
    jmp play_selected
:
    cmp #$1b
    bne :+
    lda #0
    sta browser_juke
    jmp browser_resume
:
    and #$df
    cmp #'N'
    bne pause_key
juke_resume:
    jmp browser_resume''')
    s=replace(s,'    lda #$3d\n    jsr stream_cmd\n    bcs direct_open_bad\n    cmp #0\n    bne direct_open_bad','''    lda #$3d
    jsr stream_cmd
    bcs direct_open_bad
    cmp #0
    beq :+
    cmp #$f0
    bne direct_open_bad
    lda copy_retry_used
    cmp #5
    bcs direct_open_bad
    lda #1
    sta copy_retry_pending
    bne direct_open_bad
:''')
    assert s.count('jsr select_pattern\n')==2
    s=s.replace('jsr select_pattern\n','jsr select_pattern_retry\n')
    s=replace(s,'    jsr pf_slice\n    bcc :+\n    lda #1\n    sta stream_fault','    jsr pf_slice\n    bcc :+\n    lda #$ff\n    sta pf_target')
    s=replace(s,'    cmp #$08\n    bne :+\n    jmp browser_parent\n:','    cmp #$08\n    beq browser_up\n    cmp #$15\n    beq browser_down')
    s=replace(s,'    jsr reset_song\n    PRINT chosen_msg\n    jsr print_path','    jsr reset_song\n    jsr ui_head\n    PRINT chosen_msg\n    jsr print_path\n    jsr ui_retry')
    s=replace(s,'    PRINT playing_msg\n    inc diag_stage','    jsr ui_play\n    inc diag_stage')
    # Retry accounting remains unchanged; the next framed page displays counts.
    s=replace(s,'    PRINT copy_retry_msg\n    lda copy_retry_used\n    jmp retry_count','    jmp play_attempt')
    s=replace(s,'    PRINT stage_retry_msg\n    lda stage_retry_used\nretry_count:\n    ora #$b0\n    jsr COUT\n    PRINT retry_suffix','')
    s=replace(s,'browser_draw:\n    lda #$8c\n    jsr COUT\n    PRINT picker_title','browser_draw:\n    jsr ui_head\n    PRINT picker_title')
    s=replace(s,'browser_dir_done:\n    jsr browser_cr','browser_dir_done:\n    jsr browser_cr\n    jsr ui_rule')
    s=replace(s,'    PRINT picker_empty\n    jmp browser_draw_done','    PRINT picker_empty\n    inc browser_idx\n    jmp browser_blank')
    s=replace(s,'    ldy browser_len\n    jsr browser_read_byte\n    beq browser_print_end','    ldy browser_len\n    cpy #70\n    bcs browser_print_end\n    jsr browser_read_byte\n    beq browser_print_end')
    s=replace(s,'    bne browser_draw_row\n    jmp browser_draw_done','''    bne browser_draw_row
browser_blank:
    lda browser_idx
    cmp #BROWSE_N
    bcs browser_draw_done
    jsr browser_cr
    inc browser_idx
    bne browser_blank''')
    s=replace(s,'browser_draw_done:\n    PRINT picker_help','browser_draw_done:\n    jsr ui_rule\n    PRINT picker_help')
    s=replace(s,'picker_title: .byte "NINJAPLAY SD LIBRARY",13,"FOLDER: /",0','picker_title: .byte "FOLDER: /",0')
    s=replace(s,'picker_help: .byte 13,"U/D OR ARROWS  RETURN PLAY/OPEN",13,"J JUKE ONCE  R JUKE LOOP  N NEXT",13,"F/G PAGE  B PARENT  L RELOAD  Q QUIT",13,0','picker_help: .byte "U/D OR ARROWS  RETURN PLAY/OPEN",13,"J JUKE ONCE  R LOOP  F/G PAGE",13,"B PARENT  L RELOAD  Q MENU",13,0')
    s=replace(s,'chosen_msg: .byte 13,"LOADING /",0','chosen_msg: .byte "LOADING: /",0')
    s=replace(s,'playing_msg: .byte "PLAYING. ESC/S STOP, N NEXT (JUKE).",13,0','playing_msg: .byte "NOW PLAYING: ",0')
    s=replace(s,'juke_skip_msg: .byte "SKIP FAILED SONG. CHECK FTP GUARD.",13,0','juke_skip_msg: .byte "JUKE PAUSED: ENTER RETRY N NEXT ESC",13,0')
    s=replace(s,'copy_retry_msg: .byte "COPY VERIFY FAILED. RESTAGING ",0','copy_retry_msg: .byte "RETRY COPY ",0')
    s=replace(s,'stage_retry_msg: .byte "STAGING RETRY ",0','stage_retry_msg: .byte "/5 STAGE ",0')
    # Shorten verbose prose, retaining numeric diagnostic fields and outcomes.
    for a,b in [
        ('NTP A6R6 SETUP','NTP SETUP'),('DOC REPLACED','DOC'),('T1 OVERRIDE: TIMER FREE ONLY.','T1 FREE ONLY.'),
        ('IRQ DEALLOC FAIL. RESET REQUIRED.','IRQ FREE FAIL. RESET.'),('NO DOC V1 MIRROR IN SHARED MODE.','NO DOC V1 MIRROR (SHARED).'),
        ('RELEASE FAILED. R RETRY IF BUSY; ELSE RESET.','RELEASE FAIL. R RETRY OR RESET.'),
        ('RETRY SOURCE CHANGED. STOPPED.','RETRY SOURCE CHANGED.'),
        ('LAST TICK PEAK/LATE/SAT/MISS: ','TICK PEAK/LATE/SAT/MISS: '),
        ('MCU SD VERIFY. ESC=ABORT.','SD VERIFY. ESC ABORT.'),
        ('LEGACY DOC: NO VERIFY.','LEGACY DOC NO VERIFY.'),
        ('MEDIA MCU CHECK FAILED.','MEDIA CHECK FAILED.'),
        ('BAD/UNSUPPORTED NTP.','BAD/UNSUPPORTED NTP.')]:
        s=s.replace(a,b)
    # Compact length-prefixed paths use the register-preserving COUT wrapper.
    s=replace(s,'    lda #0\n    sta browser_pos\nbrowser_print_dir:\n    ldx browser_pos','    ldx #0\nbrowser_print_dir:')
    s=replace(s,'    inx\n    stx browser_pos\n    lda browser_dir,x','    inx\n    lda browser_dir,x')
    s=replace(s,'print_path:\n    lda #0\n    sta browser_pos\nprint_path_loop:\n    ldx browser_pos','print_path:\n    ldx #0\nprint_path_loop:')
    s=replace(s,'    inx\n    stx browser_pos\n    lda path,x','    inx\n    lda path,x')
    # Keep the actionable part of diagnostics and the full byte fields.
    for a,b in [
        ('IIE ONLY. BANK ZERO AT ENTRY; NO AUX RAMDISKS.','IIE ONLY. BANK 0; NO AUX RAMDISKS.'),
        ('BANKS 1-8 MAY BE OVERWRITTEN. Y TO ENABLE: ','BANKS 1-8 OVERWRITTEN. Y=ENABLE: '),
        ('AUX PROBE FAIL; USE DISK.','AUX FAIL; USE DISK.'),
        ('VERIFYING AUX PATTERNS.','VERIFY AUX.'),
        ('NEEDS DOC DIRECT A2.','NEED DOC DIRECT.'),
        ('DOC RETARGET FAILED.','DOC RETARGET FAIL.'),
        ('STREAMING NEEDS M6C.','NEED M6C STREAM.'),
        ('CACHE READ FAILED.','CACHE READ FAIL.'),
        ('DOC READBACK PASS.','DOC VERIFY PASS.'),
        ('MAIN RAM NOT FREE.','MAIN RAM BUSY.'),
        ('LAST ERROR STAGE/RC: ','STAGE/RC: '),
        ('DIR ERROR. L RELOAD / B PARENT.','DIR ERROR. L/B RETRY/BACK.'),
        ('(NO NTP FILES/FOLDERS)','(EMPTY)'),
        ('READING DIRECTORY...','READ DIR...'),
        ('RELEASE FAIL. R RETRY OR RESET.','RELEASE FAIL: R/RESET.'),
        ('RETRY SOURCE CHANGED.','SOURCE CHANGED.'),
        ('DOC STREAM READY.','STREAM READY.'),
        ('U/D OR ARROWS  RETURN PLAY/OPEN','U/D ARROWS  RETURN PLAY/OPEN'),
        ('B PARENT  L RELOAD  Q MENU','B PARENT  L RELOAD  Q EXIT')]:
        s=s.replace(a,b)
    # More compact rule, and fixed presentation before the timer is armed.
    s=compatibility(s)
    return s+shim+'''
select_pattern_retry:
    lda #6
    sta retry_left
@again:
    jsr select_pattern
    bcc @done
    dec retry_left
    bne @again
@done:
    rts
retry_left: .byte 0
.export browser_draw,browser_keys,ui_play,path,browser_count,browser_sel,browser_dir,browser_juke,browser_page,browser_resume,pause_key,play_selected,select_pattern_retry,select_pattern,pf_idle,pf_slice,pf_target,stream_fault,play_finished,song_cancelled,cleanup_timeout,no_copy_retry,wait_one_tick,song_finished,stop,browser_fetch,pending,load_song,reset_song,direct_open,read_exact,direct_seek,phase_marker,validate_sample_stream,check_memory,file_pos,read_addr,request,eof_size,track_pair,inst_kind,inst_partner,stream_len_hi,stream_pos_lo,stream_pos_mid,stream_pos_hi,fmt_rule,slot_offset,source_version

ui_head:
    lda #$8c
    jsr COUT
    PRINT ui_title
ui_rule:
    ldx #76
@dash:
    lda #$ad
    jsr COUT
    dex
    bne @dash
    jmp browser_cr
ui_title: .byte "A2MEDIA UNIVERSAL / NTP",13,0
ui_play:
    jsr ui_head
    PRINT playing_msg
    lda song+5
    ora #$b0
    jsr COUT
    PRINT ui_ch
    jsr print_path
    jsr ui_rule
    PRINT ui_controls
    lda browser_juke
    beq @done
    ora #$b0
    jsr COUT
    PRINT ui_juke
@done:
    rts
ui_ch: .byte "CH",13,"/",0
ui_controls: .byte "ESC/S STOP  N NEXT (JUKE)",13,0
ui_juke: .byte " JUKE (1 ONCE 2 LOOP)",13,0
ui_retry:
    lda copy_retry_used
    ora stage_retry_used
    beq @done
    PRINT copy_retry_msg
    lda copy_retry_used
    ora #$b0
    jsr COUT
    PRINT stage_retry_msg
    lda stage_retry_used
    ora #$b0
    jsr COUT
    PRINT retry_suffix
    rts
@done:
    rts
'''
def assemble(work,s,stem,cfg):
    (work/(stem+'.s')).write_text(s)
    subprocess.run(['ca65','-g','--cpu','6502','-I',str(HERE),'-o',stem+'.o',stem+'.s'],cwd=work,check=True)
    subprocess.run(['ld65','-C',str(HERE/cfg),'-Ln',stem+'.lbl','-m',stem+'.map','-o',stem+'.bin',stem+'.o'],cwd=work,check=True)
    result=(work/(stem+'.bin')).read_bytes()
    print(stem,len(result),'bytes',hashlib.sha256(result).hexdigest(),flush=True)
    return result

def main():
    baseline,out=map(Path,sys.argv[1:])
    img=bytearray(baseline.read_bytes())
    original=(HERE/'player.s').read_text()
    with tempfile.TemporaryDirectory() as td:
        w=Path(td)
        subprocess.run([sys.executable,str(HERE/'prepare.py'),str(w)],check=True)
        for name,transform,cfg,expected in [
             ('NTPDIAG.SYSTEM',lambda s:s,'system.cfg','6ff30d90d34b3a912680797a4be589a6561eb81bac9395e0e3ab913c74179533'),
             ('A2NTP.BIN',overlay,'module.cfg','8d9e2ed9e78fd0f8a02ec83419aea8dfe2edffd5b1e314b236f7212f51efa8aa')]:
            stem=name.split('.')[0]
            old=assemble(w,transform(original),stem+'-original',cfg)
            assert hashlib.sha256(old).hexdigest()==expected, 'Imported source does not match original volume: '+name
            data=assemble(w,revised(transform(original)),stem,cfg)
            assert len(data)<=0x4e00
            if name.endswith('.BIN'):assert data[3:8]==b'A2U1\x01'
            _,_,ents,_,_=disk.root(img)
            oldlen=len(disk.extract(img,ents[name]))
            disk.replace_sapling(img,name,data.ljust(oldlen,b'\0'))
            (out.parent/name).write_bytes(data)
            (out.parent/(stem+'.lbl')).write_bytes((w/(stem+'.lbl')).read_bytes())
        assert len(img)==8388608
        out.write_bytes(img)
        print('PASS',out.name,hashlib.sha256(img).hexdigest(),flush=True)

if __name__=='__main__':main()
,' B=
        ('RELEASE FAIL: R/RESET.','RELEASE R/RESET.'),
        ('BANKS 1-8 OVERWRITTEN. Y=ENABLE: ','AUX BANKS 1-8 USED. Y? '),
        ('IIE ONLY. BANK 0; NO AUX RAMDISKS.','IIE BANK 0; NO AUX DISK.')):
        s=s.replace(a,b)
    return s

def revised(s):
    s=replace(s,'COUT = $FDED','COUT = native_out').replace('jsr $fdda','jsr native_hex').replace('jmp $fdda','jmp native_hex')
    # Register-preserving console adapter (both native and Videx).
    shim=(REC/'native_text.inc').read_text()
    shim=replace(shim,'    php\n    pha\n    txa\n    pha\n    tya\n    pha\n    tsx\n    lda $0103,x\n    sta nt_char','    php\n    sta nt_char\n    pha\n    txa\n    pha\n    tya\n    pha')
    s=replace(s,'    stx print_index\n    jsr COUT\n    ldx print_index\n    inx\n    bne print_z_load','    jsr COUT\n    inx\n    bne print_z_load')
    # Preserve R6 recovery policies in source, not binary-address patches.
    # Do not let anonymous labels in the new pause handler capture the
    # branches for a successful finish, manual next, or cancelled jukebox.
    s=replace(s,'''    lda browser_juke
    beq :+
    lda play_finished
    bne :+
    PRINT juke_skip_msg
:
    jmp browser_resume''','''    lda browser_juke
    beq juke_resume
    lda play_finished
    bne juke_resume
    PRINT juke_skip_msg
pause_key:
    jsr key
    cmp #13
    bne :+
    jmp play_selected
:
    cmp #$1b
    bne :+
    lda #0
    sta browser_juke
    jmp browser_resume
:
    and #$df
    cmp #'N'
    bne pause_key
juke_resume:
    jmp browser_resume''')
    s=replace(s,'    lda #$3d\n    jsr stream_cmd\n    bcs direct_open_bad\n    cmp #0\n    bne direct_open_bad','''    lda #$3d
    jsr stream_cmd
    bcs direct_open_bad
    cmp #0
    beq :+
    cmp #$f0
    bne direct_open_bad
    lda copy_retry_used
    cmp #5
    bcs direct_open_bad
    lda #1
    sta copy_retry_pending
    bne direct_open_bad
:''')
    assert s.count('jsr select_pattern\n')==2
    s=s.replace('jsr select_pattern\n','jsr select_pattern_retry\n')
    s=replace(s,'    jsr pf_slice\n    bcc :+\n    lda #1\n    sta stream_fault','    jsr pf_slice\n    bcc :+\n    lda #$ff\n    sta pf_target')
    s=replace(s,'    cmp #$08\n    bne :+\n    jmp browser_parent\n:','    cmp #$08\n    beq browser_up\n    cmp #$15\n    beq browser_down')
    s=replace(s,'    jsr reset_song\n    PRINT chosen_msg\n    jsr print_path','    jsr reset_song\n    jsr ui_head\n    PRINT chosen_msg\n    jsr print_path\n    jsr ui_retry')
    s=replace(s,'    PRINT playing_msg\n    inc diag_stage','    jsr ui_play\n    inc diag_stage')
    # Retry accounting remains unchanged; the next framed page displays counts.
    s=replace(s,'    PRINT copy_retry_msg\n    lda copy_retry_used\n    jmp retry_count','    jmp play_attempt')
    s=replace(s,'    PRINT stage_retry_msg\n    lda stage_retry_used\nretry_count:\n    ora #$b0\n    jsr COUT\n    PRINT retry_suffix','')
    s=replace(s,'browser_draw:\n    lda #$8c\n    jsr COUT\n    PRINT picker_title','browser_draw:\n    jsr ui_head\n    PRINT picker_title')
    s=replace(s,'browser_dir_done:\n    jsr browser_cr','browser_dir_done:\n    jsr browser_cr\n    jsr ui_rule')
    s=replace(s,'    PRINT picker_empty\n    jmp browser_draw_done','    PRINT picker_empty\n    inc browser_idx\n    jmp browser_blank')
    s=replace(s,'    ldy browser_len\n    jsr browser_read_byte\n    beq browser_print_end','    ldy browser_len\n    cpy #70\n    bcs browser_print_end\n    jsr browser_read_byte\n    beq browser_print_end')
    s=replace(s,'    bne browser_draw_row\n    jmp browser_draw_done','''    bne browser_draw_row
browser_blank:
    lda browser_idx
    cmp #BROWSE_N
    bcs browser_draw_done
    jsr browser_cr
    inc browser_idx
    bne browser_blank''')
    s=replace(s,'browser_draw_done:\n    PRINT picker_help','browser_draw_done:\n    jsr ui_rule\n    PRINT picker_help')
    s=replace(s,'picker_title: .byte "NINJAPLAY SD LIBRARY",13,"FOLDER: /",0','picker_title: .byte "FOLDER: /",0')
    s=replace(s,'picker_help: .byte 13,"U/D OR ARROWS  RETURN PLAY/OPEN",13,"J JUKE ONCE  R JUKE LOOP  N NEXT",13,"F/G PAGE  B PARENT  L RELOAD  Q QUIT",13,0','picker_help: .byte "U/D OR ARROWS  RETURN PLAY/OPEN",13,"J JUKE ONCE  R LOOP  F/G PAGE",13,"B PARENT  L RELOAD  Q MENU",13,0')
    s=replace(s,'chosen_msg: .byte 13,"LOADING /",0','chosen_msg: .byte "LOADING: /",0')
    s=replace(s,'playing_msg: .byte "PLAYING. ESC/S STOP, N NEXT (JUKE).",13,0','playing_msg: .byte "NOW PLAYING: ",0')
    s=replace(s,'juke_skip_msg: .byte "SKIP FAILED SONG. CHECK FTP GUARD.",13,0','juke_skip_msg: .byte "JUKE PAUSED: ENTER RETRY N NEXT ESC",13,0')
    s=replace(s,'copy_retry_msg: .byte "COPY VERIFY FAILED. RESTAGING ",0','copy_retry_msg: .byte "RETRY COPY ",0')
    s=replace(s,'stage_retry_msg: .byte "STAGING RETRY ",0','stage_retry_msg: .byte "/5 STAGE ",0')
    # Shorten verbose prose, retaining numeric diagnostic fields and outcomes.
    for a,b in [
        ('NTP A6R6 SETUP','NTP SETUP'),('DOC REPLACED','DOC'),('T1 OVERRIDE: TIMER FREE ONLY.','T1 FREE ONLY.'),
        ('IRQ DEALLOC FAIL. RESET REQUIRED.','IRQ FREE FAIL. RESET.'),('NO DOC V1 MIRROR IN SHARED MODE.','NO DOC V1 MIRROR (SHARED).'),
        ('RELEASE FAILED. R RETRY IF BUSY; ELSE RESET.','RELEASE FAIL. R RETRY OR RESET.'),
        ('RETRY SOURCE CHANGED. STOPPED.','RETRY SOURCE CHANGED.'),
        ('LAST TICK PEAK/LATE/SAT/MISS: ','TICK PEAK/LATE/SAT/MISS: '),
        ('MCU SD VERIFY. ESC=ABORT.','SD VERIFY. ESC ABORT.'),
        ('LEGACY DOC: NO VERIFY.','LEGACY DOC NO VERIFY.'),
        ('MEDIA MCU CHECK FAILED.','MEDIA CHECK FAILED.'),
        ('BAD/UNSUPPORTED NTP.','BAD/UNSUPPORTED NTP.')]:
        s=s.replace(a,b)
    # Compact length-prefixed paths use the register-preserving COUT wrapper.
    s=replace(s,'    lda #0\n    sta browser_pos\nbrowser_print_dir:\n    ldx browser_pos','    ldx #0\nbrowser_print_dir:')
    s=replace(s,'    inx\n    stx browser_pos\n    lda browser_dir,x','    inx\n    lda browser_dir,x')
    s=replace(s,'print_path:\n    lda #0\n    sta browser_pos\nprint_path_loop:\n    ldx browser_pos','print_path:\n    ldx #0\nprint_path_loop:')
    s=replace(s,'    inx\n    stx browser_pos\n    lda path,x','    inx\n    lda path,x')
    # Keep the actionable part of diagnostics and the full byte fields.
    for a,b in [
        ('IIE ONLY. BANK ZERO AT ENTRY; NO AUX RAMDISKS.','IIE ONLY. BANK 0; NO AUX RAMDISKS.'),
        ('BANKS 1-8 MAY BE OVERWRITTEN. Y TO ENABLE: ','BANKS 1-8 OVERWRITTEN. Y=ENABLE: '),
        ('AUX PROBE FAIL; USE DISK.','AUX FAIL; USE DISK.'),
        ('VERIFYING AUX PATTERNS.','VERIFY AUX.'),
        ('NEEDS DOC DIRECT A2.','NEED DOC DIRECT.'),
        ('DOC RETARGET FAILED.','DOC RETARGET FAIL.'),
        ('STREAMING NEEDS M6C.','NEED M6C STREAM.'),
        ('CACHE READ FAILED.','CACHE READ FAIL.'),
        ('DOC READBACK PASS.','DOC VERIFY PASS.'),
        ('MAIN RAM NOT FREE.','MAIN RAM BUSY.'),
        ('LAST ERROR STAGE/RC: ','STAGE/RC: '),
        ('DIR ERROR. L RELOAD / B PARENT.','DIR ERROR. L/B RETRY/BACK.'),
        ('(NO NTP FILES/FOLDERS)','(EMPTY)'),
        ('READING DIRECTORY...','READ DIR...'),
        ('RELEASE FAIL. R RETRY OR RESET.','RELEASE FAIL: R/RESET.'),
        ('RETRY SOURCE CHANGED.','SOURCE CHANGED.'),
        ('DOC STREAM READY.','STREAM READY.'),
        ('U/D OR ARROWS  RETURN PLAY/OPEN','U/D ARROWS  RETURN PLAY/OPEN'),
        ('B PARENT  L RELOAD  Q MENU','B PARENT  L RELOAD  Q EXIT')]:
        s=s.replace(a,b)
    # More compact rule, and fixed presentation before the timer is armed.
    s=compatibility(s)
    return s+shim+'''
select_pattern_retry:
    lda #6
    sta retry_left
@again:
    jsr select_pattern
    bcc @done
    dec retry_left
    bne @again
@done:
    rts
retry_left: .byte 0
.export browser_draw,browser_keys,ui_play,path,browser_count,browser_sel,browser_dir,browser_juke,browser_page,browser_resume,pause_key,play_selected,select_pattern_retry,select_pattern,pf_idle,pf_slice,pf_target,stream_fault,play_finished,song_cancelled,cleanup_timeout,no_copy_retry,wait_one_tick,song_finished,stop,browser_fetch,pending,load_song,reset_song,direct_open,read_exact,direct_seek,phase_marker,validate_sample_stream,check_memory,file_pos,read_addr,request,eof_size,track_pair,inst_kind,inst_partner,stream_len_hi,stream_pos_lo,stream_pos_mid,stream_pos_hi,fmt_rule,slot_offset,source_version

ui_head:
    lda #$8c
    jsr COUT
    PRINT ui_title
ui_rule:
    ldx #76
@dash:
    lda #$ad
    jsr COUT
    dex
    bne @dash
    jmp browser_cr
ui_title: .byte "A2MEDIA UNIVERSAL / NTP",13,0
ui_play:
    jsr ui_head
    PRINT playing_msg
    lda song+5
    ora #$b0
    jsr COUT
    PRINT ui_ch
    jsr print_path
    jsr ui_rule
    PRINT ui_controls
    lda browser_juke
    beq @done
    ora #$b0
    jsr COUT
    PRINT ui_juke
@done:
    rts
ui_ch: .byte "CH",13,"/",0
ui_controls: .byte "ESC/S STOP  N NEXT (JUKE)",13,0
ui_juke: .byte " JUKE (1 ONCE 2 LOOP)",13,0
ui_retry:
    lda copy_retry_used
    ora stage_retry_used
    beq @done
    PRINT copy_retry_msg
    lda copy_retry_used
    ora #$b0
    jsr COUT
    PRINT stage_retry_msg
    lda stage_retry_used
    ora #$b0
    jsr COUT
    PRINT retry_suffix
    rts
@done:
    rts
'''
def assemble(work,s,stem,cfg):
    (work/(stem+'.s')).write_text(s)
    subprocess.run(['ca65','-g','--cpu','6502','-I',str(HERE),'-o',stem+'.o',stem+'.s'],cwd=work,check=True)
    subprocess.run(['ld65','-C',str(HERE/cfg),'-Ln',stem+'.lbl','-m',stem+'.map','-o',stem+'.bin',stem+'.o'],cwd=work,check=True)
    result=(work/(stem+'.bin')).read_bytes()
    print(stem,len(result),'bytes',hashlib.sha256(result).hexdigest(),flush=True)
    return result

def main():
    baseline,out=map(Path,sys.argv[1:])
    img=bytearray(baseline.read_bytes())
    original=(HERE/'player.s').read_text()
    with tempfile.TemporaryDirectory() as td:
        w=Path(td)
        subprocess.run([sys.executable,str(HERE/'prepare.py'),str(w)],check=True)
        for name,transform,cfg,expected in [
             ('NTPDIAG.SYSTEM',lambda s:s,'system.cfg','6ff30d90d34b3a912680797a4be589a6561eb81bac9395e0e3ab913c74179533'),
             ('A2NTP.BIN',overlay,'module.cfg','8d9e2ed9e78fd0f8a02ec83419aea8dfe2edffd5b1e314b236f7212f51efa8aa')]:
            stem=name.split('.')[0]
            old=assemble(w,transform(original),stem+'-original',cfg)
            assert hashlib.sha256(old).hexdigest()==expected, 'Imported source does not match original volume: '+name
            data=assemble(w,revised(transform(original)),stem,cfg)
            assert len(data)<=0x4e00
            if name.endswith('.BIN'):assert data[3:8]==b'A2U1\x01'
            _,_,ents,_,_=disk.root(img)
            oldlen=len(disk.extract(img,ents[name]))
            disk.replace_sapling(img,name,data.ljust(oldlen,b'\0'))
            (out.parent/name).write_bytes(data)
            (out.parent/(stem+'.lbl')).write_bytes((w/(stem+'.lbl')).read_bytes())
        assert len(img)==8388608
        out.write_bytes(img)
        print('PASS',out.name,hashlib.sha256(img).hexdigest(),flush=True)

if __name__=='__main__':main()
),
        ('CACHE READ FAIL.','CACHE FAIL.'),('STAGE/BIND FAIL.','BIND FAIL.'),
        ('NTP VALID.','NTP OK.'),('MEDIA CHECK FAILED.','MEDIA FAIL.'),
        ('RELEASE FAIL: R/RESET.','RELEASE R/RESET.'),
        ('BANKS 1-8 OVERWRITTEN. Y=ENABLE: ','AUX BANKS 1-8 USED. Y? '),
        ('IIE ONLY. BANK 0; NO AUX RAMDISKS.','IIE BANK 0; NO AUX DISK.')):
        s=s.replace(a,b)
    return s

def revised(s):
    s=replace(s,'COUT = $FDED','COUT = native_out').replace('jsr $fdda','jsr native_hex').replace('jmp $fdda','jmp native_hex')
    # Register-preserving console adapter (both native and Videx).
    shim=(REC/'native_text.inc').read_text()
    shim=replace(shim,'    php\n    pha\n    txa\n    pha\n    tya\n    pha\n    tsx\n    lda $0103,x\n    sta nt_char','    php\n    sta nt_char\n    pha\n    txa\n    pha\n    tya\n    pha')
    s=replace(s,'    stx print_index\n    jsr COUT\n    ldx print_index\n    inx\n    bne print_z_load','    jsr COUT\n    inx\n    bne print_z_load')
    # Preserve R6 recovery policies in source, not binary-address patches.
    # Do not let anonymous labels in the new pause handler capture the
    # branches for a successful finish, manual next, or cancelled jukebox.
    s=replace(s,'''    lda browser_juke
    beq :+
    lda play_finished
    bne :+
    PRINT juke_skip_msg
:
    jmp browser_resume''','''    lda browser_juke
    beq juke_resume
    lda play_finished
    bne juke_resume
    PRINT juke_skip_msg
pause_key:
    jsr key
    cmp #13
    bne :+
    jmp play_selected
:
    cmp #$1b
    bne :+
    lda #0
    sta browser_juke
    jmp browser_resume
:
    and #$df
    cmp #'N'
    bne pause_key
juke_resume:
    jmp browser_resume''')
    s=replace(s,'    lda #$3d\n    jsr stream_cmd\n    bcs direct_open_bad\n    cmp #0\n    bne direct_open_bad','''    lda #$3d
    jsr stream_cmd
    bcs direct_open_bad
    cmp #0
    beq :+
    cmp #$f0
    bne direct_open_bad
    lda copy_retry_used
    cmp #5
    bcs direct_open_bad
    lda #1
    sta copy_retry_pending
    bne direct_open_bad
:''')
    assert s.count('jsr select_pattern\n')==2
    s=s.replace('jsr select_pattern\n','jsr select_pattern_retry\n')
    s=replace(s,'    jsr pf_slice\n    bcc :+\n    lda #1\n    sta stream_fault','    jsr pf_slice\n    bcc :+\n    lda #$ff\n    sta pf_target')
    s=replace(s,'    cmp #$08\n    bne :+\n    jmp browser_parent\n:','    cmp #$08\n    beq browser_up\n    cmp #$15\n    beq browser_down')
    s=replace(s,'    jsr reset_song\n    PRINT chosen_msg\n    jsr print_path','    jsr reset_song\n    jsr ui_head\n    PRINT chosen_msg\n    jsr print_path\n    jsr ui_retry')
    s=replace(s,'    PRINT playing_msg\n    inc diag_stage','    jsr ui_play\n    inc diag_stage')
    # Retry accounting remains unchanged; the next framed page displays counts.
    s=replace(s,'    PRINT copy_retry_msg\n    lda copy_retry_used\n    jmp retry_count','    jmp play_attempt')
    s=replace(s,'    PRINT stage_retry_msg\n    lda stage_retry_used\nretry_count:\n    ora #$b0\n    jsr COUT\n    PRINT retry_suffix','')
    s=replace(s,'browser_draw:\n    lda #$8c\n    jsr COUT\n    PRINT picker_title','browser_draw:\n    jsr ui_head\n    PRINT picker_title')
    s=replace(s,'browser_dir_done:\n    jsr browser_cr','browser_dir_done:\n    jsr browser_cr\n    jsr ui_rule')
    s=replace(s,'    PRINT picker_empty\n    jmp browser_draw_done','    PRINT picker_empty\n    inc browser_idx\n    jmp browser_blank')
    s=replace(s,'    ldy browser_len\n    jsr browser_read_byte\n    beq browser_print_end','    ldy browser_len\n    cpy #70\n    bcs browser_print_end\n    jsr browser_read_byte\n    beq browser_print_end')
    s=replace(s,'    bne browser_draw_row\n    jmp browser_draw_done','''    bne browser_draw_row
browser_blank:
    lda browser_idx
    cmp #BROWSE_N
    bcs browser_draw_done
    jsr browser_cr
    inc browser_idx
    bne browser_blank''')
    s=replace(s,'browser_draw_done:\n    PRINT picker_help','browser_draw_done:\n    jsr ui_rule\n    PRINT picker_help')
    s=replace(s,'picker_title: .byte "NINJAPLAY SD LIBRARY",13,"FOLDER: /",0','picker_title: .byte "FOLDER: /",0')
    s=replace(s,'picker_help: .byte 13,"U/D OR ARROWS  RETURN PLAY/OPEN",13,"J JUKE ONCE  R JUKE LOOP  N NEXT",13,"F/G PAGE  B PARENT  L RELOAD  Q QUIT",13,0','picker_help: .byte "U/D OR ARROWS  RETURN PLAY/OPEN",13,"J JUKE ONCE  R LOOP  F/G PAGE",13,"B PARENT  L RELOAD  Q MENU",13,0')
    s=replace(s,'chosen_msg: .byte 13,"LOADING /",0','chosen_msg: .byte "LOADING: /",0')
    s=replace(s,'playing_msg: .byte "PLAYING. ESC/S STOP, N NEXT (JUKE).",13,0','playing_msg: .byte "NOW PLAYING: ",0')
    s=replace(s,'juke_skip_msg: .byte "SKIP FAILED SONG. CHECK FTP GUARD.",13,0','juke_skip_msg: .byte "JUKE PAUSED: ENTER RETRY N NEXT ESC",13,0')
    s=replace(s,'copy_retry_msg: .byte "COPY VERIFY FAILED. RESTAGING ",0','copy_retry_msg: .byte "RETRY COPY ",0')
    s=replace(s,'stage_retry_msg: .byte "STAGING RETRY ",0','stage_retry_msg: .byte "/5 STAGE ",0')
    # Shorten verbose prose, retaining numeric diagnostic fields and outcomes.
    for a,b in [
        ('NTP A6R6 SETUP','NTP SETUP'),('DOC REPLACED','DOC'),('T1 OVERRIDE: TIMER FREE ONLY.','T1 FREE ONLY.'),
        ('IRQ DEALLOC FAIL. RESET REQUIRED.','IRQ FREE FAIL. RESET.'),('NO DOC V1 MIRROR IN SHARED MODE.','NO DOC V1 MIRROR (SHARED).'),
        ('RELEASE FAILED. R RETRY IF BUSY; ELSE RESET.','RELEASE FAIL. R RETRY OR RESET.'),
        ('RETRY SOURCE CHANGED. STOPPED.','RETRY SOURCE CHANGED.'),
        ('LAST TICK PEAK/LATE/SAT/MISS: ','TICK PEAK/LATE/SAT/MISS: '),
        ('MCU SD VERIFY. ESC=ABORT.','SD VERIFY. ESC ABORT.'),
        ('LEGACY DOC: NO VERIFY.','LEGACY DOC NO VERIFY.'),
        ('MEDIA MCU CHECK FAILED.','MEDIA CHECK FAILED.'),
        ('BAD/UNSUPPORTED NTP.','BAD/UNSUPPORTED NTP.')]:
        s=s.replace(a,b)
    # Compact length-prefixed paths use the register-preserving COUT wrapper.
    s=replace(s,'    lda #0\n    sta browser_pos\nbrowser_print_dir:\n    ldx browser_pos','    ldx #0\nbrowser_print_dir:')
    s=replace(s,'    inx\n    stx browser_pos\n    lda browser_dir,x','    inx\n    lda browser_dir,x')
    s=replace(s,'print_path:\n    lda #0\n    sta browser_pos\nprint_path_loop:\n    ldx browser_pos','print_path:\n    ldx #0\nprint_path_loop:')
    s=replace(s,'    inx\n    stx browser_pos\n    lda path,x','    inx\n    lda path,x')
    # Keep the actionable part of diagnostics and the full byte fields.
    for a,b in [
        ('IIE ONLY. BANK ZERO AT ENTRY; NO AUX RAMDISKS.','IIE ONLY. BANK 0; NO AUX RAMDISKS.'),
        ('BANKS 1-8 MAY BE OVERWRITTEN. Y TO ENABLE: ','BANKS 1-8 OVERWRITTEN. Y=ENABLE: '),
        ('AUX PROBE FAIL; USE DISK.','AUX FAIL; USE DISK.'),
        ('VERIFYING AUX PATTERNS.','VERIFY AUX.'),
        ('NEEDS DOC DIRECT A2.','NEED DOC DIRECT.'),
        ('DOC RETARGET FAILED.','DOC RETARGET FAIL.'),
        ('STREAMING NEEDS M6C.','NEED M6C STREAM.'),
        ('CACHE READ FAILED.','CACHE READ FAIL.'),
        ('DOC READBACK PASS.','DOC VERIFY PASS.'),
        ('MAIN RAM NOT FREE.','MAIN RAM BUSY.'),
        ('LAST ERROR STAGE/RC: ','STAGE/RC: '),
        ('DIR ERROR. L RELOAD / B PARENT.','DIR ERROR. L/B RETRY/BACK.'),
        ('(NO NTP FILES/FOLDERS)','(EMPTY)'),
        ('READING DIRECTORY...','READ DIR...'),
        ('RELEASE FAIL. R RETRY OR RESET.','RELEASE FAIL: R/RESET.'),
        ('RETRY SOURCE CHANGED.','SOURCE CHANGED.'),
        ('DOC STREAM READY.','STREAM READY.'),
        ('U/D OR ARROWS  RETURN PLAY/OPEN','U/D ARROWS  RETURN PLAY/OPEN'),
        ('B PARENT  L RELOAD  Q MENU','B PARENT  L RELOAD  Q EXIT')]:
        s=s.replace(a,b)
    # More compact rule, and fixed presentation before the timer is armed.
    s=compatibility(s)
    return s+shim+'''
select_pattern_retry:
    lda #6
    sta retry_left
@again:
    jsr select_pattern
    bcc @done
    dec retry_left
    bne @again
@done:
    rts
retry_left: .byte 0
.export browser_draw,browser_keys,ui_play,path,browser_count,browser_sel,browser_dir,browser_juke,browser_page,browser_resume,pause_key,play_selected,select_pattern_retry,select_pattern,pf_idle,pf_slice,pf_target,stream_fault,play_finished,song_cancelled,cleanup_timeout,no_copy_retry,wait_one_tick,song_finished,stop,browser_fetch,pending,load_song,reset_song,direct_open,read_exact,direct_seek,phase_marker,validate_sample_stream,check_memory,file_pos,read_addr,request,eof_size,track_pair,inst_kind,inst_partner,stream_len_hi,stream_pos_lo,stream_pos_mid,stream_pos_hi,fmt_rule,slot_offset,source_version

ui_head:
    lda #$8c
    jsr COUT
    PRINT ui_title
ui_rule:
    ldx #76
@dash:
    lda #$ad
    jsr COUT
    dex
    bne @dash
    jmp browser_cr
ui_title: .byte "A2MEDIA UNIVERSAL / NTP",13,0
ui_play:
    jsr ui_head
    PRINT playing_msg
    lda song+5
    ora #$b0
    jsr COUT
    PRINT ui_ch
    jsr print_path
    jsr ui_rule
    PRINT ui_controls
    lda browser_juke
    beq @done
    ora #$b0
    jsr COUT
    PRINT ui_juke
@done:
    rts
ui_ch: .byte "CH",13,"/",0
ui_controls: .byte "ESC/S STOP  N NEXT (JUKE)",13,0
ui_juke: .byte " JUKE (1 ONCE 2 LOOP)",13,0
ui_retry:
    lda copy_retry_used
    ora stage_retry_used
    beq @done
    PRINT copy_retry_msg
    lda copy_retry_used
    ora #$b0
    jsr COUT
    PRINT stage_retry_msg
    lda stage_retry_used
    ora #$b0
    jsr COUT
    PRINT retry_suffix
    rts
@done:
    rts
'''
def assemble(work,s,stem,cfg):
    (work/(stem+'.s')).write_text(s)
    subprocess.run(['ca65','-g','--cpu','6502','-I',str(HERE),'-o',stem+'.o',stem+'.s'],cwd=work,check=True)
    subprocess.run(['ld65','-C',str(HERE/cfg),'-Ln',stem+'.lbl','-m',stem+'.map','-o',stem+'.bin',stem+'.o'],cwd=work,check=True)
    result=(work/(stem+'.bin')).read_bytes()
    print(stem,len(result),'bytes',hashlib.sha256(result).hexdigest(),flush=True)
    return result

def main():
    baseline,out=map(Path,sys.argv[1:])
    img=bytearray(baseline.read_bytes())
    original=(HERE/'player.s').read_text()
    with tempfile.TemporaryDirectory() as td:
        w=Path(td)
        subprocess.run([sys.executable,str(HERE/'prepare.py'),str(w)],check=True)
        for name,transform,cfg,expected in [
             ('NTPDIAG.SYSTEM',lambda s:s,'system.cfg','6ff30d90d34b3a912680797a4be589a6561eb81bac9395e0e3ab913c74179533'),
             ('A2NTP.BIN',overlay,'module.cfg','8d9e2ed9e78fd0f8a02ec83419aea8dfe2edffd5b1e314b236f7212f51efa8aa')]:
            stem=name.split('.')[0]
            old=assemble(w,transform(original),stem+'-original',cfg)
            assert hashlib.sha256(old).hexdigest()==expected, 'Imported source does not match original volume: '+name
            data=assemble(w,revised(transform(original)),stem,cfg)
            assert len(data)<=0x4e00
            if name.endswith('.BIN'):assert data[3:8]==b'A2U1\x01'
            _,_,ents,_,_=disk.root(img)
            oldlen=len(disk.extract(img,ents[name]))
            disk.replace_sapling(img,name,data.ljust(oldlen,b'\0'))
            (out.parent/name).write_bytes(data)
            (out.parent/(stem+'.lbl')).write_bytes((w/(stem+'.lbl')).read_bytes())
        assert len(img)==8388608
        out.write_bytes(img)
        print('PASS',out.name,hashlib.sha256(img).hexdigest(),flush=True)

if __name__=='__main__':main()
