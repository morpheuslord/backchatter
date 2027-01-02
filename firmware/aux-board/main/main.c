// Main chip (ESP32-P4). One task owns bc_ctl; everything else posts to it.
#include "bc_version.h"
#include "board.h"
#include "driver/temperature_sensor.h"
#include "driver/uart.h"
#include "esp_check.h"
#include "esp_event.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/task.h"
#include "nvs_flash.h"
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// UART0 goes to the CH343 chip behind the USB-C port.
#define PHONE_UART UART_NUM_0
#define TX_BUFFER (32 * 1024)
// Captured frames may not use the last part, so replies and status always fit.
#define TX_RESERVE (8 * 1024)

typedef struct {
    enum { M_STATE, M_RECORDS, M_IQ, M_STATS, M_UPDATE, M_USB, M_RFID, M_RFID_CHIP, M_LOG } type;
    union {
        struct { bc_radio_state_t state; char fw[32]; } radio;
        struct { uint8_t *data; size_t len; } blob;
        bc_radio_stats_t stats;
        struct { bc_update_phase_t phase; int percent; } update;
        bc_usb_event_t usb;
        bc_rfid_ev_t rfid;
        uint8_t rfid_chip;
    };
} msg_t;

static QueueHandle_t inbox;
static TaskHandle_t ctl_task;
static temperature_sensor_handle_t thermometer;
static bc_ctl_t ctl;
static bc_ui_t ui;
static uint8_t rfid_chip;
static atomic_uint missed; // frames that came in while the inbox was full

static bool post(const msg_t *m, TickType_t wait)
{
    return xQueueSend(inbox, m, xTaskGetCurrentTaskHandle() == ctl_task ? 0 : wait) == pdTRUE;
}

static bool post_blob(int type, const void *data, size_t len, TickType_t wait)
{
    msg_t m = {.type = type, .blob = {malloc(len), len}};
    if (!m.blob.data) {
        return false;
    }
    memcpy(m.blob.data, data, len);
    if (!post(&m, wait)) {
        free(m.blob.data);
        return false;
    }
    return true;
}

void post_radio_state(bc_radio_state_t state, const char *fw)
{
    msg_t m = {.type = M_STATE, .radio.state = state};
    snprintf(m.radio.fw, sizeof(m.radio.fw), "%s", fw ? fw : "");
    post(&m, portMAX_DELAY);
}

void post_radio_records(const uint8_t *data, size_t len)
{
    uint32_t records = 0;
    bool login = false; // worth waiting for
    for (size_t at = 0; at + sizeof(bc_rec_t) <= len; records++) {
        bc_rec_t r;
        memcpy(&r, data + at, sizeof(r));
        at += sizeof(r);
        login |= r.source == BC_SRC_WIFI && at + r.len <= len && bc_wifi_is_login(data + at, r.len);
        at += r.len;
    }
    if (!post_blob(M_RECORDS, data, len, pdMS_TO_TICKS(login ? 1000 : 50))) {
        atomic_fetch_add(&missed, records);
    }
}

void post_radio_iq(const uint8_t *data, size_t len)
{
    post_blob(M_IQ, data, len, pdMS_TO_TICKS(50));
}

void post_rfid(const bc_rfid_ev_t *ev)
{
    msg_t m = {.type = M_RFID, .rfid = *ev};
    post(&m, portMAX_DELAY);
}

void post_rfid_chip(uint8_t version)
{
    msg_t m = {.type = M_RFID_CHIP, .rfid_chip = version};
    post(&m, pdMS_TO_TICKS(100));
}

void post_radio_stats(const bc_radio_stats_t *s)
{
    msg_t m = {.type = M_STATS, .stats = *s};
    post(&m, pdMS_TO_TICKS(200));
}

void post_update(bc_update_phase_t phase, int percent)
{
    msg_t m = {.type = M_UPDATE, .update = {phase, percent}};
    post(&m, portMAX_DELAY);
}

void post_usb(bc_usb_event_t ev)
{
    msg_t m = {.type = M_USB, .usb = ev};
    post(&m, pdMS_TO_TICKS(100));
}

// Logs travel as frames, because raw text on this port would break the others.
static int log_to_phone(const char *fmt, va_list args)
{
    char line[256];
    int n = vsnprintf(line, sizeof(line), fmt, args);
    if (n > 0 && !xPortInIsrContext()) {
        post_blob(M_LOG, line, n < (int)sizeof(line) ? (size_t)n : sizeof(line) - 1, 0);
    }
    return n;
}

// ---- what bc_ctl needs ----

static bool op_send(void *ctx, const uint8_t *wire, size_t len, bool droppable)
{
    if (droppable) {
        size_t room = 0;
        uart_get_tx_buffer_free_size(PHONE_UART, &room);
        if (room < len + TX_RESERVE) {
            return false;
        }
    }
    return uart_write_bytes(PHONE_UART, wire, len) == (int)len;
}

static void op_baud(void *ctx, uint32_t baud)
{
    uart_wait_tx_done(PHONE_UART, pdMS_TO_TICKS(1000));
    uart_set_baudrate(PHONE_UART, baud);
}

static bool op_radio_start(void *ctx, const bc_radio_cfg_t *cfg) { return radio_link_run(cfg); }
static void op_radio_stop(void *ctx) { radio_link_stop(); }
static bool op_radio_update(void *ctx) { return radio_link_update(); }
static bool op_usb_start(void *ctx, const bc_usb_cfg_t *cfg) { return usb_test_start(cfg); }
static void op_usb_stop(void *ctx) { usb_test_stop(); }
static bool op_usb_type(void *ctx) { return usb_test_type(); }
static bool op_rfid_start(void *ctx, const bc_rfid_cfg_t *cfg) { return rfid_run(cfg); }
static void op_rfid_stop(void *ctx) { rfid_stop(); }
static bool op_display_chip(void *ctx, bool sh1106) { return display_set_chip(sh1106); }
static bool op_temperature(void *ctx, float *c) { return thermometer && temperature_sensor_get_celsius(thermometer, c) == ESP_OK; }
static uint32_t op_heap(void *ctx) { return esp_get_free_heap_size(); }

static void handle(msg_t *m)
{
    ctl.lost += atomic_exchange(&missed, 0);
    switch (m->type) {
    case M_STATE: bc_ctl_radio_state(&ctl, m->radio.state, m->radio.fw); break;
    case M_RECORDS: bc_ctl_radio_records(&ctl, m->blob.data, m->blob.len); free(m->blob.data); break;
    case M_IQ: bc_ctl_radio_iq(&ctl, m->blob.data, m->blob.len); free(m->blob.data); break;
    case M_RFID: bc_ctl_rfid(&ctl, &m->rfid); break;
    case M_RFID_CHIP: rfid_chip = m->rfid_chip; break;
    case M_LOG: bc_ctl_log(&ctl, (char *)m->blob.data, m->blob.len); free(m->blob.data); break;
    case M_STATS: bc_ctl_radio_stats(&ctl, &m->stats); break;
    case M_UPDATE: bc_ctl_update_progress(&ctl, m->update.phase, m->update.percent); break;
    case M_USB: bc_ctl_usb_event(&ctl, m->usb); break;
    }
}

// The display is optional. Without one this costs a comparison.
static void show(void)
{
    static uint64_t next;
    bc_ui_input_t in;
    const char *chip = display_chip();
    bc_ctl_parts(&ctl, rfid_chip, chip);
    while (display_input(&in)) {
        bc_ui_input(&ui, &ctl, in);
        next = 0;
    }
    if (chip && ctl.now >= next) {
        next = ctl.now + 100;
        if (bc_ui_draw(&ui, &ctl)) {
            display_show(ui.picture);
        }
    }
}

static void control(void *arg)
{
    static const bc_ops_t ops = {
        .send = op_send, .set_baud = op_baud, .radio_start = op_radio_start, .radio_stop = op_radio_stop,
        .radio_update = op_radio_update, .usb_start = op_usb_start, .usb_stop = op_usb_stop, .usb_type = op_usb_type,
        .rfid_start = op_rfid_start, .rfid_stop = op_rfid_stop, .display_chip = op_display_chip,
        .temperature = op_temperature, .free_heap = op_heap, .fw = BC_FW_VERSION,
    };
    static uint8_t rx[512];
    ctl_task = xTaskGetCurrentTaskHandle();
    vTaskDelay(pdMS_TO_TICKS(20)); // the other end needs a pause to follow the new speed
    uart_write_bytes(PHONE_UART, "", 1); // a zero byte ends whatever the boot code printed
    bc_ctl_init(&ctl, &ops, (uint64_t)esp_timer_get_time() / 1000);
    esp_log_set_vprintf(log_to_phone);
    radio_link_start();
    rfid_start();
    display_start();
    for (;;) {
        int n = uart_read_bytes(PHONE_UART, rx, sizeof(rx), pdMS_TO_TICKS(5));
        bc_ctl_tick(&ctl, (uint64_t)esp_timer_get_time() / 1000);
        if (n > 0) {
            bc_ctl_rx(&ctl, rx, (size_t)n);
        }
        msg_t m;
        for (int i = 0; i < 32 && xQueueReceive(inbox, &m, 0); i++) {
            handle(&m);
        }
        show();
    }
}

void app_main(void)
{
    esp_err_t err = nvs_flash_init();
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        ESP_ERROR_CHECK(nvs_flash_erase());
        err = nvs_flash_init();
    }
    ESP_ERROR_CHECK(err);
    ESP_ERROR_CHECK(esp_event_loop_create_default());

    uart_config_t uart = {
        .baud_rate = BC_BAUD_DEFAULT, .data_bits = UART_DATA_8_BITS, .parity = UART_PARITY_DISABLE,
        .stop_bits = UART_STOP_BITS_1, .flow_ctrl = UART_HW_FLOWCTRL_DISABLE, .source_clk = UART_SCLK_DEFAULT,
    };
    ESP_ERROR_CHECK(uart_driver_install(PHONE_UART, 4096, TX_BUFFER, 0, NULL, 0));
    fflush(stdout);
    uart_wait_tx_done(PHONE_UART, pdMS_TO_TICKS(200));
    ESP_ERROR_CHECK(uart_param_config(PHONE_UART, &uart));

    temperature_sensor_config_t range = TEMPERATURE_SENSOR_CONFIG_DEFAULT(-10, 80);
    if (temperature_sensor_install(&range, &thermometer) != ESP_OK || temperature_sensor_enable(thermometer) != ESP_OK) {
        thermometer = NULL;
    }
    inbox = xQueueCreate(32, sizeof(msg_t));
    ESP_ERROR_CHECK(inbox ? ESP_OK : ESP_ERR_NO_MEM);
    xTaskCreatePinnedToCore(control, "control", 12288, NULL, 10, NULL, 1);
}
