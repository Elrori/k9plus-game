#pragma once
#include <stdint.h>
#include <string.h>
#define K9_MAX_PACKET 1472
#define K9_FRAME_SIZE (K9_MAX_PACKET+12)
static inline uint16_t k9_u16(const uint8_t* p) { return p[0]|((uint16_t)p[1]<<8); }
static inline void k9_put16(uint8_t* p,uint16_t v) { p[0]=v;p[1]=v>>8; }
static inline uint32_t k9_u32(const uint8_t* p) { return k9_u16(p)|((uint32_t)k9_u16(p+2)<<16); }
static inline uint16_t k9_crc16(const uint8_t* p,unsigned n) {
    uint16_t c=0xffff;
    while(n--) { c^=(uint16_t)*p++<<8;for(int i=0;i<8;i++)c=(c&0x8000)?(c<<1)^0x1021:c<<1; }
    return c;
}
static inline unsigned k9_wrap(uint8_t* p,char transport,uint8_t type,uint16_t seq,const uint8_t* data,unsigned n) {
    memcpy(p,"K9",2);p[2]=transport;p[3]='1';p[4]=type;p[5]=0;
    k9_put16(p+6,seq);k9_put16(p+8,n);if(n)memcpy(p+10,data,n);
    k9_put16(p+10+n,k9_crc16(p,10+n));return n+12;
}
static inline int k9_valid(const uint8_t* p,char transport,unsigned n) {
    return n>=12 && p[0]=='K' && p[1]=='9' && p[2]==transport && p[3]=='1' &&
        k9_u16(p+8)<=K9_MAX_PACKET && n==12u+k9_u16(p+8) && k9_u16(p+n-2)==k9_crc16(p,n-2);
}
