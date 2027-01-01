#include "bc_ctl.h"
#include "cJSON.h"
#include <math.h>
#include <stdio.h>
#include <string.h>

#define CMD_MAX 1024
#define CMD_DEPTH 4
#define STOP_TIMEOUT_MS 3000
#define STATS_TIMEOUT_MS 5000
#define BAUD_CONFIRM_MS 3000
#define USB_REFUSED_MS 5000
#define USB_NO_HOST_MS 30000

static const char *const JOB_NAME[] = {"", "wifi.survey", "wifi.capture", "zigbee.survey", "zigbee.capture", "usb.test"};
static const char *const PHASE_NAME[] = {"preparing", "running", "stopping"};
static const char *const RADIO_NAME[] = {"starting", "ready", "outdated", "updating", "offline"};
static const char *const USB_NAME[] = {"keyboard", "storage", "serial"};

// ---- sending ----

static bool send_frame(bc_ctl_t *c, uint8_t type, const void *payload, size_t len)
{
    size_t n = bc_frame_encode(type, c->seq, payload, len, c->wire, sizeof(c->wire));
    if (!n) {
        return false;
    }
    bool droppable = type == BC_T_PACKET || type == BC_T_LOG;
    if (!c->ops.send(c->ops.ctx, c->wire, n, droppable)) {
        return false;
    }
    c->seq++;
    return true;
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

static void add_hello(bc_ctl_t *c, cJSON *o)
{
    cJSON_AddNumberToObject(o, "proto", BC_PROTO_VERSION);
    cJSON_AddStringToObject(o, "board", "esp32-p4-nano");
    cJSON_AddStringToObject(o, "fw", c->ops.fw);
    cJSON_AddBoolToObject(o, "simulated", c->ops.simulated);
    add_radio(c, o);
    cJSON *ops = cJSON_AddArrayToObject(o, "ops");
    for (int i = BC_JOB_WIFI_SURVEY; i <= BC_JOB_USB; i++) {
        cJSON_AddItemToArray(ops, cJSON_CreateString(JOB_NAME[i]));
    }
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

// ---- jobs and the Lab ----

static void job_finish(bc_ctl_t *c, const char *result)
{
    if (c->job != BC_JOB_USB && c->stats.job == c->job_id) {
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
    return !(out[0] & 1); // a group address is not a network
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

static err_t cmd_radio_job(bc_ctl_t *c, const cJSON *in, bc_job_kind_t kind, cJSON *out)
{
    err_t e = can_start(c, true);
    if (e.err) {
        return e;
    }
    bool wifi = kind == BC_JOB_WIFI_SURVEY || kind == BC_JOB_WIFI_CAPTURE;
    bool survey = kind == BC_JOB_WIFI_SURVEY || kind == BC_JOB_ZB_SURVEY;
    int lo = wifi ? 1 : 11, hi = wifi ? 13 : 26, n;
    bc_radio_cfg_t cfg = {.source = wifi ? BC_SRC_WIFI : BC_SRC_ZIGBEE, .survey = survey};
    if (survey) {
        uint32_t mask;
        if (!get_channels(in, lo, hi, &mask)) {
            return FAIL("bad_request", wifi ? "channels must list numbers from 1 to 13" : "channels must list numbers from 11 to 26");
        }
        if (!get_int(in, "dwell_ms", 100, 5000, wifi ? 250 : 500, &n)) {
            return FAIL("bad_request", "dwell_ms must be 100 to 5000");
        }
        cfg.channels = mask;
        cfg.dwell_ms = (uint16_t)n;
    } else {
        if (!get_int(in, "channel", lo, hi, 0, &n)) {
            return FAIL("bad_request", wifi ? "channel must be 1 to 13" : "channel must be 11 to 26");
        }
        cfg.channels = 1u << n;
        if (wifi && !get_mac(in, "bssid", cfg.bssid)) {
            return FAIL("bad_request", "bssid must name one network, like 02:00:00:aa:00:01");
        }
        uint16_t pan = 0;
        if (!wifi && (!get_hex16(in, "pan", -1, &pan) || pan == 0xffff)) {
            return FAIL("bad_request", "pan must name one network, like 0x1a62");
        }
        cfg.pan = pan;
    }
    cfg.job = job_begin(c, kind);
    if (!c->ops.radio_start(c->ops.ctx, &cfg)) {
        c->job = BC_JOB_NONE;
        return FAIL("failed", "The radio chip did not take the job");
    }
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
    for (int k = BC_JOB_WIFI_SURVEY; k <= BC_JOB_ZB_CAPTURE; k++) {
        if (!strcmp(op, JOB_NAME[k])) {
            return cmd_radio_job(c, in, (bc_job_kind_t)k, out);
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
            return FAIL("radio_offline", "The radio chip is not answering");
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
    char text[CMD_MAX + 1];
    cJSON *in = NULL;
    if (len <= CMD_MAX) {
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
            // The chip may still be listening, so do not trust it with more work.
            const char *result = c->result;
            bc_ctl_radio_state(c, BC_RADIO_OFFLINE, c->radio_fw);
            if (c->job) {
                job_finish(c, result);
            }
        }
    } else if (c->job && c->now - c->last_stats >= STATS_TIMEOUT_MS) {
        job_stop(c, "failed");
    } else if (c->job && c->phase == BC_PHASE_RUNNING && c->now - c->last_progress >= 500) {
        send_progress(c);
    }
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
    if (state != BC_RADIO_READY && c->job && c->job != BC_JOB_USB) {
        job_finish(c, c->phase == BC_PHASE_STOPPING ? c->result : "failed");
    }
}

// Returns the entry's index when it is worth reporting now, or -1.
static int seen_due(bc_ctl_t *c, const uint8_t key[6], int8_t rssi, bool always)
{
    size_t i = 0;
    while (i < c->seen_n && memcmp(c->seen[i].key, key, 6)) {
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
        memcpy(c->seen[i].key, key, 6);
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

static void report_ap(bc_ctl_t *c, const bc_rec_t *r, const uint8_t *f)
{
    bc_ap_t ap;
    if (!bc_wifi_parse_ap(f, r->len, &ap) || seen_due(c, ap.bssid, r->rssi, false) < 0) {
        return;
    }
    char mac[18], ssid[33], hex[65] = "";
    snprintf(mac, sizeof(mac), "%02x:%02x:%02x:%02x:%02x:%02x", ap.bssid[0], ap.bssid[1], ap.bssid[2],
             ap.bssid[3], ap.bssid[4], ap.bssid[5]);
    for (int i = 0; i < ap.ssid_len; i++) {
        ssid[i] = ap.ssid[i] >= 0x20 && ap.ssid[i] < 0x7f ? (char)ap.ssid[i] : '?';
        snprintf(hex + i * 2, 3, "%02x", ap.ssid[i]);
    }
    ssid[ap.ssid_len] = 0;
    cJSON *o = event(c, "wifi.ap");
    cJSON_AddNumberToObject(o, "job", c->job_id);
    cJSON_AddStringToObject(o, "bssid", mac);
    cJSON_AddStringToObject(o, "ssid", ssid);
    cJSON_AddStringToObject(o, "ssid_hex", hex);
    cJSON_AddNumberToObject(o, "channel", ap.channel ? ap.channel : r->channel);
    cJSON_AddNumberToObject(o, "rssi", r->rssi);
    cJSON_AddStringToObject(o, "security", ap.security);
    cJSON_AddBoolToObject(o, "hidden", ap.hidden);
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
        uint8_t key[6] = {(uint8_t)pans[i], (uint8_t)(pans[i] >> 8), r->channel};
        int at = seen_due(c, key, r->rssi, true);
        if (at < 0) {
            continue;
        }
        char pan[8];
        snprintf(pan, sizeof(pan), "0x%04x", pans[i]);
        cJSON *o = event(c, "zigbee.pan");
        cJSON_AddNumberToObject(o, "job", c->job_id);
        cJSON_AddStringToObject(o, "pan", pan);
        cJSON_AddNumberToObject(o, "channel", r->channel);
        cJSON_AddNumberToObject(o, "rssi", r->rssi);
        cJSON_AddNumberToObject(o, "frames", c->seen[at].frames);
        send_json(c, BC_T_EVENT, o);
    }
}

void bc_ctl_radio_records(bc_ctl_t *c, const uint8_t *data, size_t len)
{
    bc_rec_t r;
    while (len >= sizeof(r)) {
        memcpy(&r, data, sizeof(r));
        size_t whole = sizeof(r) + r.len;
        if (whole > len || r.len > BC_SNAPLEN) {
            return;
        }
        // Late frames from a job that is over go nowhere.
        if (c->lab_open && c->job && c->phase != BC_PHASE_STOPPING) {
            const uint8_t *f = data + sizeof(r);
            if (c->job == BC_JOB_WIFI_SURVEY && r.source == BC_SRC_WIFI) {
                report_ap(c, &r, f);
            } else if (c->job == BC_JOB_ZB_SURVEY && r.source == BC_SRC_ZIGBEE) {
                report_pans(c, &r, f);
            } else if ((c->job == BC_JOB_WIFI_CAPTURE && r.source == BC_SRC_WIFI)
                       || (c->job == BC_JOB_ZB_CAPTURE && r.source == BC_SRC_ZIGBEE)) {
                c->lost += !send_frame(c, BC_T_PACKET, data, whole);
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
    if (!c->job || c->job == BC_JOB_USB || s->job != c->job_id) {
        return;
    }
    c->stats = *s;
    c->last_stats = c->now;
    if (!s->running) {
        job_finish(c, c->phase == BC_PHASE_STOPPING ? c->result : "failed");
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
