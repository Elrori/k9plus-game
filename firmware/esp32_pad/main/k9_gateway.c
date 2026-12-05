#include "k9_gateway.h"
#include "k9_frame.h"
#include "k9_input.h"
#include "k9_seats.h"
#include <stdio.h>
#include <stdlib.h>
#include <freertos/FreeRTOS.h>
#include <freertos/task.h>
#include <freertos/queue.h>
#include <freertos/semphr.h>
#include <driver/spi_master.h>
#include <driver/gpio.h>
#include <driver/usb_serial_jtag.h>
#include <esp_timer.h>
#include <esp_random.h>
#include <esp_heap_caps.h>
#include <esp_wifi.h>

typedef struct { uint16_t length,seq,request_crc;uint8_t data[K9_MAX_PACKET]; } command_t;
static source_t sources[K9_CONTROLLERS+1];
static k9_seats_t seats;
static portMUX_TYPE input_lock=portMUX_INITIALIZER_UNLOCKED;
static QueueHandle_t commands;
static SemaphoreHandle_t usb_lock;
static spi_device_handle_t spi;
static TaskHandle_t worker;
static bool menu_pending,menu_open=true;
static volatile uint32_t transfers,crc_errors,link_timeouts,usb_errors,completed;
static volatile uint32_t sd_commands,sd_elapsed_us,spi_elapsed_us,usb_frames;
static volatile unsigned ble_mask;
static volatile uint32_t sd_submit_us,sd_wait_us,sd_finish_us,sd_missing,usb_replies;
static volatile uint32_t usb_disconnected,usb_short_write,usb_duplicate,usb_rejected,usb_rx_bytes,usb_noise;
typedef struct {uint16_t seq,crc;bool valid;} pending_t;
static pending_t pending[9];
void k9_gateway_ble_mask(unsigned mask) {ble_mask=mask;}
static int pending_add(uint16_t seq,uint16_t crc) {
    int slot=-1;
    portENTER_CRITICAL(&input_lock);
    for(unsigned i=0;i<9;i++) {
        if(pending[i].valid && pending[i].seq==seq && pending[i].crc==crc) {slot=-2;break;}
        if(!pending[i].valid)slot=(int)i;
    }
    if(slot>=0)pending[slot]=(pending_t){seq,crc,true};
    portEXIT_CRITICAL(&input_lock);
    return slot;
}
static void pending_remove(uint16_t seq,uint16_t crc) {
    portENTER_CRITICAL(&input_lock);
    for(unsigned i=0;i<9;i++)if(pending[i].seq==seq && pending[i].crc==crc)pending[i].valid=false;
    portEXIT_CRITICAL(&input_lock);
}
static uint16_t spi_seq;
static uint8_t *spi_tx,*spi_rx;
static int64_t last_pad,last_worker_yield;
static uint32_t sent_buttons=0xffffffff;
static uint8_t usb_out[K9_FRAME_SIZE];

unsigned k9_gateway_join(unsigned source) {
    portENTER_CRITICAL(&input_lock);
    unsigned p=k9_join(&seats,source);
    portEXIT_CRITICAL(&input_lock);
    return p;
}
void k9_gateway_leave(unsigned source) {
    if(source>=K9_CONTROLLERS)return;
    portENTER_CRITICAL(&input_lock);
    sources[source]=(source_t){0};k9_leave(&seats,source);
    portEXIT_CRITICAL(&input_lock);
    if(worker)xTaskNotifyGive(worker);
}
unsigned k9_gateway_player(unsigned source) {
    portENTER_CRITICAL(&input_lock);
    unsigned p=k9_player(&seats,source);
    portEXIT_CRITICAL(&input_lock);
    return p;
}
unsigned k9_gateway_controller(unsigned source,uint16_t bits) {
    if(source>=K9_CONTROLLERS)return 0;
    portENTER_CRITICAL(&input_lock);
    unsigned p=k9_player(&seats,source);
    sources[source]=(source_t){{p?bits&0xfff:0,0},esp_timer_get_time()};
    portEXIT_CRITICAL(&input_lock);
    if(worker)xTaskNotifyGive(worker);
    return p;
}
void k9_gateway_debug_pad(uint16_t p1,uint16_t p2) {
    portENTER_CRITICAL(&input_lock);
    sources[K9_CONTROLLERS]=(source_t){{p1&0xfff,p2&0xfff},esp_timer_get_time()};
    portEXIT_CRITICAL(&input_lock);
    if(worker)xTaskNotifyGive(worker);
}
void k9_gateway_menu(void) {
    portENTER_CRITICAL(&input_lock);menu_pending=true;portEXIT_CRITICAL(&input_lock);
    if(worker)xTaskNotifyGive(worker);
}
static uint32_t buttons(void) {
    int64_t now=esp_timer_get_time();
    portENTER_CRITICAL(&input_lock);
    uint32_t result=k9_seated_merge(&seats,sources,now);
    portEXIT_CRITICAL(&input_lock);
    return result;
}
char* k9_gateway_status(char* out,unsigned n) {
    wifi_sta_list_t stations={0};esp_wifi_ap_get_sta_list(&stations);
    snprintf(out,n,"{\"gateway\":\"K9 SPI 2.3\",\"spi_hz\":8000000,\"spi_transfers\":%lu,\"crc_errors\":%lu,\"timeouts\":%lu,\"usb_errors\":%lu,\"completed\":%lu,\"heap\":%lu,\"ap_clients\":%d,\"buttons\":%lu,\"ready\":%d,\"sd_commands\":%lu,\"sd_us\":%lu,\"spi_us\":%lu,\"usb_frames\":%lu,\"ble_seats\":%u,\"sd_submit_us\":%lu,\"sd_wait_us\":%lu,\"sd_finish_us\":%lu,\"sd_missing\":%lu,\"usb_replies\":%lu,\"usb_disconnected\":%lu,\"usb_short_write\":%lu,\"usb_duplicate\":%lu,\"usb_rejected\":%lu,\"usb_rx_bytes\":%lu,\"usb_noise\":%lu,\"fpga_buttons\":%lu,\"players\":[%u,%u,%u,%u,%u,%u]}",
        (unsigned long)transfers,(unsigned long)crc_errors,(unsigned long)link_timeouts,
        (unsigned long)usb_errors,(unsigned long)completed,(unsigned long)esp_get_free_heap_size(),stations.num,
        (unsigned long)buttons(),gpio_get_level(8),(unsigned long)sd_commands,
        (unsigned long)sd_elapsed_us,(unsigned long)spi_elapsed_us,(unsigned long)usb_frames,ble_mask,(unsigned long)sd_submit_us,(unsigned long)sd_wait_us,
        (unsigned long)sd_finish_us,(unsigned long)sd_missing,(unsigned long)usb_replies,(unsigned long)usb_disconnected,(unsigned long)usb_short_write,(unsigned long)usb_duplicate,(unsigned long)usb_rejected,(unsigned long)usb_rx_bytes,(unsigned long)usb_noise,(unsigned long)sent_buttons,k9_gateway_player(0),k9_gateway_player(1),k9_gateway_player(2),k9_gateway_player(3),k9_gateway_player(4),k9_gateway_player(5));return out;
}
static void usb_send(uint8_t type,uint16_t seq,const uint8_t* p,unsigned n) {
    if(type==2)usb_replies++;
    // The SOF/tick-based connection hint can briefly report false while the
    // host is transferring. Never discard an accepted request's response on
    // that hint; the bounded driver write handles an actual disconnection.
    if(!usb_serial_jtag_is_connected())usb_disconnected++;
    xSemaphoreTake(usb_lock,portMAX_DELAY);
    unsigned size=k9_wrap(usb_out,'U',type,seq,p,n),offset=0;
    while(offset<size) {
        int written=usb_serial_jtag_write_bytes(usb_out+offset,size-offset,pdMS_TO_TICKS(100));
        if(written<=0)break;
        offset+=written;
    }
    xSemaphoreGive(usb_lock);
    if(offset!=size)usb_short_write++;
}
static bool exchange(unsigned n) {
    spi_transaction_t t={.length=n*8,.rxlength=n*8,.tx_buffer=spi_tx,.rx_buffer=spi_rx};
    transfers++;
    int64_t start=esp_timer_get_time();
    // A single owner polls DMA completion, avoiding two scheduler handoffs.
    // Interrupts remain enabled; the worker yields on elapsed time below.
    bool ok=spi_device_polling_transmit(spi,&t)==ESP_OK;
    spi_elapsed_us+=(uint32_t)(esp_timer_get_time()-start);
    return ok;
}
// Snapshot header is only a length hint. Full header+payload CRC must pass
// before any status or reply is used. Reads never consume a reply.
static bool read_mailbox(unsigned* length) {
    memset(spi_tx,0,12);
    if(!exchange(12))return false;
    if(memcmp(spi_rx,"K9S1",4))return false;
    unsigned n=k9_u16(spi_rx+8);
    if(n>K9_MAX_PACKET)return false;
    if(n) {memset(spi_tx,0,n+12);if(!exchange(n+12))return false;}
    if(!k9_valid(spi_rx,'S',n+12)) {crc_errors++;return false;}
    *length=n;return true;
}
static void acknowledge(uint16_t seq) {
    unsigned n=k9_wrap(spi_tx,'S',3,seq,NULL,0);exchange(n);
}
static void inspect_status(const uint8_t* p,unsigned n) {
    if(n>=56 && (p[3]==0x81 || p[3]==0x82 || p[3]==0xb0 || p[3]==0xb2))menu_open=(p[46]&1)!=0;
}
// Only this worker touches SPI. One accepted command remains outstanding until
// FPGA completes, even after a PC timeout. Never re-execute an accepted write.
static bool execute(const uint8_t* data,unsigned size,uint8_t* reply,unsigned* reply_size) {
    uint16_t seq=++spi_seq;bool accepted=false,submitted=false,got_reply=false;
    int64_t start=esp_timer_get_time(),deadline=start+180000000,last_send=0,reply_at=0;
    *reply_size=0;
    while(esp_timer_get_time()<deadline) {
        unsigned n=0;
        if(!read_mailbox(&n)) {vTaskDelay(1);continue;}
        uint16_t observed=k9_u16(spi_rx+6);uint8_t flags=spi_rx[5];
        if(submitted && !(flags&4)) {
            // Reset can occur before an accepted reboot is observed on MISO.
            // Never submit the same non-idempotent operation into the new boot.
            return data[3]==0x64 || data[3]==0x31;
        }
        if(accepted && (!(flags&4) || observed!=seq)) {
            // IPROG/SELECT intentionally destroys the old mailbox. Other
            // commands have an uncertain outcome after reset: never replay.
            return data[3]==0x64 || data[3]==0x31;
        }
        if(submitted && (flags&4) && observed==seq)accepted=true;
        if(flags&2) {
            if(accepted && observed==seq && !got_reply) {
                memcpy(reply,spi_rx+10,n);*reply_size=n;got_reply=true;reply_at=esp_timer_get_time();inspect_status(reply,n);
            }
            acknowledge(observed);
            continue;
        }
        if(accepted && (flags&1)) {
            completed++;
            if(data[3]==0x11 || data[3]==0x12) {
                int64_t end=esp_timer_get_time();sd_commands++;sd_elapsed_us+=(uint32_t)(end-start);
                if(!got_reply)sd_missing++;
                else {sd_submit_us+=(uint32_t)(last_send-start);sd_wait_us+=(uint32_t)(reply_at-last_send);sd_finish_us+=(uint32_t)(end-reply_at);}
            }
            return true;
        }
        if(!accepted && (flags&1) && (!submitted || esp_timer_get_time()-last_send>20000)) {
            // A restarted ESP must not collide with FPGA's last accepted ID.
            if(!submitted && (flags&4) && observed==seq)seq=++spi_seq;
            unsigned bytes=k9_wrap(spi_tx,'S',1,seq,data,size);
            exchange(bytes);submitted=true;last_send=esp_timer_get_time();
        }
        // Bound CPU occupancy by wall time, not poll count. Fast status polls
        // must not introduce a 1 ms sleep into every SD sector transaction.
        if(esp_timer_get_time()-last_worker_yield>=8000) {
            vTaskDelay(1);last_worker_yield=esp_timer_get_time();
        }
    }
    link_timeouts++;return false;
}
static void make_command(uint8_t* p,uint8_t cmd,uint32_t arg) {
    memset(p,0,16);memcpy(p,"K9G",3);p[3]=cmd;
    k9_put16(p+4,0);k9_put16(p+8,arg);k9_put16(p+10,arg>>16);
}
typedef struct {uint16_t seq,length,request_crc;bool valid,failed;uint8_t data[K9_MAX_PACKET];} replay_t;
static replay_t replay[8];
static void spi_worker(void* unused) {
    (void)unused;
    command_t* c=malloc(sizeof(*c));uint8_t* response=malloc(K9_MAX_PACKET);
    configASSERT(c && response);
    ESP_ERROR_CHECK(spi_device_acquire_bus(spi,portMAX_DELAY));
    unsigned slot=0;
    while(1) {
        uint32_t pad=buttons();bool menu;
        portENTER_CRITICAL(&input_lock);menu=menu_pending;menu_pending=false;portEXIT_CRITICAL(&input_lock);
        if(menu || pad!=sent_buttons || esp_timer_get_time()-last_pad>=16000) {
            uint8_t p[16];unsigned n;
            bool target_menu=!menu_open;
            if(menu)make_command(p,0x30,target_menu?1:0);
            else {make_command(p,2,pad);p[12]=1;}
            if(execute(p,16,response,&n)) {
                if(menu)menu_open=target_menu;
                else {sent_buttons=pad;last_pad=esp_timer_get_time();}
            }
        }
        if(xQueueReceive(commands,c,0)==pdTRUE) {
            uint16_t crc=c->request_crc;replay_t* old=NULL;
            for(unsigned i=0;i<8;i++)if(replay[i].valid && replay[i].seq==c->seq && replay[i].request_crc==crc)old=&replay[i];
            if(old) {
                if(old->failed) {uint8_t err=1;usb_send(5,c->seq,&err,1);}
                else if(old->length)usb_send(2,c->seq,old->data,old->length);
                pending_remove(c->seq,crc);continue;
            }
            // USB PAD is a source; other sources must remain present in its reply.
            if(c->data[3]==2) {uint32_t p=buttons();k9_put16(c->data+8,p);k9_put16(c->data+10,p>>16);}
            unsigned n=0;
            bool ok=execute(c->data,c->length,response,&n);
            replay_t* cache=&replay[slot++%8];
            *cache=(replay_t){.seq=c->seq,.length=n,.request_crc=crc,.valid=true,.failed=!ok};
            if(ok && n) {memcpy(cache->data,response,n);usb_send(2,c->seq,response,n);}
            if(!ok) {uint8_t err=1;usb_send(5,c->seq,&err,1);}
            pending_remove(c->seq,crc);
        } else ulTaskNotifyTake(pdTRUE,pdMS_TO_TICKS(1));
    }
}
static void usb_reader(void* unused) {
    (void)unused;
    uint8_t* frame=malloc(K9_FRAME_SIZE);command_t* c=malloc(sizeof(*c));
    configASSERT(frame && c);
    unsigned used=0;int64_t last_byte=0;
    while(1) {
        uint8_t chunk[256];int n=usb_serial_jtag_read_bytes(chunk,sizeof(chunk),pdMS_TO_TICKS(20));
        if(n<=0) {if(esp_timer_get_time()-last_byte>500000)used=0;vTaskDelay(1);continue;}
        usb_rx_bytes+=(uint32_t)n;last_byte=esp_timer_get_time();
        for(int i=0;i<n;i++) {
            if(used==K9_FRAME_SIZE)used=0;
            frame[used++]=chunk[i];
            while(used>=4 && memcmp(frame,"K9U1",4)) {usb_noise++;memmove(frame,frame+1,--used);}
            if(used<10)continue;
            unsigned len=k9_u16(frame+8);
            if(len>K9_MAX_PACKET) {used=0;usb_errors++;continue;}
            if(used<len+12)continue;
            if(k9_valid(frame,'U',used)) {
                uint16_t seq=k9_u16(frame+6);
                if(frame[4]==0 && len==0) {char info[768];k9_gateway_status(info,sizeof(info));usb_send(4,seq,(uint8_t*)info,strlen(info));}
                // Transport-only loopback: benchmark USB without touching FPGA/SD.
                if(frame[4]==6)usb_send(6,seq,frame+10,len);
                if(frame[4]==1 && len>=16 && !memcmp(frame+10,"K9G",3)) {
                    usb_frames++;
                    c->seq=seq;c->length=len;memcpy(c->data,frame+10,len);
                    if(c->data[3]==2) {
                        k9_gateway_debug_pad(k9_u16(c->data+8),k9_u16(c->data+10));
                        if(!(c->data[12]&1)) {used=0;continue;}
                    }
                    // The validated outer CRC already fingerprints header + K9G bytes.
                    // Reuse it for pending/replay identity instead of hashing
                    // the payload again in both USB and SPI tasks.
                    uint16_t crc=k9_u16(frame+10+len);c->request_crc=crc;
                    int slot=pending_add(seq,crc);
                    if(slot==-2) {usb_duplicate++;used=0;continue;} // retry of a queued/executing command
                    if(slot<0 || xQueueSend(commands,c,0)!=pdTRUE) {
                        usb_rejected++;
                        if(slot>=0)pending_remove(seq,crc);
                        uint8_t err=2;usb_send(5,seq,&err,1);
                    } else xTaskNotifyGive(worker);
                }
            } else usb_errors++;
            used=0;
        }
    }
}
void k9_gateway_init(void) {
    commands=xQueueCreate(8,sizeof(command_t));usb_lock=xSemaphoreCreateMutex();
    configASSERT(commands && usb_lock);
    spi_tx=heap_caps_malloc(K9_FRAME_SIZE,MALLOC_CAP_DMA);spi_rx=heap_caps_malloc(K9_FRAME_SIZE,MALLOC_CAP_DMA);
    configASSERT(spi_tx && spi_rx);
    spi_bus_config_t bus={.mosi_io_num=5,.miso_io_num=6,.sclk_io_num=4,.quadwp_io_num=-1,.quadhd_io_num=-1,.max_transfer_sz=K9_FRAME_SIZE};
    ESP_ERROR_CHECK(spi_bus_initialize(SPI2_HOST,&bus,SPI_DMA_CH_AUTO));
    spi_device_interface_config_t dev={.clock_speed_hz=8000000,.mode=0,.spics_io_num=7,
        .queue_size=1,.cs_ena_pretrans=4,.cs_ena_posttrans=4,.input_delay_ns=35};
    ESP_ERROR_CHECK(spi_bus_add_device(SPI2_HOST,&dev,&spi));
    gpio_config_t ready={.pin_bit_mask=1ULL<<8,.mode=GPIO_MODE_INPUT,.pull_up_en=GPIO_PULLUP_ENABLE};
    ESP_ERROR_CHECK(gpio_config(&ready));
    usb_serial_jtag_driver_config_t usb={.tx_buffer_size=8192,.rx_buffer_size=8192};
    ESP_ERROR_CHECK(usb_serial_jtag_driver_install(&usb));
    spi_seq=(uint16_t)esp_random();
    xTaskCreate(spi_worker,"k9_spi",6144,NULL,3,&worker);
    xTaskCreate(usb_reader,"k9_usb",4096,NULL,4,NULL);
}
