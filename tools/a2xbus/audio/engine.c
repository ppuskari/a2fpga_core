#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include "ayumi.h"
#include "ssi263.h"
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

enum { RATE=48000 };
static struct ayumi ay[4];
static unsigned char regs[4][16];
static ssi263_t speech;
static int chips;
static float dc[2];

static void reset(int c) {
    memset(regs[c],0,16);
    ayumi_configure(&ay[c],0, chips==4 ? 2045454.f : 1022727.f,RATE);
    ayumi_set_noise(&ay[c],1);
    ayumi_set_envelope_shape(&ay[c],0);
}

static void write_ay(int c,int r,int v) {
    struct ayumi *a=&ay[c];
    unsigned char *p=regs[c];
    p[r]=v;
    if(r<6) {
        int j=r&~1;
        ayumi_set_tone(a,j/2,p[j]+256*(p[j+1]&15));
    } else if(r==6) ayumi_set_noise(a,v&31);
    else if(r<=10) {
        for(int i=0;i<3;i++) {
            ayumi_set_volume(a,i,p[8+i]&15);
            ayumi_set_mixer(a,i,(p[7]>>i)&1,(p[7]>>(i+3))&1,(p[8+i]>>4)&1);
        }
    } else if(r<=12) ayumi_set_envelope(a,p[11]+256*p[12]);
    else if(r==13) ayumi_set_envelope_shape(a,v&15); /* even identical writes */
}

static void sample(uint64_t frame) {
    ssi263_tick(&speech,frame*1000000/RATE);
    float s=ssi263_render_sample(&speech)*0.32f;
    float out[2]={s,s};
    for(int c=0;c<chips;c++) {
        ayumi_process(&ay[c]);
        out[c&1]+=ay[c].left*(0.40f/chips);
    }
    for(int k=0;k<2;k++) {
        dc[k]+=0.0013f*(out[k]-dc[k]);
        float x=out[k]-dc[k];
        if(!isfinite(x)) exit(3);
        int pcm=(int)(32767.f*fminf(1.f,fmaxf(-1.f,x)));
        putchar(pcm&255);
        putchar(((unsigned)pcm>>8)&255);
    }
}

/* Private input from render.py: absolute frame, chip (4=speech), register, byte.
   Register 16 resets one AY. Device 5 marks the exclusive end frame. */
int main(int argc,char **argv) {
#ifdef _WIN32
    _setmode(_fileno(stdout),_O_BINARY);
#endif
    if(argc!=2 || (strcmp(argv[1],"2") && strcmp(argv[1],"4"))) return 2;
    chips=atoi(argv[1]);
    for(int c=0;c<chips;c++) reset(c);
    ssi263_init(&speech);
    ssi263_set_sample_rate(&speech,RATE);
    unsigned long long t,frame=0;
    int c,r,v;
    while(scanf("%llu%d%d%d",&t,&c,&r,&v)==4) {
        if(t<frame || t>RATE*3600ULL || r<0 || v<0 || v>255 ||
           c<0 || c>5 || (c<4 && (c>=chips || r>16)) || (c==4 && r>4)) return 2;
        while(frame<t) sample(frame++);
        if(c==5) return fflush(stdout) || ferror(stdout);
        if(c==4) ssi263_inject_reg(&speech,r,v,frame*1000000/RATE);
        else if(r==16) reset(c);
        else write_ay(c,r,v);
    }
    return 2;
}
