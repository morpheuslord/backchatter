#include "bc_ctl.h"
#include "cJSON.h"
#include <math.h>
#include <stdio.h>
#include <string.h>

#define CMD_DEPTH 4
#define STOP_TIMEOUT_MS 3000
#define STATS_TIMEOUT_MS 5000
#define BAUD_CONFIRM_MS 3000
#define USB_REFUSED_MS 5000
#define USB_NO_HOST_MS 30000
// The C6's receiver, as measured by the ESP-SDR project.
#define C6_MIN_HZ 1950000000.0
#define C6_MAX_HZ 2850000000.0
#define SEND_MAX_MS 60000

static const char *const JOB_NAME[BC_JOB_COUNT] = {
    "", "wifi.survey", "wifi.capture", "zigbee.survey", "zigbee.capture", "usb.test", "wifi.devices", "wifi.monitor",
    "wifi.send", "ble.scan", "ble.read", "ble.advertise", "rfid.scan", "rfid.read", "rfid.write", "sdr.spectrum", "sdr.capture",
};
static const uint32_t SDR_RATE[] = {80000000, 40000000, 16000000};

static bool is_rfid(bc_job_kind_t k) { return k >= BC_JOB_RFID_SCAN && k <= BC_JOB_RFID_WRITE; }
static bool is_radio(bc_job_kind_t k) { return k && k != BC_JOB_USB && !is_rfid(k); }
static const char *const PHASE_NAME[] = {"preparing", "running", "stopping"};
static const char *const RADIO_NAME[] = {"starting", "ready", "outdated", "updating", "offline"};
static const char *const USB_NAME[] = {"keyboard", "storage", "serial"};

// ---- sending ----

static bool send_wire(bc_ctl_t *c, uint8_t type, const void *payload, size_t len, bool droppable)
{
    size_t n = bc_frame_encode(type, c->seq, payload, len, c->wire, sizeof(c->wire));
    if (!n) {
        return false;
    }
    if (!c->ops.send(c->ops.ctx, c->wire, n, droppable)) {
        return false;
    }
    c->seq++;
    return true;
}

static bool send_frame(bc_ctl_t *c, uint8_t type, const void *payload, size_t len)
{
    return send_wire(c, type, payload, len, type == BC_T_PACKET || type == BC_T_SAMPLES || type == BC_T_LOG);
}

static void send_json(bc_ctl_t *c, uint8_t type, cJSON *o)
{
    char *text = cJSON_PrintUnformatted(o);
    if (text) {
        send_frame(c, type, text, strlen(text));
        cJSON_free(text);
    }
    cJSON_Delete(o);
}

static cJSON *event(bc_ctl_t *c, const char *name)
{
    cJSON *o = cJSON_CreateObject();
    cJSON_AddStringToObject(o, "ev", name);
    cJSON_AddNumberToObject(o, "t", (double)c->now);
    return o;
}

static void add_radio(bc_ctl_t *c, cJSON *o)
{
    cJSON *r = cJSON_AddObjectToObject(o, "radio");
    cJSON_AddStringToObject(r, "state", RADIO_NAME[c->radio]);
    if (c->radio_fw[0]) {
        cJSON_AddStringToObject(r, "fw", c->radio_fw);
    } else {
        cJSON_AddNullToObject(r, "fw");
    }
}

static void add_parts(bc_ctl_t *c, cJSON *o)
{
    cJSON *p = cJSON_AddObjectToObject(o, "parts");
    if (c->rfid_chip) {
        char v[8];
        snprintf(v, sizeof(v), "0x%02x", c->rfid_chip);
        cJSON_AddStringToObject(p, "rfid", v);
    } else {
        cJSON_AddNullToObject(p, "rfid");
    }
    if (c->display) {
        cJSON_AddStringToObject(p, "display", c->display);
    } else {
        cJSON_AddNullToObject(p, "display");
    }
}

static void add_hello(bc_ctl_t *c, cJSON *o)
{
    cJSON_AddNumberToObject(o, "proto", BC_PROTO_VERSION);
    cJSON_AddStringToObject(o, "board", "esp32-p4-nano");
    cJSON_AddStringToObject(o, "fw", c->ops.fw);
    cJSON_AddBoolToObject(o, "simulated", c->ops.simulated);
    add_radio(c, o);
    cJSON *ops = cJSON_AddArrayToObject(o, "ops");
    for (int i = BC_JOB_WIFI_SURVEY; i < BC_JOB_COUNT; i++) {
        cJSON_AddItemToArray(ops, cJSON_CreateString(JOB_NAME[i]));
    }
    add_parts(c, o);
    cJSON *list = cJSON_AddArrayToObject(o, "sdr"), *sdr = cJSON_CreateObject(), *rates;
    cJSON_AddItemToArray(list, sdr);
    cJSON_AddNumberToObject(sdr, "id", 1);
    cJSON_AddStringToObject(sdr, "name", "On-board radio (ESP32-C6)");
    cJSON_AddNumberToObject(sdr, "min_hz", C6_MIN_HZ);
    cJSON_AddNumberToObject(sdr, "max_hz", C6_MAX_HZ);
    rates = cJSON_AddArrayToObject(sdr, "rates_hz");
    for (int i = 0; i < 3; i++) {
        cJSON_AddItemToArray(rates, cJSON_CreateNumber(SDR_RATE[i]));
    }
    cJSON_AddNumberToObject(sdr, "max_samples", BC_IQ_MAX);
    cJSON_AddBoolToObject(sdr, "continuous", false);
    cJSON_AddBoolToObject(sdr, "sends", false);
}

static void send_status(bc_ctl_t *c)
{
    c->last_status = c->now;
    c->status_due = false;
    cJSON *o = event(c, "status");
    cJSON *lab = cJSON_AddObjectToObject(o, "lab");
    cJSON_AddBoolToObject(lab, "open", c->lab_open);
    cJSON_AddNumberToObject(lab, "left_s", c->lab_open ? (double)((c->lab_until - c->now + 999) / 1000) : 0);
    add_radio(c, o);
    if (c->job) {
        cJSON *j = cJSON_AddObjectToObject(o, "job");
        cJSON_AddNumberToObject(j, "id", c->job_id);
        cJSON_AddStringToObject(j, "op", JOB_NAME[c->job]);
        cJSON_AddStringToObject(j, "phase", PHASE_NAME[c->phase]);
        cJSON_AddNumberToObject(j, "ran_ms", (double)(c->now - c->job_start));
    } else {
        cJSON_AddNullToObject(o, "job");
    }
    cJSON *l = cJSON_AddObjectToObject(o, "link");
    cJSON_AddNumberToObject(l, "baud", c->baud);
    cJSON_AddNumberToObject(l, "lost", c->lost);
    float temp;
    if (c->ops.temperature(c->ops.ctx, &temp)) {
        cJSON_AddNumberToObject(o, "temp_c", round(temp * 10) / 10);
    } else {
        cJSON_AddNullToObject(o, "temp_c");
    }
    add_parts(c, o);
    cJSON_AddNumberToObject(o, "heap_kb", c->ops.free_heap(c->ops.ctx) / 1024);
    send_json(c, BC_T_EVENT, o);
}

static void send_progress(bc_ctl_t *c)
{
    const bc_radio_stats_t *s = &c->stats;
    uint32_t total = 0;
    for (int i = 0; i < BC_KIND_COUNT; i++) {
        total += s->frames[i];
    }
    uint64_t span = c->now - c->fps_at;
    uint32_t fps = span ? (uint32_t)((uint64_t)(total - c->fps_frames) * 1000 / span) : 0;
    c->fps_frames = total;
    c->fps_at = c->now;
    c->last_progress = c->now;

    cJSON *o = event(c, "progress");
    cJSON_AddNumberToObject(o, "job", c->job_id);
    cJSON_AddNumberToObject(o, "channel", s->channel);
    cJSON_AddNumberToObject(o, "step", s->step);
    cJSON_AddNumberToObject(o, "steps", s->steps);
    cJSON *f = cJSON_AddObjectToObject(o, "frames");
    cJSON_AddNumberToObject(f, "mgmt", s->frames[BC_KIND_MGMT]);
    cJSON_AddNumberToObject(f, "data", s->frames[BC_KIND_DATA]);
    cJSON_AddNumberToObject(f, "ctrl", s->frames[BC_KIND_CTRL]);
    cJSON_AddNumberToObject(f, "other", s->frames[BC_KIND_OTHER]);
    cJSON_AddNumberToObject(o, "kept", s->kept);
    cJSON_AddNumberToObject(o, "bytes", s->bytes);
    cJSON_AddNumberToObject(o, "lost_radio", s->lost);
    cJSON_AddNumberToObject(o, "fps", fps);
    if (s->heap_kb) {
        cJSON_AddNumberToObject(o, "radio_heap_kb", s->heap_kb);
    }
    if (c->job == BC_JOB_WIFI_SEND) {
        cJSON_AddNumberToObject(o, "sent", s->sent);
        cJSON_AddNumberToObject(o, "unsent", s->unsent);
    }
    if (total) {
        cJSON_AddNumberToObject(o, "rssi", s->rssi);
    } else {
        cJSON_AddNullToObject(o, "rssi");
    }
    send_json(c, BC_T_EVENT, o);
}

static void send_usb(bc_ctl_t *c, const char *phase)
{
    char id[8];
    c->usb_phase = phase;
    c->usb_since = c->now;
    cJSON *o = event(c, "usb");
    cJSON_AddNumberToObject(o, "job", c->job_id);
    cJSON_AddStringToObject(o, "as", USB_NAME[c->usb.as]);
    cJSON_AddStringToObject(o, "port", c->usb.pins ? "pins" : "socket");
    snprintf(id, sizeof(id), "0x%04x", c->usb.vid);
    cJSON_AddStringToObject(o, "vid", id);
    snprintf(id, sizeof(id), "0x%04x", c->usb.pid);
    cJSON_AddStringToObject(o, "pid", id);
    cJSON_AddStringToObject(o, "phase", phase);
    const char *verdict = !strcmp(phase, "accepted") || !strcmp(phase, "typed") ? "allowed"
                        : !strcmp(phase, "refused") ? "blocked"
                        : !strcmp(phase, "no_host") ? "no_host" : NULL;
    if (verdict) {
        cJSON_AddStringToObject(o, "verdict", verdict);
    }
    cJSON_AddNumberToObject(o, "reads", c->usb_reads);
    send_json(c, BC_T_EVENT, o);
}

static void iq_send(bc_ctl_t *c);

// ---- jobs and the Lab ----

static void job_finish(bc_ctl_t *c, const char *result)
{
    if (is_radio(c->job) && c->stats.job == c->job_id) {
        send_progress(c); // final totals
    }
    cJSON *o = event(c, "job");
    cJSON_AddNumberToObject(o, "id", c->job_id);
    cJSON_AddStringToObject(o, "op", JOB_NAME[c->job]);
    cJSON_AddStringToObject(o, "result", result);
    cJSON_AddNumberToObject(o, "ran_ms", (double)(c->now - c->job_start));
    send_json(c, BC_T_EVENT, o);
    c->job = BC_JOB_NONE;
    c->status_due = true;
}

static void job_stop(bc_ctl_t *c, const char *result)
{
    if (!c->job || c->phase == BC_PHASE_STOPPING) {
        return;
    }
    c->result = result;
    c->phase = BC_PHASE_STOPPING;
    c->phase_since = c->now;
    c->status_due = true;
    if (c->job == BC_JOB_USB) {
        c->ops.usb_stop(c->ops.ctx);
        job_finish(c, result);
    } else if (is_rfid(c->job)) {
        c->ops.rfid_stop(c->ops.ctx);
    } else {
        c->ops.radio_stop(c->ops.ctx);
    }
}

static void lab_close(bc_ctl_t *c, const char *why)
{
    if (c->lab_open) {
        c->lab_open = false;
        c->status_due = true;
        job_stop(c, why);
    }
}

static uint32_t job_begin(bc_ctl_t *c, bc_job_kind_t kind)
{
    c->job = kind;
    c->phase = BC_PHASE_PREPARING;
    c->job_start = c->phase_since = c->last_stats = c->last_progress = c->fps_at = c->now;
    c->fps_frames = 0;
    memset(&c->stats, 0, sizeof(c->stats));
    c->seen_n = 0;
    c->notes = 0;
    c->noted++;
    c->iq_busy = c->iq_gap = false;
    c->iq_have = c->iq_seq = c->spectra = 0;
    c->usb_phase = NULL;
    c->status_due = true;
    return ++c->job_id;
}

// ---- commands ----

typedef struct {
    const char *err, *msg;
} err_t;
static const err_t OK = {0};
#define FAIL(code, text) ((err_t){code, text})

static bool get_int(const cJSON *o, const char *key, int lo, int hi, int fallback, int *out)
{
    const cJSON *v = cJSON_GetObjectItemCaseSensitive(o, key);
    if (!v) {
        *out = fallback;
        return fallback >= lo && fallback <= hi;
    }
    if (!cJSON_IsNumber(v) || v->valuedouble < lo || v->valuedouble > hi || v->valuedouble != floor(v->valuedouble)) {
        return false;
    }
    *out = (int)v->valuedouble;
    return true;
}

static int hexval(char ch)
{
    return ch >= '0' && ch <= '9' ? ch - '0' : ch >= 'a' && ch <= 'f' ? ch - 'a' + 10 : ch >= 'A' && ch <= 'F' ? ch - 'A' + 10 : -1;
}

// "0x1a62", exactly four digits.
static bool get_hex16(const cJSON *o, const char *key, int fallback, uint16_t *out)
{
    const cJSON *v = cJSON_GetObjectItemCaseSensitive(o, key);
    if (!v && fallback >= 0) {
        *out = (uint16_t)fallback;
        return true;
    }
    if (!cJSON_IsString(v) || strlen(v->valuestring) != 6 || strncmp(v->valuestring, "0x", 2)) {
        return false;
    }
    int n = 0;
    for (int i = 2; i < 6; i++) {
        int h = hexval(v->valuestring[i]);
        if (h < 0) {
            return false;
        }
        n = n << 4 | h;
    }
    *out = (uint16_t)n;
    return true;
}

static bool get_mac(const cJSON *o, const char *key, uint8_t out[6])
{
    const cJSON *v = cJSON_GetObjectItemCaseSensitive(o, key);
    if (!cJSON_IsString(v) || strlen(v->valuestring) != 17) {
        return false;
    }
    const char *s = v->valuestring;
    for (int i = 0; i < 6; i++) {
        int hi = hexval(s[i * 3]), lo = hexval(s[i * 3 + 1]);
        if (hi < 0 || lo < 0 || (i < 5 && s[i * 3 + 2] != ':')) {
            return false;
        }
        out[i] = (uint8_t)(hi << 4 | lo);
    }
    return true;
}

static bool get_text(const cJSON *o, const char *key, const char *fallback, char out[32])
{
    const cJSON *v = cJSON_GetObjectItemCaseSensitive(o, key);
    const char *s = fallback;
    if (v) {
        if (!cJSON_IsString(v)) {
            return false;
        }
        s = v->valuestring;
    }
    size_t n = strlen(s);
    if (n < 1 || n > 31) {
        return false;
    }
    for (size_t i = 0; i < n; i++) {
        if (s[i] < 0x20 || s[i] > 0x7e) {
            return false;
        }
    }
    memcpy(out, s, n + 1);
    return true;
}

static bool get_channels(const cJSON *o, int lo, int hi, uint32_t *mask)
{
    const cJSON *v = cJSON_GetObjectItemCaseSensitive(o, "channels"), *item = NULL;
    *mask = 0;
    if (!v) {
        for (int ch = lo; ch <= hi; ch++) {
            *mask |= 1u << ch;
        }
        return true;
    }
    if (!cJSON_IsArray(v)) {
        return false;
    }
    cJSON_ArrayForEach(item, v) {
        if (!cJSON_IsNumber(item) || item->valuedouble < lo || item->valuedouble > hi || item->valuedouble != floor(item->valuedouble)) {
            return false;
        }
        *mask |= 1u << (int)item->valuedouble;
    }
    return *mask != 0;
}

static err_t can_start(bc_ctl_t *c, bool radio)
{
    if (!c->lab_open) {
        return FAIL("lab_closed", "Open the Lab first");
    }
    if (c->job) {
        return FAIL("busy", "Another job is running");
    }
    if (radio && c->radio == BC_RADIO_OUTDATED) {
        return FAIL("radio_outdated", "Update the radio firmware first");
    }
    if (radio && c->radio != BC_RADIO_READY) {
        return FAIL("radio_offline", "The radio chip is not ready");
    }
    if (!radio && c->radio == BC_RADIO_UPDATING) {
        return FAIL("busy", "The radio firmware is updating");
    }
    return OK;
}

static bool get_bool(const cJSON *o, const char *key)
{
    return cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(o, key));
}

static bool get_num(const cJSON *o, const char *key, double lo, double hi, double *out)
{
    const cJSON *v = cJSON_GetObjectItemCaseSensitive(o, key);
    if (!cJSON_IsNumber(v) || !(v->valuedouble >= lo && v->valuedouble <= hi)) {
        return false;
    }
    *out = v->valuedouble;
    return true;
}

// Plain hex, two digits a byte. Returns the length, or -1.
static int hex_bytes(const cJSON *v, uint8_t *out, size_t cap)
{
    size_t n = cJSON_IsString(v) ? strlen(v->valuestring) : 1;
    if (n % 2 || n / 2 > cap) {
        return -1;
    }
    for (size_t i = 0; i < n; i += 2) {
        int hi = hexval(v->valuestring[i]), lo = hexval(v->valuestring[i + 1]);
        if (hi < 0 || lo < 0) {
            return -1;
        }
        out[i / 2] = (uint8_t)(hi << 4 | lo);
    }
    return (int)(n / 2);
}
static int get_hex(const cJSON *o, const char *key, uint8_t *out, size_t cap)
{
    return hex_bytes(cJSON_GetObjectItemCaseSensitive(o, key), out, cap);
}

static err_t get_hops(const cJSON *in, bc_radio_cfg_t *cfg, int lo, int hi, int dwell)
{
    int n;
    uint32_t mask;
    if (!get_channels(in, lo, hi, &mask)) {
        return FAIL("bad_request", lo == 1 ? "channels must list numbers from 1 to 13" : "channels must list numbers from 11 to 26");
    }
    if (!get_int(in, "dwell_ms", 100, 5000, dwell, &n)) {
        return FAIL("bad_request", "dwell_ms must be 100 to 5000");
    }
    cfg->channels = mask;
    cfg->dwell_ms = (uint16_t)n;
    return OK;
}

static err_t get_channel(const cJSON *in, bc_radio_cfg_t *cfg, int lo, int hi)
{
    int n;
    if (!get_int(in, "channel", lo, hi, 0, &n)) {
        return FAIL("bad_request", lo == 1 ? "channel must be 1 to 13" : "channel must be 11 to 26");
    }
    cfg->channels = 1u << n;
    return OK;
}

// One device or network, not a group address and not all zeros.
static bool get_one(const cJSON *in, const char *key, uint8_t out[6])
{
    return get_mac(in, key, out) && !(out[0] & 1) && memcmp(out, "\0\0\0\0\0", 6);
}

static err_t args_monitor(const cJSON *in, bc_radio_cfg_t *cfg)
{
    static const char *const KIND[] = {"mgmt", "data", "ctrl"};
    const cJSON *kinds = cJSON_GetObjectItemCaseSensitive(in, "kinds"), *k = NULL;
    err_t e = cJSON_HasObjectItem(in, "channel") ? get_channel(in, cfg, 1, 13) : get_hops(in, cfg, 1, 13, 500);
    if (e.err) {
        return e;
    }
    cfg->kinds = kinds ? 0 : 0x0f;
    cJSON_ArrayForEach(k, kinds) {
        int i = 0;
        while (i < 3 && !(cJSON_IsString(k) && !strcmp(k->valuestring, KIND[i]))) {
            i++;
        }
        if (i == 3) {
            return FAIL("bad_request", "kinds can list mgmt, data and ctrl");
        }
        cfg->kinds |= (uint8_t)(1 << i);
    }
    if (!cfg->kinds) {
        return FAIL("bad_request", "kinds can list mgmt, data and ctrl");
    }
    if (cJSON_HasObjectItem(in, "address") && !get_one(in, "address", cfg->target)) {
        return FAIL("bad_request", "address must name one device or network");
    }
    return OK;
}

static err_t args_send(const cJSON *in, bc_radio_cfg_t *cfg)
{
    int count, every;
    err_t e = get_channel(in, cfg, 1, 13);
    if (e.err) {
        return e;
    }
    if (!get_int(in, "count", 1, 1000, 1, &count) || !get_int(in, "every_ms", 20, 5000, 100, &every) || count * every > SEND_MAX_MS) {
        return FAIL("bad_request", "count must be 1 to 1000 and every_ms 20 to 5000, for a minute at most");
    }
    cfg->count = (uint16_t)count;
    cfg->every_ms = (uint16_t)every;
    bool named = cJSON_HasObjectItem(in, "target");
    if (named && !get_one(in, "target", cfg->target)) {
        return FAIL("bad_request", "target must name one device, like 02:00:00:aa:00:01");
    }
    const cJSON *kind = cJSON_GetObjectItemCaseSensitive(in, "kind");
    const char *k = cJSON_IsString(kind) ? kind->valuestring : "";
    char ssid[33] = "";
    const cJSON *name = cJSON_GetObjectItemCaseSensitive(in, "ssid");
    if (name && (!cJSON_IsString(name) || strlen(name->valuestring) > 32)) {
        return FAIL("bad_request", "ssid takes up to 32 bytes");
    }
    snprintf(ssid, sizeof(ssid), "%s", name ? name->valuestring : "");
    if (!strcmp(k, "probe")) {
        cfg->len = (uint16_t)bc_wifi_make_probe(cfg->data, named ? cfg->target : (const uint8_t *)"\xff\xff\xff\xff\xff\xff", ssid);
    } else if (!strcmp(k, "beacon")) {
        if (!ssid[0]) {
            return FAIL("bad_request", "A beacon needs an ssid");
        }
        cfg->len = (uint16_t)bc_wifi_make_beacon(cfg->data, ssid, (uint8_t)__builtin_ctz(cfg->channels));
    } else if (!strcmp(k, "raw")) {
        int n = get_hex(in, "frame", cfg->data, sizeof(cfg->data));
        if (n < 0) {
            return FAIL("bad_request", "frame must be 24 to 1400 bytes in hex, without the checksum");
        }
        cfg->len = (uint16_t)n;
    } else {
        return FAIL("bad_request", "kind must be probe, beacon or raw");
    }
    const char *no = bc_wifi_send_refused(cfg->data, cfg->len, cfg->target);
    return no ? FAIL("refused", no) : OK;
}

static err_t args_advertise(const cJSON *in, bc_radio_cfg_t *cfg)
{
    int every, n;
    uint8_t *d = cfg->data;
    if (!get_int(in, "every_ms", 100, 5000, 500, &every)) {
        return FAIL("bad_request", "every_ms must be 100 to 5000");
    }
    cfg->every_ms = (uint16_t)every;
    if (cJSON_HasObjectItem(in, "raw")) {
        n = get_hex(in, "raw", d, 31);
        if (n < 0) {
            return FAIL("bad_request", "raw must be up to 31 bytes in hex");
        }
    } else {
        n = 0;
        d[n++] = 2; d[n++] = 1; d[n++] = 6; // findable, no classic Bluetooth
        const cJSON *list = cJSON_GetObjectItemCaseSensitive(in, "services"), *s = NULL;
        cJSON_ArrayForEach(s, list) {
            uint8_t u[2];
            if (hex_bytes(s, u, 2) != 2 || n + 4 > 31) {
                return FAIL("bad_request", "services must list up to 7 short ids, like 180f");
            }
            d[n++] = 3; d[n++] = 3; d[n++] = u[1]; d[n++] = u[0];
        }
        uint8_t data[24];
        int k = cJSON_HasObjectItem(in, "data") ? get_hex(in, "data", data, sizeof(data)) : 0;
        uint16_t company = 0xffff; // the number set aside for tests
        if (k < 0 || !get_hex16(in, "company", 0xffff, &company)) {
            return FAIL("bad_request", "data takes up to 24 bytes in hex, company looks like 0xffff");
        }
        char name[32] = "";
        if (cJSON_HasObjectItem(in, "name") && !get_text(in, "name", "", name)) {
            return FAIL("bad_request", "name takes 1 to 31 plain characters");
        }
        size_t m = strlen(name);
        if (n + (k ? k + 4 : 0) + (m ? (int)m + 2 : 0) > 31) {
            return FAIL("bad_request", "Name, services and data don't fit in one broadcast of 31 bytes");
        }
        if (k) {
            d[n++] = (uint8_t)(k + 3); d[n++] = 0xff; d[n++] = (uint8_t)company; d[n++] = (uint8_t)(company >> 8);
            memcpy(d + n, data, (size_t)k);
            n += k;
        }
        if (m) {
            d[n++] = (uint8_t)(m + 1); d[n++] = 9;
            memcpy(d + n, name, m);
            n += (int)m;
        }
        if (!k && !m && n == 3) {
            return FAIL("bad_request", "Give a name, services, data or raw");
        }
    }
    cfg->len = (uint16_t)n;
    const char *no = bc_ble_send_refused(d, (size_t)n);
    return no ? FAIL("refused", no) : OK;
}

static err_t args_sdr(bc_ctl_t *c, const cJSON *in, bc_radio_cfg_t *cfg, bool spectrum)
{
    double hz, rate;
    int n, avg, every, count;
    if (!get_int(in, "source", 1, 1, 1, &n)) {
        return FAIL("bad_request", "source must be an id from hello's sdr list");
    }
    if (!get_num(in, "center_hz", C6_MIN_HZ, C6_MAX_HZ, &hz)) {
        return FAIL("bad_request", "center_hz must be 1950000000 to 2850000000");
    }
    cfg->center_khz = (uint32_t)round(hz / 1000);
    cfg->rate = 0;
    if (cJSON_HasObjectItem(in, "rate_hz")) {
        if (!get_num(in, "rate_hz", 1, 80000000, &rate)) {
            rate = 0;
        }
        while (cfg->rate < 3 && SDR_RATE[cfg->rate] != rate) {
            cfg->rate++;
        }
        if (cfg->rate == 3) {
            return FAIL("bad_request", "rate_hz must be 80000000, 40000000 or 16000000");
        }
    }
    if (!get_int(in, "gain", 0, 76, 0, &n)) {
        return FAIL("bad_request", "gain must be 0 for automatic, or 1 to 76");
    }
    cfg->gain = (uint8_t)n;
    if (spectrum) {
        if (!get_int(in, "bins", 64, BC_BINS_MAX, 512, &n) || n & (n - 1) || !get_int(in, "average", 1, 64, 4, &avg) || n * avg > BC_IQ_MAX) {
            return FAIL("bad_request", "bins must be a power of two from 64 to 2048, and bins times average at most 16380");
        }
        c->iq_bins = (uint16_t)n;
        cfg->samples = (uint16_t)(n * avg);
        if (!get_int(in, "every_ms", 50, 5000, 200, &every) || !get_int(in, "count", 0, 10000, 0, &count)) {
            return FAIL("bad_request", "every_ms must be 50 to 5000 and count 0 to 10000");
        }
    } else {
        c->iq_bins = 0;
        if (!get_int(in, "samples", 64, BC_IQ_MAX, 4096, &n) || !get_int(in, "every_ms", 50, 5000, 1000, &every)
                || !get_int(in, "count", 0, 1000, 1, &count)) {
            return FAIL("bad_request", "samples must be 64 to 16380, every_ms 50 to 5000 and count 0 to 1000");
        }
        cfg->samples = (uint16_t)n;
    }
    cfg->every_ms = (uint16_t)every;
    c->iq_left = (uint16_t)count; // counted here, as the phone gets them
    return OK;
}

static err_t cmd_radio_job(bc_ctl_t *c, const cJSON *in, bc_job_kind_t kind, cJSON *out)
{
    static const uint8_t MODE[BC_JOB_COUNT] = {
        [BC_JOB_WIFI_SURVEY] = BC_MODE_WIFI_SURVEY, [BC_JOB_WIFI_CAPTURE] = BC_MODE_WIFI_CAPTURE, [BC_JOB_ZB_SURVEY] = BC_MODE_ZB_SURVEY,
        [BC_JOB_ZB_CAPTURE] = BC_MODE_ZB_CAPTURE, [BC_JOB_WIFI_DEVICES] = BC_MODE_WIFI_DEVICES, [BC_JOB_WIFI_MONITOR] = BC_MODE_WIFI_MONITOR,
        [BC_JOB_WIFI_SEND] = BC_MODE_WIFI_SEND, [BC_JOB_BLE_SCAN] = BC_MODE_BLE_SCAN, [BC_JOB_BLE_READ] = BC_MODE_BLE_READ,
        [BC_JOB_BLE_ADVERTISE] = BC_MODE_BLE_ADVERTISE, [BC_JOB_SDR_SPECTRUM] = BC_MODE_SDR, [BC_JOB_SDR_CAPTURE] = BC_MODE_SDR,
    };
    err_t e = can_start(c, true);
    if (e.err) {
        return e;
    }
    bc_radio_cfg_t *cfg = &c->cfg;
    memset(cfg, 0, sizeof(*cfg));
    cfg->mode = MODE[kind];
    switch (kind) {
    case BC_JOB_WIFI_SURVEY: e = get_hops(in, cfg, 1, 13, 250); break;
    case BC_JOB_WIFI_DEVICES: e = get_hops(in, cfg, 1, 13, 500); break;
    case BC_JOB_ZB_SURVEY: e = get_hops(in, cfg, 11, 26, 500); break;
    case BC_JOB_WIFI_CAPTURE:
        e = get_channel(in, cfg, 1, 13);
        if (!e.err && !get_one(in, "bssid", cfg->target)) {
            e = FAIL("bad_request", "bssid must name one network, like 02:00:00:aa:00:01");
        }
        break;
    case BC_JOB_ZB_CAPTURE: {
        uint16_t pan = 0;
        e = get_channel(in, cfg, 11, 26);
        if (!e.err && (!get_hex16(in, "pan", -1, &pan) || pan == 0xffff)) {
            e = FAIL("bad_request", "pan must name one network, like 0x1a62");
        }
        cfg->pan = pan;
        break;
    }
    case BC_JOB_WIFI_MONITOR: e = args_monitor(in, cfg); break;
    case BC_JOB_WIFI_SEND: e = args_send(in, cfg); break;
    case BC_JOB_BLE_SCAN: cfg->active = get_bool(in, "active"); break;
    case BC_JOB_BLE_READ: {
        const cJSON *t = cJSON_GetObjectItemCaseSensitive(in, "addr_type");
        cfg->addr_type = cJSON_IsString(t) && !strcmp(t->valuestring, "random");
        if (!get_mac(in, "address", cfg->target) || (!cfg->addr_type && !(cJSON_IsString(t) && !strcmp(t->valuestring, "public")))) {
            e = FAIL("bad_request", "address and addr_type (public or random) must name one device");
        }
        break;
    }
    case BC_JOB_BLE_ADVERTISE: e = args_advertise(in, cfg); break;
    case BC_JOB_SDR_SPECTRUM: e = args_sdr(c, in, cfg, true); break;
    case BC_JOB_SDR_CAPTURE: e = args_sdr(c, in, cfg, false); break;
    default: e = FAIL("unknown_op", "This firmware does not know that command"); break;
    }
    if (e.err) {
        return e;
    }
    cfg->job = job_begin(c, kind);
    if (!c->ops.radio_start(c->ops.ctx, cfg)) {
        c->job = BC_JOB_NONE;
        return FAIL("failed", "The radio chip did not take the job");
    }
    cJSON_AddNumberToObject(out, "job", c->job_id);
    return OK;
}

static err_t cmd_rfid_job(bc_ctl_t *c, const cJSON *in, bc_job_kind_t kind, cJSON *out)
{
    err_t e = can_start(c, false);
    if (e.err) {
        return e;
    }
    bc_rfid_cfg_t *cfg = &c->rfid;
    memset(cfg, 0, sizeof(*cfg));
    cfg->what = kind == BC_JOB_RFID_SCAN ? BC_RFID_SCAN : kind == BC_JOB_RFID_READ ? BC_RFID_READ : BC_RFID_WRITE;
    if (cJSON_HasObjectItem(in, "uid")) {
        int n = get_hex(in, "uid", cfg->uid, sizeof(cfg->uid));
        if (n != 4 && n != 7 && n != 10) {
            return FAIL("bad_request", "uid must be 4, 7 or 10 bytes in hex");
        }
        cfg->uid_len = (uint8_t)n;
    }
    const cJSON *list = cJSON_GetObjectItemCaseSensitive(in, "keys"), *v = NULL;
    cJSON_ArrayForEach(v, list) {
        if (cfg->nkeys == BC_RFID_KEYS || hex_bytes(v, cfg->keys[cfg->nkeys], 6) != 6) {
            return FAIL("bad_request", "keys can list up to 16 keys of 6 bytes in hex");
        }
        cfg->nkeys++;
    }
    if (kind == BC_JOB_RFID_WRITE) {
        const cJSON *t = cJSON_GetObjectItemCaseSensitive(in, "key_type");
        cfg->key_b = cJSON_IsString(t) && !strcmp(t->valuestring, "b");
        cfg->trailers = get_bool(in, "trailers");
        if (!cfg->uid_len) {
            return FAIL("bad_request", "Writing needs the tag's uid");
        }
        if (cJSON_HasObjectItem(in, "key")) {
            if (get_hex(in, "key", cfg->keys[0], 6) != 6) {
                return FAIL("bad_request", "key must be 6 bytes in hex");
            }
        } else {
            memset(cfg->keys[0], 0xff, 6);
        }
        cfg->nkeys = 1;
        const cJSON *blocks = cJSON_GetObjectItemCaseSensitive(in, "blocks");
        cJSON_ArrayForEach(v, blocks) {
            int b, n = get_hex(v, "data", cfg->write[cfg->nwrite % BC_RFID_WRITES].data, 16);
            if (cfg->nwrite == BC_RFID_WRITES || !get_int(v, "block", 1, 255, 0, &b) || (n != 16 && n != 4)) {
                return FAIL("bad_request", "blocks can list up to 16 blocks, each with block and 16 (or 4) bytes of data in hex");
            }
            cfg->write[cfg->nwrite].len = (uint8_t)n;
            cfg->write[cfg->nwrite++].block = (uint8_t)b;
        }
        if (!cfg->nwrite) {
            return FAIL("bad_request", "blocks must list what to write");
        }
    }
    cfg->job = job_begin(c, kind);
    if (!c->ops.rfid_start(c->ops.ctx, cfg)) {
        c->job = BC_JOB_NONE;
        return FAIL("failed", "The RFID reader did not start");
    }
    c->phase = BC_PHASE_RUNNING;
    cJSON_AddNumberToObject(out, "job", c->job_id);
    return OK;
}

static err_t cmd_usb_test(bc_ctl_t *c, const cJSON *in, cJSON *out)
{
    static const char *const PRODUCT[] = {"Backchatter test keyboard", "Backchatter test drive", "Backchatter test serial"};
    err_t e = can_start(c, false);
    if (e.err) {
        return e;
    }
    const cJSON *as = cJSON_GetObjectItemCaseSensitive(in, "as");
    bc_usb_cfg_t cfg = {0};
    int i = 0;
    while (i < 3 && !(cJSON_IsString(as) && !strcmp(as->valuestring, USB_NAME[i]))) {
        i++;
    }
    if (i == 3) {
        return FAIL("bad_request", "as must be keyboard, storage or serial");
    }
    cfg.as = (bc_usb_as_t)i;
    const cJSON *port = cJSON_GetObjectItemCaseSensitive(in, "port");
    cfg.pins = cJSON_IsString(port) && !strcmp(port->valuestring, "pins");
    if (port && !cfg.pins && !(cJSON_IsString(port) && !strcmp(port->valuestring, "socket"))) {
        return FAIL("bad_request", "port must be socket or pins");
    }
    if (!get_hex16(in, "vid", 0x303a, &cfg.vid) || !get_hex16(in, "pid", 0x4001 + i, &cfg.pid)) {
        return FAIL("bad_request", "vid and pid must look like 0x1234");
    }
    if (!get_text(in, "maker", "Backchatter", cfg.maker) || !get_text(in, "product", PRODUCT[i], cfg.product)
            || !get_text(in, "serial", "BC000001", cfg.serial)) {
        return FAIL("bad_request", "maker, product and serial take 1 to 31 plain characters");
    }
    c->usb = cfg;
    c->usb_reads = 0;
    c->usb_mounted = false;
    job_begin(c, BC_JOB_USB);
    if (!c->ops.usb_start(c->ops.ctx, &cfg)) {
        c->job = BC_JOB_NONE;
        return FAIL("failed", "The USB test port did not start");
    }
    c->phase = BC_PHASE_RUNNING;
    cJSON_AddNumberToObject(out, "job", c->job_id);
    return OK;
}

static err_t cmd_lab_open(bc_ctl_t *c, const cJSON *in)
{
    int s;
    if (c->lab_open) {
        return FAIL("lab_open", "The Lab is already open and cannot be extended");
    }
    if (!get_int(in, "seconds", 1, BC_LAB_MAX_S, 0, &s)) {
        return FAIL("bad_request", "seconds must be 1 to 900");
    }
    c->lab_open = true;
    c->lab_until = c->now + (uint64_t)s * 1000;
    return OK;
}

static err_t run_command(bc_ctl_t *c, const char *op, const cJSON *in, cJSON *out, uint32_t *new_baud)
{
    for (int k = 1; k < BC_JOB_COUNT; k++) {
        if (k != BC_JOB_USB && !strcmp(op, JOB_NAME[k])) {
            return is_rfid((bc_job_kind_t)k) ? cmd_rfid_job(c, in, (bc_job_kind_t)k, out) : cmd_radio_job(c, in, (bc_job_kind_t)k, out);
        }
    }
    if (!strcmp(op, "ping")) {
        return OK;
    }
    if (!strcmp(op, "hello")) {
        add_hello(c, out);
        return OK;
    }
    if (!strcmp(op, "status")) {
        c->status_due = true;
        return OK;
    }
    if (!strcmp(op, "lab.open")) {
        err_t e = cmd_lab_open(c, in);
        c->status_due = !e.err || c->status_due;
        return e;
    }
    if (!strcmp(op, "lab.close")) {
        lab_close(c, "lab_closed");
        return OK;
    }
    if (!strcmp(op, "job.stop")) {
        if (!c->job) {
            return FAIL("no_job", "Nothing is running");
        }
        job_stop(c, "stopped");
        return OK;
    }
    if (!strcmp(op, "usb.test")) {
        return cmd_usb_test(c, in, out);
    }
    if (!strcmp(op, "usb.type")) {
        if (!c->lab_open) {
            return FAIL("lab_closed", "Open the Lab first");
        }
        if (c->job != BC_JOB_USB || c->usb.as != BC_USB_KEYBOARD || !c->usb_mounted) {
            return FAIL("not_ready", "Needs a keyboard test that the computer accepted");
        }
        return c->ops.usb_type(c->ops.ctx) ? OK : FAIL("not_ready", "The last line is still being typed");
    }
    if (!strcmp(op, "display.chip")) {
        const cJSON *v = cJSON_GetObjectItemCaseSensitive(in, "chip");
        bool sh = cJSON_IsString(v) && !strcmp(v->valuestring, "sh1106");
        if (!sh && !(cJSON_IsString(v) && !strcmp(v->valuestring, "ssd1306"))) {
            return FAIL("bad_request", "chip must be ssd1306 or sh1106");
        }
        return c->ops.display_chip(c->ops.ctx, sh) ? OK : FAIL("failed", "The setting could not be stored");
    }
    if (!strcmp(op, "link.baud")) {
        static const int RATES[] = {921600, 1500000, 2000000, 3000000};
        int n;
        if (get_int(in, "baud", 1, 3000000, 0, &n)) {
            for (int i = 0; i < 4; i++) {
                if (RATES[i] == n) {
                    *new_baud = (uint32_t)n;
                    return OK;
                }
            }
        }
        return FAIL("bad_request", "baud must be 921600, 1500000, 2000000 or 3000000");
    }
    if (!strcmp(op, "radio.update")) {
        if (c->job || c->radio == BC_RADIO_UPDATING) {
            return FAIL("busy", "Stop the running job first");
        }
        if (c->radio == BC_RADIO_STARTING || c->radio == BC_RADIO_OFFLINE) {
            return FAIL("radio_offline", c->radio == BC_RADIO_STARTING ? "The radio chip is still starting, try again in 15 seconds"
                                                                       : "The radio chip is not answering");
        }
        if (!c->ops.radio_update(c->ops.ctx)) {
            return FAIL("failed", "No radio firmware is stored on the board");
        }
        bc_ctl_radio_state(c, BC_RADIO_UPDATING, c->radio_fw);
        return OK;
    }
    return FAIL("unknown_op", "This firmware does not know that command");
}

static bool shallow(const char *s)
{
    int depth = 0;
    bool quoted = false;
    for (; *s; s++) {
        if (quoted) {
            if (*s == '\\' && s[1]) {
                s++;
            } else if (*s == '"') {
                quoted = false;
            }
        } else if (*s == '"') {
            quoted = true;
        } else if (*s == '{' || *s == '[') {
            if (++depth > CMD_DEPTH) {
                return false;
            }
        } else if (*s == '}' || *s == ']') {
            depth--;
        }
    }
    return true;
}

static void on_command(bc_ctl_t *c, const uint8_t *payload, size_t len)
{
    char *text = c->cmd;
    cJSON *in = NULL;
    if (len <= BC_CMD_MAX) {
        memcpy(text, payload, len);
        text[len] = 0;
        // The depth check keeps the parser's recursion off a small stack.
        in = shallow(text) ? cJSON_Parse(text) : NULL;
    }
    int id = 0;
    bool has_id = get_int(in, "id", 1, 2147483647, 0, &id);
    const cJSON *op = cJSON_GetObjectItemCaseSensitive(in, "op");
    cJSON *out = cJSON_CreateObject();
    cJSON_AddNumberToObject(out, "id", id);
    cJSON *ok = cJSON_AddTrueToObject(out, "ok");
    uint32_t new_baud = 0;
    err_t e;
    if (!cJSON_IsObject(in)) {
        e = FAIL("bad_json", "The command is not a JSON object");
    } else if (!has_id || !cJSON_IsString(op)) {
        e = FAIL("bad_request", "A command needs id and op");
    } else {
        c->last_cmd = c->now;
        if (c->baud_confirm_by) {
            c->baud_confirm_by = 0;
            c->status_due = true;
        }
        e = run_command(c, op->valuestring, in, out, &new_baud);
    }
    if (e.err) {
        cJSON_SetBoolValue(ok, 0);
        cJSON_AddStringToObject(out, "err", e.err);
        cJSON_AddStringToObject(out, "msg", e.msg);
    }
    send_json(c, BC_T_REPLY, out);
    cJSON_Delete(in);
    if (new_baud && new_baud != c->baud) {
        c->ops.set_baud(c->ops.ctx, new_baud);
        c->baud = new_baud;
        c->baud_confirm_by = c->now + BAUD_CONFIRM_MS;
    }
    if (!e.err && c->job == BC_JOB_USB && !c->usb_phase) {
        send_usb(c, "waiting");
    }
}

// ---- entry points ----

void bc_ctl_init(bc_ctl_t *c, const bc_ops_t *ops, uint64_t now_ms)
{
    memset(c, 0, sizeof(*c));
    c->ops = *ops;
    c->now = c->last_cmd = now_ms;
    c->baud = BC_BAUD_DEFAULT;
    bc_decoder_init(&c->dec);
    cJSON *o = event(c, "hello");
    add_hello(c, o);
    send_json(c, BC_T_EVENT, o);
    c->status_due = true;
}

void bc_ctl_rx(bc_ctl_t *c, const uint8_t *bytes, size_t len)
{
    bc_frame_t f;
    while (len--) {
        if (bc_decoder_push(&c->dec, *bytes++, &f) && f.type == BC_T_CMD) {
            on_command(c, f.payload, f.len);
        }
    }
}

void bc_ctl_tick(bc_ctl_t *c, uint64_t now_ms)
{
    c->now = now_ms;
    if (c->lab_open && c->now >= c->lab_until) {
        lab_close(c, "lab_expired");
    }
    if (c->now - c->last_cmd >= BC_SILENCE_MS) {
        lab_close(c, "phone_gone");
    }
    bool unconfirmed = c->baud_confirm_by && c->now >= c->baud_confirm_by;
    if (c->baud != BC_BAUD_DEFAULT && (unconfirmed || c->now - c->last_cmd >= BC_SILENCE_MS)) {
        c->ops.set_baud(c->ops.ctx, BC_BAUD_DEFAULT);
        c->baud = BC_BAUD_DEFAULT;
        c->baud_confirm_by = 0;
        c->status_due = true;
    } else if (unconfirmed) {
        c->baud_confirm_by = 0;
    }
    if (c->job == BC_JOB_USB) {
        uint64_t waited = c->now - c->usb_since;
        if (c->usb_phase && !strcmp(c->usb_phase, "waiting") && waited >= USB_NO_HOST_MS) {
            send_usb(c, "no_host");
        } else if (c->usb_phase && !strcmp(c->usb_phase, "reading") && waited >= USB_REFUSED_MS) {
            send_usb(c, "refused");
        }
    } else if (c->job && c->phase == BC_PHASE_STOPPING) {
        if (c->now - c->phase_since >= STOP_TIMEOUT_MS) {
            // The chip may still be at it, so do not trust it with more work.
            const char *result = c->result;
            if (is_rfid(c->job)) {
                c->rfid_chip = 0;
                job_finish(c, result);
                return;
            }
            bc_ctl_radio_state(c, BC_RADIO_OFFLINE, c->radio_fw);
            if (c->job) {
                job_finish(c, result);
            }
        }
    } else if (is_radio(c->job) && c->now - c->last_stats >= STATS_TIMEOUT_MS) {
        job_stop(c, "failed");
    } else if (is_radio(c->job) && c->phase == BC_PHASE_RUNNING && c->now - c->last_progress >= 500) {
        send_progress(c);
    }
    iq_send(c);
    if (c->status_due || c->now - c->last_status >= 1000) {
        send_status(c);
    }
}

void bc_ctl_log(bc_ctl_t *c, const char *text, size_t len)
{
    send_frame(c, BC_T_LOG, text, len > 512 ? 512 : len);
}

void bc_ctl_radio_state(bc_ctl_t *c, bc_radio_state_t state, const char *fw)
{
    c->radio = state;
    if (fw && fw != c->radio_fw) {
        snprintf(c->radio_fw, sizeof(c->radio_fw), "%s", fw);
    }
    c->status_due = true;
    if (state != BC_RADIO_READY && is_radio(c->job)) {
        job_finish(c, c->phase == BC_PHASE_STOPPING ? c->result : "failed");
    }
}

// Returns the entry's index when it is worth reporting now, or -1.
static int seen_due(bc_ctl_t *c, const uint8_t key[8], int8_t rssi, bool always)
{
    size_t i = 0;
    while (i < c->seen_n && memcmp(c->seen[i].key, key, 8)) {
        i++;
    }
    if (i == c->seen_n) {
        if (c->seen_n == BC_SEEN_MAX) { // replace the one heard longest ago
            i = 0;
            for (size_t j = 1; j < BC_SEEN_MAX; j++) {
                i = c->seen[j].sent < c->seen[i].sent ? j : i;
            }
        } else {
            c->seen_n++;
        }
        memcpy(c->seen[i].key, key, 8);
        c->seen[i].frames = 1;
    } else {
        c->seen[i].frames++;
        int diff = rssi - c->seen[i].rssi;
        if (c->now - c->seen[i].sent < 1000 || (!always && diff > -3 && diff < 3)) {
            return -1;
        }
    }
    c->seen[i].rssi = rssi;
    c->seen[i].sent = c->now;
    return (int)i;
}

static void put_mac(char out[18], const uint8_t *m)
{
    snprintf(out, 18, "%02x:%02x:%02x:%02x:%02x:%02x", m[0], m[1], m[2], m[3], m[4], m[5]);
}
static void put_ssid(char *out, const uint8_t *s, size_t n)
{
    for (size_t i = 0; i < n; i++) {
        out[i] = s[i] >= 0x20 && s[i] < 0x7f ? (char)s[i] : '?';
    }
    out[n] = 0;
}
static void put_hex(char *out, const uint8_t *d, size_t n)
{
    static const char DIGIT[] = "0123456789abcdef";
    for (size_t i = 0; i < n; i++) {
        out[i * 2] = DIGIT[d[i] >> 4];
        out[i * 2 + 1] = DIGIT[d[i] & 15];
    }
    out[n * 2] = 0;
}

static void note(bc_ctl_t *c, const uint8_t key[8], const char *text, int8_t rssi)
{
    size_t i = 0;
    while (i < c->notes && memcmp(c->note[i].key, key, 8)) {
        i++;
    }
    if (i == BC_NOTES) {
        return;
    }
    c->notes += i == c->notes;
    memcpy(c->note[i].key, key, 8);
    snprintf(c->note[i].text, sizeof(c->note[i].text), "%s", text);
    c->note[i].rssi = rssi;
    c->noted++;
}

static void report_ap(bc_ctl_t *c, const bc_rec_t *r, const uint8_t *f)
{
    bc_ap_t ap;
    if (!bc_wifi_parse_ap(f, r->len, &ap)) {
        return;
    }
    uint8_t key[8] = {0};
    memcpy(key, ap.bssid, 6);
    if (seen_due(c, key, r->rssi, false) < 0) {
        return;
    }
    char mac[18], ssid[33], hex[65];
    put_mac(mac, ap.bssid);
    put_ssid(ssid, ap.ssid, ap.ssid_len);
    put_hex(hex, ap.ssid, ap.ssid_len);
    note(c, key, ap.ssid_len ? ssid : mac, r->rssi);
    cJSON *o = event(c, "wifi.ap");
    cJSON_AddNumberToObject(o, "job", c->job_id);
    cJSON_AddStringToObject(o, "bssid", mac);
    cJSON_AddStringToObject(o, "ssid", ssid);
    cJSON_AddStringToObject(o, "ssid_hex", hex);
    cJSON_AddNumberToObject(o, "channel", ap.channel ? ap.channel : r->channel);
    cJSON_AddNumberToObject(o, "rssi", r->rssi);
    cJSON_AddStringToObject(o, "security", ap.security);
    cJSON_AddBoolToObject(o, "hidden", ap.hidden);
    cJSON_AddBoolToObject(o, "tkip", (ap.ciphers | ap.group) & BC_CIPHER_TKIP);
    if (ap.rsn) {
        cJSON_AddStringToObject(o, "pmf", ap.pmf == 2 ? "required" : ap.pmf ? "optional" : "none");
    } else {
        cJSON_AddNullToObject(o, "pmf");
    }
    cJSON_AddBoolToObject(o, "wps", ap.wps);
    if (ap.wps) {
        cJSON_AddBoolToObject(o, "wps_locked", ap.wps_locked);
    }
    send_json(c, BC_T_EVENT, o);
}

static void report_pans(bc_ctl_t *c, const bc_rec_t *r, const uint8_t *f)
{
    uint16_t pans[2];
    int n = bc_zb_pans(f, r->len, pans);
    for (int i = 0; i < n; i++) {
        if (i == 1 && pans[1] == pans[0]) {
            break;
        }
        uint8_t key[8] = {(uint8_t)pans[i], (uint8_t)(pans[i] >> 8), r->channel};
        int at = seen_due(c, key, r->rssi, true);
        if (at < 0) {
            continue;
        }
        char pan[8];
        snprintf(pan, sizeof(pan), "0x%04x", pans[i]);
        note(c, key, pan, r->rssi);
        cJSON *o = event(c, "zigbee.pan");
        cJSON_AddNumberToObject(o, "job", c->job_id);
        cJSON_AddStringToObject(o, "pan", pan);
        cJSON_AddNumberToObject(o, "channel", r->channel);
        cJSON_AddNumberToObject(o, "rssi", r->rssi);
        cJSON_AddNumberToObject(o, "frames", c->seen[at].frames);
        send_json(c, BC_T_EVENT, o);
    }
}

static void report_device(bc_ctl_t *c, const bc_rec_t *r, const uint8_t *f)
{
    bc_sta_t d;
    if (!bc_wifi_parse_device(f, r->len, &d)) {
        return;
    }
    // A name it asks for is news of its own.
    uint8_t key[8] = {0, 0, 0, 0, 0, 0, 1, d.ssid_len ? (uint8_t)bc_crc32(0, d.ssid, d.ssid_len) : 0};
    memcpy(key, d.mac, 6);
    int at = seen_due(c, key, d.heard ? r->rssi : 0, d.heard);
    if (at < 0) {
        return;
    }
    char mac[18], bssid[18], ssid[33];
    put_mac(mac, d.mac);
    put_mac(bssid, d.bssid);
    put_ssid(ssid, d.ssid, d.ssid_len);
    key[7] = 0;
    note(c, key, mac, d.heard ? r->rssi : 0);
    cJSON *o = event(c, "wifi.device");
    cJSON_AddNumberToObject(o, "job", c->job_id);
    cJSON_AddStringToObject(o, "address", mac);
    cJSON_AddItemToObject(o, "bssid", d.joined ? cJSON_CreateString(bssid) : cJSON_CreateNull());
    cJSON_AddNumberToObject(o, "channel", r->channel);
    cJSON_AddItemToObject(o, "rssi", d.heard ? cJSON_CreateNumber(r->rssi) : cJSON_CreateNull());
    cJSON_AddBoolToObject(o, "random", d.mac[0] & 2);
    cJSON_AddItemToObject(o, "asks_for", d.ssid_len ? cJSON_CreateString(ssid) : cJSON_CreateNull());
    cJSON_AddNumberToObject(o, "frames", c->seen[at].frames);
    send_json(c, BC_T_EVENT, o);
}

static void put_uuid(char out[37], const uint8_t *u, int n)
{
    put_hex(out, u, (size_t)n);
    if (n == 16) {
        char h[33];
        memcpy(h, out, 33);
        snprintf(out, 37, "%.8s-%.4s-%.4s-%.4s-%.12s", h, h + 8, h + 12, h + 16, h + 20);
    }
}

static void report_ble(bc_ctl_t *c, const bc_rec_t *r, const uint8_t *f)
{
    bc_ble_adv_t a;
    bc_ble_info_t info;
    if (r->len < sizeof(a) || r->len > sizeof(a) + 255) {
        return;
    }
    memcpy(&a, f, sizeof(a));
    const uint8_t *d = f + sizeof(a);
    size_t n = r->len - sizeof(a);
    uint8_t key[8] = {0, 0, 0, 0, 0, 0, 2, a.type == 4};
    memcpy(key, a.addr, 6);
    int at = seen_due(c, key, r->rssi, false);
    if (at < 0) {
        return;
    }
    bc_ble_parse(d, n, &info);
    char addr[18], hex[511], text[37];
    put_mac(addr, a.addr);
    put_hex(hex, d, n);
    key[7] = 0;
    if (info.has_name || a.type != 4) {
        bool named = false; // keep a name once it is known
        for (size_t i = 0; i < c->notes; i++) {
            named = named || (!memcmp(c->note[i].key, key, 8) && !info.has_name && strcmp(c->note[i].text, addr));
        }
        if (!named) {
            note(c, key, info.has_name ? info.name : addr, r->rssi);
        }
    }
    cJSON *o = event(c, "ble.device");
    cJSON_AddNumberToObject(o, "job", c->job_id);
    cJSON_AddStringToObject(o, "address", addr);
    cJSON_AddStringToObject(o, "addr_type", a.addr_type ? "random" : "public");
    cJSON_AddNumberToObject(o, "rssi", r->rssi);
    cJSON_AddBoolToObject(o, "connectable", a.type <= 1);
    cJSON_AddBoolToObject(o, "response", a.type == 4);
    cJSON_AddItemToObject(o, "name", info.has_name ? cJSON_CreateString(info.name) : cJSON_CreateNull());
    if (info.has_company) {
        snprintf(text, sizeof(text), "0x%04x", info.company);
    }
    cJSON_AddItemToObject(o, "company", info.has_company ? cJSON_CreateString(text) : cJSON_CreateNull());
    cJSON *list = cJSON_AddArrayToObject(o, "services");
    for (int i = 0; i < info.services; i++) {
        put_uuid(text, info.service[i].uuid, info.service[i].len);
        cJSON_AddItemToArray(list, cJSON_CreateString(text));
    }
    cJSON_AddItemToObject(o, "tx_power", info.has_tx ? cJSON_CreateNumber(info.tx) : cJSON_CreateNull());
    cJSON_AddStringToObject(o, "data", hex);
    cJSON_AddNumberToObject(o, "frames", c->seen[at].frames);
    send_json(c, BC_T_EVENT, o);
}

static void report_gatt(bc_ctl_t *c, const bc_rec_t *r, const uint8_t *f)
{
    static const char *const WHAT[] = {"connected", "service", "characteristic", "value", "refused", "disconnected"};
    static const char *const PROP[] = {"broadcast", "read", "write_no_answer", "write", "notify", "indicate", "signed_write", "extended"};
    bc_gatt_t g;
    char text[1025];
    if (r->len < sizeof(g) || r->len > sizeof(g) + 512) {
        return;
    }
    memcpy(&g, f, sizeof(g));
    if (g.what > BC_GATT_LOST || (g.uuid_len && g.uuid_len != 2 && g.uuid_len != 4 && g.uuid_len != 16)) {
        return;
    }
    cJSON *o = event(c, "ble.gatt");
    cJSON_AddNumberToObject(o, "job", c->job_id);
    cJSON_AddStringToObject(o, "what", WHAT[g.what]);
    if (g.what != BC_GATT_CONNECTED && g.what != BC_GATT_LOST) {
        cJSON_AddNumberToObject(o, "handle", g.handle);
    }
    if (g.uuid_len) {
        put_uuid(text, g.uuid, g.uuid_len);
        cJSON_AddStringToObject(o, "uuid", text);
        uint8_t key[8] = {(uint8_t)g.handle, (uint8_t)(g.handle >> 8), g.what};
        note(c, key, text, 0);
    }
    if (g.what == BC_GATT_CHARACTERISTIC) {
        cJSON *props = cJSON_AddArrayToObject(o, "can");
        for (int i = 0; i < 8; i++) {
            if (g.props & 1 << i) {
                cJSON_AddItemToArray(props, cJSON_CreateString(PROP[i]));
            }
        }
    }
    if (g.what == BC_GATT_VALUE) {
        put_hex(text, f + sizeof(g), r->len - sizeof(g));
        cJSON_AddStringToObject(o, "data", text);
    }
    send_json(c, BC_T_EVENT, o);
}

// ---- samples ----

static void iq_head(bc_ctl_t *c, bc_sdr_head_t *h, uint8_t format, uint32_t total, uint32_t offset, uint32_t count)
{
    *h = (bc_sdr_head_t){
        .source = 1, .format = format, .flags = c->iq_gap ? BC_SDR_GAP : 0, .seq = c->iq_seq, .t_us = c->iq_t,
        .center_hz = (uint64_t)c->cfg.center_khz * 1000, .rate_hz = SDR_RATE[c->cfg.rate], .total = total, .offset = offset, .count = count,
    };
}

// Sends as much of the snapshot as the link has room for. The rest waits.
static void iq_send(bc_ctl_t *c)
{
    enum { EACH = 1000 };
    static uint8_t buf[sizeof(bc_sdr_head_t) + (EACH * sizeof(bc_iq16_t) > BC_BINS_MAX ? EACH * sizeof(bc_iq16_t) : BC_BINS_MAX)];
    bc_sdr_head_t h;
    if (!c->iq_busy || c->phase == BC_PHASE_STOPPING) {
        return;
    }
    if (c->iq_bins) {
        bool clipped = bc_spectrum(c->iq, c->iq_total, c->iq_bins, 512, c->spectrum);
        iq_head(c, &h, BC_SDR_SPECTRUM, c->iq_bins, 0, c->iq_bins);
        h.flags |= clipped ? BC_SDR_CLIPPED : 0;
        memcpy(buf, &h, sizeof(h));
        memcpy(buf + sizeof(h), c->spectrum, c->iq_bins);
        c->lost += !send_frame(c, BC_T_SAMPLES, buf, sizeof(h) + c->iq_bins);
        c->spectra++;
    } else {
        while (c->iq_sent < c->iq_total) {
            uint32_t n = c->iq_total - c->iq_sent < EACH ? c->iq_total - c->iq_sent : EACH;
            iq_head(c, &h, BC_SDR_IQ16, c->iq_total, c->iq_sent, n);
            memcpy(buf, &h, sizeof(h));
            memcpy(buf + sizeof(h), c->iq + c->iq_sent, n * sizeof(bc_iq16_t));
            if (!send_frame(c, BC_T_SAMPLES, buf, sizeof(h) + n * sizeof(bc_iq16_t))) {
                return;
            }
            c->iq_sent += n;
        }
    }
    c->iq_busy = c->iq_gap = false;
    if (c->iq_left && !--c->iq_left) {
        job_stop(c, "done");
    }
}

void bc_ctl_radio_iq(bc_ctl_t *c, const uint8_t *data, size_t len)
{
    bc_iq_t h;
    if (len < sizeof(h) || (c->job != BC_JOB_SDR_SPECTRUM && c->job != BC_JOB_SDR_CAPTURE)) {
        return;
    }
    memcpy(&h, data, sizeof(h));
    if (h.job != c->job_id || h.total > BC_IQ_MAX || h.offset + h.count > h.total || len != sizeof(h) + h.count * 4u) {
        return;
    }
    if (c->iq_busy) {
        c->iq_gap = true; // the phone is still getting the last one
        return;
    }
    if (h.offset == 0) {
        c->iq_gap = c->iq_gap || (c->iq_seq && h.seq != c->iq_seq + 1);
        c->iq_seq = h.seq;
        c->iq_total = h.total;
        c->iq_t = h.t_us;
        c->iq_have = 0;
    }
    if (h.seq != c->iq_seq || h.offset != c->iq_have || h.total != c->iq_total) {
        return;
    }
    for (size_t i = 0; i < h.count; i++) {
        uint32_t w;
        memcpy(&w, data + sizeof(h) + i * 4, 4);
        c->iq[h.offset + i].i = (int16_t)((int32_t)(w << 22) >> 22);
        c->iq[h.offset + i].q = (int16_t)((int32_t)(w << 12) >> 22);
    }
    c->iq_have += h.count;
    if (c->iq_have == c->iq_total) {
        c->iq_have = UINT32_MAX; // a repeated last part must not count twice
        c->iq_sent = 0;
        c->iq_busy = true;
    }
}

// ---- RFID and parts ----

void bc_ctl_rfid(bc_ctl_t *c, const bc_rfid_ev_t *ev)
{
    if (!is_rfid(c->job) || ev->job != c->job_id) {
        return;
    }
    if (ev->kind == BC_RFID_END) {
        bool missing = !strcmp(ev->result, "no_reader");
        if (missing && c->rfid_chip) {
            c->rfid_chip = 0;
        }
        job_finish(c, c->phase == BC_PHASE_STOPPING ? c->result : ev->result);
        return;
    }
    if (c->phase == BC_PHASE_STOPPING) {
        return;
    }
    char text[33];
    cJSON *o;
    if (ev->kind == BC_RFID_TAG || ev->kind == BC_RFID_GONE) {
        put_hex(text, ev->tag.uid, ev->tag.uid_len);
        uint8_t key[8] = {0};
        memcpy(key, ev->tag.uid, ev->tag.uid_len < 8 ? ev->tag.uid_len : 8);
        note(c, key, text, 0);
        o = event(c, "rfid.tag");
        cJSON_AddNumberToObject(o, "job", c->job_id);
        cJSON_AddBoolToObject(o, "here", ev->kind == BC_RFID_TAG);
        cJSON_AddStringToObject(o, "uid", text);
        cJSON_AddStringToObject(o, "type", bc_tag_name(ev->tag.kind));
        cJSON_AddNumberToObject(o, "blocks", ev->tag.blocks);
        cJSON_AddNumberToObject(o, "block_bytes", ev->tag.block_bytes);
        snprintf(text, sizeof(text), "0x%04x", ev->tag.atqa);
        cJSON_AddStringToObject(o, "atqa", text);
        snprintf(text, sizeof(text), "0x%02x", ev->tag.sak);
        cJSON_AddStringToObject(o, "sak", text);
        if (ev->other) {
            cJSON_AddBoolToObject(o, "other", true);
        }
        send_json(c, BC_T_EVENT, o);
        return;
    }
    o = event(c, ev->kind == BC_RFID_WROTE ? "rfid.wrote" : "rfid.block");
    cJSON_AddNumberToObject(o, "job", c->job_id);
    cJSON_AddNumberToObject(o, "block", ev->block);
    if (ev->kind == BC_RFID_LOCKED) {
        cJSON_AddNullToObject(o, "data");
    } else {
        put_hex(text, ev->data, ev->len);
        cJSON_AddStringToObject(o, "data", text);
        char label[40];
        snprintf(label, sizeof(label), "%3u %.19s", ev->block, text);
        uint8_t key[8] = {(uint8_t)ev->block, (uint8_t)(ev->block >> 8), 0, 0, 0, 0, 0, 1};
        note(c, key, label, 0);
    }
    if (ev->key_type) {
        char type[2] = {(char)(ev->key_type | 0x20), 0};
        put_hex(text, ev->key, 6);
        cJSON_AddStringToObject(o, "key", text);
        cJSON_AddStringToObject(o, "key_type", type);
    }
    send_json(c, BC_T_EVENT, o);
}

void bc_ctl_parts(bc_ctl_t *c, uint8_t rfid_chip, const char *display)
{
    c->status_due = c->status_due || c->rfid_chip != rfid_chip || c->display != display;
    c->rfid_chip = rfid_chip;
    c->display = display;
}

const char *bc_ctl_local(bc_ctl_t *c, const char *json)
{
    cJSON *in = cJSON_Parse(json), *out = cJSON_CreateObject();
    const cJSON *op = cJSON_GetObjectItemCaseSensitive(in, "op");
    uint32_t baud = 0;
    err_t e = cJSON_IsString(op) ? run_command(c, op->valuestring, in, out, &baud) : FAIL("bad_json", "?");
    cJSON_Delete(in);
    cJSON_Delete(out);
    return e.err ? e.msg : NULL;
}

const char *bc_ctl_job_name(const bc_ctl_t *c) { return JOB_NAME[c->job]; }

void bc_ctl_radio_records(bc_ctl_t *c, const uint8_t *data, size_t len)
{
    bc_rec_t r;
    while (len >= sizeof(r)) {
        memcpy(&r, data, sizeof(r));
        size_t whole = sizeof(r) + r.len;
        if (whole > len || r.len > BC_SNAPLEN) {
            return;
        }
        // Late frames from a job that is over go nowhere, but a capture still
        // gets those that were on their way when it was stopped.
        if (c->lab_open && c->job && (c->phase != BC_PHASE_STOPPING || c->job == BC_JOB_WIFI_CAPTURE)) {
            const uint8_t *f = data + sizeof(r);
            if (c->job == BC_JOB_WIFI_SURVEY && r.source == BC_SRC_WIFI) {
                report_ap(c, &r, f);
            } else if (c->job == BC_JOB_ZB_SURVEY && r.source == BC_SRC_ZIGBEE) {
                report_pans(c, &r, f);
            } else if (c->job == BC_JOB_WIFI_DEVICES && r.source == BC_SRC_WIFI) {
                report_ap(c, &r, f);
                report_device(c, &r, f);
            } else if (c->job == BC_JOB_BLE_SCAN && r.source == BC_SRC_BLE) {
                report_ble(c, &r, f);
            } else if (c->job == BC_JOB_BLE_READ && r.source == BC_SRC_GATT) {
                report_gatt(c, &r, f);
            } else if (((c->job == BC_JOB_WIFI_CAPTURE || c->job == BC_JOB_WIFI_MONITOR || c->job == BC_JOB_WIFI_SEND) && r.source == BC_SRC_WIFI)
                       || (c->job == BC_JOB_ZB_CAPTURE && r.source == BC_SRC_ZIGBEE)) {
                bool must = r.source == BC_SRC_WIFI
                    && bc_wifi_must_keep(c->job == BC_JOB_WIFI_CAPTURE ? BC_MODE_WIFI_CAPTURE : BC_MODE_WIFI_MONITOR, f, r.len);
                c->lost += !send_wire(c, BC_T_PACKET, data, whole, !must);
            }
        }
        data += whole;
        len -= whole;
    }
}

void bc_ctl_radio_stats(bc_ctl_t *c, const bc_radio_stats_t *s)
{
    if (c->radio == BC_RADIO_OFFLINE && !s->running) { // it stopped late, but it did stop
        bc_ctl_radio_state(c, BC_RADIO_READY, NULL);
    }
    if (!is_radio(c->job) || s->job != c->job_id) {
        return;
    }
    c->stats = *s;
    c->last_stats = c->now;
    if (!s->running) {
        job_finish(c, c->phase == BC_PHASE_STOPPING ? c->result : s->failed ? "failed" : "done");
    } else if (c->phase == BC_PHASE_PREPARING) {
        c->phase = BC_PHASE_RUNNING;
        c->status_due = true;
    }
}

void bc_ctl_update_progress(bc_ctl_t *c, bc_update_phase_t phase, int percent)
{
    static const char *const NAME[] = {"writing", "restarting", "failed"};
    cJSON *o = event(c, "radio.update");
    cJSON_AddNumberToObject(o, "percent", percent);
    cJSON_AddStringToObject(o, "phase", NAME[phase]);
    send_json(c, BC_T_EVENT, o);
    if (phase == BC_UPDATE_FAILED) {
        bc_ctl_radio_state(c, BC_RADIO_OUTDATED, NULL);
    }
}

void bc_ctl_usb_event(bc_ctl_t *c, bc_usb_event_t ev)
{
    if (c->job != BC_JOB_USB || !c->usb_phase) {
        return;
    }
    switch (ev) {
    case BC_USB_EV_SETUP:
        c->usb_reads++;
        if (!strcmp(c->usb_phase, "waiting") || !strcmp(c->usb_phase, "no_host") || !strcmp(c->usb_phase, "unplugged")) {
            send_usb(c, "reading");
        }
        break;
    case BC_USB_EV_MOUNTED:
        c->usb_mounted = true;
        send_usb(c, "accepted");
        break;
    case BC_USB_EV_GONE:
        if (c->usb_mounted) {
            c->usb_mounted = false;
            send_usb(c, "unplugged");
        }
        break;
    case BC_USB_EV_TYPED:
        send_usb(c, "typed");
        break;
    }
}
