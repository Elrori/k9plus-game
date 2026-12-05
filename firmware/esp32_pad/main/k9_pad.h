#ifndef K9_PAD_H
#define K9_PAD_H
#include <stdbool.h>
#include <stdint.h>
#include <controller/uni_gamepad.h>

enum { K9_A=1, K9_B=2, K9_SELECT=4, K9_START=8,
       K9_UP=16, K9_DOWN=32, K9_LEFT=64, K9_RIGHT=128,
       K9_TURBO_A=256, K9_TURBO_B=512, K9_L=1024, K9_R=2048, K9_MENU=4096 };

static inline int8_t k9_axis(int32_t value, int8_t prev) {
    if (value <= -180) return -1;
    if (value >= 180) return 1;
    if (prev < 0 && value < -120) return -1;
    if (prev > 0 && value > 120) return 1;
    return 0;
}
static inline uint16_t k9_map(const uni_gamepad_t* gp, int8_t* x, int8_t* y) {
    uint16_t p=0;
    *x=k9_axis(gp->axis_x,*x); *y=k9_axis(gp->axis_y,*y);
    if (gp->buttons & BUTTON_A) p|=K9_A;
    if (gp->buttons & BUTTON_B) p|=K9_B;
    if (gp->buttons & BUTTON_Y) p|=K9_TURBO_A;
    if (gp->buttons & BUTTON_X) p|=K9_TURBO_B;
    if (gp->buttons & BUTTON_SHOULDER_L) p|=K9_L;
    if (gp->buttons & BUTTON_SHOULDER_R) p|=K9_R;
    if (gp->misc_buttons & MISC_BUTTON_SELECT) p|=K9_SELECT;
    if (gp->misc_buttons & MISC_BUTTON_START) p|=K9_START;
    if (gp->misc_buttons & MISC_BUTTON_CAPTURE) p|=K9_MENU;
    // D-pad takes precedence over stick per axis. Opposite directions neutralize.
    uint8_t vertical=gp->dpad & (DPAD_UP|DPAD_DOWN);
    uint8_t horizontal=gp->dpad & (DPAD_LEFT|DPAD_RIGHT);
    if (vertical == DPAD_UP || (!vertical && *y<0)) p|=K9_UP;
    if (vertical == DPAD_DOWN || (!vertical && *y>0)) p|=K9_DOWN;
    if (horizontal == DPAD_LEFT || (!horizontal && *x<0)) p|=K9_LEFT;
    if (horizontal == DPAD_RIGHT || (!horizontal && *x>0)) p|=K9_RIGHT;
    return p;
}
#endif
