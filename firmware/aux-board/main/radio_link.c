// Talks to the radio chip (ESP32-C6) over SDIO with ESP-Hosted. Calls into
// ESP-Hosted block until the C6 answers, so they all happen in one task here.
#include "bc_version.h"
#include "board.h"
#include "bc_frame.h"
#include "eh_host.h"
#include "eh_host_core.h"
#include "eh_host_event.h"
#include "eh_host_feat_peer_data.h"
#include "eh_host_mcu_transport_state.h"
#include "esp_event.h"
#include "esp_log.h"
#include "esp_partition.h"
#include "esp_system.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/task.h"
#include <stdio.h>
#include <string.h>

static const char *TAG = "radio_link";

// Written in front of the image by tools/pack_radio.py.
typedef struct {
    char magic[4]; // "BCRF"
    uint32_t size;
    uint32_t crc;
    char version[20];
} bundle_t;
_Static_assert(sizeof(bundle_t) == 32, "shared with tools/pack_radio.py");

typedef struct {
    enum { DO_START, DO_STOP, DO_UPDATE, DO_RECONNECT } what;
    bc_radio_cfg_t cfg;
} order_t;

static QueueHandle_t orders;
static uint32_t running_major, running_minor;
static const char *problem; // why the last connection failed
static bool update_unproven; // an update restarted us, and the radio has not come back with the new firmware yet

// The app waits for the outcome of an update, also across the restart.
static void update_failed(void)
{
    update_unproven = false;
    post_update(BC_UPDATE_FAILED, 0);
}

static void on_records(uint32_t id, const uint8_t *data, size_t len, void *ctx)
{
    post_radio_records(data, len);
}

static void on_iq(uint32_t id, const uint8_t *data, size_t len, void *ctx)
{
    post_radio_iq(data, len);
}

static void on_stats(uint32_t id, const uint8_t *data, size_t len, void *ctx)
{
    bc_radio_stats_t s;
    if (len == sizeof(s)) {
        memcpy(&s, data, len);
        post_radio_stats(&s);
    }
}

static const esp_partition_t *find_bundle(bundle_t *b)
{
    const esp_partition_t *p = esp_partition_find_first(ESP_PARTITION_TYPE_DATA, 0x40, "radio_fw");
    if (!p || esp_partition_read(p, 0, b, sizeof(*b)) != ESP_OK || memcmp(b->magic, "BCRF", 4)
            || b->size == 0 || b->size > p->size - sizeof(*b)) {
        return NULL;
    }
    return p;
}

static bool connect_radio(void)
{
    problem = "the link did not start";
    xQueueReset(orders); // they were meant for the connection before this one
    if (eh_host_init(NULL) != 0) {
        return false;
    }
    if (eh_host_connect_to_slave() != 0) {
        problem = eh_host_mcu_transport_state_is_rx_ready() ? "the chip is there but sends no greeting" : "no chip found on the SDIO wires";
        return false;
    }
    ESP_LOGI(TAG, "the chip greeted us, asking for its version");
    char running[40] = "";
    esp_hosted_app_desc_t app = {0};
    eh_host_coprocessor_fwver_t v = {0};
    if (eh_host_sys_get_cp_fw_version(&v) == ESP_OK) {
        running_major = v.major1;
        running_minor = v.minor1;
        snprintf(running, sizeof(running), "%lu.%lu.%lu", (unsigned long)v.major1, (unsigned long)v.minor1, (unsigned long)v.patch1);
    }
    bool ours = eh_host_sys_get_cp_app_desc(&app) == ESP_OK
             && !strncmp(app.version, BC_RADIO_PREFIX, strlen(BC_RADIO_PREFIX));
    if (ours) {
        snprintf(running, sizeof(running), "%.31s", app.version + strlen(BC_RADIO_PREFIX));
    } else if (!running[0]) {
        // Boards ship with firmware from 2024 that greets us and can be updated,
        // but drops this question without an answer.
        snprintf(running, sizeof(running), "unknown");
    }
    ESP_LOGI(TAG, "it runs %s%s", ours ? "our firmware " : "other firmware, version ", running);
    // What counts is the radio firmware stored here, not our own version.
    bundle_t b;
    const char *wanted = find_bundle(&b) ? b.version : BC_FW_VERSION;
    if (!ours || strncmp(running, wanted, sizeof(b.version))) {
        if (update_unproven) {
            ESP_LOGE(TAG, "the update did not take: the radio chip runs %s, not %s", running, wanted);
            update_failed();
        }
        post_radio_state(BC_RADIO_OUTDATED, running);
        return true;
    }
    if (eh_host_peer_data_register(BC_RADIO_RECORDS, on_records, NULL) != ESP_OK
            || eh_host_peer_data_register(BC_RADIO_IQ, on_iq, NULL) != ESP_OK
            || eh_host_peer_data_register(BC_RADIO_STATS, on_stats, NULL) != ESP_OK) {
        problem = "our message channel did not open";
        return false;
    }
    update_unproven = false;
    post_radio_state(BC_RADIO_READY, running);
    return true;
}

static bool write_image(const esp_partition_t *p, const bundle_t *b)
{
    static uint8_t chunk[1400];
    uint32_t crc = 0;
    for (size_t at = 0; at < b->size; at += sizeof(chunk)) { // check before touching the C6
        size_t n = b->size - at < sizeof(chunk) ? b->size - at : sizeof(chunk);
        if (esp_partition_read(p, sizeof(*b) + at, chunk, n) != ESP_OK) {
            return false;
        }
        crc = bc_crc32(crc, chunk, n);
    }
    if (crc != b->crc) {
        ESP_LOGE(TAG, "stored radio firmware is damaged");
        return false;
    }
    post_update(BC_UPDATE_WRITING, 0);
    ESP_LOGI(TAG, "the radio chip clears its memory for the update, up to 30 s");
    esp_err_t err = eh_host_cp_ota_begin();
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "the radio chip did not start the update: %s", esp_err_to_name(err));
        return false;
    }
    int shown = -1;
    for (size_t at = 0; at < b->size; at += sizeof(chunk)) {
        size_t n = b->size - at < sizeof(chunk) ? b->size - at : sizeof(chunk);
        if (esp_partition_read(p, sizeof(*b) + at, chunk, n) != ESP_OK || eh_host_cp_ota_write(chunk, n) != ESP_OK) {
            ESP_LOGE(TAG, "radio update stopped at byte %u", (unsigned)at);
            return false;
        }
        vTaskDelay(pdMS_TO_TICKS(10)); // ESP-Hosted's own updater pauses too, for stability
        int percent = (int)((at + n) * 100 / b->size);
        if (percent != shown) {
            post_update(BC_UPDATE_WRITING, percent);
            shown = percent;
        }
    }
    if ((err = eh_host_cp_ota_end()) != ESP_OK) {
        ESP_LOGE(TAG, "the radio chip refused the finished image: %s", esp_err_to_name(err));
        return false;
    }
    // Older factory firmware switches images at the end step and has no
    // activate command.
    bool has_activate = running_major > 2 || (running_major == 2 && running_minor > 5);
    return !has_activate || eh_host_cp_ota_activate() == ESP_OK;
}

static void took_too_long(void *arg)
{
    ESP_LOGE(TAG, "the radio update hangs, restarting the board");
    esp_restart();
}

// Returns only if it failed. Each step has its own time limit in ESP-Hosted.
// The timer is for a hang nobody foresaw, and ends before the tools give up.
static void update(void)
{
    bundle_t b;
    esp_timer_handle_t limit = NULL;
    const esp_timer_create_args_t args = {.callback = took_too_long, .name = "update_limit"};
    if (esp_timer_create(&args, &limit) == ESP_OK) {
        esp_timer_start_once(limit, 240 * 1000000ULL);
    }
    const esp_partition_t *p = find_bundle(&b);
    if (p && write_image(p, &b)) {
        ESP_LOGI(TAG, "radio update written, restarting the board");
        post_update(BC_UPDATE_RESTARTING, 100);
        vTaskDelay(pdMS_TO_TICKS(2500)); // the C6 needs about 600 ms to come back
        esp_restart();
    }
    if (limit) {
        esp_timer_stop(limit);
        esp_timer_delete(limit);
    }
    update_failed();
}

static void on_link_lost(void *arg, esp_event_base_t base, int32_t id, void *data)
{
    order_t o = {.what = DO_RECONNECT};
    xQueueSend(orders, &o, 0);
}

static void connect_until_it_works(void)
{
    for (int tries = 1; !connect_radio(); tries++) { // resets the C6 each time
        if (update_unproven && tries == 2) {
            ESP_LOGE(TAG, "the radio chip has not come back after the update");
            update_failed();
        }
        post_radio_state(BC_RADIO_OFFLINE, NULL);
        eh_host_deinit();
        vTaskDelay(pdMS_TO_TICKS(100)); // let the lines before this one out
        ESP_LOGW(TAG, "%s, trying again in 15 s", problem);
        vTaskDelay(pdMS_TO_TICKS(15000));
    }
}

static void radio_task(void *arg)
{
    // Only the radio update restarts the board from software.
    update_unproven = esp_reset_reason() == ESP_RST_SW;
    esp_event_loop_create_default(); // may exist already
    esp_event_handler_register(EH_HOST_EVENT, EH_HOST_EVENT_TRANSPORT_FAILURE, on_link_lost, NULL);
    for (;;) {
        connect_until_it_works();
        for (bool up = true; up;) {
            static order_t o;
            xQueueReceive(orders, &o, portMAX_DELAY);
            switch (o.what) {
            // A failed send needs no handling: the missing stats end the job.
            case DO_START: eh_host_peer_data_send(BC_RADIO_START, (const uint8_t *)&o.cfg, BC_RADIO_CFG_HEAD + o.cfg.len); break;
            case DO_STOP: eh_host_peer_data_send(BC_RADIO_STOP, (const uint8_t *)"", 1); break;
            case DO_UPDATE: update(); up = false; break;
            case DO_RECONNECT: ESP_LOGE(TAG, "lost the link to the radio chip"); up = false; break;
            }
        }
        post_radio_state(BC_RADIO_STARTING, NULL);
        eh_host_deinit();
    }
}

void radio_link_start(void)
{
    orders = xQueueCreate(4, sizeof(order_t));
    ESP_ERROR_CHECK(orders ? ESP_OK : ESP_ERR_NO_MEM);
    xTaskCreatePinnedToCore(radio_task, "radio_link", 8192, NULL, 8, NULL, 0);
}

bool radio_link_run(const bc_radio_cfg_t *cfg)
{
    static order_t o; // only the control task gets here
    o.what = DO_START;
    o.cfg = *cfg;
    return xQueueSend(orders, &o, 0) == pdTRUE;
}

void radio_link_stop(void)
{
    order_t o = {.what = DO_STOP};
    xQueueSend(orders, &o, 0);
}

bool radio_link_update(void)
{
    bundle_t b;
    order_t o = {.what = DO_UPDATE};
    return find_bundle(&b) && xQueueSend(orders, &o, 0) == pdTRUE;
}
