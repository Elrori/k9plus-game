idf_component_register(SRCS "main.c" "k9_platform.c" "k9_console.c"
    INCLUDE_DIRS "."
    REQUIRES bluepad32 btstack console esp_driver_uart esp_driver_gpio)
