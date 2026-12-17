#include "smm_ntp_stage.h"
#include "fpga_spi.h"
#include <string.h>
static smm_stage_info_t stage;
static uint32_t crc_state, scan_crc, scan_pos;
#define SMM_STEP_BYTES 1024u /* A7R1: bounded scan/generate work per mailbox step */
#define SMM_CRC_SEGMENT 32768u
/* Cumulative source CRC checkpoints, one per 32 KiB or final partial segment.
 * 152 entries = 608 bytes at the full 4.75 MiB capacity. No heap. */
static uint32_t source_crc[(SMM_CAPACITY+SMM_CRC_SEGMENT-1u)/SMM_CRC_SEGMENT];
static uint32_t scan_segment_start,scan_segment_crc;
static bool scan_retry_segment,scan_retry_full,scan_segment_used_burst;
/* Count mismatches before fallback destroys the evidence. No per-byte logging. */
static void stage_read_diag(uint32_t addr,const uint8_t *expected,const uint8_t *actual,uint16_t n){
    for(unsigned i=0;i<n;i++){
        uint8_t delta=expected[i]^actual[i];
        if(!delta)continue;
        if(!stage.first_bad_addr){stage.first_bad_addr=addr+i;
            stage.first_bad_expected=expected[i];stage.first_bad_actual=actual[i];}
        if(delta==0x20u){if(actual[i]&0x20u)stage.bit5_high++;else stage.bit5_low++;}
        else stage.other_bits++;
    }
}
#ifdef A2_SMM_BURST
static bool burst_write_ok;
static uint32_t read_retry_at[4];
static unsigned scan_level,scan_good_segments;
static const uint16_t read_size[4]={0,8,16,32};
#define SMM_READ_COOLDOWN 65536u
/* Each size has its own cooldown. A short tail mismatch cannot disable
 * a larger size which has not failed. Retry eligibility is measured in
 * payload bytes, not fragmented mailbox frame counts. */
static void checked_read(uint32_t addr,const uint8_t *expected,uint8_t *got,uint16_t n){
    while(n){
        const uint32_t pos=addr-stage.region.base;
        unsigned level=3;
        while(level && (read_size[level]>n || pos<read_retry_at[level]))level--;
        uint16_t k=level?read_size[level]:n;
        stage.read_frames[level]++;
        if(level){
            if(read_retry_at[level]){
                read_retry_at[level]=0;stage.read_promotions++;
            }
            fpga_spi_smm_burst_read(addr,got,k);
            stage.burst_read_bytes+=k;
            if(memcmp(got,expected,k)){
                stage_read_diag(addr,expected,got,k);
                stage.read_misses[level-1]++;
                stage.burst_read_fallbacks++;
                read_retry_at[level]=pos+SMM_READ_COOLDOWN;
                fpga_spi_xfer_read(FPGA_SPACE_SDRAM,addr,got,k);
            }
        }else{
            /* Do not swallow a tail at which a larger mode can be retried. */
            if(k>32u)k=32u;
            fpga_spi_xfer_read(FPGA_SPACE_SDRAM,addr,got,k);
        }
        addr+=k;expected+=k;got+=k;n-=k;
    }
}
#endif
/* Nibble CRC table: 64 bytes, two lookups rather than eight bit iterations. */
static const uint32_t crc_nibble[16]={
    0x00000000u,0x1db71064u,0x3b6e20c8u,0x26d930acu,
    0x76dc4190u,0x6b6b51f4u,0x4db26158u,0x5005713cu,
    0xedb88320u,0xf00f9344u,0xd6d6a3e8u,0xcb61b38cu,
    0x9b64c2b0u,0x86d3d2d4u,0xa00ae278u,0xbdbdf21cu
};
static uint32_t crc_byte(uint32_t crc,uint8_t b){
    crc^=b;
    crc=(crc>>4)^crc_nibble[crc&15u];
    return (crc>>4)^crc_nibble[crc&15u];
}
bool smm_ntp_begin(uint32_t bytes){
    if(stage.state!=SMM_STAGE_IDLE||smm_diag_active()||bytes<9u)return false;
    if(!smm_alloc(SMM_NTP,bytes,512,&stage.region))return false;
    stage.received=0;stage.crc=0;stage.read_retries=0;
    stage.burst_write_bytes=stage.burst_read_bytes=0;
    stage.burst_write_fallbacks=stage.burst_read_fallbacks=0;
#ifdef A2_SMM_BURST
    burst_write_ok=true;memset(read_retry_at,0,sizeof read_retry_at);
    scan_level=3;scan_good_segments=0;
#endif
    stage.fault_reason=0;scan_pos=0;scan_crc=UINT32_MAX;crc_state=UINT32_MAX;
    scan_segment_start=0;scan_segment_crc=UINT32_MAX;
    scan_retry_segment=scan_retry_full=scan_segment_used_burst=false;
    stage.scan_burst_bytes=stage.scan_bytewise_bytes=0;
    stage.scan_segment_retries=stage.scan_full_retries=0;
    memset(stage.scan_frames,0,sizeof stage.scan_frames);stage.state=SMM_STAGE_RECEIVING;return true;
}
bool smm_ntp_push(const uint8_t *data,uint16_t bytes){
    if(stage.state!=SMM_STAGE_RECEIVING)return false;
    if(!data||!bytes||bytes>stage.region.size-stage.received){stage.fault_reason=2;smm_ntp_fault();return false;}
    /* Verify every frame before publishing its length. Burst modes are independent
     * and fail closed to R3 bytewise transactions on the first mismatch. */
    uint8_t got[64];
    while(bytes){
        uint16_t n=bytes>sizeof got?sizeof got:bytes;
        uint32_t addr=stage.region.base+stage.received;
#ifdef A2_SMM_BURST
        bool used_fast_write=burst_write_ok && n>=8u;
        if(used_fast_write){
            fpga_spi_smm_burst_write(addr,data,n);
            stage.burst_write_bytes+=n;
        }else
#endif
        fpga_spi_xfer_write(FPGA_SPACE_SDRAM,addr,data,n);
#ifdef A2_SMM_BURST
        checked_read(addr,data,got,n);
#else
        fpga_spi_xfer_read(FPGA_SPACE_SDRAM,addr,got,n);
#endif
        if(memcmp(got,data,n)){
            stage_read_diag(addr,data,got,n);
            unsigned i=0;while(i<n && got[i]==data[i])i++;
            stage.fault_addr=addr+i;stage.fault_expected=data[i];stage.fault_actual=got[i];
            /* Retry read only: never hide an uncertain write by rewriting. */
            for(unsigned attempt=0;attempt<2 && memcmp(got,data,n);attempt++){
                stage.read_retries++;
                fpga_spi_xfer_read(FPGA_SPACE_SDRAM,addr,got,n);
            }
#ifdef A2_SMM_BURST
            /* Only this unpublished, exclusively owned destination can be
             * rewritten. Record a separate write fallback; never retry writes
             * to a READY allocation or hide a persistent bytewise mismatch. */
            if(memcmp(got,data,n) && used_fast_write){
                burst_write_ok=false;stage.burst_write_fallbacks++;
                for(unsigned level=1;level<4;level++)read_retry_at[level]=stage.received+SMM_READ_COOLDOWN;
                fpga_spi_xfer_write(FPGA_SPACE_SDRAM,addr,data,n);
                fpga_spi_xfer_read(FPGA_SPACE_SDRAM,addr,got,n);
                for(unsigned attempt=0;attempt<2 && memcmp(got,data,n);attempt++){
                    stage.read_retries++;
                    fpga_spi_xfer_read(FPGA_SPACE_SDRAM,addr,got,n);
                }
            }
#endif
            if(memcmp(got,data,n)){
                i=0;while(i<n && got[i]==data[i])i++;
                stage.fault_addr=addr+i;stage.fault_expected=data[i];stage.fault_actual=got[i];
                stage.fault_reason=1;smm_ntp_fault();return false;
            }
        }
        for(unsigned i=0;i<n;i++){
            crc_state=crc_byte(crc_state,got[i]);
            uint32_t end=stage.received+i+1u;
            if(end%SMM_CRC_SEGMENT==0 || end==stage.region.size)
                source_crc[(end-1u)/SMM_CRC_SEGMENT]=crc_state;
        }
        stage.received+=n;stage.crc=crc_state^UINT32_MAX;bytes-=n;data+=n;
    }
    return true;
}
bool smm_ntp_commit(uint32_t expected_crc){
    if(stage.state!=SMM_STAGE_RECEIVING)return false;
    if(stage.received!=stage.region.size||stage.crc!=expected_crc){stage.fault_reason=3;smm_ntp_fault();return false;}
    stage.state=SMM_STAGE_READY;return true;
}
void smm_ntp_fault(void){if(stage.state==SMM_STAGE_RECEIVING){if(!stage.fault_reason)stage.fault_reason=4;stage.state=SMM_STAGE_FAULT;}}
bool smm_ntp_abort(void){
    if(stage.region.handle&&!smm_free(SMM_NTP,stage.region.handle))return false;
    memset(&stage,0,sizeof stage);crc_state=0;return true;
}
bool smm_ntp_acquire(smm_region_t *out){
    if(!out||stage.state!=SMM_STAGE_READY)return false;
    if(!smm_pin(SMM_NTP,stage.region.handle))return false;
    *out=stage.region;return true;
}
bool smm_ntp_release(smm_handle_t handle){
    return stage.state==SMM_STAGE_READY&&handle==stage.region.handle&&smm_unpin(SMM_NTP,handle);
}
smm_stage_info_t smm_ntp_info(void){return stage;}

uint16_t smm_ntp_read(uint32_t offset,uint8_t *data,uint16_t capacity){
    if(stage.state!=SMM_STAGE_READY||!data||!capacity||capacity>SMM_NTP_READ_MAX||offset>=stage.region.size)return 0;
    uint32_t left=stage.region.size-offset;
    uint16_t n=left<capacity?(uint16_t)left:capacity;
    fpga_spi_xfer_read(FPGA_SPACE_SDRAM,stage.region.base+offset,data,n);
    return n;
}

/* Synthetic diagnostic: exercise the same allocated SDRAM path without MLI or FIFO data. */
int smm_ntp_generate_step(void){
    if(stage.state!=SMM_STAGE_RECEIVING)return -1;
    uint8_t b[64];
    for(unsigned k=0;k<SMM_STEP_BYTES/sizeof b && stage.received<stage.region.size;k++){
        uint32_t left=stage.region.size-stage.received;
        uint16_t n=left<sizeof b?(uint16_t)left:sizeof b;
        for(unsigned i=0;i<n;i++){uint32_t x=stage.received+i;b[i]=(uint8_t)(x^(x>>8)^(x>>16)^(x>>24));}
        if(!smm_ntp_push(b,n))return -1;
    }
    return stage.received==stage.region.size?1:0;
}
/* Independent read-only scan. Each checkpoint is compared against the
 * original staged CRC. On a fast segment mismatch, rewind only that segment
 * and retry bytewise. If that fails, one full bytewise pass is permitted.
 * No data is rewritten, and a mismatched final CRC never returns success. */
int smm_ntp_scan_step(void){
    if(stage.state!=SMM_STAGE_READY)return -1;
    uint8_t b[32];
    unsigned budget=SMM_STEP_BYTES;
    while(budget && scan_pos<stage.region.size){
        uint32_t left=stage.region.size-scan_pos;
        uint32_t boundary=SMM_CRC_SEGMENT-(scan_pos%SMM_CRC_SEGMENT);
        if(left>boundary)left=boundary;
        if(left>budget)left=budget;
        unsigned level=0;
#ifdef A2_SMM_BURST
        if(!scan_retry_segment&&!scan_retry_full){
            level=scan_level;
            while(level&&read_size[level]>left)level--;
        }
#endif
        uint16_t n=left<sizeof b?(uint16_t)left:sizeof b;
#ifdef A2_SMM_BURST
        if(level){
            n=read_size[level];
            fpga_spi_smm_burst_read(stage.region.base+scan_pos,b,n);
            stage.scan_burst_bytes+=n;scan_segment_used_burst=true;
        }else
#endif
        {
            fpga_spi_xfer_read(FPGA_SPACE_SDRAM,stage.region.base+scan_pos,b,n);
            stage.scan_bytewise_bytes+=n;
        }
        stage.scan_frames[level]++;
        for(unsigned i=0;i<n;i++)scan_crc=crc_byte(scan_crc,b[i]);
        scan_pos+=n;budget-=n;
        if(scan_pos%SMM_CRC_SEGMENT==0||scan_pos==stage.region.size){
            const uint32_t expected=source_crc[(scan_pos-1u)/SMM_CRC_SEGMENT];
            if(scan_retry_full){
                if(scan_crc!=expected && !stage.scan_full_bad_end){
                    stage.scan_full_bad_end=scan_pos;stage.scan_full_bad_expected=expected^UINT32_MAX;
                    stage.scan_full_bad_actual=scan_crc^UINT32_MAX;
                }
                continue;
            }
            if(scan_crc!=expected){
                if(!stage.scan_bad_end){
                    stage.scan_bad_end=scan_pos;stage.scan_bad_expected=expected^UINT32_MAX;
                    stage.scan_bad_actual=scan_crc^UINT32_MAX;
                }
                if(!scan_retry_segment && scan_segment_used_burst){
                    stage.scan_segment_retries++;
                    scan_retry_segment=true;
                    scan_pos=scan_segment_start;scan_crc=scan_segment_crc;
#ifdef A2_SMM_BURST
                    if(scan_level)scan_level--;
                    scan_good_segments=0;
#endif
                    return 0;
                }
                stage.scan_full_retries++;
                scan_retry_full=true;scan_retry_segment=false;
                scan_pos=0;scan_crc=UINT32_MAX;
                return 0;
            }
#ifdef A2_SMM_BURST
            if(!scan_retry_segment && ++scan_good_segments>=4u && scan_level<3u){
                scan_level++;scan_good_segments=0;
            }
#endif
            scan_retry_segment=false;scan_segment_used_burst=false;
            scan_segment_start=scan_pos;scan_segment_crc=scan_crc;
        }
    }
    if(scan_pos<stage.region.size)return 0;
    if((scan_crc^UINT32_MAX)!=stage.crc){
        if(!scan_retry_full){
            stage.scan_full_retries++;
            scan_retry_full=true;scan_pos=0;scan_crc=UINT32_MAX;
            return 0;
        }
        stage.fault_reason=5;
        /* CRC locates the first disagreeing prefix, not an individual byte. */
        stage.fault_addr=stage.region.base+(stage.scan_full_bad_end?((stage.scan_full_bad_end-1u)/SMM_CRC_SEGMENT)*SMM_CRC_SEGMENT:0u);
        stage.state=SMM_STAGE_FAULT;return -1;
    }
    stage.scan_verified=1;
    return 1;
}

/* Private-memory A7R1 lab. Two write methods and three independent read
 * methods; read each complete allocation after writing. No SD/FTP or DOC writes.
 * Static state, maximum 512 bytes per step (64 for single-byte transactions). */
static smm_region_t diag_region;
static smm_diag_info_t diag_result;
static uint32_t diag_pos;
static unsigned diag_write,diag_phase; /* 0 write; 1..3 read */
static uint8_t diag_pattern(uint32_t off,unsigned pass){
    return (uint8_t)(off^(off>>8)^(off>>16)^(pass?0xffu:0u));
}
bool smm_diag_active(void){return diag_region.handle!=0;}
const smm_diag_info_t *smm_diag_info(void){return &diag_result;}
bool smm_diag_begin(void){
    if(smm_diag_active() || stage.state!=SMM_STAGE_IDLE)return false;
    if(!smm_alloc(SMM_MEDIA,SMM_DIAG_BYTES,512,&diag_region))return false;
    memset(&diag_result,0,sizeof diag_result);
    diag_result.base=diag_region.base;
#ifdef A2_SMM_BURST
    diag_result.write_modes=2;diag_result.read_modes=3;
#else
    diag_result.write_modes=1;diag_result.read_modes=2;
#endif
    diag_pos=0;diag_write=0;diag_phase=0;
    return true;
}
bool smm_diag_abort(void){
    if(!diag_region.handle)return true;
    if(!smm_free(SMM_MEDIA,diag_region.handle))return false;
    memset(&diag_region,0,sizeof diag_region);return true;
}
static void diag_compare(smm_diag_count_t *c,uint32_t off,const uint8_t *got,uint16_t n){
    for(unsigned i=0;i<n;i++){
        uint8_t exp=diag_pattern(off+i,diag_write),delta=exp^got[i];
        c->tested++;
        if(!delta)continue;
        if(!c->errors){c->first_addr=diag_region.base+off+i;c->first_expected=exp;c->first_actual=got[i];}
        c->errors++;
        if(delta==0x20u){if(got[i]&0x20u)c->bit5_high++;else c->bit5_low++;}
        else c->other_bits++;
    }
}
int smm_diag_step(void){
    if(!smm_diag_active())return -1;
    if(diag_write>=diag_result.write_modes)return smm_diag_abort()?1:-1;
    uint8_t b[32];
    unsigned budget=diag_phase==1?64u:512u;
    while(budget && diag_pos<diag_region.size){
        uint16_t n=diag_phase==1?1u:sizeof b;
        if(n>budget)n=(uint16_t)budget;
        if(n>diag_region.size-diag_pos)n=(uint16_t)(diag_region.size-diag_pos);
        uint32_t addr=diag_region.base+diag_pos;
        if(!diag_phase){
            for(unsigned i=0;i<n;i++)b[i]=diag_pattern(diag_pos+i,diag_write);
#ifdef A2_SMM_BURST
            if(diag_write)fpga_spi_smm_burst_write(addr,b,n);else
#endif
            fpga_spi_xfer_write(FPGA_SPACE_SDRAM,addr,b,n);
        }else{
#ifdef A2_SMM_BURST
            if(diag_phase==3)fpga_spi_smm_burst_read(addr,b,n);else
#endif
            fpga_spi_xfer_read(FPGA_SPACE_SDRAM,addr,b,n);
            diag_compare(&diag_result.counts[diag_write][diag_phase-1],diag_pos,b,n);
        }
        diag_pos+=n;budget-=n;
    }
    if(diag_pos<diag_region.size)return 0;
    diag_pos=0;
    if(++diag_phase<=diag_result.read_modes)return 0;
    diag_phase=0;
    if(++diag_write<diag_result.write_modes)return 0;
    return smm_diag_abort()?1:-1;
}

#ifdef A2_SMM_STREAM
#define STREAM_AP 0x800500u
static smm_handle_t stream_handle;
static bool stream_capability(void){
    uint8_t sig[4];fpga_spi_xfer_read(FPGA_SPACE_LOCAL,STREAM_AP,sig,4);
    return !memcmp(sig,"NTS1",4);
}
static bool stream_stop_hw(void){
    const uint8_t stop=0x5a;uint8_t status;
    /* Bounded, release the SPI lock each poll. A failed drain is sticky
     * at the caller: retain the allocation until a retry or cold reset. */
    for(unsigned i=0;i<256;i++){
        if((i&15u)==0)fpga_spi_xfer_write(FPGA_SPACE_LOCAL,STREAM_AP+10,&stop,1);
        fpga_spi_xfer_read(FPGA_SPACE_LOCAL,STREAM_AP+10,&status,1);
        if((status&3u)==2u && !(status&0xf8u))return true;
    }
    return false;
}
bool smm_stream_boot_guard(void){
    if(!stream_capability()||!stream_stop_hw())return false;
    return true;
}
bool smm_stream_bound(void){return stream_handle!=0;}
bool smm_stream_unbind(void){
    if(!stream_handle)return true;
    if(!stream_capability()||!stream_stop_hw())return false;
    if(!smm_ntp_release(stream_handle))return false;
    stream_handle=0;return true;
}
/* FPGA drained is a live idle indication, not a sticky grant. Video and
 * other SDRAM clients can make it deassert between separate SPI commands.
 * Keep hardware's write guard; retry rejected bytes and ARM with readback.
 * No sample data is rewritten, and no region is released without drain. */
static uint8_t bind_error,bind_status;
uint8_t smm_stream_bind_error(void){return bind_error;}
uint8_t smm_stream_bind_status(void){return bind_status;}
static uint8_t stream_status(void){
    uint8_t status=0xff;
    fpga_spi_xfer_read(FPGA_SPACE_LOCAL,STREAM_AP+10,&status,1);
    bind_status=status;
    return status;
}
static bool stream_write_checked(unsigned off,uint8_t value){
    for(unsigned i=0;i<64;i++){
        uint8_t got=0xff;
        fpga_spi_xfer_write(FPGA_SPACE_LOCAL,STREAM_AP+off,&value,1);
        fpga_spi_xfer_read(FPGA_SPACE_LOCAL,STREAM_AP+off,&got,1);
        if(got==value)return true;
    }
    return false;
}
static bool stream_bind_fail(uint8_t error,bool cleanup){
    bind_error=error;
    (void)stream_status();
    if(cleanup)(void)smm_stream_unbind();
    return false;
}
bool smm_stream_bind(uint32_t expected_crc){
    bind_error=0;bind_status=0xff;
    if(stream_handle){bind_error=1;return false;}
    if(stage.state!=SMM_STAGE_READY){bind_error=2;return false;}
    if(!stage.scan_verified){bind_error=3;return false;}
    if(stage.crc!=expected_crc){bind_error=4;return false;}
    if(!stream_capability()){bind_error=5;return false;}
    smm_region_t r;
    if(!smm_ntp_acquire(&r)){bind_error=6;return false;}
    stream_handle=r.handle;
    if(!stream_stop_hw())return stream_bind_fail(7,false);
    uint8_t cfg[6],got[6];
    for(unsigned i=0;i<3;i++){
        cfg[i]=(uint8_t)(r.base>>(8*i));cfg[i+3]=(uint8_t)(r.size>>(8*i));
    }
    for(unsigned i=0;i<6;i++)
        if(!stream_write_checked(4+i,cfg[i]))
            return stream_bind_fail((uint8_t)(0x14+i),true);
    fpga_spi_xfer_read(FPGA_SPACE_LOCAL,STREAM_AP+4,got,6);
    if(memcmp(cfg,got,6))return stream_bind_fail(0x1a,true);
    uint8_t cmd=0xa5;
    for(unsigned i=0;i<64;i++){
        uint8_t status=stream_status();
        if((status&5u)==5u && !(status&0xf8u))return true;
        if(status&0xf9u)return stream_bind_fail(0x1b,true);
        /* Only request ARM when the verified descriptor is valid and the
         * hardware reports drained. A busy transition can still reject it. */
        if((status&6u)==6u)
            fpga_spi_xfer_write(FPGA_SPACE_LOCAL,STREAM_AP+10,&cmd,1);
    }
    {
        uint8_t status=stream_status();
        if((status&5u)==5u && !(status&0xf8u))return true;
    }
    return stream_bind_fail(0x1b,true);
}
#endif
