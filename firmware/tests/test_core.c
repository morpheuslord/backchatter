// Unit and fuzz tests for the portable code. Built with AddressSanitizer.
#include "bc_air.h"
#include "bc_ctl.h"
#include "bc_frame.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int checks;
#define CHECK(x) do { checks++; if (!(x)) { printf("FAILED %s:%d: %s\n", __FILE__, __LINE__, #x); exit(1); } } while (0)

// Copies into an exact-size heap block, so any over-read trips the sanitizer.
static uint8_t *exact(const void *p, size_t n)
{
    uint8_t *m = malloc(n ? n : 1);
    memcpy(m, p, n);
    return m;
}

static void test_frames(void)
{
    static uint8_t in[BC_MAX_PAYLOAD + 1], wire[BC_WIRE_MAX];
    static bc_decoder_t d;
    bc_frame_t f = {0};
    bc_decoder_init(&d);
    CHECK(bc_crc32(0, "123456789", 9) == 0xCBF43926);
    for (int round = 0; round < 3000; round++) {
        size_t n = round < 1200 ? (size_t)round : (size_t)rand() % (BC_MAX_PAYLOAD + 1);
        n = round == 2999 ? BC_MAX_PAYLOAD : n;
        int style = rand() % 3;
        for (size_t i = 0; i < n; i++) {
            in[i] = style == 0 ? 0 : style == 1 ? 0x55 : (uint8_t)rand();
        }
        // Boot text before a frame must not hurt the next one after a zero.
        for (const char *s = "ESP-ROM:esp32p4 boot\r\n"; round % 7 == 0 && *s; s++) {
            CHECK(!bc_decoder_push(&d, (uint8_t)*s, &f));
        }
        bc_decoder_push(&d, 0, &f);
        size_t w = bc_frame_encode(BC_T_EVENT, (uint16_t)round, in, n, wire, sizeof(wire));
        CHECK(w > 0 && w <= sizeof(wire) && wire[w - 1] == 0 && !memchr(wire, 0, w - 1));
        for (size_t i = 0; i < w; i++) {
            CHECK(bc_decoder_push(&d, wire[i], &f) == (i == w - 1));
        }
        CHECK(f.type == BC_T_EVENT && f.seq == (uint16_t)round && f.len == n && !memcmp(f.payload, in, n));
        // One flipped bit is always caught.
        wire[(size_t)rand() % (w - 1)] ^= (uint8_t)(1 << rand() % 8);
        for (size_t i = 0; i < w; i++) {
            CHECK(!bc_decoder_push(&d, wire[i], &f));
        }
    }
    CHECK(bc_frame_encode(1, 0, in, BC_MAX_PAYLOAD + 1, wire, sizeof(wire)) == 0);
    for (int i = 0; i < 2000000; i++) {
        bc_decoder_push(&d, (uint8_t)(rand() % 300 ? rand() : 0), &f);
    }
}

static size_t make_beacon(uint8_t *f, const void *ies, size_t n, bool privacy)
{
    memset(f, 0, 36);
    f[0] = 0x80;
    memcpy(f + 16, "\x02\x00\x00\xaa\x00\x01", 6);
    f[34] = privacy ? 0x10 : 0;
    memcpy(f + 36, ies, n);
    return 36 + n;
}

static const char *security(const char *ies, size_t n, bool privacy)
{
    uint8_t f[400];
    bc_ap_t ap;
    size_t len = make_beacon(f, ies, n, privacy);
    return bc_wifi_parse_ap(f, len, &ap) ? ap.security : "none";
}

#define RSN(akm) "\0\1A\x30\x12\1\0\0\x0f\xac\4\1\0\0\x0f\xac\4\1\0\0\x0f\xac" akm
#define SEC(ies, priv) security(ies, sizeof(ies) - 1, priv)

static void test_wifi(void)
{
    uint8_t f[600];
    bc_ap_t ap;
    size_t n = make_beacon(f, "\0\7Homelab\3\1\6", 12, false);
    CHECK(bc_wifi_parse_ap(f, n, &ap));
    CHECK(ap.ssid_len == 7 && !memcmp(ap.ssid, "Homelab", 7) && ap.channel == 6 && !ap.hidden);
    CHECK(!strcmp(SEC("\0\1A", false), "open"));
    CHECK(!strcmp(SEC("\0\1A", true), "wep"));
    CHECK(!strcmp(SEC(RSN("\2"), true), "wpa2"));
    CHECK(!strcmp(SEC(RSN("\x08"), true), "wpa3"));
    CHECK(!strcmp(SEC(RSN("\x12"), true), "owe"));
    CHECK(!strcmp(SEC(RSN("\1"), true), "enterprise"));
    CHECK(!strcmp(SEC("\0\1A\x30\x16\1\0\0\x0f\xac\4\1\0\0\x0f\xac\4\2\0\0\x0f\xac\2\0\x0f\xac\x08", true), "wpa2/wpa3"));
    CHECK(!strcmp(SEC("\0\1A\xdd\4\0\x50\xf2\1", true), "wpa"));
    n = make_beacon(f, "\0\0", 2, false);
    CHECK(bc_wifi_parse_ap(f, n, &ap) && ap.hidden);
    n = make_beacon(f, "\0\x21", 2, false);
    CHECK(!bc_wifi_parse_ap(f, n, &ap)); // name longer than the frame

    const uint8_t mine[6] = {2, 0, 0, 0xaa, 0, 1}, other[6] = {2, 0, 0, 0xaa, 0, 9};
    CHECK(bc_wifi_matches(f, n, mine) && !bc_wifi_matches(f, n, other));
    uint8_t ack[10] = {0xd4, 0, 0, 0, 2, 0, 0, 0xaa, 0, 1};
    CHECK(bc_wifi_kind(ack, 10) == BC_KIND_CTRL && bc_wifi_matches(ack, 10, mine) && !bc_wifi_matches(ack, 10, other));
    CHECK(!bc_wifi_matches(ack, 9, mine));
}

static void test_zigbee(void)
{
    uint16_t p[2];
    uint8_t data[] = {0x41, 0x88, 1, 0x62, 0x1a, 0, 0, 1, 0};
    CHECK(bc_zb_pans(data, sizeof(data), p) == 1 && p[0] == 0x1a62);
    CHECK(bc_zb_matches(data, sizeof(data), 0x1a62) && !bc_zb_matches(data, sizeof(data), 0x1a63));
    uint8_t bcast[] = {0x01, 0x88, 1, 0xff, 0xff, 0xff, 0xff, 0x62, 0x1a, 0, 0}; // both ids, broadcast first
    CHECK(bc_zb_pans(bcast, sizeof(bcast), p) == 1 && p[0] == 0x1a62);
    uint8_t beacon[] = {0x00, 0x80, 1, 0x62, 0x1a, 0, 0}; // source only
    CHECK(bc_zb_pans(beacon, sizeof(beacon), p) == 1 && p[0] == 0x1a62);
    uint8_t ack[] = {0x02, 0x00, 1};
    CHECK(bc_zb_pans(ack, sizeof(ack), p) == 0 && bc_zb_kind(ack, 3) == BC_KIND_CTRL);
    uint8_t thread[] = {0x41, 0xa9, 0x62, 0x1a, 0, 0, 1, 0}; // 2015 format, no sequence number
    CHECK(bc_zb_pans(thread, sizeof(thread), p) == 1 && p[0] == 0x1a62);
}

static void test_fuzz_air(void)
{
    const uint8_t any[6] = {1, 2, 3, 4, 5, 6};
    for (int round = 0; round < 400000; round++) {
        uint8_t b[160];
        size_t n = (size_t)rand() % sizeof(b);
        for (size_t i = 0; i < n; i++) {
            b[i] = (uint8_t)rand();
        }
        if (n > 40 && round % 2) { // look enough like a beacon to get deep
            b[0] = 0x80;
            b[36] = 0;
            b[37] = (uint8_t)(rand() % 6);
            if (n > (size_t)40 + b[37]) {
                b[38 + b[37]] = 48;
                b[39 + b[37]] = (uint8_t)(rand() % 40);
            }
        }
        uint8_t *f = exact(b, n);
        bc_ap_t ap;
        uint16_t pans[2];
        bc_wifi_parse_ap(f, n, &ap);
        bc_wifi_matches(f, n, any);
        bc_zb_pans(f, n, pans);
        bc_zb_matches(f, n, 7);
        free(f);
    }
}

// ---- controller with a stub board ----

static struct { int sent, starts, stops, usb_stops; bool full; char last[8192]; uint32_t baud; } B;
static bc_decoder_t seen;
static bool b_send(void *x, const uint8_t *w, size_t n, bool packet)
{
    if (packet && B.full) return false;
    bc_frame_t f;
    for (size_t i = 0; i < n; i++) {
        if (bc_decoder_push(&seen, w[i], &f) && f.type != BC_T_PACKET) {
            memcpy(B.last, f.payload, f.len);
            B.last[f.len] = 0;
        }
    }
    B.sent++;
    return true;
}
static void b_baud(void *x, uint32_t b) { B.baud = b; }
static bool b_start(void *x, const bc_radio_cfg_t *c) { B.starts++; return true; }
static void b_stop(void *x) { B.stops++; }
static bool b_update(void *x) { return true; }
static bool b_usb(void *x, const bc_usb_cfg_t *c) { return true; }
static void b_usb_stop(void *x) { B.usb_stops++; }
static bool b_type(void *x) { return true; }
static bool b_temp(void *x, float *c) { return false; }
static uint32_t b_heap(void *x) { return 0; }
static const bc_ops_t STUB = {b_send, b_baud, b_start, b_stop, b_update, b_usb, b_usb_stop, b_type, b_temp, b_heap, "test", true, NULL};

static const char *cmd(bc_ctl_t *c, const char *json)
{
    static uint8_t w[BC_WIRE_MAX];
    size_t n = bc_frame_encode(BC_T_CMD, 0, json, strlen(json), w, sizeof(w));
    bc_ctl_rx(c, w, n);
    return B.last;
}
#define HAS(s) (strstr(B.last, s) != NULL)

static void test_lab_rules(void)
{
    static bc_ctl_t c;
    bc_decoder_init(&seen);
    bc_ctl_init(&c, &STUB, 0);
    bc_ctl_radio_state(&c, BC_RADIO_READY, "test");

    // Nothing runs while the Lab is locked.
    const char *locked[] = {
        "{\"id\":1,\"op\":\"wifi.survey\"}", "{\"id\":1,\"op\":\"zigbee.survey\"}", "{\"id\":1,\"op\":\"usb.type\"}",
        "{\"id\":1,\"op\":\"wifi.capture\",\"channel\":6,\"bssid\":\"02:00:00:aa:00:01\"}",
        "{\"id\":1,\"op\":\"usb.test\",\"as\":\"keyboard\"}"};
    for (size_t i = 0; i < sizeof(locked) / sizeof(*locked); i++) {
        cmd(&c, locked[i]);
        CHECK(HAS("lab_closed"));
    }
    CHECK(B.starts == 0);
    cmd(&c, "{\"id\":2,\"op\":\"lab.open\",\"seconds\":901}");
    CHECK(HAS("bad_request"));
    cmd(&c, "{\"id\":2,\"op\":\"lab.open\",\"seconds\":900}");
    CHECK(HAS("\"ok\":true"));
    cmd(&c, "{\"id\":3,\"op\":\"lab.open\",\"seconds\":900}");
    CHECK(HAS("\"lab_open\""));

    // A capture always needs one real target.
    const char *no_target[] = {
        "{\"id\":4,\"op\":\"wifi.capture\",\"channel\":6}",
        "{\"id\":4,\"op\":\"wifi.capture\",\"channel\":6,\"bssid\":\"ff:ff:ff:ff:ff:ff\"}",
        "{\"id\":4,\"op\":\"wifi.capture\",\"bssid\":\"02:00:00:aa:00:01\"}",
        "{\"id\":4,\"op\":\"wifi.capture\",\"channel\":14,\"bssid\":\"02:00:00:aa:00:01\"}",
        "{\"id\":4,\"op\":\"zigbee.capture\",\"channel\":15}",
        "{\"id\":4,\"op\":\"zigbee.capture\",\"channel\":15,\"pan\":\"0xffff\"}"};
    for (size_t i = 0; i < sizeof(no_target) / sizeof(*no_target); i++) {
        cmd(&c, no_target[i]);
        CHECK(HAS("bad_request"));
    }
    CHECK(B.starts == 0);

    // Silence stops the job and locks the board.
    cmd(&c, "{\"id\":5,\"op\":\"wifi.survey\"}");
    CHECK(HAS("\"job\":1") && B.starts == 1);
    cmd(&c, "{\"id\":6,\"op\":\"zigbee.survey\"}");
    CHECK(HAS("busy"));
    bc_ctl_tick(&c, 4000);
    CHECK(c.lab_open);
    bc_ctl_tick(&c, 10000);
    CHECK(!c.lab_open && B.stops == 1);
    bc_radio_stats_t s = {.job = 1, .running = 0};
    bc_ctl_radio_stats(&c, &s);
    CHECK(HAS("phone_gone") && !c.job);

    // The time limit holds even with a chatty phone.
    cmd(&c, "{\"id\":7,\"op\":\"lab.open\",\"seconds\":900}");
    cmd(&c, "{\"id\":8,\"op\":\"usb.test\",\"as\":\"storage\"}");
    for (uint64_t t = 10000; t < 909000; t += 1000) {
        bc_ctl_tick(&c, t);
        cmd(&c, "{\"id\":9,\"op\":\"ping\"}");
        CHECK(c.lab_open);
    }
    bc_ctl_tick(&c, 910000);
    CHECK(!c.lab_open && !c.job && B.usb_stops == 1);

    // The line can be typed only after the computer accepted a keyboard.
    cmd(&c, "{\"id\":10,\"op\":\"lab.open\",\"seconds\":900}");
    cmd(&c, "{\"id\":11,\"op\":\"usb.test\",\"as\":\"keyboard\",\"vid\":\"0x046d\"}");
    cmd(&c, "{\"id\":12,\"op\":\"usb.type\"}");
    CHECK(HAS("not_ready"));
    bc_ctl_usb_event(&c, BC_USB_EV_SETUP);
    CHECK(HAS("reading") && HAS("0x046d"));
    bc_ctl_tick(&c, 915000);
    cmd(&c, "{\"id\":13,\"op\":\"ping\"}");
    CHECK(!strcmp(c.usb_phase, "refused"));
    bc_ctl_usb_event(&c, BC_USB_EV_MOUNTED);
    CHECK(HAS("accepted") && HAS("allowed"));
    cmd(&c, "{\"id\":14,\"op\":\"usb.type\"}");
    CHECK(HAS("\"ok\":true"));
    cmd(&c, "{\"id\":15,\"op\":\"lab.close\"}");

    // A speed the phone cannot use is undone.
    cmd(&c, "{\"id\":16,\"op\":\"link.baud\",\"baud\":3000000}");
    CHECK(B.baud == 3000000);
    bc_ctl_tick(&c, 918000);
    CHECK(B.baud == 921600);
    cmd(&c, "{\"id\":17,\"op\":\"link.baud\",\"baud\":123}");
    CHECK(HAS("bad_request"));

    // A radio that will not stop is not trusted until it reports in.
    cmd(&c, "{\"id\":18,\"op\":\"lab.open\",\"seconds\":900}");
    cmd(&c, "{\"id\":19,\"op\":\"wifi.survey\"}");
    cmd(&c, "{\"id\":20,\"op\":\"job.stop\"}");
    bc_ctl_tick(&c, 921100);
    CHECK(c.radio == BC_RADIO_OFFLINE && !c.job);
    bc_ctl_radio_stats(&c, &s);
    CHECK(c.radio == BC_RADIO_READY);

    // Dropped packets are counted.
    cmd(&c, "{\"id\":21,\"op\":\"wifi.capture\",\"channel\":6,\"bssid\":\"02:00:00:aa:00:01\"}");
    uint8_t rec[26] = {1, 6, 0xd0, 0, [12] = 10, [14] = 10};
    B.full = true;
    bc_ctl_radio_records(&c, rec, sizeof(rec));
    B.full = false;
    CHECK(c.lost == 1);
}

static void test_fuzz_ctl(void)
{
    static bc_ctl_t c;
    static const char *const WORDS[] = {
        "{", "}", "[", "]", "\"id\":1", ",", ":", "\"op\":\"wifi.survey\"", "\"channels\":[1,6]", "\"op\":\"usb.test\"",
        "\"as\":\"keyboard\"", "\"op\":\"lab.open\"", "\"seconds\":900", "null", "1e999", "-1", "\"bssid\":\"zz\"", "\\", "\"",
        "\"op\":\"hello\"", "\"op\":\"job.stop\"", "\"dwell_ms\":1.5", "\"channels\":[]", "\"op\":\"radio.update\""};
    bc_decoder_init(&seen);
    bc_ctl_init(&c, &STUB, 0);
    bc_ctl_radio_state(&c, BC_RADIO_READY, "test");
    for (int round = 0; round < 60000; round++) {
        char j[2048] = "{";
        for (int i = rand() % 12; i > 0; i--) {
            strcat(j, WORDS[(size_t)rand() % (sizeof(WORDS) / sizeof(*WORDS))]);
            strcat(j, rand() % 3 ? "," : "");
        }
        strcat(j, rand() % 2 ? "\"id\":1}" : "}");
        cmd(&c, j);
        uint8_t b[300];
        size_t n = (size_t)rand() % sizeof(b);
        for (size_t i = 0; i < n; i++) {
            b[i] = (uint8_t)(rand() % 4 ? rand() : 0);
        }
        uint8_t *m = exact(b, n);
        bc_ctl_radio_records(&c, m, n);
        free(m);
        bc_ctl_tick(&c, (uint64_t)round * 20);
    }
    char deep[1000];
    memset(deep, '[', sizeof(deep) - 1);
    deep[sizeof(deep) - 1] = 0;
    cmd(&c, deep);
    CHECK(HAS("bad_json"));
}

int main(void)
{
    srand(7);
    test_frames();
    test_wifi();
    test_zigbee();
    test_fuzz_air();
    test_lab_rules();
    test_fuzz_ctl();
    printf("core: %d checks passed\n", checks);
    return 0;
}
