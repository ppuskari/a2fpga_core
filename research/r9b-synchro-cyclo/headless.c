#include "defc.h"
extern int g_audio_enable,g_limit_speed;
extern Engine_reg engine;
extern FILE *raster_log,*raster_ins,*raster_lines,*raster_irqs;
extern int raster_ins_on;
extern int adb_update_mouse(Kimage*,int,int,int,int);
extern Kimage g_mainwin_kimage;
static void snap(const char *name) {
 Kimage *k=&g_mainwin_kimage;
 FILE *f=fopen(name,"wb"); if(!f)return;
 fprintf(f,"P6\n%d %d\n255\n",k->a2_width_full,k->a2_height_full);
 for(int y=0;y<k->a2_height_full;y++) for(int x=0;x<k->a2_width_full;x++) {
   word32 v=k->wptr[y*k->a2_width_full+x]; fputc(v>>16,f);fputc(v>>8,f);fputc(v,f);
 } fclose(f);
}
int main(int argc,char **argv){
 if(parse_argv(argc,argv,1))return 1;
 g_audio_enable=0; g_limit_speed=2;
 if(kegs_init(32,704,480,0))return 2;
 video_set_red_mask(0xff0000);video_set_green_mask(0xff00);video_set_blue_mask(0xff);video_set_palette(); g_limit_speed=2;
 for(int f=0;f<90;f++){if(run_16ms())break;}
 fprintf(stderr,"After init PC %06x psr %04x\n",engine.kpc,engine.psr);
 const char *prog=getenv("PROGRAM"); unsigned base=0x2000;
 if(prog && !strcmp(prog,"BORDER"))base=0x1000;
 if(!prog)prog="S.C.DEMO";
 FILE *in=fopen(prog,"rb"); if(!in)return 3;
 int ch; unsigned a=base;
 while((ch=fgetc(in))!=EOF)set_memory_c(a++,ch,0);
 fclose(in);
 // Reproduce ProDOS SYS entry bank, emulation mode, IRQ disabled.
 engine.kpc=base;engine.psr=0x134;engine.acc=0;engine.xreg=0;engine.yreg=0;engine.stack=0x1ff;engine.direct=0;engine.dbank=0;
 clear_halt();
 raster_log=fopen("raster.csv","w"); if(!raster_log)return 4;
 fprintf(raster_log,"tick,vbl_tick,op,address,value,pc,ins_tick,opcode,psr,acc,x,y,dp,db,border,speed,mode,shadow\n");
 raster_ins=fopen("instructions.csv","w"); fprintf(raster_ins,"tick,pc,opcode,psr,acc,x,y,dp,db,b1,b2,b3\n");
 raster_lines=fopen("palette_lines.csv","w"); fprintf(raster_lines,"tick,vbl_tick,line,bank,scb,lo,hi\n"); raster_irqs=fopen("irq.csv","w"); fprintf(raster_irqs,"tick,vbl_tick,event,pc,irq_pending\n");
 for(int f=0;f<420;f++){if(f==120 || f==510 || f==810) adb_update_mouse(&g_mainwin_kimage,320,200,1,1); if(f==130 || f==520 || f==820) adb_update_mouse(&g_mainwin_kimage,320,200,0,1); if(f==180 || f==480 || f==960) adb_physical_key_update(&g_mainwin_kimage,0x31,32,0); if(f==185 || f==485 || f==965) adb_physical_key_update(&g_mainwin_kimage,0x31,32,1); raster_ins_on=(f%180==40);int ret=run_16ms();if(ret){fprintf(stderr,"stop %d frame %d PC %06x\n",ret,f,engine.kpc);break;} if(f%120==119){char out[32];snprintf(out,sizeof(out),"screen-%03d.ppm",f+1);snap(out);fprintf(stderr,"frame %d PC %06x\n",f+1,engine.kpc);}}
 fclose(raster_lines);fclose(raster_irqs);fclose(raster_ins);fclose(raster_log); raster_log=0;
 return 0;
}
