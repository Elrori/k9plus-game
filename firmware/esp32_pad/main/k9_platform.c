#include <string.h>
#include <uni.h>
#include <btstack_run_loop.h>
#include <driver/uart.h>
#include <esp_err.h>
#include "sdkconfig.h"
#include "k9_pad.h"

// HID callbacks, timer and UART writes share the BTstack thread (no task races).
// UART1 carries binary frames only; logging/console uses native USB.
static struct {
    uni_hid_device_t* device;
    uint16_t buttons;
    int8_t x,y;
} seats[2];
static btstack_timer_source_t heartbeat;
static uint8_t sequence;
static int seat_for(uni_hid_device_t* d) {
    for(int i=0;i<2;i++) if(seats[i].device==d) return i;
    return -1;
}
static void send_state(void) {
    uint8_t frame[10];
    uint8_t active=(seats[0].device?1:0)|(seats[1].device?2:0);
    k9_frame(frame,sequence++,active,seats[0].buttons,seats[1].buttons);
    // Buffered interrupt-driven UART, only this thread writes (no interleaving).
    uart_write_bytes(UART_NUM_1,frame,sizeof(frame));
}
static void tick(btstack_timer_source_t* timer) {
    send_state();
    btstack_run_loop_set_timer(timer,10);
    btstack_run_loop_add_timer(timer);
}
static void init(int argc,const char** argv) {
    ARG_UNUSED(argc); ARG_UNUSED(argv);
    const uart_config_t config={.baud_rate=115200,.data_bits=UART_DATA_8_BITS,
        .parity=UART_PARITY_DISABLE,.stop_bits=UART_STOP_BITS_1,
        .flow_ctrl=UART_HW_FLOWCTRL_DISABLE,.source_clk=UART_SCLK_DEFAULT};
    ESP_ERROR_CHECK(uart_param_config(UART_NUM_1,&config));
    ESP_ERROR_CHECK(uart_set_pin(UART_NUM_1,CONFIG_K9_PAD_TX_GPIO,UART_PIN_NO_CHANGE,
                                UART_PIN_NO_CHANGE,UART_PIN_NO_CHANGE));
    ESP_ERROR_CHECK(uart_driver_install(UART_NUM_1,256,256,0,NULL,0));
}
static void initialized(void) {
    // uni_hid_device_setup() runs after init() and resets this override.
    uni_hid_device_set_allowed_types(UNI_HID_DEVICE_TYPE_GAMEPAD);
#if CONFIG_K9_PAD_CLEAR_KEYS_ON_BOOT
    uni_bt_del_keys_unsafe();
#endif
    // Keep bonding keys on ordinary reboot, unlike the upstream demo.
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
        if(d->report_parser.set_player_leds) d->report_parser.set_player_leds(d,1<<i);
        logi("K9: player %d connected\n",i+1);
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
    if(i>=0) { memset(&seats[i],0,sizeof(seats[i])); send_state(); }
    uni_bt_start_scanning_and_autoconnect_unsafe();
}
static void controller_data(uni_hid_device_t* d,uni_controller_t* ctl) {
    int i=seat_for(d);
    if(i<0 || ctl->klass!=UNI_CONTROLLER_CLASS_GAMEPAD) return;
    uint16_t buttons=k9_map(&ctl->gamepad,&seats[i].x,&seats[i].y);
    if(buttons!=seats[i].buttons) { seats[i].buttons=buttons; send_state(); }
}
struct uni_platform* k9_get_platform(void) {
    static struct uni_platform platform={.name="K9 UART gamepad",
        .init=init,.on_init_complete=initialized,.on_device_ready=ready,
        .on_device_connected=connected,.on_oob_event=oob_event,
        .on_device_disconnected=disconnected,.on_controller_data=controller_data};
    return &platform;
}
