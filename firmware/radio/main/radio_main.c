// Radio chip (ESP32-C6). Listens on 2.4 GHz Wi-Fi or 802.15.4 (Zigbee, Thread)
// and hands frames to the P4. It never transmits: no function that sends a
// frame is called here, and tools/build.sh fails if one gets linked in.
#include "bc_air.h"
#include "eh_cp.h"
#include "eh_cp_feat_peer_data.h"
#include "esp_attr.h"
#include "esp_check.h"
#include "esp_event.h"
#include "esp_ieee802154.h"
#include "esp_log.h"
#include "esp_ota_ops.h"
#include "esp_timer.h"
#include "esp_wifi.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/ringbuf.h"
#include "freertos/task.h"
#include "nvs_flash.h"
#include <string.h>

static const char *TAG = "radio";

#define RING_BYTES (64 * 1024)
#define BATCH_BYTES 4096
#define STATS_MS 250

typedef struct {
    bool start;
    bc_radio_cfg_t cfg;
} order_t;

static QueueHandle_t orders;
static RingbufHandle_t ring;
static bc_radio_cfg_t cfg;
static bc_radio_stats_t st;
static volatile bool listening, sender_idle = true;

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
    bool beacon = p->payload[0] == 0x80 || p->payload[0] == 0x50;
    if (cfg.survey ? !beacon : !bc_wifi_matches(p->payload, n, cfg.bssid)) {
        return;
    }
    bc_rec_t r = {
        .source = BC_SRC_WIFI, .channel = (uint8_t)p->rx_ctrl.channel, .rssi = (int8_t)p->rx_ctrl.rssi,
        .flags = n > BC_SNAPLEN ? BC_REC_TRUNCATED : 0, .t_us = (uint64_t)esp_timer_get_time(),
        .orig_len = (uint16_t)n, .len = (uint16_t)(n > BC_SNAPLEN ? BC_SNAPLEN : n),
    };
    void *slot;
    if (xRingbufferSendAcquire(ring, &slot, sizeof(r) + r.len, 0) != pdTRUE) {
        st.lost++;
        return;
    }
    memcpy(slot, &r, sizeof(r));
    memcpy((uint8_t *)slot + sizeof(r), p->payload, r.len);
    xRingbufferSendComplete(ring, slot);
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
        return cfg.survey || bc_zb_matches(f, r->len, cfg.pan);
    }
    return true; // Wi-Fi was filtered on arrival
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
                    if (eh_cp_feat_peer_data_send(BC_RADIO_RECORDS, batch, used) != ESP_OK) {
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
            if (used && eh_cp_feat_peer_data_send(BC_RADIO_RECORDS, batch, used) != ESP_OK) {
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
    if (cfg.source == BC_SRC_WIFI) {
        return esp_wifi_set_channel(channel, WIFI_SECOND_CHAN_NONE);
    }
    ESP_RETURN_ON_ERROR(esp_ieee802154_set_channel(channel), TAG, "channel");
    return esp_ieee802154_receive();
}

static esp_err_t radio_on(void)
{
    if (cfg.source == BC_SRC_ZIGBEE) {
        ESP_RETURN_ON_ERROR(esp_ieee802154_enable(), TAG, "802.15.4");
        ESP_RETURN_ON_ERROR(esp_ieee802154_set_promiscuous(true), TAG, "promiscuous");
        return esp_ieee802154_set_rx_when_idle(true);
    }
    wifi_init_config_t init = WIFI_INIT_CONFIG_DEFAULT();
    init.nvs_enable = 0;
    ESP_RETURN_ON_ERROR(esp_wifi_init(&init), TAG, "init");
    ESP_RETURN_ON_ERROR(esp_wifi_set_mode(WIFI_MODE_NULL), TAG, "mode");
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
    if (cfg.source == BC_SRC_ZIGBEE) {
        esp_ieee802154_sleep();
        esp_ieee802154_disable();
    } else {
        esp_wifi_set_promiscuous(false);
        esp_wifi_stop();
        esp_wifi_deinit();
    }
}

static void send_stats(void)
{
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

static void radio_task(void *arg)
{
    int64_t hop_at = 0, stats_at = 0;
    for (;;) {
        order_t o;
        if (xQueueReceive(orders, &o, listening ? pdMS_TO_TICKS(10) : portMAX_DELAY)) {
            if (listening) {
                finish(false);
            } else if (!o.start) {
                send_stats(); // already stopped: say so again
            }
            if (o.start) {
                cfg = o.cfg;
                memset(&st, 0, sizeof(st));
                st.job = cfg.job;
                st.running = 1;
                st.step = 1;
                st.steps = (uint8_t)__builtin_popcount(cfg.channels);
                esp_err_t err = cfg.channels ? radio_on() : ESP_ERR_INVALID_ARG;
                listening = err == ESP_OK;
                if (err != ESP_OK || tune((uint8_t)__builtin_ctz(cfg.channels)) != ESP_OK) {
                    ESP_LOGE(TAG, "could not start listening");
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
        int64_t now = esp_timer_get_time();
        if (cfg.survey && st.steps > 1 && now >= hop_at) {
            uint32_t above = cfg.channels & ~((2u << st.channel) - 1);
            st.step = above ? st.step + 1 : 1;
            tune((uint8_t)__builtin_ctz(above ? above : cfg.channels));
            hop_at = now + cfg.dwell_ms * 1000LL;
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
    order_t o = {.start = true};
    if (len == sizeof(o.cfg)) {
        memcpy(&o.cfg, data, len);
        xQueueSend(orders, &o, 0);
    }
}

static void on_stop(uint32_t id, const uint8_t *data, size_t len, void *ctx)
{
    order_t o = {.start = false};
    xQueueSend(orders, &o, 0);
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
    orders = xQueueCreate(4, sizeof(order_t));
    ring = xRingbufferCreate(RING_BYTES, RINGBUF_TYPE_NOSPLIT);
    ESP_ERROR_CHECK(orders && ring ? ESP_OK : ESP_ERR_NO_MEM);
    ESP_ERROR_CHECK(eh_cp_init());
    ESP_ERROR_CHECK(eh_cp_feat_peer_data_register_callback(BC_RADIO_START, on_start, NULL));
    ESP_ERROR_CHECK(eh_cp_feat_peer_data_register_callback(BC_RADIO_STOP, on_stop, NULL));
    xTaskCreate(sender_task, "sender", 4096, NULL, 6, NULL);
    xTaskCreate(radio_task, "radio", 4096, NULL, 7, NULL);
    // If the factory bootloader supports rollback, this keeps the update.
    esp_ota_mark_app_valid_cancel_rollback();
    ESP_LOGI(TAG, "ready, listening only");
}
