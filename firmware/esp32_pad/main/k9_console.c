#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>
#include <freertos/FreeRTOS.h>
#include <freertos/task.h>
#include <linenoise/linenoise.h>
#include "k9_console.h"

static ssize_t console_read(int fd, void* buffer, size_t length) {
    ssize_t result = read(fd, buffer, length);
    if (result <= 0) {
        // IDF 5.5 USB VFS returns -1 immediately when no USB host sends SOF.
        // Its priority-2 REPL retries without sleeping, starving the priority-1
        // BTstack main loop on a single-core C3 (charger/power-bank operation).
        // Yield on both error and EOF; a positive read remains unchanged.
        TickType_t ticks = pdMS_TO_TICKS(20);
        vTaskDelay(ticks ? ticks : 1);
    }
    return result;
}

void k9_console_install(void) {
    linenoiseSetReadFunction(console_read);
}

// Override linenoise's documented weak hook. linenoiseProbe() calls it while
// Bluepad32 initializes the console, before the REPL task can preempt app_main.
// Installing only after uni_init() is too late for a headless cold boot.
void linenoiseSetReadCharacteristics(void) {
    int fd = fileno(stdin);
    int flags = fcntl(fd, F_GETFL);
    if (flags >= 0) {
        (void)fcntl(fd, F_SETFL, flags & ~O_NONBLOCK);
    }
    k9_console_install();
}
