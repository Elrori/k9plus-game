#include <btstack_port_esp32.h>
#include <btstack_run_loop.h>
#include <uni.h>
#include "sdkconfig.h"
#include "k9_gateway.h"
#include <esp_log.h>
#if !CONFIG_IDF_TARGET_ESP32C3 || !CONFIG_BLUEPAD32_PLATFORM_CUSTOM
#error "Build the K9 custom platform for ESP32-C3"
#endif
struct uni_platform* k9_get_platform(void);
void app_main(void) {
    esp_log_level_set("*", ESP_LOG_NONE);
    btstack_init();
    k9_gateway_init();
    uni_platform_set_custom(k9_get_platform());
    uni_init(0, NULL);
    k9_gateway_web_init();
    btstack_run_loop_execute();
}
