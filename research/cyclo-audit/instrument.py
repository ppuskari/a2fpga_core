from pathlib import Path
def edit(name,old,new):
 p=Path('src')/name;s=p.read_text();assert old in s;p.write_text(s.replace(old,new))
edit('engine.h','        if(raster_ins_on', '''        if (raster_ins) {
            word32 event[4]={(word32)dfcyc,(word32)(dfcyc>>32),raster_pc,opcode};
            fwrite(event,sizeof(event),1,raster_ins);
        }
        if(0 && raster_ins_on''')
edit('headless.c','fopen("instructions.csv","w")','fopen("instructions.bin","wb")')
edit('headless.c','fprintf(raster_ins,"tick,pc,opcode,psr,acc,x,y,dp,db,b1,b2,b3\\n");','if(!raster_ins)return 7;')
edit('headless.c','f<420','f<1200')
edit('video.c',"        fputc('\\n',raster_palette);","""        fprintf(raster_palette,",%02x,%02x,%02x,%02x\\n",
             g_slow_memory_ptr[(bank<<16)+0x2000+line*160],
             g_slow_memory_ptr[(bank<<16)+0x2000+line*160+1],
             g_slow_memory_ptr[(bank<<16)+0x2000+line*160+158],
             g_slow_memory_ptr[(bank<<16)+0x2000+line*160+159]);""")
edit('headless.c','scb,palette_bytes','scb,palette_bytes,left0,left1,right1,right0')
edit('engine_c.c','if((tmp1 >= 0x19d00',"""if (tmp1>=0x12000 && tmp1<0x19d00 && ((tmp1-0x12000)%160==0 || (tmp1-0x12000)%160==159)) raster_event(dfcyc,'E',0xe00000+tmp1,val);
        if((tmp1 >= 0x19d00""")
edit('engine.h','if(0 && raster_ins_on', '''if (raster_ins && raster_pc>=0x900 && raster_pc<0xcef &&
            (raster_pc==0xa3c || raster_pc==0xa62 || raster_pc==0xa76 ||
            raster_pc==0xb34 || raster_pc==0xc0b || raster_pc==0xc82 ||
            raster_pc==0xa8a || raster_pc==0xa8d || raster_pc==0x971))
            fprintf(stderr,"STEP,%llu,%04x,%04x,%04x,%04x,%02x%02x%02x\\n",
               (unsigned long long)raster_start,raster_pc,acc,xreg,yreg,arg_ptr[1],arg_ptr[2],arg_ptr[3]);
        if(0 && raster_ins_on''')
