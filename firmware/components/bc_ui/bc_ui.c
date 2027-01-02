#include "bc_ui.h"
#include <stdio.h>
#include <string.h>

// 5x7 letters, one byte a column, for characters 32 to 126.
static const uint8_t FONT[95][5] = {
    {0x00,0x00,0x00,0x00,0x00},{0x00,0x00,0x5f,0x00,0x00},{0x00,0x07,0x00,0x07,0x00},{0x14,0x7f,0x14,0x7f,0x14},{0x24,0x2a,0x7f,0x2a,0x12},
    {0x23,0x13,0x08,0x64,0x62},{0x36,0x49,0x56,0x20,0x50},{0x00,0x08,0x07,0x03,0x00},{0x00,0x1c,0x22,0x41,0x00},{0x00,0x41,0x22,0x1c,0x00},
    {0x2a,0x1c,0x7f,0x1c,0x2a},{0x08,0x08,0x3e,0x08,0x08},{0x00,0x80,0x70,0x30,0x00},{0x08,0x08,0x08,0x08,0x08},{0x00,0x00,0x60,0x60,0x00},
    {0x20,0x10,0x08,0x04,0x02},{0x3e,0x51,0x49,0x45,0x3e},{0x00,0x42,0x7f,0x40,0x00},{0x72,0x49,0x49,0x49,0x46},{0x21,0x41,0x49,0x4d,0x33},
    {0x18,0x14,0x12,0x7f,0x10},{0x27,0x45,0x45,0x45,0x39},{0x3c,0x4a,0x49,0x49,0x31},{0x41,0x21,0x11,0x09,0x07},{0x36,0x49,0x49,0x49,0x36},
    {0x46,0x49,0x49,0x29,0x1e},{0x00,0x00,0x14,0x00,0x00},{0x00,0x40,0x34,0x00,0x00},{0x00,0x08,0x14,0x22,0x41},{0x14,0x14,0x14,0x14,0x14},
    {0x00,0x41,0x22,0x14,0x08},{0x02,0x01,0x59,0x09,0x06},{0x3e,0x41,0x5d,0x59,0x4e},{0x7c,0x12,0x11,0x12,0x7c},{0x7f,0x49,0x49,0x49,0x36},
    {0x3e,0x41,0x41,0x41,0x22},{0x7f,0x41,0x41,0x41,0x3e},{0x7f,0x49,0x49,0x49,0x41},{0x7f,0x09,0x09,0x09,0x01},{0x3e,0x41,0x41,0x51,0x73},
    {0x7f,0x08,0x08,0x08,0x7f},{0x00,0x41,0x7f,0x41,0x00},{0x20,0x40,0x41,0x3f,0x01},{0x7f,0x08,0x14,0x22,0x41},{0x7f,0x40,0x40,0x40,0x40},
    {0x7f,0x02,0x1c,0x02,0x7f},{0x7f,0x04,0x08,0x10,0x7f},{0x3e,0x41,0x41,0x41,0x3e},{0x7f,0x09,0x09,0x09,0x06},{0x3e,0x41,0x51,0x21,0x5e},
    {0x7f,0x09,0x19,0x29,0x46},{0x26,0x49,0x49,0x49,0x32},{0x03,0x01,0x7f,0x01,0x03},{0x3f,0x40,0x40,0x40,0x3f},{0x1f,0x20,0x40,0x20,0x1f},
    {0x3f,0x40,0x38,0x40,0x3f},{0x63,0x14,0x08,0x14,0x63},{0x03,0x04,0x78,0x04,0x03},{0x61,0x59,0x49,0x4d,0x43},{0x00,0x7f,0x41,0x41,0x41},
    {0x02,0x04,0x08,0x10,0x20},{0x00,0x41,0x41,0x41,0x7f},{0x04,0x02,0x01,0x02,0x04},{0x40,0x40,0x40,0x40,0x40},{0x00,0x03,0x07,0x08,0x00},
    {0x20,0x54,0x54,0x78,0x40},{0x7f,0x28,0x44,0x44,0x38},{0x38,0x44,0x44,0x44,0x28},{0x38,0x44,0x44,0x28,0x7f},{0x38,0x54,0x54,0x54,0x18},
    {0x00,0x08,0x7e,0x09,0x02},{0x18,0xa4,0xa4,0x9c,0x78},{0x7f,0x08,0x04,0x04,0x78},{0x00,0x44,0x7d,0x40,0x00},{0x20,0x40,0x40,0x3d,0x00},
    {0x7f,0x10,0x28,0x44,0x00},{0x00,0x41,0x7f,0x40,0x00},{0x7c,0x04,0x78,0x04,0x78},{0x7c,0x08,0x04,0x04,0x78},{0x38,0x44,0x44,0x44,0x38},
    {0xfc,0x18,0x24,0x24,0x18},{0x18,0x24,0x24,0x18,0xfc},{0x7c,0x08,0x04,0x04,0x08},{0x48,0x54,0x54,0x54,0x24},{0x04,0x04,0x3f,0x44,0x24},
    {0x3c,0x40,0x40,0x20,0x7c},{0x1c,0x20,0x40,0x20,0x1c},{0x3c,0x40,0x30,0x40,0x3c},{0x44,0x28,0x10,0x28,0x44},{0x4c,0x90,0x90,0x90,0x7c},
    {0x44,0x64,0x54,0x4c,0x44},{0x00,0x08,0x36,0x41,0x00},{0x00,0x00,0x77,0x00,0x00},{0x00,0x41,0x36,0x08,0x00},{0x02,0x01,0x02,0x04,0x02},
};

static const struct { const char *name, *command; } MENU[] = {
    {"Wi-Fi networks", "{\"op\":\"wifi.survey\"}"},
    {"Wi-Fi devices", "{\"op\":\"wifi.devices\"}"},
    {"Bluetooth", "{\"op\":\"ble.scan\",\"active\":true}"},
    {"Zigbee, Thread", "{\"op\":\"zigbee.survey\"}"},
    {"RFID tag", "{\"op\":\"rfid.scan\"}"},
    {"2.4 GHz spectrum", "{\"op\":\"sdr.spectrum\",\"center_hz\":2441000000,\"bins\":256,\"average\":16}"},
};
#define ITEMS ((int)(sizeof(MENU) / sizeof(*MENU)))

static const char *const TITLE[BC_JOB_COUNT] = {
    "", "Wi-Fi networks", "Wi-Fi capture", "Zigbee, Thread", "Zigbee capture", "USB test", "Wi-Fi devices", "Wi-Fi monitor",
    "Wi-Fi sending", "Bluetooth", "Bluetooth device", "Bluetooth sending", "RFID tag", "RFID reading", "RFID writing", "Spectrum", "Raw samples",
};

static void text(uint8_t *p, int row, int col, const char *s, bool inverted)
{
    int x = col * 6;
    if (inverted) {
        memset(p + row * 128, 0xff, 128);
    }
    for (; *s && x + 6 <= 128; s++, x += 6) {
        const uint8_t *g = FONT[*s >= 32 && *s < 127 ? *s - 32 : '?' - 32];
        for (int i = 0; i < 5; i++) {
            p[row * 128 + x + i] = inverted ? (uint8_t)~g[i] : g[i];
        }
    }
}

static void right(uint8_t *p, int row, const char *s, bool inverted)
{
    int col = 21 - (int)strlen(s), x = col * 6;
    for (int i = 0; s[i]; i++, x += 6) {
        const uint8_t *g = FONT[s[i] >= 32 && s[i] < 127 ? s[i] - 32 : 0];
        for (int k = 0; k < 5; k++) {
            p[row * 128 + x + k] = inverted ? (uint8_t)~g[k] : g[k];
        }
    }
}

static void clock_text(char out[12], uint64_t ms)
{
    unsigned s = (unsigned)(ms / 1000);
    snprintf(out, 12, "%u:%02u", s / 60 % 1000, s % 60);
}

static void home(const bc_ctl_t *c, uint8_t *p)
{
    static const char *const RADIO[] = {"starting", "ready", "needs update", "updating", "no answer"};
    char left[12], line[24];
    text(p, 0, 0, "Backchatter", true);
    if (c->lab_open) {
        clock_text(left, c->lab_until - c->now);
        right(p, 0, left, true);
        text(p, 2, 0, c->job ? "Running:" : "Lab is open", false);
        text(p, 3, 0, TITLE[c->job], false);
    } else {
        text(p, 2, 0, "Locked. Open the Lab", false);
        text(p, 3, 0, "on your phone.", false);
    }
    snprintf(line, sizeof(line), "Radio  %s", RADIO[c->radio]);
    text(p, 5, 0, line, false);
    text(p, 6, 0, c->rfid_chip ? "RFID   ready" : "RFID   not found", false);
    text(p, 7, 0, c->job ? "CONFIRM to look" : c->lab_open ? "CONFIRM for tools" : c->ops.fw, false);
}

static void menu(const bc_ui_t *u, const bc_ctl_t *c, uint8_t *p)
{
    text(p, 0, 0, "Tools", false);
    for (int i = 0; i < ITEMS; i++) {
        text(p, i + 1, 1, MENU[i].name, i == u->choice);
    }
    if (u->why) {
        memset(p + 6 * 128, 0, 256);
        char line[22];
        snprintf(line, sizeof(line), "%.21s", u->why);
        text(p, 6, 0, line, false);
        text(p, 7, 0, strlen(u->why) > 21 ? u->why + 21 + (u->why[21] == ' ') : "", false);
    }
}

static void spectrum(const bc_ctl_t *c, uint8_t *p)
{
    size_t bins = c->iq_bins;
    uint8_t best = 255;
    if (!c->spectra || !bins) {
        text(p, 3, 0, "Waiting for samples", false);
        return;
    }
    for (size_t i = 0; i < bins; i++) {
        best = c->spectrum[i] < best ? c->spectrum[i] : best;
    }
    for (int x = 0; x < 128; x++) { // 48 dots for the strongest 72 dB
        uint8_t v = 255;
        size_t from = (size_t)x * bins / 128, to = (size_t)(x + 1) * bins / 128;
        for (size_t i = from; i < (to > from ? to : from + 1); i++) {
            v = c->spectrum[i] < v ? c->spectrum[i] : v;
        }
        int h = 48 - (v - best) / 3;
        for (int y = 0; y < h; y++) {
            p[(6 - y / 8) * 128 + x] |= (uint8_t)(0x80 >> y % 8);
        }
    }
    char line[24];
    snprintf(line, sizeof(line), "%u MHz", (unsigned)(c->cfg.center_khz / 1000));
    text(p, 7, 0, line, false);
}

static void list(const bc_ui_t *u, const bc_ctl_t *c, uint8_t *p, int rows)
{
    for (int i = 0; i < rows && u->scroll + i < (int)c->notes; i++) {
        const bc_note_t *n = &c->note[u->scroll + i];
        char line[24], level[8] = "";
        if (n->rssi) {
            snprintf(level, sizeof(level), "%d", n->rssi);
        }
        int room = level[0] ? 16 : 21;
        snprintf(line, sizeof(line), "%.*s", room, n->text);
        text(p, 1 + i, 0, line, false);
        right(p, 1 + i, level, false);
    }
}

static void job(const bc_ui_t *u, const bc_ctl_t *c, uint8_t *p)
{
    char line[40], t[12];
    bool over = u->screen == BC_UI_RESULT;
    bc_job_kind_t k = over ? u->job : c->job;
    text(p, 0, 0, TITLE[k], true);
    if (!over) {
        clock_text(t, c->now - c->job_start);
        right(p, 0, t, true);
    }
    if (k == BC_JOB_SDR_SPECTRUM) {
        spectrum(c, p);
    } else if (c->notes) {
        list(u, c, p, 6);
        snprintf(line, sizeof(line), "%u found", (unsigned)c->notes);
        text(p, 7, 0, line, false);
    } else if (k == BC_JOB_USB) {
        text(p, 3, 0, c->usb_phase ? c->usb_phase : "", false);
    } else if (k == BC_JOB_RFID_SCAN || k == BC_JOB_RFID_READ || k == BC_JOB_RFID_WRITE) {
        text(p, 3, 0, over ? "No tag" : "Hold a tag to it", false);
    } else if (k == BC_JOB_WIFI_SEND) {
        snprintf(line, sizeof(line), "%lu sent", (unsigned long)c->stats.sent);
        text(p, 3, 0, line, false);
    } else if (k != BC_JOB_BLE_ADVERTISE) {
        snprintf(line, sizeof(line), "%lu kept", (unsigned long)c->stats.kept);
        text(p, 3, 0, over ? "Nothing found" : "Listening", false);
        text(p, 4, 0, line, false);
    }
    right(p, 7, over ? "ended" : "CONFIRM stop", false);
}

void bc_ui_input(bc_ui_t *u, bc_ctl_t *c, bc_ui_input_t in)
{
    bool ok = in == BC_UI_PUSH || in == BC_UI_CONFIRM;
    int turn = in == BC_UI_LEFT ? -1 : in == BC_UI_RIGHT ? 1 : 0;
    u->why = NULL;
    switch (u->screen) {
    case BC_UI_HOME:
        if (c->job && (ok || turn)) {
            u->screen = BC_UI_JOB;
        } else if (ok || turn) {
            u->screen = BC_UI_MENU;
        }
        break;
    case BC_UI_MENU:
        u->choice = (u->choice + turn + ITEMS) % ITEMS;
        if (in == BC_UI_BACK) {
            u->screen = BC_UI_HOME;
        } else if (ok) {
            u->why = bc_ctl_local(c, MENU[u->choice].command);
            u->why_until = c->now + 4000;
        }
        break;
    case BC_UI_JOB:
    case BC_UI_RESULT:
        u->scroll += turn;
        u->scroll = u->scroll > (int)c->notes - 6 ? (int)c->notes - 6 : u->scroll;
        u->scroll = u->scroll < 0 ? 0 : u->scroll;
        if (in == BC_UI_BACK) {
            u->screen = BC_UI_HOME; // the job goes on
        } else if (in == BC_UI_CONFIRM && u->screen == BC_UI_JOB) {
            bc_ctl_local(c, "{\"op\":\"job.stop\"}");
        } else if (ok && u->screen == BC_UI_RESULT) {
            u->screen = BC_UI_MENU;
        }
        break;
    }
}

bool bc_ui_draw(bc_ui_t *u, const bc_ctl_t *c)
{
    uint8_t p[BC_UI_BYTES] = {0};
    if (c->job && !u->job) { // show new work, whoever started it
        u->screen = BC_UI_JOB;
        u->scroll = 0;
    }
    if (c->job) {
        u->job = c->job;
    } else {
        if (u->screen == BC_UI_JOB) {
            u->screen = BC_UI_RESULT;
        }
        if (u->screen != BC_UI_RESULT) {
            u->job = BC_JOB_NONE;
        }
    }
    if (c->job && u->screen == BC_UI_RESULT) {
        u->screen = BC_UI_JOB;
        u->scroll = 0;
    }
    if (u->why && c->now >= u->why_until) {
        u->why = NULL;
    }
    switch (u->screen) {
    case BC_UI_HOME: home(c, p); break;
    case BC_UI_MENU: menu(u, c, p); break;
    default: job(u, c, p); break;
    }
    if (!memcmp(p, u->picture, sizeof(p))) {
        return false;
    }
    memcpy(u->picture, p, sizeof(p));
    return true;
}

int bc_knob_read(bc_knob_t *k, bool a, bool b)
{
    // Which way each change of the two switches goes. Impossible jumps count 0.
    static const int8_t WAY[16] = {0, -1, 1, 0, 1, 0, 0, -1, -1, 0, 0, 1, 0, 1, -1, 0};
    uint8_t is = (uint8_t)(a << 1 | b);
    if (is == k->was) {
        return 0;
    }
    k->sum = (int8_t)(k->sum + WAY[k->was << 2 | is]);
    k->was = is;
    if (is != 3) {
        return 0;
    }
    int step = k->sum >= 2 ? 1 : k->sum <= -2 ? -1 : 0; // at rest, both open
    k->sum = 0;
    return step;
}

bool bc_button_read(bc_button_t *b, bool pressed)
{
    b->steady = pressed == b->down ? 0 : (uint8_t)(b->steady + 1);
    if (b->steady < 10) {
        return false;
    }
    b->steady = 0;
    b->down = pressed;
    return pressed;
}
