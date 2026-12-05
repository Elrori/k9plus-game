#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "k9_input.h"
#include "k9_frame.h"
int main(void) {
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
    assert(k9_crc16((const uint8_t*)"123456789",9)==0x29b1);
    unsigned n=k9_wrap(bytes,'S',1,65535,payload,sizeof(payload));
    assert(n==K9_FRAME_SIZE && k9_valid(bytes,'S',n));
    assert(!k9_valid(bytes,'S',n-1));
    assert(!k9_valid(bytes,'U',n));
    bytes[800]^=1;assert(!k9_valid(bytes,'S',n));
    puts("K9_GATEWAY_NATIVE_PASS: independent sources/expiry/opposites/max frame/CRC");
    return 0;
}
