#pragma once
#include <stdint.h>
typedef struct {uint16_t buttons[2];int64_t updated;} source_t;
static inline uint32_t k9_merge(const source_t* sources,unsigned count,int64_t now) {
    uint16_t p[2]={0,0};
    for(unsigned i=0;i<count;i++)if(now-sources[i].updated<350000) {
        p[0]|=sources[i].buttons[0];p[1]|=sources[i].buttons[1];
    }
    for(unsigned i=0;i<2;i++) {
        if((p[i]&0x30)==0x30)p[i]&=(uint16_t)~0x30;
        if((p[i]&0xc0)==0xc0)p[i]&=(uint16_t)~0xc0;
    }
    return (p[0]&0xfff)|((uint32_t)(p[1]&0xfff)<<16);
}
