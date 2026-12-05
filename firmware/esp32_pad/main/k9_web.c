#include "k9_gateway.h"
#include "k9_frame.h"
#include <stdlib.h>
#include <esp_http_server.h>
#include <esp_wifi.h>
#include <esp_event.h>
#include <esp_netif.h>
extern const char web_start[] asm("_binary_webpad_html_start");
extern const char web_end[] asm("_binary_webpad_html_end");
typedef struct {unsigned source,player;bool menu;} client_t;
static bool slots[4];
static esp_err_t page(httpd_req_t* r) {
    httpd_resp_set_type(r,"text/html; charset=utf-8");
    httpd_resp_set_hdr(r,"Cache-Control","no-store");
    return httpd_resp_send(r,web_start,web_end-web_start-1);
}
static esp_err_t status(httpd_req_t* r) {
    char info[768];k9_gateway_status(info,sizeof(info));
    httpd_resp_set_type(r,"application/json");return httpd_resp_sendstr(r,info);
}
static void release(void* context) {
    client_t* c=context;if(!c)return;
    k9_gateway_leave(c->source);slots[c->source-2]=false;free(c);
}
static esp_err_t ws(httpd_req_t* r) {
    if(r->method==HTTP_GET) {
        for(unsigned i=0;i<4;i++)if(!slots[i]) {
            client_t* c=calloc(1,sizeof(*c));if(!c)return ESP_ERR_NO_MEM;
            c->source=i+2;c->player=255;k9_gateway_join(c->source);
            slots[i]=true;r->sess_ctx=c;r->free_ctx=release;return ESP_OK;
        }
        return ESP_FAIL;
    }
    client_t* c=r->sess_ctx;if(!c)return ESP_FAIL;
    uint8_t bytes[2];httpd_ws_frame_t frame={0};
    esp_err_t e=httpd_ws_recv_frame(r,&frame,0);if(e!=ESP_OK)return e;
    if(frame.type!=HTTPD_WS_TYPE_BINARY || frame.len!=2)return ESP_FAIL;
    frame.payload=bytes;e=httpd_ws_recv_frame(r,&frame,sizeof(bytes));if(e!=ESP_OK)return e;
    uint16_t p=k9_u16(bytes);bool menu=(p&4096)!=0;
    unsigned player=k9_gateway_controller(c->source,p);
    if(player && menu && !c->menu)k9_gateway_menu();
    c->menu=menu;
    if(player!=c->player) {
        char text[24];int n=snprintf(text,sizeof(text),"{\"player\":%u}",player);
        httpd_ws_frame_t reply={.type=HTTPD_WS_TYPE_TEXT,.payload=(uint8_t*)text,.len=(size_t)n};
        e=httpd_ws_send_frame(r,&reply);if(e!=ESP_OK)return e;
        c->player=player;
    }
    return ESP_OK;
}
void k9_gateway_web_init(void) {
    ESP_ERROR_CHECK(esp_netif_init());ESP_ERROR_CHECK(esp_event_loop_create_default());
    esp_netif_create_default_wifi_ap();
    wifi_init_config_t init=WIFI_INIT_CONFIG_DEFAULT();ESP_ERROR_CHECK(esp_wifi_init(&init));
    // AP settings are RAM-only; do not overwrite existing Bluetooth NVS keys.
    ESP_ERROR_CHECK(esp_wifi_set_storage(WIFI_STORAGE_RAM));
    wifi_config_t config={.ap={.ssid="K9-Gamepad",.ssid_len=10,.password="k9gamepad",
        .channel=6,.max_connection=4,.authmode=WIFI_AUTH_WPA2_PSK,.beacon_interval=100}};
    ESP_ERROR_CHECK(esp_wifi_set_mode(WIFI_MODE_AP));
    ESP_ERROR_CHECK(esp_wifi_set_config(WIFI_IF_AP,&config));
    ESP_ERROR_CHECK(esp_wifi_start());
    httpd_config_t server=HTTPD_DEFAULT_CONFIG();server.max_open_sockets=6;
    server.lru_purge_enable=true;server.stack_size=4096;
    httpd_handle_t http;ESP_ERROR_CHECK(httpd_start(&http,&server));
    httpd_uri_t home={.uri="/",.method=HTTP_GET,.handler=page};
    httpd_uri_t state={.uri="/status",.method=HTTP_GET,.handler=status};
    httpd_uri_t socket={.uri="/pad",.method=HTTP_GET,.handler=ws,.is_websocket=true};
    ESP_ERROR_CHECK(httpd_register_uri_handler(http,&home));
    ESP_ERROR_CHECK(httpd_register_uri_handler(http,&state));
    ESP_ERROR_CHECK(httpd_register_uri_handler(http,&socket));
}
