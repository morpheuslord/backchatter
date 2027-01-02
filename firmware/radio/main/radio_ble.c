// Bluetooth LE: find devices, list what one device offers, broadcast.
// It never pairs and never writes to a device.
#include "esp_check.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "host/ble_hs.h"
#include "host/util/util.h"
#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "radio.h"
#include <string.h>

#define MAX_SERVICES 24
#define MAX_CHARS 96

static bool up;
static uint8_t own_type;
static uint16_t conn = BLE_HS_CONN_HANDLE_NONE;
static struct { uint16_t start, end; ble_uuid_any_t uuid; } service[MAX_SERVICES];
static struct { uint16_t handle; uint8_t props; ble_uuid_any_t uuid; } chr[MAX_CHARS];
static int services, chars, at_service, at_char;
static uint8_t value[512];
static size_t value_len;

static void hand(uint8_t source, int8_t rssi, const void *head, size_t head_len, const void *data, size_t n)
{
    bc_rec_t r = {.source = source, .rssi = rssi, .t_us = (uint64_t)esp_timer_get_time(),
                  .orig_len = (uint16_t)(head_len + n), .len = (uint16_t)(head_len + n)};
    radio_hand(&r, head, head_len, data, n);
}

static void tell(uint8_t what, uint16_t handle, uint8_t props, const ble_uuid_any_t *u, const void *data, size_t n)
{
    bc_gatt_t g = {.what = what, .handle = handle, .props = props};
    if (u && u->u.type == BLE_UUID_TYPE_16) {
        g.uuid_len = 2;
        g.uuid[0] = (uint8_t)(u->u16.value >> 8);
        g.uuid[1] = (uint8_t)u->u16.value;
    } else if (u && u->u.type == BLE_UUID_TYPE_32) {
        g.uuid_len = 4;
        for (int i = 0; i < 4; i++) {
            g.uuid[i] = (uint8_t)(u->u32.value >> (24 - 8 * i));
        }
    } else if (u) {
        g.uuid_len = 16;
        for (int i = 0; i < 16; i++) {
            g.uuid[i] = u->u128.value[15 - i];
        }
    }
    int8_t rssi = 0;
    ble_gap_conn_rssi(conn, &rssi);
    hand(BC_SRC_GATT, rssi, &g, sizeof(g), data, n);
}

// ---- listing one device ----

static void read_next(void);
static void list_next(void);

static void hang_up(void)
{
    if (ble_gap_terminate(conn, BLE_ERR_REM_USER_CONN_TERM) != 0) {
        radio_done(true);
    }
}

static int on_value(uint16_t c, const struct ble_gatt_error *e, struct ble_gatt_attr *attr, void *arg)
{
    if (e->status == 0 && attr) { // one part of the value
        size_t n = OS_MBUF_PKTLEN(attr->om);
        n = n < sizeof(value) - value_len ? n : sizeof(value) - value_len;
        os_mbuf_copydata(attr->om, 0, (int)n, value + value_len);
        value_len += n;
        return 0;
    }
    bool ok = e->status == BLE_HS_EDONE || value_len; // some devices refuse only the question for more
    tell(ok ? BC_GATT_VALUE : BC_GATT_REFUSED, chr[at_char].handle, 0, &chr[at_char].uuid, value, ok ? value_len : 0);
    at_char++;
    read_next();
    return 0;
}

static void read_next(void)
{
    while (at_char < chars && !(chr[at_char].props & BLE_GATT_CHR_PROP_READ)) {
        at_char++;
    }
    value_len = 0;
    if (at_char == chars || ble_gattc_read_long(conn, chr[at_char].handle, 0, on_value, NULL) != 0) {
        hang_up();
    }
}

static int on_char(uint16_t c, const struct ble_gatt_error *e, const struct ble_gatt_chr *found, void *arg)
{
    if (e->status == 0 && found) {
        if (chars < MAX_CHARS) {
            chr[chars].handle = found->val_handle;
            chr[chars].props = found->properties;
            chr[chars].uuid = found->uuid;
            chars++;
        }
        tell(BC_GATT_CHARACTERISTIC, found->val_handle, found->properties, &found->uuid, NULL, 0);
        return 0;
    }
    at_service++;
    list_next();
    return 0;
}

static void list_next(void)
{
    if (at_service == services) {
        read_next();
        return;
    }
    tell(BC_GATT_SERVICE, service[at_service].start, 0, &service[at_service].uuid, NULL, 0);
    if (ble_gattc_disc_all_chrs(conn, service[at_service].start, service[at_service].end, on_char, NULL) != 0) {
        hang_up();
    }
}

static int on_service(uint16_t c, const struct ble_gatt_error *e, const struct ble_gatt_svc *found, void *arg)
{
    if (e->status == 0 && found) {
        if (services < MAX_SERVICES) {
            service[services].start = found->start_handle;
            service[services].end = found->end_handle;
            service[services].uuid = found->uuid;
            services++;
        }
        return 0;
    }
    list_next();
    return 0;
}

// ---- events ----

static int on_gap(struct ble_gap_event *ev, void *arg)
{
    switch (ev->type) {
    case BLE_GAP_EVENT_DISC: {
        bc_ble_adv_t a = {.type = ev->disc.event_type, .addr_type = ev->disc.addr.type & 1};
        for (int i = 0; i < 6; i++) {
            a.addr[i] = ev->disc.addr.val[5 - i];
        }
        st.frames[BC_KIND_MGMT]++;
        st.rssi = ev->disc.rssi;
        hand(BC_SRC_BLE, ev->disc.rssi, &a, sizeof(a), ev->disc.data, ev->disc.length_data);
        break;
    }
    case BLE_GAP_EVENT_CONNECT:
        if (ev->connect.status != 0) {
            radio_done(true);
            break;
        }
        conn = ev->connect.conn_handle;
        tell(BC_GATT_CONNECTED, 0, 0, NULL, NULL, 0);
        if (ble_gattc_disc_all_svcs(conn, on_service, NULL) != 0) {
            hang_up();
        }
        break;
    case BLE_GAP_EVENT_DISCONNECT:
        tell(BC_GATT_LOST, 0, 0, NULL, NULL, 0);
        conn = BLE_HS_CONN_HANDLE_NONE;
        // Done only if everything was read before the link went down.
        radio_done(at_service < services || at_char < chars || services == 0);
        break;
    case BLE_GAP_EVENT_ADV_COMPLETE:
        radio_done(true); // it should go on until stopped
        break;
    default:
        break;
    }
    return 0;
}

static int begin(void)
{
    int err = ble_hs_util_ensure_addr(0);
    if (err || (err = ble_hs_id_infer_auto(0, &own_type))) {
        return err;
    }
    if (cfg.mode == BC_MODE_BLE_SCAN) {
        struct ble_gap_disc_params p = {.passive = !cfg.active, .filter_duplicates = 0, .itvl = 160, .window = 160};
        return ble_gap_disc(own_type, BLE_HS_FOREVER, &p, on_gap, NULL);
    }
    if (cfg.mode == BC_MODE_BLE_READ) {
        ble_addr_t peer = {.type = cfg.addr_type ? BLE_ADDR_RANDOM : BLE_ADDR_PUBLIC};
        for (int i = 0; i < 6; i++) {
            peer.val[i] = cfg.target[5 - i];
        }
        return ble_gap_connect(own_type, &peer, 10000, NULL, on_gap, NULL);
    }
    if (bc_ble_send_refused(cfg.data, cfg.len)) {
        return BLE_HS_EINVAL;
    }
    uint16_t every = (uint16_t)(cfg.every_ms * 8 / 5); // steps of 0.625 ms
    struct ble_gap_adv_params p = {.conn_mode = BLE_GAP_CONN_MODE_NON, .disc_mode = BLE_GAP_DISC_MODE_NON, .itvl_min = every, .itvl_max = every};
    err = ble_gap_adv_set_data(cfg.data, cfg.len);
    return err ? err : ble_gap_adv_start(own_type, NULL, BLE_HS_FOREVER, &p, on_gap, NULL);
}

static void on_sync(void)
{
    if (begin() != 0) {
        radio_done(true);
    }
}
static void on_reset(int reason) { radio_done(true); }

static void host_task(void *arg)
{
    nimble_port_run();
    nimble_port_freertos_deinit();
}

esp_err_t ble_on(void)
{
    services = chars = at_service = at_char = 0;
    conn = BLE_HS_CONN_HANDLE_NONE;
    ESP_RETURN_ON_ERROR(nimble_port_init(), "ble", "init");
    ble_hs_cfg.sync_cb = on_sync;
    ble_hs_cfg.reset_cb = on_reset;
    nimble_port_freertos_init(host_task);
    up = true;
    return ESP_OK;
}

void ble_off(void)
{
    if (up && nimble_port_stop() == 0) {
        nimble_port_deinit();
    }
    up = false;
}
