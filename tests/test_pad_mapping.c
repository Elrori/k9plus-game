// Native unit test against the pinned Bluepad32 gamepad header (no mocks).
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "k9_pad.h"

int main(void) {
    uni_gamepad_t gp={0};
    int8_t x=0,y=0;
    assert(k9_map(&gp,&x,&y)==0);
    static const uint16_t buttons[]={BUTTON_A,BUTTON_B,BUTTON_X,BUTTON_Y,
        BUTTON_SHOULDER_L,BUTTON_SHOULDER_R};
    static const uint16_t expected[]={K9_A,K9_B,K9_TURBO_B,K9_TURBO_A,K9_L,K9_R};
    for(unsigned i=0;i<sizeof(buttons)/sizeof(*buttons);i++) {
        gp.buttons=buttons[i]; assert(k9_map(&gp,&x,&y)==expected[i]);
    }
    gp.buttons=0;
    gp.misc_buttons=MISC_BUTTON_SELECT|MISC_BUTTON_START|MISC_BUTTON_CAPTURE;
    assert(k9_map(&gp,&x,&y)==(K9_SELECT|K9_START|K9_MENU));
    gp.misc_buttons=MISC_BUTTON_SYSTEM;
    assert(k9_map(&gp,&x,&y)==0); // no accidental Xbox button reset/menu
    gp.misc_buttons=0;
    gp.axis_x=179;gp.axis_y=-179;assert(k9_map(&gp,&x,&y)==0);
    gp.axis_x=180;gp.axis_y=-180;assert(k9_map(&gp,&x,&y)==(K9_RIGHT|K9_UP));
    gp.axis_x=121;gp.axis_y=-121;assert(k9_map(&gp,&x,&y)==(K9_RIGHT|K9_UP));
    gp.axis_x=120;gp.axis_y=-120;assert(k9_map(&gp,&x,&y)==0);
    gp.axis_x=-512;gp.axis_y=511;assert(k9_map(&gp,&x,&y)==(K9_LEFT|K9_DOWN));
    gp.dpad=DPAD_UP|DPAD_RIGHT;assert(k9_map(&gp,&x,&y)==(K9_UP|K9_RIGHT));
    gp.dpad=DPAD_UP|DPAD_DOWN|DPAD_LEFT|DPAD_RIGHT;
    assert(k9_map(&gp,&x,&y)==0); // physical opposites neutralize, even against stick
    gp.dpad=0;gp.axis_x=0;gp.axis_y=0;assert(k9_map(&gp,&x,&y)==0);
    assert(k9_crc8((const uint8_t*)"123456789",9)==0xf4); // CRC-8/SMBUS known vector
    uint8_t frame[10];
    k9_frame(frame,255,3,0x1c91,0x0222);
    const uint8_t expected_frame[]={0xa5,0x5a,1,255,3,0x91,0x1c,0x22,2,0x44};
    assert(memcmp(frame,expected_frame,10)==0);
    k9_frame(frame,0,0,0xffff,0xffff);
    assert(frame[4]==0&&frame[5]==0&&frame[6]==0&&frame[7]==0&&frame[8]==0);
    k9_frame(frame,0,1,0xffff,0xffff);
    assert(frame[4]==1&&frame[5]==0xff&&frame[6]==0x1f&&frame[7]==0&&frame[8]==0);
    puts("K9_PAD_MAPPING_PASS");
    return 0;
}
