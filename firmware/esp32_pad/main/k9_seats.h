#pragma once
#include <stdint.h>
#include <string.h>

#define K9_CONTROLLERS 6
// IDs are source+1; zero means vacant. Queue preserves connection order.
// USB debug input is deliberately outside this allocator.
typedef struct {uint8_t owner[2],queue[K9_CONTROLLERS],count;} k9_seats_t;
static inline unsigned k9_player(const k9_seats_t* s,unsigned source) {
    for(unsigned p=0;p<2;p++)if(s->owner[p]==source+1)return p+1;
    return 0;
}
static inline void k9_assign(k9_seats_t* s) {
    for(unsigned p=0;p<2;p++)if(!s->owner[p]) {
        for(unsigned i=0;i<s->count;i++)if(!k9_player(s,s->queue[i]-1u)) {
            s->owner[p]=s->queue[i];break;
        }
    }
}
static inline unsigned k9_join(k9_seats_t* s,unsigned source) {
    if(source>=K9_CONTROLLERS)return 0;
    for(unsigned i=0;i<s->count;i++)if(s->queue[i]==source+1)return k9_player(s,source);
    if(s->count<K9_CONTROLLERS)s->queue[s->count++]=(uint8_t)(source+1);
    k9_assign(s);return k9_player(s,source);
}
static inline void k9_leave(k9_seats_t* s,unsigned source) {
    for(unsigned p=0;p<2;p++)if(s->owner[p]==source+1)s->owner[p]=0;
    for(unsigned i=0;i<s->count;i++)if(s->queue[i]==source+1) {
        memmove(s->queue+i,s->queue+i+1,--s->count-i);break;
    }
    k9_assign(s);
}
