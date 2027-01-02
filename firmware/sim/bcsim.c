// A pretend aux board. Runs the real bc_ctl code against made-up radio traffic
// and a made-up computer, on a pseudo serial port. For building the app and for
// the tests. Every frame it "hears" is invented here.
//
//   bcsim [--radio ready|outdated|offline] [--host allow|block|none]
//         [--tag classic|ntag|none] [--no-rfid] [--no-display] [--reset] [--fast]
//
// Prints the port to open on the first line.
#define _GNU_SOURCE
#include "bc_ctl.h"
#include "bc_version.h"
#include "fake_rc522.h"
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <poll.h>
#include <pthread.h>
#include <pty.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

static struct {
    int fd;
    bc_ctl_t ctl;
    uint64_t now;
    int speed; // --fast makes the board's clock run 10 times faster
    const char *host, *radio;

    bc_radio_cfg_t cfg;
    bool radio_on, stop_asked;
    bc_radio_stats_t st;
    uint64_t hop_at, stats_at, frame_at, send_at, iq_at;
    uint32_t iq_seq;
    int gatt_step;

    fake_rc522_t reader;
    fake_tag_t tag;
    bc_rfid_cfg_t rfid;
    volatile bool rfid_stop;
    bool rfid_on;
    pthread_t rfid_thread;
    pthread_mutex_t lock;
    bc_rfid_ev_t rfid_ev[600];
    size_t rfid_n;

    bool usb_on, usb_mounted;
    uint64_t usb_at, typed_at;
    int usb_step;

    uint64_t update_at;
    int update_pct;
} S;

static uint64_t real_ms(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000 + (uint64_t)t.tv_nsec / 1000000;
}

static bool op_send(void *ctx, const uint8_t *w, size_t n, bool packet)
{
    while (n) {
        ssize_t k = write(S.fd, w, n);
        if (k < 0 && errno != EAGAIN && errno != EINTR) {
            return false; // nobody has the port open
        }
        if (k < 0) {
            usleep(1000);
            continue;
        }
        w += k;
        n -= (size_t)k;
    }
    return true;
}
static void op_baud(void *ctx, uint32_t b) { fprintf(stderr, "sim: baud %u\n", b); }

static bool op_radio_start(void *ctx, const bc_radio_cfg_t *cfg)
{
    S.cfg = *cfg;
    memset(&S.st, 0, sizeof(S.st));
    S.st.job = cfg->job;
    S.st.running = 1;
    S.st.steps = (uint8_t)(cfg->channels ? __builtin_popcount(cfg->channels) : 1);
    S.st.step = 1;
    S.st.channel = (uint8_t)(cfg->channels ? __builtin_ctz(cfg->channels) : 0);
    S.radio_on = true;
    S.stop_asked = false;
    S.hop_at = S.now + cfg->dwell_ms;
    S.stats_at = S.now + 120;
    S.frame_at = S.send_at = S.iq_at = S.now;
    S.iq_seq = 0;
    S.gatt_step = 0;
    return true;
}
static void op_radio_stop(void *ctx) { S.stop_asked = true; }
static bool op_update(void *ctx)
{
    S.update_at = S.now + 100;
    S.update_pct = 0;
    return true;
}
static bool op_usb_start(void *ctx, const bc_usb_cfg_t *cfg)
{
    S.usb_on = true;
    S.usb_mounted = false;
    S.usb_step = 0;
    S.usb_at = S.now + 1500;
    return true;
}
static void op_usb_stop(void *ctx) { S.usb_on = false; }
static bool op_usb_type(void *ctx)
{
    if (S.typed_at) {
        return false;
    }
    S.typed_at = S.now + 400;
    return true;
}
static bool op_temp(void *ctx, float *c) { *c = 41.5f + (float)(S.now / 1000 % 7) * 0.3f; return true; }
static uint32_t op_heap(void *ctx) { return 402 * 1024; }

// ---- invented traffic ----

typedef struct { const char *ssid; uint8_t mac[6]; uint8_t ch; int rssi; int sec; } sim_ap_t;
enum { OPEN, WPA2, WPA3 };
static const sim_ap_t APS[] = {
    {"Homelab", {2, 0, 0, 0xaa, 0, 1}, 6, -48, WPA3},
    {"Homelab-IoT", {2, 0, 0, 0xaa, 0, 2}, 6, -51, WPA2},
    {"Neighbour 4B", {2, 0, 0, 0xbb, 0, 1}, 1, -71, WPA2},
    {"Cafe Guest", {2, 0, 0, 0xcc, 0, 1}, 11, -66, OPEN},
    {"", {2, 0, 0, 0xdd, 0, 1}, 11, -79, WPA2},
    {"Printer setup", {2, 0, 0, 0xee, 0, 1}, 3, -83, OPEN},
};
typedef struct { uint16_t pan; uint8_t ch; int rssi; } sim_pan_t;
static const sim_pan_t PANS[] = {{0x1a62, 15, -61}, {0x0b3d, 15, -82}, {0x6f21, 25, -74}};

static size_t beacon(const sim_ap_t *ap, uint8_t *f)
{
    static const uint8_t wpa2[] = {48, 20, 1, 0, 0, 0xf, 0xac, 4, 1, 0, 0, 0xf, 0xac, 4, 1, 0, 0, 0xf, 0xac, 2, 0, 0};
    memset(f, 0, 36);
    f[0] = 0x80;
    memset(f + 4, 0xff, 6);
    memcpy(f + 10, ap->mac, 6);
    memcpy(f + 16, ap->mac, 6);
    f[32] = 100;
    f[34] = ap->sec == OPEN ? 0x01 : 0x11;
    size_t n = 36;
    f[n++] = 0;
    f[n++] = (uint8_t)strlen(ap->ssid);
    memcpy(f + n, ap->ssid, strlen(ap->ssid));
    n += strlen(ap->ssid);
    f[n++] = 3; f[n++] = 1; f[n++] = ap->ch;
    if (ap->sec != OPEN) {
        memcpy(f + n, wpa2, sizeof(wpa2));
        f[n + 19] = ap->sec == WPA3 ? 8 : 2;
        n += sizeof(wpa2);
    }
    return n;
}

static const uint8_t OWN[6] = {2, 0, 0, 0xbc, 0, 1};
static bool is_wifi(void) { return S.cfg.mode <= BC_MODE_WIFI_SEND; }

static void hand_over(uint8_t source, const uint8_t *f, size_t n, size_t keep, int rssi, uint8_t flags)
{
    uint8_t buf[sizeof(bc_rec_t) + BC_TX_MAX];
    bc_rec_t r = {.source = source, .channel = S.st.channel, .rssi = (int8_t)rssi, .flags = flags | (keep < n ? BC_REC_TRUNCATED : 0),
                  .t_us = S.now * 1000, .orig_len = (uint16_t)n, .len = (uint16_t)keep};
    S.st.kept++;
    S.st.bytes += (uint32_t)keep;
    memcpy(buf, &r, sizeof(r));
    memcpy(buf + sizeof(r), f, keep);
    bc_ctl_radio_records(&S.ctl, buf, sizeof(r) + keep);
}

static void emit(const uint8_t *f, size_t n, int rssi)
{
    bool wifi = is_wifi();
    size_t keep = n;
    int kind = wifi ? bc_wifi_kind(f, n) : bc_zb_kind(f, n);
    S.st.frames[kind]++;
    S.st.rssi = (int8_t)rssi;
    if (!(wifi ? bc_wifi_wanted(&S.cfg, OWN, f, n, &keep) : S.cfg.mode == BC_MODE_ZB_SURVEY || bc_zb_matches(f, n, S.cfg.pan))) {
        return;
    }
    hand_over(wifi ? BC_SRC_WIFI : BC_SRC_ZIGBEE, f, n, keep, rssi, 0);
}

static void one_frame(void)
{
    uint8_t f[512] = {0};
    size_t n;
    int jitter = rand() % 5 - 2;
    if (is_wifi()) {
        const sim_ap_t *ap = &APS[(size_t)rand() % (sizeof(APS) / sizeof(*APS))];
        if (ap->ch != S.st.channel) {
            return;
        }
        int roll = rand() % 10;
        if (roll == 9 && rand() % 2) { // a phone looking for a network it knows
            n = bc_wifi_make_probe(f, (const uint8_t *)"\xff\xff\xff\xff\xff\xff", rand() % 2 ? "Old office" : "");
            memcpy(f + 10, (uint8_t[]){0xda, 0, 0, 0x22, 0, 7}, 6);
            emit(f, n, -63 + jitter);
            return;
        }
        if (roll < 4) {
            n = beacon(ap, f);
        } else if (roll < 8) { // encrypted data, network to client
            f[0] = 0x08; f[1] = 0x42;
            memcpy(f + 4, (uint8_t[]){2, 0, 0, 0x11, 0, (uint8_t)(rand() % 3)}, 6);
            memcpy(f + 10, ap->mac, 6);
            memcpy(f + 16, ap->mac, 6);
            n = 60 + (size_t)rand() % 400;
            for (size_t i = 24; i < n; i++) {
                f[i] = (uint8_t)rand();
            }
        } else { // acknowledgement to the network
            f[0] = 0xd4;
            memcpy(f + 4, ap->mac, 6);
            n = 10;
        }
        emit(f, n, ap->rssi + jitter);
    } else {
        const sim_pan_t *p = &PANS[(size_t)rand() % (sizeof(PANS) / sizeof(*PANS))];
        if (p->ch != S.st.channel || rand() % 4) {
            return;
        }
        f[0] = 0x41; f[1] = 0x88; // data, short addresses, one network id
        f[2] = (uint8_t)rand();
        f[3] = (uint8_t)p->pan; f[4] = (uint8_t)(p->pan >> 8);
        f[7] = (uint8_t)(rand() % 4);
        n = 30 + (size_t)rand() % 60;
        for (size_t i = 9; i < n; i++) {
            f[i] = (uint8_t)rand();
        }
        emit(f, n, p->rssi + jitter);
    }
}

// ---- sending, Bluetooth and samples ----

static void send_tick(void)
{
    if (S.now < S.send_at) {
        return;
    }
    if (S.st.sent == S.cfg.count) {
        S.radio_on = false;
        S.st.running = 0;
        bc_ctl_radio_stats(&S.ctl, &S.st);
        return;
    }
    S.send_at = S.now + S.cfg.every_ms;
    S.st.sent++;
    bc_wifi_sign(S.cfg.data, S.cfg.len, OWN);
    hand_over(BC_SRC_WIFI, S.cfg.data, S.cfg.len, S.cfg.len, 0, BC_REC_SENT);
    if (S.cfg.data[0] == 0x40) { // networks on this channel answer a probe
        for (size_t i = 0; i < sizeof(APS) / sizeof(*APS); i++) {
            uint8_t f[512];
            if (APS[i].ch == S.st.channel && (S.cfg.data[4] == 0xff || !memcmp(S.cfg.data + 4, APS[i].mac, 6))) {
                size_t n = beacon(&APS[i], f);
                f[0] = 0x50;
                memcpy(f + 4, OWN, 6);
                emit(f, n, APS[i].rssi);
            }
        }
    }
}

typedef struct { uint8_t type, random, addr[6]; int rssi; uint8_t len, data[31]; } sim_ble_t;
static const sim_ble_t BLES[] = {
    {0, 1, {0xc1, 0, 0, 0, 0, 1}, -52, 3, {2, 1, 6}},
    {4, 1, {0xc1, 0, 0, 0, 0, 1}, -52, 15, {10, 9, 'L', 'a', 'b', ' ', 'b', 'a', 'n', 'd', '1', 3, 3, 0x0f, 0x18}},
    {3, 1, {0x5a, 0, 0, 0, 0, 2}, -70, 9, {2, 1, 6, 5, 0xff, 0xff, 0xff, 1, 2}},
    {0, 0, {0x02, 0, 0, 0, 0, 3}, -81, 12, {2, 1, 6, 8, 9, 'T', 'h', 'e', 'r', 'm', 'o', '1'}},
};

static void ble_tick(void)
{
    static const struct { bc_gatt_t g; const char *value; } TREE[] = {
        {{BC_GATT_CONNECTED, 0, 0, 0, {0}}, ""},
        {{BC_GATT_SERVICE, 1, 0, 2, {0x18, 0x00}}, ""}, {{BC_GATT_CHARACTERISTIC, 3, 2, 2, {0x2a, 0x00}}, ""}, {{BC_GATT_VALUE, 3, 0, 2, {0x2a, 0x00}}, "Lab band1"},
        {{BC_GATT_SERVICE, 16, 0, 2, {0x18, 0x0f}}, ""}, {{BC_GATT_CHARACTERISTIC, 18, 0x12, 2, {0x2a, 0x19}}, ""}, {{BC_GATT_VALUE, 18, 0, 2, {0x2a, 0x19}}, "W"},
        {{BC_GATT_SERVICE, 32, 0, 16, {0x6e, 0x40, 0, 1, 0xb5, 0xa3, 0xf3, 0x93, 0xe0, 0xa9, 0xe5, 0x0e, 0x24, 0xdc, 0xca, 0x9e}}, ""},
        {{BC_GATT_CHARACTERISTIC, 34, 0x0a, 16, {0x6e, 0x40, 0, 2, 0xb5, 0xa3, 0xf3, 0x93, 0xe0, 0xa9, 0xe5, 0x0e, 0x24, 0xdc, 0xca, 0x9e}}, ""},
        {{BC_GATT_REFUSED, 34, 0, 16, {0x6e, 0x40, 0, 2, 0xb5, 0xa3, 0xf3, 0x93, 0xe0, 0xa9, 0xe5, 0x0e, 0x24, 0xdc, 0xca, 0x9e}}, ""},
        {{BC_GATT_LOST, 0, 0, 0, {0}}, ""},
    };
    uint8_t buf[64];
    if (S.cfg.mode == BC_MODE_BLE_SCAN) {
        for (; S.frame_at < S.now; S.frame_at += 20) {
            const sim_ble_t *b = &BLES[(size_t)rand() % (sizeof(BLES) / sizeof(*BLES))];
            if (b->type == 4 && !S.cfg.active) {
                continue;
            }
            bc_ble_adv_t a = {.type = b->type, .addr_type = b->random};
            memcpy(a.addr, b->addr, 6);
            memcpy(buf, &a, sizeof(a));
            memcpy(buf + sizeof(a), b->data, b->len);
            S.st.frames[BC_KIND_MGMT]++;
            S.st.rssi = (int8_t)b->rssi;
            hand_over(BC_SRC_BLE, buf, sizeof(a) + b->len, sizeof(a) + b->len, b->rssi + rand() % 5 - 2, 0);
        }
    } else if (S.cfg.mode == BC_MODE_BLE_READ && S.now >= S.frame_at) {
        S.frame_at = S.now + 100;
        bool known = !memcmp(S.cfg.target, BLES[0].addr, 6);
        if (!known || S.gatt_step == sizeof(TREE) / sizeof(*TREE)) {
            S.radio_on = false;
            S.st.running = 0;
            S.st.failed = !known;
            bc_ctl_radio_stats(&S.ctl, &S.st);
            return;
        }
        size_t n = strlen(TREE[S.gatt_step].value);
        memcpy(buf, &TREE[S.gatt_step].g, sizeof(bc_gatt_t));
        memcpy(buf + sizeof(bc_gatt_t), TREE[S.gatt_step].value, n);
        S.gatt_step++;
        hand_over(BC_SRC_GATT, buf, sizeof(bc_gatt_t) + n, sizeof(bc_gatt_t) + n, BLES[0].rssi, 0);
    }
}

// Noise, a busy Wi-Fi channel 6 and a steady tone at 2426 MHz.
static void iq_tick(void)
{
    if (S.now < S.iq_at) {
        return;
    }
    static const double RATE[] = {80e6, 40e6, 16e6};
    S.iq_at = S.now + S.cfg.every_ms;
    S.iq_seq++;
    double tone = (2426e6 - S.cfg.center_khz * 1e3) / RATE[S.cfg.rate];
    for (uint32_t at = 0; at < S.cfg.samples; at += 1000) {
        uint8_t buf[sizeof(bc_iq_t) + 4000];
        bc_iq_t h = {.job = S.cfg.job, .seq = S.iq_seq, .t_us = S.now * 1000, .offset = (uint16_t)at, .total = S.cfg.samples,
                     .count = (uint16_t)(S.cfg.samples - at < 1000 ? S.cfg.samples - at : 1000)};
        memcpy(buf, &h, sizeof(h));
        for (uint32_t k = 0; k < h.count; k++) {
            double turn = 2 * M_PI * fmod(tone * (at + k), 1);
            bool inside = fabs(tone) < 0.5;
            int i = (int)(inside * 100 * cos(turn)) + rand() % 9 - 4, q = (int)(inside * 100 * sin(turn)) + rand() % 9 - 4;
            uint32_t w = ((uint32_t)i & 0x3ff) | ((uint32_t)q & 0x3ff) << 10;
            memcpy(buf + sizeof(h) + k * 4, &w, 4);
        }
        bc_ctl_radio_iq(&S.ctl, buf, sizeof(h) + h.count * 4u);
    }
}

// ---- the RFID reader, on a thread like the real one ----

static uint64_t rf_now(void) { return real_ms() * (uint64_t)S.speed; }
static void rf_sleep(int ms) { usleep((useconds_t)(ms * 1000 / S.speed)); }
static bool rf_stop(void *ctx) { return S.rfid_stop; }
static void rf_emit(void *ctx, const bc_rfid_ev_t *e)
{
    pthread_mutex_lock(&S.lock);
    if (S.rfid_n < sizeof(S.rfid_ev) / sizeof(*S.rfid_ev)) {
        S.rfid_ev[S.rfid_n++] = *e;
    }
    pthread_mutex_unlock(&S.lock);
}
static void *rf_main(void *arg)
{
    bc_rfid_io_t io = fake_rc522_io(&S.reader);
    bc_rfid_run(&io, &S.rfid, rf_stop, rf_emit, NULL);
    return NULL;
}
static bool op_rfid_start(void *ctx, const bc_rfid_cfg_t *cfg)
{
    if (S.rfid_on) {
        pthread_join(S.rfid_thread, NULL);
    }
    S.rfid = *cfg;
    S.rfid_stop = false;
    S.rfid_on = !pthread_create(&S.rfid_thread, NULL, rf_main, NULL);
    return S.rfid_on;
}
static void op_rfid_stop(void *ctx) { S.rfid_stop = true; }
static void rfid_tick(void)
{
    static bc_rfid_ev_t ev[600];
    pthread_mutex_lock(&S.lock);
    size_t n = S.rfid_n;
    memcpy(ev, S.rfid_ev, n * sizeof(*ev));
    S.rfid_n = 0;
    pthread_mutex_unlock(&S.lock);
    for (size_t i = 0; i < n; i++) {
        bc_ctl_rfid(&S.ctl, &ev[i]);
    }
}
static bool op_display_chip(void *ctx, bool sh1106) { return true; }

static void radio_tick(void)
{
    if (!S.radio_on) {
        return;
    }
    if (S.stop_asked) {
        S.radio_on = false;
        S.st.running = 0;
        bc_ctl_radio_stats(&S.ctl, &S.st);
        return;
    }
    if (S.st.steps > 1 && S.now >= S.hop_at) {
        uint32_t above = S.cfg.channels >> (S.st.channel + 1) << (S.st.channel + 1);
        S.st.channel = (uint8_t)__builtin_ctz(above ? above : S.cfg.channels);
        S.st.step = above ? S.st.step + 1 : 1;
        S.hop_at = S.now + S.cfg.dwell_ms;
    }
    if (S.cfg.mode <= BC_MODE_ZB_CAPTURE) {
        for (; S.frame_at < S.now; S.frame_at += 3) {
            one_frame();
        }
    }
    if (S.cfg.mode == BC_MODE_WIFI_SEND) {
        send_tick();
    } else if (S.cfg.mode == BC_MODE_SDR) {
        iq_tick();
    } else if (S.cfg.mode >= BC_MODE_BLE_SCAN) {
        ble_tick();
    }
    if (!S.radio_on) {
        return;
    }
    if (S.now >= S.stats_at) {
        S.stats_at = S.now + 250;
        bc_ctl_radio_stats(&S.ctl, &S.st);
    }
}

static void usb_tick(void)
{
    if (S.typed_at && S.now >= S.typed_at) {
        S.typed_at = 0;
        bc_ctl_usb_event(&S.ctl, BC_USB_EV_TYPED);
    }
    if (!S.usb_on || S.now < S.usb_at || !strcmp(S.host, "none")) {
        return;
    }
    if (S.usb_step < 5) {
        S.usb_step++;
        S.usb_at = S.now + 120;
        bc_ctl_usb_event(&S.ctl, BC_USB_EV_SETUP);
    } else if (!S.usb_mounted && !strcmp(S.host, "allow")) {
        S.usb_mounted = true;
        bc_ctl_usb_event(&S.ctl, BC_USB_EV_MOUNTED);
    }
}

static void update_tick(void)
{
    if (!S.update_at || S.now < S.update_at) {
        return;
    }
    S.update_at = S.now + 100;
    S.update_pct += 5;
    if (S.update_pct <= 100) {
        bc_ctl_update_progress(&S.ctl, BC_UPDATE_WRITING, S.update_pct);
    } else if (S.update_pct == 105) {
        bc_ctl_update_progress(&S.ctl, BC_UPDATE_RESTARTING, 100);
    } else if (S.update_pct > 120) { // the real board restarts here
        S.update_at = 0;
        bc_ops_t ops = S.ctl.ops;
        bc_ctl_init(&S.ctl, &ops, S.now);
        bc_ctl_radio_state(&S.ctl, BC_RADIO_READY, BC_FW_VERSION);
    }
}

int main(int argc, char **argv)
{
    S.speed = 1;
    S.host = "allow";
    S.radio = "ready";
    const char *tag = "classic";
    bool rfid = true, display = true, reset = false;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--fast")) {
            S.speed = 10;
        } else if (!strcmp(argv[i], "--radio") && i + 1 < argc) {
            S.radio = argv[++i];
        } else if (!strcmp(argv[i], "--host") && i + 1 < argc) {
            S.host = argv[++i];
        } else if (!strcmp(argv[i], "--tag") && i + 1 < argc) {
            tag = argv[++i];
        } else if (!strcmp(argv[i], "--no-rfid")) {
            rfid = false;
        } else if (!strcmp(argv[i], "--reset")) { // starts once someone talks to it, like a board that opening the port restarts
            reset = true;
        } else if (!strcmp(argv[i], "--no-display")) {
            display = false;
        } else {
            fprintf(stderr, "usage: bcsim [--radio ready|outdated|offline] [--host allow|block|none] [--tag classic|ntag|none] [--no-rfid] [--no-display] [--reset] [--fast]\n");
            return 2;
        }
    }
    int slave;
    struct termios raw;
    memset(&raw, 0, sizeof(raw));
    cfmakeraw(&raw);
    if (openpty(&S.fd, &slave, NULL, &raw, NULL)) {
        perror("openpty");
        return 1;
    }
    printf("%s\n", ttyname(slave));
    fflush(stdout);
    fcntl(S.fd, F_SETFL, O_NONBLOCK);

    if (reset) {
        struct pollfd p = {.fd = S.fd, .events = POLLIN};
        char gone[512];
        poll(&p, 1, -1);
        (void)!read(S.fd, gone, sizeof(gone));
    }

    srand(1);
    uint64_t t0 = real_ms();
    S.now = 800;
    bc_ops_t ops = {
        .send = op_send, .set_baud = op_baud, .radio_start = op_radio_start, .radio_stop = op_radio_stop,
        .radio_update = op_update, .usb_start = op_usb_start, .usb_stop = op_usb_stop, .usb_type = op_usb_type,
        .rfid_start = op_rfid_start, .rfid_stop = op_rfid_stop, .display_chip = op_display_chip,
        .temperature = op_temp, .free_heap = op_heap, .fw = BC_FW_VERSION, .simulated = true,
    };
    pthread_mutex_init(&S.lock, NULL);
    if (!strcmp(tag, "ntag")) {
        fake_tag_ntag213(&S.tag);
    } else {
        fake_tag_classic(&S.tag);
    }
    S.reader = (fake_rc522_t){.fitted = rfid, .tag = strcmp(tag, "none") ? &S.tag : NULL, .now = rf_now, .sleep = rf_sleep};
    bc_ctl_init(&S.ctl, &ops, S.now);
    bc_ctl_parts(&S.ctl, rfid ? 0x92 : 0, display ? "ssd1306" : NULL);
    if (!strcmp(S.radio, "outdated")) {
        bc_ctl_radio_state(&S.ctl, BC_RADIO_OUTDATED, "2.3.0");
    } else {
        bc_ctl_radio_state(&S.ctl, strcmp(S.radio, "offline") ? BC_RADIO_READY : BC_RADIO_OFFLINE, BC_FW_VERSION);
    }
    for (;;) {
        struct pollfd p = {.fd = S.fd, .events = POLLIN};
        poll(&p, 1, 5);
        S.now = 800 + (real_ms() - t0) * (uint64_t)S.speed;
        bc_ctl_tick(&S.ctl, S.now);
        if (p.revents & POLLIN) {
            uint8_t b[512];
            ssize_t n = read(S.fd, b, sizeof(b));
            if (n > 0) {
                bc_ctl_rx(&S.ctl, b, (size_t)n);
            }
        }
        radio_tick();
        usb_tick();
        update_tick();
        rfid_tick();
    }
}
