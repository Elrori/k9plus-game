#pragma once
#include <stdint.h>
void k9_gateway_init(void);
// source 0: BLE, 1: USB, 2..5: independent web clients. Atomic two-player state.
void k9_gateway_pad(unsigned source, uint16_t p1, uint16_t p2);
void k9_gateway_menu(void);
void k9_gateway_ble_mask(unsigned mask);
void k9_gateway_web_init(void);
char* k9_gateway_status(char* out, unsigned size);
