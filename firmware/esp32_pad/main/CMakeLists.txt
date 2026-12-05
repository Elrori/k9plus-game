idf_component_register(SRCS "main.c" "k9_platform.c" "k9_gateway.c" "k9_web.c"
    INCLUDE_DIRS "."
    EMBED_TXTFILES "webpad.html"
    REQUIRES bluepad32 btstack esp_driver_spi esp_driver_gpio esp_driver_usb_serial_jtag
        esp_wifi esp_http_server esp_netif esp_timer nvs_flash)
