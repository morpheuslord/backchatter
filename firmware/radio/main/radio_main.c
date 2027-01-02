// Radio chip (ESP32-C6). Does one thing at a time: Wi-Fi, 802.15.4 (Zigbee,
// Thread), Bluetooth LE or raw samples, and hands what it hears to the P4.
//
// It sends in three cases only: Wi-Fi frames that pass bc_wifi_send_refused,
// always under its own address; Bluetooth scan questions and one connection to a
// named device; and broadcasts that pass bc_ble_send_refused.
#include "radio.h"
#include "eh_cp.h"
#include "eh_cp_feat_peer_data.h"
#include "esp_attr.h"
#include "esp_check.h"
#include "esp_ieee802154.h"
#include "esp_log.h"
#include "esp_mac.h"
#include "esp_ota_ops.h"
#include "esp_timer.h"
#include "esp_wifi.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/ringbuf.h"
#include "freertos/task.h"
#include "nvs_flash.h"
#include <stdlib.h>
#include <string.h>

static const char *TAG = "radio";

#define RING_BYTES SDR_MEMORY // the sample recorder's memory, unused while frames are queued
#define RING_FOR_LOGINS (16 * 1024)
#define BATCH_BYTES 4096
// What the main chip can surely take. Other frames beyond this are dropped here,
// where they are counted, so that the link stays free for logins.
#define OTHER_BYTES_PER_S (400 * 1024)
#define STATS_MS 250

typedef bc_radio_cfg_t *order_t; // NULL: stop

static QueueHandle_t orders;
static RingbufHandle_t ring;
static StaticRingbuffer_t ring_state;
static volatile bool sender_idle = true;
static volatile enum { GOING, ENDED_WELL, ENDED_BADLY } ended;
static uint8_t own[6];
static int64_t send_at;
bc_radio_cfg_t cfg;
bc_radio_stats_t st;
volatile bool listening;

static bool is_zigbee(void) { return cfg.mode == BC_MODE_ZB_SURVEY || cfg.mode == BC_MODE_ZB_CAPTURE; }
static bool is_ble(void) { return cfg.mode >= BC_MODE_BLE_SCAN && cfg.mode <= BC_MODE_BLE_ADVERTISE; }

void radio_done(bool failed) { ended = failed ? ENDED_BADLY : ENDED_WELL; }

void radio_hand(const bc_rec_t *head, const void *first, size_t first_len, const void *rest, size_t rest_len)
{
    void *slot;
    if (!listening) {
        return;
    }
    if (xRingbufferSendAcquire(ring, &slot, sizeof(*head) + first_len + rest_len, 0) != pdTRUE) {
        st.lost++;
        return;
    }
    memcpy(slot, head, sizeof(*head));
    memcpy((uint8_t *)slot + sizeof(*head), first, first_len);
    if (rest_len) {
        memcpy((uint8_t *)slot + sizeof(*head) + first_len, rest, rest_len);
    }
    xRingbufferSendComplete(ring, slot);
}

// ---- hearing frames ----

static void on_wifi(void *buf, wifi_promiscuous_pkt_type_t type)
{
    const wifi_promiscuous_pkt_t *p = buf;
    size_t n = p->rx_ctrl.sig_len;
    if (!listening || type == WIFI_PKT_MISC || n <= 4) {
        return;
    }
    n -= 4; // checksum
    int kind = bc_wifi_kind(p->payload, n);
    st.frames[kind]++;
    st.rssi = (int8_t)p->rx_ctrl.rssi;
    size_t keep;
    if (!bc_wifi_wanted(&cfg, own, p->payload, n, &keep)) {
        return;
    }
    keep = keep > BC_SNAPLEN ? BC_SNAPLEN : keep;
    // The last part of the queue is kept for logins: they come once, and heavy
    // traffic must not push them out.
    if (!bc_wifi_must_keep(cfg.mode, p->payload, n)) {
        static int64_t since;
        static uint32_t bytes;
        int64_t now = esp_timer_get_time();
        if (now - since >= 100000) {
            since = now;
            bytes = 0;
        }
        if (bytes + keep > OTHER_BYTES_PER_S / 10 || xRingbufferGetCurFreeSize(ring) < keep + RING_FOR_LOGINS) {
            st.lost++;
            return;
        }
        bytes += keep;
    }
    bc_rec_t r = {
        .source = BC_SRC_WIFI, .channel = (uint8_t)p->rx_ctrl.channel, .rssi = (int8_t)p->rx_ctrl.rssi,
        .flags = keep < n ? BC_REC_TRUNCATED : 0, .t_us = (uint64_t)esp_timer_get_time(),
        .orig_len = (uint16_t)n, .len = (uint16_t)keep,
    };
    radio_hand(&r, p->payload, keep, NULL, 0);
}

// Runs in the radio interrupt: copy and leave. Filtering happens in the sender.
void IRAM_ATTR esp_ieee802154_receive_done(uint8_t *frame, esp_ieee802154_frame_info_t *info)
{
    uint8_t item[sizeof(bc_rec_t) + 128];
    size_t n = frame[0] & 0x7f;
    BaseType_t woken = pdFALSE;
    if (listening && n > 2) {
        n -= 2; // checksum
        bc_rec_t r = {
            .source = BC_SRC_ZIGBEE, .channel = info->channel, .rssi = info->rssi, .t_us = info->timestamp,
            .orig_len = (uint16_t)n, .len = (uint16_t)n,
        };
        memcpy(item, &r, sizeof(r));
        memcpy(item + sizeof(r), frame + 1, n);
        if (xRingbufferSendFromISR(ring, item, sizeof(r) + n, &woken) != pdTRUE) {
            st.lost++;
        }
    }
    esp_ieee802154_receive_handle_done(frame);
    portYIELD_FROM_ISR(woken);
}

// ---- handing them over ----

static bool wanted(const bc_rec_t *r, const uint8_t *f)
{
    if (r->source == BC_SRC_ZIGBEE) {
        st.frames[bc_zb_kind(f, r->len)]++;
        st.rssi = r->rssi;
        return cfg.mode == BC_MODE_ZB_SURVEY || bc_zb_matches(f, r->len, cfg.pan);
    }
    return true; // the others were filtered on arrival
}

static bool hand_over(const uint8_t *batch, size_t len)
{
    for (int i = 0; i < 20; i++) { // the link can be busy for a moment
        if (eh_cp_feat_peer_data_send(BC_RADIO_RECORDS, batch, len) == ESP_OK) {
            return true;
        }
        vTaskDelay(pdMS_TO_TICKS(50));
    }
    return false;
}

static void sender_task(void *arg)
{
    static uint8_t batch[BATCH_BYTES];
    size_t used = 0;
    uint32_t held = 0;
    for (;;) {
        size_t n;
        uint8_t *item = xRingbufferReceive(ring, &n, pdMS_TO_TICKS(used ? 20 : 100));
        if (item) {
            sender_idle = false;
            bc_rec_t r;
            memcpy(&r, item, sizeof(r));
            if (wanted(&r, item + sizeof(r))) {
                st.kept++;
                st.bytes += r.len;
                if (used + n > sizeof(batch)) {
                    if (!hand_over(batch, used)) {
                        st.lost += held;
                    }
                    used = held = 0;
                }
                memcpy(batch + used, item, n);
                used += n;
                held++;
            }
            vRingbufferReturnItem(ring, item);
        } else {
            if (used && !hand_over(batch, used)) {
                st.lost += held;
            }
            used = held = 0;
            sender_idle = true;
        }
    }
}

// ---- tuning ----

static esp_err_t tune(uint8_t channel)
{
    st.channel = channel;
    if (!is_zigbee()) {
        return esp_wifi_set_channel(channel, WIFI_SECOND_CHAN_NONE);
    }
    ESP_RETURN_ON_ERROR(esp_ieee802154_set_channel(channel), TAG, "channel");
    return esp_ieee802154_receive();
}

static esp_err_t radio_on(void)
{
    if (is_ble()) {
        return ble_on();
    }
    if (cfg.mode == BC_MODE_SDR) {
        return sdr_on();
    }
    if (is_zigbee()) {
        ESP_RETURN_ON_ERROR(esp_ieee802154_enable(), TAG, "802.15.4");
        ESP_RETURN_ON_ERROR(esp_ieee802154_set_promiscuous(true), TAG, "promiscuous");
        return esp_ieee802154_set_rx_when_idle(true);
    }
    wifi_init_config_t init = WIFI_INIT_CONFIG_DEFAULT();
    init.nvs_enable = 0;
    ESP_RETURN_ON_ERROR(esp_wifi_init(&init), TAG, "init");
    ESP_RETURN_ON_ERROR(esp_wifi_set_mode(cfg.mode == BC_MODE_WIFI_SEND ? WIFI_MODE_STA : WIFI_MODE_NULL), TAG, "mode");
    wifi_country_t india = {.cc = "IN", .schan = 1, .nchan = 13, .policy = WIFI_COUNTRY_POLICY_MANUAL};
    ESP_RETURN_ON_ERROR(esp_wifi_set_country(&india), TAG, "country");
    ESP_RETURN_ON_ERROR(esp_wifi_start(), TAG, "start");
    wifi_promiscuous_filter_t all = {.filter_mask = WIFI_PROMIS_FILTER_MASK_MGMT | WIFI_PROMIS_FILTER_MASK_CTRL | WIFI_PROMIS_FILTER_MASK_DATA};
    wifi_promiscuous_filter_t ctrl = {.filter_mask = WIFI_PROMIS_CTRL_FILTER_MASK_ALL};
    ESP_RETURN_ON_ERROR(esp_wifi_set_promiscuous_filter(&all), TAG, "filter");
    ESP_RETURN_ON_ERROR(esp_wifi_set_promiscuous_ctrl_filter(&ctrl), TAG, "filter");
    ESP_RETURN_ON_ERROR(esp_wifi_set_promiscuous_rx_cb(on_wifi), TAG, "callback");
    return esp_wifi_set_promiscuous(true);
}

// Undoes radio_on, including one that failed half way.
static void radio_off(void)
{
    listening = false;
    if (is_ble()) {
        ble_off();
    } else if (cfg.mode == BC_MODE_SDR) {
        sdr_off();
    } else if (is_zigbee()) {
        esp_ieee802154_sleep();
        esp_ieee802154_disable();
    } else {
        esp_wifi_set_promiscuous(false);
        esp_wifi_stop();
        esp_wifi_deinit();
    }
}

static void send_one(void)
{
    if (st.sent + st.unsent >= cfg.count) {
        radio_done(st.sent == 0);
        return;
    }
    bc_wifi_sign(cfg.data, cfg.len, own);
    if (bc_wifi_send_refused(cfg.data, cfg.len, cfg.target) || esp_wifi_80211_tx(WIFI_IF_STA, cfg.data, cfg.len, true) != ESP_OK) {
        st.unsent++;
        return;
    }
    st.sent++;
    bc_rec_t r = {.source = BC_SRC_WIFI, .channel = st.channel, .flags = BC_REC_SENT, .t_us = (uint64_t)esp_timer_get_time(),
                  .orig_len = cfg.len, .len = cfg.len};
    radio_hand(&r, cfg.data, cfg.len, NULL, 0);
}

static void send_stats(void)
{
    st.heap_kb = (uint16_t)(esp_get_minimum_free_heap_size() / 1024);
    bc_radio_stats_t copy = st;
    eh_cp_feat_peer_data_send(BC_RADIO_STATS, (const uint8_t *)&copy, sizeof(copy));
}

static void finish(bool failed)
{
    radio_off();
    for (int i = 0; i < 50; i++) { // let queued frames out before the final word
        vTaskDelay(pdMS_TO_TICKS(20));
        UBaseType_t waiting = 0;
        vRingbufferGetInfo(ring, NULL, NULL, NULL, NULL, &waiting);
        if (!waiting && sender_idle) {
            break;
        }
    }
    st.running = 0;
    st.failed = failed;
    send_stats();
}

static bool begin(order_t o)
{
    memcpy(&cfg, o, sizeof(cfg));
    memset(&st, 0, sizeof(st));
    st.job = cfg.job;
    st.running = 1;
    st.step = 1;
    bool hops = !is_ble() && cfg.mode != BC_MODE_SDR;
    st.steps = hops ? (uint8_t)__builtin_popcount(cfg.channels) : 1;
    ended = GOING;
    send_at = esp_timer_get_time() + 100000; // let the radio settle first
    if ((hops && !cfg.channels) || (cfg.mode == BC_MODE_WIFI_SEND && cfg.every_ms < 20)) {
        return false;
    }
    UBaseType_t waiting = 0;
    vRingbufferGetInfo(ring, NULL, NULL, NULL, NULL, &waiting);
    if (cfg.mode == BC_MODE_SDR && (waiting || !sender_idle)) {
        return false; // its memory is still in use
    }
    listening = true; // a mode may hear something before it has fully started
    esp_err_t err = radio_on();
    return err == ESP_OK && (!hops || tune((uint8_t)__builtin_ctz(cfg.channels)) == ESP_OK);
}

static void radio_task(void *arg)
{
    int64_t hop_at = 0, stats_at = 0;
    for (;;) {
        order_t o;
        if (xQueueReceive(orders, &o, listening ? pdMS_TO_TICKS(10) : portMAX_DELAY)) {
            if (listening) {
                finish(false);
            } else if (!o) {
                send_stats(); // already stopped: say so again
            }
            if (o) {
                bool ok = begin(o);
                free(o);
                if (!ok) {
                    ESP_LOGE(TAG, "could not start");
                    finish(true);
                    continue;
                }
                hop_at = esp_timer_get_time() + cfg.dwell_ms * 1000LL;
                stats_at = 0;
            }
        }
        if (!listening) {
            continue;
        }
        if (ended != GOING) {
            finish(ended == ENDED_BADLY);
            continue;
        }
        int64_t now = esp_timer_get_time();
        if (st.steps > 1 && now >= hop_at) {
            uint32_t above = cfg.channels & ~((2u << st.channel) - 1);
            st.step = above ? st.step + 1 : 1;
            tune((uint8_t)__builtin_ctz(above ? above : cfg.channels));
            hop_at = now + cfg.dwell_ms * 1000LL;
        }
        if (cfg.mode == BC_MODE_WIFI_SEND && now >= send_at) {
            send_one();
            send_at = now + cfg.every_ms * 1000LL;
        } else if (cfg.mode == BC_MODE_SDR) {
            sdr_poll();
        }
        if (now >= stats_at) {
            send_stats();
            stats_at = now + STATS_MS * 1000LL;
        }
    }
}

// Both run in the link's receive task, so they only pass the order on.
static void on_start(uint32_t id, const uint8_t *data, size_t len, void *ctx)
{
    if (len < BC_RADIO_CFG_HEAD || len > sizeof(bc_radio_cfg_t)) {
        return;
    }
    order_t o = calloc(1, sizeof(*o));
    if (!o) {
        return;
    }
    memcpy(o, data, len);
    if (o->len != len - BC_RADIO_CFG_HEAD || !xQueueSend(orders, &o, 0)) {
        free(o);
    }
}

static void on_stop(uint32_t id, const uint8_t *data, size_t len, void *ctx)
{
    order_t o = NULL;
    xQueueSend(orders, &o, 0);
}

// The link comes first and nothing before or after it may stop the chip: as long
// as the link runs, a faulty build can be replaced over it. Without it, only a
// wire helps.
void app_main(void)
{
    esp_err_t err = nvs_flash_init();
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        nvs_flash_erase();
        err = nvs_flash_init();
    }
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "no settings storage: %s", esp_err_to_name(err));
    }
    if ((err = eh_cp_init()) != ESP_OK) { // creates the event loop too
        ESP_LOGE(TAG, "link: %s", esp_err_to_name(err));
    }
    orders = xQueueCreate(4, sizeof(order_t));
    ring = xRingbufferCreateStatic(RING_BYTES, RINGBUF_TYPE_NOSPLIT, sdr_memory, &ring_state);
    if (!orders || !ring || esp_read_mac(own, ESP_MAC_WIFI_STA) != ESP_OK
            || xTaskCreate(sender_task, "sender", 4096, NULL, 6, NULL) != pdPASS
            || xTaskCreate(radio_task, "radio", 4096, NULL, 7, NULL) != pdPASS
            || eh_cp_feat_peer_data_register_callback(BC_RADIO_START, on_start, NULL) != ESP_OK
            || eh_cp_feat_peer_data_register_callback(BC_RADIO_STOP, on_stop, NULL) != ESP_OK) {
        ESP_LOGE(TAG, "the radio part did not start, updates still work");
        return;
    }
    // If the factory bootloader supports rollback, this keeps the update.
    esp_ota_mark_app_valid_cancel_rollback();
    ESP_LOGI(TAG, "ready");
}
