// A pretend aux board. Runs the real bc_ctl code against made-up radio traffic
// and a made-up computer, on a pseudo serial port. For building the app and for
// the tests. Every frame it "hears" is invented here.
//
//   bcsim [--radio ready|outdated|offline] [--host allow|block|none] [--fast]
//
// Prints the port to open on the first line.
#define _GNU_SOURCE
#include "bc_ctl.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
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
    uint64_t hop_at, stats_at, frame_at;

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
    S.st.steps = (uint8_t)__builtin_popcount(cfg->channels);
    S.st.step = 1;
    S.st.channel = (uint8_t)__builtin_ctz(cfg->channels);
    S.radio_on = true;
    S.stop_asked = false;
    S.hop_at = S.now + cfg->dwell_ms;
    S.stats_at = S.now + 120;
    S.frame_at = S.now;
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

static void emit(const uint8_t *f, size_t n, int rssi)
{
    bool wifi = S.cfg.source == BC_SRC_WIFI;
    int kind = wifi ? bc_wifi_kind(f, n) : bc_zb_kind(f, n);
    S.st.frames[kind]++;
    S.st.rssi = (int8_t)rssi;
    bool keep = S.cfg.survey ? kind == BC_KIND_MGMT || !wifi
              : wifi ? bc_wifi_matches(f, n, S.cfg.bssid) : bc_zb_matches(f, n, S.cfg.pan);
    if (!keep) {
        return;
    }
    S.st.kept++;
    S.st.bytes += (uint32_t)n;
    uint8_t buf[sizeof(bc_rec_t) + 512];
    bc_rec_t r = {.source = S.cfg.source, .channel = S.st.channel, .rssi = (int8_t)rssi,
                  .t_us = S.now * 1000, .orig_len = (uint16_t)n, .len = (uint16_t)n};
    memcpy(buf, &r, sizeof(r));
    memcpy(buf + sizeof(r), f, n);
    bc_ctl_radio_records(&S.ctl, buf, sizeof(r) + n);
}

static void one_frame(void)
{
    uint8_t f[512] = {0};
    size_t n;
    int jitter = rand() % 5 - 2;
    if (S.cfg.source == BC_SRC_WIFI) {
        const sim_ap_t *ap = &APS[(size_t)rand() % (sizeof(APS) / sizeof(*APS))];
        if (ap->ch != S.st.channel) {
            return;
        }
        int roll = rand() % 10;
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
    if (S.cfg.survey && S.now >= S.hop_at) {
        uint32_t above = S.cfg.channels >> (S.st.channel + 1) << (S.st.channel + 1);
        S.st.channel = (uint8_t)__builtin_ctz(above ? above : S.cfg.channels);
        S.st.step = above ? S.st.step + 1 : 1;
        S.hop_at = S.now + S.cfg.dwell_ms;
    }
    for (; S.frame_at < S.now; S.frame_at += 3) {
        one_frame();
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
        bc_ctl_radio_state(&S.ctl, BC_RADIO_READY, "0.1.0");
    }
}

int main(int argc, char **argv)
{
    S.speed = 1;
    S.host = "allow";
    S.radio = "ready";
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--fast")) {
            S.speed = 10;
        } else if (!strcmp(argv[i], "--radio") && i + 1 < argc) {
            S.radio = argv[++i];
        } else if (!strcmp(argv[i], "--host") && i + 1 < argc) {
            S.host = argv[++i];
        } else {
            fprintf(stderr, "usage: bcsim [--radio ready|outdated|offline] [--host allow|block|none] [--fast]\n");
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

    srand(1);
    uint64_t t0 = real_ms();
    S.now = 800;
    bc_ops_t ops = {
        .send = op_send, .set_baud = op_baud, .radio_start = op_radio_start, .radio_stop = op_radio_stop,
        .radio_update = op_update, .usb_start = op_usb_start, .usb_stop = op_usb_stop, .usb_type = op_usb_type,
        .temperature = op_temp, .free_heap = op_heap, .fw = "0.1.0", .simulated = true,
    };
    bc_ctl_init(&S.ctl, &ops, S.now);
    if (!strcmp(S.radio, "outdated")) {
        bc_ctl_radio_state(&S.ctl, BC_RADIO_OUTDATED, "2.3.0");
    } else {
        bc_ctl_radio_state(&S.ctl, strcmp(S.radio, "offline") ? BC_RADIO_READY : BC_RADIO_OFFLINE, "0.1.0");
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
    }
}
