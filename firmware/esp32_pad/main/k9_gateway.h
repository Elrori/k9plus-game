#pragma once
#include <stdint.h>
void k9_gateway_init(void);
// Controller sources 0..1: BLE devices; 2..5: independent web clients.
unsigned k9_gateway_join(unsigned source);
void k9_gateway_leave(unsigned source);
unsigned k9_gateway_player(unsigned source);
unsigned k9_gateway_controller(unsigned source, uint16_t buttons);
// USB debugging can address either player but never reserves a player seat.
void k9_gateway_debug_pad(uint16_t p1, uint16_t p2);
void k9_gateway_menu(void);
void k9_gateway_ble_mask(unsigned mask);
void k9_gateway_web_init(void);
char* k9_gateway_status(char* out, unsigned size);
