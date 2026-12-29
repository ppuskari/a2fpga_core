#include <cstdio>
#include <cstdlib>
#include <cstring>
#include "cpu.hpp"
#include "cpus/cpu_65816_impl.hpp"
uint64_t debug_level=0;
// Renderer-free scanner: preserve the original NClockIIgs bus/refresh/scan
// timing and GS2 counter encoding, without generating pixel data.
VideoScannerII::VideoScannerII(MMU_II*) {}
VideoScannerII::~VideoScannerII() {}
void VideoScannerII::video_cycle(){if (++scan_index == cycles_per_frame) scan_index=0;}
void VideoScannerII::init_video_addresses(){}
void VideoScannerII::init_mode_table(){}
void VideoScannerII::set_video_mode(){}
void VideoScannerII::allocate(uint32_t){}
void VideoScannerII::clear_mode_change_queue(){}
struct Bus:MMU {
  NClockIIgs &clock; VideoScannerII &scan; cpu_state &cpu;
  uint8_t mem[65536]{}; uint8_t io[256]{};
  unsigned current_pc=0, writes=0;
  Bus(NClockIIgs& c,VideoScannerII& s,cpu_state& p):MMU(256,256),clock(c),scan(s),cpu(p){
    for(unsigned i=0;i<256;i++) if(i!=0xc0) map_page_both(i,mem+i*256,"RAM");
  }
  uint8_t read(uint32_t addr) override {
    addr &= 65535;
    if((addr>>8)!=0xc0) return mem[addr];
    clock.set_next_cycle_type(CYCLE_TYPE_SYNC);
    switch(addr&255){
    case 0x2e: return scan.get_counters(clock.needs_slow_sync()).v>>1;
    case 0x2f: {auto a=scan.get_counters(clock.needs_slow_sync());return ((a.v&1)<<7)|a.h;}
    case 0: return 0;
    default:return io[addr&255];
    }
  }
  void write(uint32_t addr,uint8_t data) override{
    addr &= 65535;
    if((addr>>8)!=0xc0){ mem[addr]=data; return; }
    clock.set_next_cycle_type(CYCLE_TYPE_SYNC);
    auto v=clock.get_vid_cycles(); auto a=scan.get_counters(clock.needs_slow_sync());
    printf("%llu,%u,%u,%04x,%04x,%02x,%02x,%llu\n",(unsigned long long)(v/17030),scan.get_vcount(),scan.get_hcount(),current_pc,addr,io[addr&255],data,(unsigned long long)clock.get_c14m());
    io[addr&255]=data;writes++;
  }
};
int main(int argc,char**argv){
  NClockIIgs clock(CLOCK_SET_US,CLOCK_2_8MHZ);
  VideoScannerII scan(nullptr);
  clock.set_video_scanner(&scan);
  cpu_state cpu(PROCESSOR_65816,1024);
  CPU6502Core<CPU65816_E_8_8_Traits,TraceEnabled> core(&clock); cpu.core=&core;
  Bus *bus=new Bus(clock,scan,cpu);cpu.set_mmu(bus);
  FILE *f=fopen(argv[1],"rb"); if(!f||fread(bus->mem+0x2000,1,1331,f)!=1331) return 1;fclose(f);
  // Start at the first raster initialization instruction after ROM text setup.
  cpu.E=1;cpu.p=0x34;cpu.sp=0x1ff;cpu.full_pc=0x2025;
  unsigned phase=argc>2?atoi(argv[2]):0, nframes=argc>3?atoi(argv[3]):300;
  for(unsigned q=0;q<phase;q++) clock.incr_cycles();
  puts("frame,line,h,pc,address,old,new,c14m");
  while(clock.get_vid_cycles()<17030ull*nframes){
    bus->current_pc=cpu.full_pc;
    core.execute_next(&cpu);
    if(cpu.full_pc<0x2000||cpu.full_pc>=0x2153){fprintf(stderr,"unexpected PC %06x\n",cpu.full_pc);return 2;}
  }
}
