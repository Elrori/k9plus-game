#include <string.h>
#include <uni.h>
#include <btstack_run_loop.h>
#include <gap.h>
#include "k9_gateway.h"
#include <esp_timer.h>
#include <esp_err.h>
#include "sdkconfig.h"
#include "k9_pad.h"

// Device handles stay in BTstack; gateway shares player seats with web clients.
static struct {
    uni_hid_device_t* device;
    uint16_t buttons;
    int8_t x,y;
    unsigned player;
} seats[2];
static btstack_timer_source_t heartbeat;
static bool menu_previous;
static int64_t menu_combo_since;
static bool menu_combo_fired;
static int seat_for(uni_hid_device_t* d) {
    for(int i=0;i<2;i++) if(seats[i].device==d) return i;
    return -1;
}
static void send_state(void) {
    k9_gateway_ble_mask((seats[0].device?1:0)|(seats[1].device?2:0));
    uint16_t p1=seats[0].device && k9_gateway_player(0)?seats[0].buttons:0;
    uint16_t p2=seats[1].device && k9_gateway_player(1)?seats[1].buttons:0;
    bool menu=((p1|p2)&K9_MENU)!=0;
    int64_t now=esp_timer_get_time();
    bool combo=((p1&12)==12)||((p2&12)==12);
    if(combo) {
        if(!menu_combo_since)menu_combo_since=now;
        if(!menu_combo_fired && now-menu_combo_since>=500000) {k9_gateway_menu();menu_combo_fired=true;}
    } else {menu_combo_since=0;menu_combo_fired=false;}
    // The ESP owns the menu chord. Do not also trigger the FPGA's legacy
    // SELECT+START timer and race the explicit MENU command.
    if((p1&12)==12)p1&=(uint16_t)~12;
    if((p2&12)==12)p2&=(uint16_t)~12;
    if(menu && !menu_previous)k9_gateway_menu();
    menu_previous=menu;
    for(unsigned i=0;i<2;i++)if(seats[i].device) {
        unsigned player=k9_gateway_controller(i,i?p2:p1);
        if(player!=seats[i].player) {
            seats[i].player=player;
            if(seats[i].device->report_parser.set_player_leds)
                seats[i].device->report_parser.set_player_leds(seats[i].device,player?(1u<<(player-1)):0);
        }
    }
}
static void tick(btstack_timer_source_t* timer) {
    send_state();
    btstack_run_loop_set_timer(timer,10);
    btstack_run_loop_add_timer(timer);
}
static void init(int argc,const char** argv) {
    ARG_UNUSED(argc); ARG_UNUSED(argv);

}
static void initialized(void) {
    // uni_hid_device_setup() runs after init() and resets this override.
    uni_hid_device_set_allowed_types(UNI_HID_DEVICE_TYPE_GAMEPAD);
#if CONFIG_K9_PAD_CLEAR_KEYS_ON_BOOT
    uni_bt_del_keys_unsafe();
#endif
    // Keep bonding keys on ordinary reboot, unlike the upstream demo.
    // Upstream defaults to continuous scanning (30 ms / 30 ms). Leave RF
    // windows for SoftAP association and WPA key exchange on single-radio C3.
    gap_set_scan_parameters(0,160,24); // passive, 100 ms interval, 15 ms window
    uni_bt_start_scanning_and_autoconnect_unsafe();
    uni_bt_allow_incoming_connections(true);
    btstack_run_loop_set_timer_handler(&heartbeat,tick);
    tick(&heartbeat);
}
static uni_error_t ready(uni_hid_device_t* d) {
    if(uni_hid_device_is_virtual_device(d)) return UNI_ERROR_INVALID_DEVICE;
    if(seat_for(d)>=0) return UNI_ERROR_SUCCESS;
    for(int i=0;i<2;i++) if(!seats[i].device) {
        seats[i].device=d; seats[i].buttons=0; seats[i].x=0; seats[i].y=0;
        k9_gateway_join((unsigned)i);seats[i].player=255;
        send_state(); return UNI_ERROR_SUCCESS;
    }
    return UNI_ERROR_NO_SLOTS;
}
static void connected(uni_hid_device_t* d) {
    // Bluepad32 invokes this unconditionally, before the HID device is ready.
    // Do not allocate a player until ready() accepts the controller.
    ARG_UNUSED(d);
}
static void oob_event(uni_platform_oob_event_t event,void* data) {
    // Also required: upstream invokes this without a NULL check on scan-state
    // changes and the Xbox system button. Neither action resets the game.
    ARG_UNUSED(event); ARG_UNUSED(data);
}
static void disconnected(uni_hid_device_t* d) {
    int i=seat_for(d);
    if(i>=0) { k9_gateway_leave((unsigned)i);memset(&seats[i],0,sizeof(seats[i])); send_state(); }
    uni_bt_start_scanning_and_autoconnect_unsafe();
}
static void controller_data(uni_hid_device_t* d,uni_controller_t* ctl) {
    int i=seat_for(d);
    if(i<0 || ctl->klass!=UNI_CONTROLLER_CLASS_GAMEPAD) return;
    uint16_t buttons=k9_map(&ctl->gamepad,&seats[i].x,&seats[i].y);
    if(buttons!=seats[i].buttons) { seats[i].buttons=buttons; send_state(); }
}
struct uni_platform* k9_get_platform(void) {
    static struct uni_platform platform={.name="K9 SPI gateway",
        .init=init,.on_init_complete=initialized,.on_device_ready=ready,
        .on_device_connected=connected,.on_oob_event=oob_event,
        .on_device_disconnected=disconnected,.on_controller_data=controller_data};
    return &platform;
}
