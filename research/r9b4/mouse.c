#include "defc.h"
extern int g_audio_enable,g_limit_speed;
extern Engine_reg engine;
extern FILE *raster_log,*raster_ins,*raster_lines,*raster_irqs;
extern int raster_ins_on;
extern FILE *raster_segments,*raster_palette;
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
 raster_segments=fopen("border_segments.csv","w");
 raster_palette=fopen("palette_snapshots.csv","w");
 if(!raster_segments || !raster_palette) return 5;
 fprintf(raster_segments,"render_vbl,index,integer_cycle,renderer_line,offset,next_color\n");
 fprintf(raster_palette,"render_tick,render_vbl,line,bank,scb,palette_bytes\n");
 raster_log=fopen("raster.csv","w"); if(!raster_log)return 4;
 fprintf(raster_log,"tick,vbl_tick,op,address,value,pc,ins_tick,opcode,psr,acc,x,y,dp,db,border,speed,mode,shadow\n");
 raster_ins=fopen("instructions.csv","w"); fprintf(raster_ins,"tick,pc,opcode,psr,acc,x,y,dp,db,b1,b2,b3\n");
 raster_lines=fopen("palette_lines.csv","w"); fprintf(raster_lines,"tick,vbl_tick,line,bank,scb,lo,hi\n"); raster_irqs=fopen("irq.csv","w"); fprintf(raster_irqs,"tick,vbl_tick,event,pc,irq_pending\n");
 for(int f=0;f<6000;f++){
 if(f==1200 || f==1212) adb_update_mouse(&g_mainwin_kimage,320,200,f==1200,1); if(f>=2100 && f<2150 && f%5==0) adb_update_mouse(&g_mainwin_kimage,0,10,0,0x1001); if(f==2150 || f==2162) adb_update_mouse(&g_mainwin_kimage,0,0,f==2150,0x1001); if(f==3000 || f==3012) adb_update_mouse(&g_mainwin_kimage,0,0,f==3000,0x1001); if(f==4300 || f==4312) adb_update_mouse(&g_mainwin_kimage,0,0,f==4300,0x1001);
 int ret=run_16ms();if(ret)break;
 if(f%150==149 || (f>=2099 && f<2260 && f%10==9)){char out[32];snprintf(out,sizeof(out),"screen-%04d.ppm",f+1);snap(out);fprintf(stderr,"frame %d PC %06x\n",f+1,engine.kpc);}}
 fclose(raster_segments);fclose(raster_palette);raster_segments=0;raster_palette=0;
 fclose(raster_lines);fclose(raster_irqs);fclose(raster_ins);fclose(raster_log); raster_log=0;
 return 0;
}
