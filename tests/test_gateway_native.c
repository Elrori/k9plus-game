#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "k9_input.h"
#include "k9_frame.h"
static uint16_t reference_crc(const uint8_t* p,unsigned n) {
    uint16_t c=0xffff;
    while(n--) {
        c^=(uint16_t)*p++<<8;
        for(int i=0;i<8;i++)c=(uint16_t)((c&0x8000)?(c<<1)^0x1021:c<<1);
    }
    return c;
}
int main(void) {
    // Both BLE devices and all four web sockets share the same two players.
    for(unsigned a=0;a<K9_CONTROLLERS;a++)for(unsigned b=0;b<K9_CONTROLLERS;b++)if(a!=b) {
        k9_seats_t seats={0};source_t src[K9_CONTROLLERS+1]={0};
        src[K9_CONTROLLERS]=(source_t){{0x400,0x800},1000000};
        assert(k9_join(&seats,a)==1 && k9_join(&seats,b)==2);
        assert(k9_join(&seats,a)==1 && seats.count==2);
        src[a]=(source_t){{1,0},1000000};src[b]=(source_t){{2,0},1000000};
        assert(k9_seated_merge(&seats,src,1000000)==0x08020401);
        src[K9_CONTROLLERS]=(source_t){0};
        assert(k9_seated_merge(&seats,src,1000000)==0x00020001);
        assert(k9_seated_merge(&seats,src,1350000)==0);
        unsigned c=0;while(c==a || c==b)c++;
        assert(k9_join(&seats,c)==0);
        k9_leave(&seats,a);
        assert(k9_player(&seats,b)==2 && k9_player(&seats,c)==1);
        assert(k9_join(&seats,a)==0); // reconnect cannot steal the live seats
        k9_leave(&seats,b);
        assert(k9_player(&seats,a)==2 && k9_player(&seats,c)==1);
        k9_leave(&seats,a);k9_leave(&seats,c);
        assert(seats.count==0 && !seats.owner[0] && !seats.owner[1]);
    }
    source_t inputs[6]={0};
    inputs[0]=(source_t){{1,0x400},1000000};
    inputs[1]=(source_t){{2,0x800},1100000};
    inputs[2]=(source_t){{1,0},1200000};
    assert(k9_merge(inputs,6,1200000)==0x0c000003);
    inputs[2]=(source_t){{0,0},1250000};
    assert(k9_merge(inputs,6,1250000)==0x0c000003); // web release preserves BLE A
    assert(k9_merge(inputs,6,1350000)==0x08000002); // BLE alone expires
    assert(k9_merge(inputs,6,1450000)==0); // USB independently expires
    inputs[0]=(source_t){{0x10,0x40},2000000};
    inputs[1]=(source_t){{0x20,0x80},2000000};
    assert(k9_merge(inputs,6,2000000)==0); // opposing sources neutralize
    uint8_t bytes[K9_FRAME_SIZE],payload[K9_MAX_PACKET];
    for(unsigned i=0;i<sizeof(payload);i++)payload[i]=(uint8_t)i;
    for(unsigned size=0;size<=sizeof(payload);size++)
        assert(k9_crc16(payload,size)==reference_crc(payload,size));
    assert(k9_crc16((const uint8_t*)"123456789",9)==0x29b1);
    unsigned n=k9_wrap(bytes,'S',1,65535,payload,sizeof(payload));
    assert(n==K9_FRAME_SIZE && k9_valid(bytes,'S',n));
    assert(!k9_valid(bytes,'S',n-1));
    assert(!k9_valid(bytes,'U',n));
    bytes[800]^=1;assert(!k9_valid(bytes,'S',n));
    puts("K9_GATEWAY_NATIVE_PASS: independent sources/expiry/opposites/max frame/CRC");
    return 0;
}
