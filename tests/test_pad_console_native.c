#include <assert.h>
#include <stdarg.h>
#include <fcntl.h>
#include <unistd.h>
#include <freertos/FreeRTOS.h>

void k9_console_install(void);
void linenoiseSetReadCharacteristics(void);
static ssize_t (*reader)(int,void*,size_t);
unsigned int test_tick_ms=1;
void* k9_stdin;
static ssize_t next_result;
static unsigned int delays,last_delay,reads;
static int get_flags,applied_flags,sets;
static void* last_buffer;
static size_t last_length;
static int last_fd;
void linenoiseSetReadFunction(ssize_t (*fn)(int,void*,size_t)) { reader=fn; }
ssize_t read(int fd,void* buffer,size_t length) {
    reads++;last_fd=fd;last_buffer=buffer;last_length=length;return next_result;
}
int fileno(void* stream) { (void)stream;return 7; }
int fcntl(int fd,int operation,...) {
    assert(fd==7);
    if(operation==F_GETFL) return get_flags;
    assert(operation==F_SETFL);
    va_list arguments;va_start(arguments,operation);
    applied_flags=va_arg(arguments,int);va_end(arguments);sets++;return 0;
}
void vTaskDelay(TickType_t ticks) { delays++;last_delay=ticks; }
int main(void) {
    char buffer[4];
    k9_console_install();assert(reader);
    next_result=-1;
    for(int i=0;i<1000;i++) assert(reader(7,buffer,sizeof(buffer))==-1);
    assert(delays==1000 && last_delay==20 && reads==1000);
    assert(last_fd==7 && last_buffer==buffer && last_length==sizeof(buffer));
    next_result=0;assert(reader(7,buffer,4)==0 && delays==1001);
    next_result=3;assert(reader(7,buffer,4)==3 && delays==1001);
    next_result=-1;test_tick_ms=100;
    assert(reader(7,buffer,4)==-1 && last_delay==1);
    reader=0;get_flags=O_NONBLOCK|8;
    linenoiseSetReadCharacteristics();assert(reader && sets==1 && applied_flags==8);
    reader=0;get_flags=-1;
    linenoiseSetReadCharacteristics();assert(reader && sets==1);
    return 0;
}
