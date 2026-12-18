#include "catalog_shared.h"
#include "mcu_mod_now_playing.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define N 500u
#define CHUNKS 9u
static void release(char *p, unsigned *freed)
{
    void *raw=catalog_chunk_release(p);
    if(raw){++*freed;free(raw);}
}
static void run(bool browser_first)
{
    char *browser_chunks[CHUNKS]={0},*juke_chunks[CHUNKS]={0};
    catalog_browser_ref_t refs[N+1];
    catalog_track_ref_t tracks[N];
    unsigned count=0,freed=0;
    for(unsigned c=0;c<CHUNKS;c++){
        browser_chunks[c]=catalog_chunk_init(malloc(sizeof(catalog_chunk_t)+1024u));
        assert(browser_chunks[c]);
    }
    refs[0]=(catalog_browser_ref_t){0,0,1}; /* directory, never a track */
    for(unsigned i=0;i<N;i++){
        unsigned c=i/60u,off=(i%60u)*16u+16u;
        refs[i+1]=(catalog_browser_ref_t){off,c,0};
        char name[32];snprintf(name,sizeof(name),"Track%03u.mod",i);
        assert(strlen(name)<16u);strcpy(browser_chunks[c]+off,name);
    }
    assert(!catalog_share_mod(refs,N+1,browser_chunks,CHUNKS,tracks,N-1,juke_chunks,CHUNKS,&count));
    assert(!catalog_share_mod(refs,N+1,browser_chunks,CHUNKS,tracks,N,juke_chunks,CHUNKS-1,&count));
    assert(count==0);
    assert(catalog_share_mod(refs,N+1,browser_chunks,CHUNKS,tracks,N,juke_chunks,CHUNKS,&count));
    assert(count==N);
    for(unsigned c=0;c<CHUNKS;c++){
        assert(catalog_chunk_header(browser_chunks[c])->refs==2u);
        assert(browser_chunks[c]==juke_chunks[c]);
    }
    for(unsigned c=0;c<CHUNKS;c++)release(browser_first?browser_chunks[c]:juke_chunks[c],&freed);
    assert(freed==0);
    for(unsigned i=0;i<N;i++){
        char expected[32];snprintf(expected,sizeof(expected),"Track%03u.mod",i);
        assert(tracks[i].dir_id==0 && strcmp((browser_first?juke_chunks:browser_chunks)[tracks[i].chunk_id]+tracks[i].offset,expected)==0);
    }
    for(unsigned c=0;c<CHUNKS;c++)release(browser_first?juke_chunks[c]:browser_chunks[c],&freed);
    assert(freed==CHUNKS);
}
int main(void)
{
    run(true);run(false);
    mod_now_playing_t now;
    for(unsigned channels=4;channels<=8;channels+=2){
        mod_now_playing_publish_channels("ProTracker/1/test.mod",270,500,channels);
        assert(mod_now_playing_snapshot(&now) && now.active && now.channels==channels);
        assert(now.track==270 && now.total==500 && !strcmp(now.path,"ProTracker/1/test.mod"));
    }
    mod_now_playing_clear();
    assert(mod_now_playing_snapshot(&now) && !now.active && !now.channels);
    puts("PASS 500-track shared catalog, both release orders, capacity rejection and actual MOD channels");
    return 0;
}
