// SPDX-License-Identifier: GPL-3.0-or-later
// Headless KEGS 1.33 fixture. Link with the unmodified KEGS engine_c.c.
// Enter native mode after the demo's ROM calls, run its own initialization,
// code relocation, polling and self-modifying frame loop. No ROM required.
#include "defc.h"
#include <stdlib.h>
#include <stdio.h>
#include <stdarg.h>
int g_limit_speed=2, g_halt_sim,g_engine_recalc_event,g_code_red,g_ignore_halts,
    g_user_halt_bad,g_wait_pending,g_irq_pending,g_num_brk,g_num_cop,
    g_emul_6502_ind_page_cross_bug;
dword64 g_dcycles_end,g_cur_dfcyc;
byte *g_slow_memory_ptr,*g_rom_fc_ff_ptr,*g_rom_cards_ptr,*g_dummy_memory1_ptr;
Kimage g_debugwin_kimage;
word32 g_log_pc_enable, g_slow_mem_changed[0x20000];
Pc_log *g_log_pc_ptr,*g_log_pc_start_ptr,*g_log_pc_end_ptr;
Data_log *g_log_data_ptr,*g_log_data_start_ptr,*g_log_data_end_ptr;
Page_info page_info_rd_wr[0x20000+PAGE_INFO_PAD_SIZE];
static byte ram[1<<24] __attribute__((aligned(256)));
static byte io[256] = {[0x22]=0xf2,[0x29]=1,[0x36]=0x80};
static Engine_reg cpu;
static int pass;
void halt_printf(const char *fmt,...){
    va_list ap; va_start(ap,fmt); vfprintf(stderr,fmt,ap); va_end(ap); exit(2);
}
void scb_changed(dword64 a,word32 b,word32 c,word32 d){}
void check_breakpoints(word32 a,dword64 b,word32 c,word32 d){abort();}
void debugger_update_list_kpc(void){abort();}
word32 moremem_fix_vector_pull(word32 a){abort();}
byte *memalloc_align(int a,int b,void **c){abort();}
void video_set_active(Kimage *a,int b){abort();}
word32 get_memory_io(word32 addr,dword64 *t){
    unsigned v=((*t>>16)/65)%262;
    switch(addr&255){
    case 0x2e: return (v<256 ? v+256 : v-6)>>1;
    case 0: case 1: case 0x10: case 0x11: case 0x22: case 0x23:
    case 0x29: case 0x2a: case 0x34: case 0x35: case 0x41: return io[addr&255];
    default: halt_printf("unhandled read %06x PC %x\n",addr,cpu.kpc); return 0;
    }
}
void set_memory_io(word32 addr,int val,dword64 *t){
    unsigned tick=*t>>16;
    printf("%d,%u,%u,%u,%06X,%06X,%02X,%02X,",pass,tick/(262*65),tick/65%262,tick%65,cpu.kpc,addr,io[addr&255],val&255);
    // The relocated scroll routines set PAGE2, then STA absolute,X.
    // Record the destination of that next instruction separately.
    if(cpu.kpc==0xfd7 || cpu.kpc==0xfe0){
        unsigned pc=cpu.kpc+3;
        if(ram[pc]!=0x9d) halt_printf("unexpected relocated routine\n");
        printf("%06X", ((addr&1)<<16) + ram[pc+1] + (ram[pc+2]<<8) + cpu.xreg);
    }
    putchar('\n');
    // C300 enabled 80STORE. PAGE2 selects aux/main for $0400..07ff.
    if((addr&255)==0x54 || (addr&255)==0x55){
        for(int i=4;i<8;i++){
            byte *p=ram+256*i+(addr&1)*65536;
            SET_PAGE_INFO_RD(i,p);
            SET_PAGE_INFO_WR(i,p+((addr&1)?BANK_SHADOW2:BANK_SHADOW));
        }
    }
    io[addr&255]=val;
}
int main(int argc,char **argv){
    if(argc<2) return 1;
    FILE *f=fopen(argv[1],"rb");
    if(!f || fread(ram+0x2000,1,6251,f)!=6250) return 1;
    fclose(f);
    g_slow_memory_ptr=ram+0xe00000;
    for(int i=0;i<65536;i++){
        byte *p=ram+256*i;
        int flags=0;
        if(i==0xc0 || i==0xe0c0 || i==0xe1c0 || i==0x1c0)
            flags=BANK_IO_TMP|BANK_IO2_TMP;
        SET_PAGE_INFO_RD(i,p+flags);
        if((i>=4&&i<8)||(i>=0x20&&i<0x60)) flags=BANK_SHADOW;
        if(i>=0x120&&i<0x1a0) flags=BANK_SHADOW2;
        SET_PAGE_INFO_WR(i,p+flags);
    }
    Fplus speed={65536/2.8,(1.98-1.0/2.8)*65536};
    cpu=(Engine_reg){.kpc=0x2020,.stack=0x1ff,.fplus_ptr=&speed};
    if(argc>2) cpu.dfcyc=(dword64)atoi(argv[2])<<16;
    puts("pass,frame,line,h65,pc,address,old,new,next_text_dst");
    int count=argc>3?atoi(argv[3]):4;
    while(cpu.dfcyc<((dword64)100*262*65<<16)){
        if(cpu.kpc==0x2170 && ++pass>count) return 0;
        // Optional private snapshot after the strip update, before visible
        // scroller lines. Do not put the supplied demo or its data in Git.
        if(argc>4 && pass==count && cpu.kpc==0x2345){
            FILE *snapshot=fopen(argv[4],"wbx");
            if(!snapshot || fwrite(ram+0xe12000,1,32768,snapshot)!=32768) return 3;
            if(fclose(snapshot)) return 3;
        }
        g_dcycles_end=cpu.dfcyc;
        if(enter_engine(&cpu)||g_halt_sim) halt_printf("CPU stop PC %06x\n",cpu.kpc);
    }
    return 2;
}
