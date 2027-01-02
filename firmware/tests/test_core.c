// Unit and fuzz tests for the portable code. Built with AddressSanitizer.
#include "bc_air.h"
#include "bc_ctl.h"
#include "bc_frame.h"
#include <math.h>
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

    // TKIP for the group only, frame protection offered, WPS there and locked.
    static const char MIXED[] = "\0\1A\x30\x14\1\0\0\x0f\xac\2\1\0\0\x0f\xac\4\1\0\0\x0f\xac\2\x80\0"
                                "\xdd\x0e\0\x50\xf2\4\x10\x4a\0\1\x10\x10\x57\0\1\1";
    n = make_beacon(f, MIXED, sizeof(MIXED) - 1, true);
    CHECK(bc_wifi_parse_ap(f, n, &ap) && ap.ciphers == BC_CIPHER_CCMP && ap.group == BC_CIPHER_TKIP && ap.pmf == 1);
    CHECK(ap.rsn && ap.wps && ap.wps_locked && !ap.wpa1);
    static const char OLD[] = "\0\1A\xdd\x16\0\x50\xf2\1\1\0\0\x50\xf2\2\1\0\0\x50\xf2\0\1\0\0\x50\xf2\2";
    n = make_beacon(f, OLD, sizeof(OLD) - 1, true); // its devices use the group's cipher
    CHECK(bc_wifi_parse_ap(f, n, &ap) && ap.wpa1 && !ap.rsn && ap.ciphers == BC_CIPHER_TKIP && !ap.wps);

    // Logins, plain, with a priority, and with the HT field. Encrypted ones don't count.
    uint8_t login[60] = {0x08, 0x02};
    memcpy(login + 24, "\xaa\xaa\3\0\0\0\x88\x8e", 8);
    CHECK(bc_wifi_is_login(login, 32) && !bc_wifi_is_login(login, 31));
    login[0] = 0x88;
    CHECK(!bc_wifi_is_login(login, 60));
    memcpy(login + 26, "\xaa\xaa\3\0\0\0\x88\x8e", 8);
    login[24] = 0;
    CHECK(bc_wifi_is_login(login, 60));
    login[1] |= 0x80;
    memcpy(login + 30, "\xaa\xaa\3\0\0\0\x88\x8e", 8);
    CHECK(bc_wifi_is_login(login, 60));
    login[24] = 0x80; // bundled with other packets
    CHECK(!bc_wifi_is_login(login, 60));
    memcpy(login + 44, "\xaa\xaa\3\0\0\0\x88\x8e", 8);
    CHECK(bc_wifi_is_login(login, 52) && !bc_wifi_is_login(login, 51) && !bc_wifi_is_login(login, 25));
    login[1] |= 0x40;
    CHECK(!bc_wifi_is_login(login, 60));
    CHECK(bc_wifi_must_keep(BC_MODE_WIFI_CAPTURE, f, n) && !bc_wifi_must_keep(BC_MODE_WIFI_MONITOR, f, n));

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
        bc_wifi_is_login(f, n);
        bc_zb_pans(f, n, pans);
        bc_zb_matches(f, n, 7);
        bc_sta_t sta;
        bc_ble_info_t info;
        bc_wifi_parse_device(f, n, &sta);
        bc_ble_parse(f, n, &info);
        bc_ble_send_refused(f, n);
        if (bc_wifi_send_refused(f, n, any) == NULL) {
            bc_wifi_sign(f, n, any);
        }
        free(f);
    }
}

// ---- controller with a stub board ----

static struct { int sent, starts, stops, usb_stops; bool full; char last[8192]; uint32_t baud; bc_radio_cfg_t cfg; bc_rfid_cfg_t rfid; uint8_t samples[4200]; size_t samples_n, values; } B;
static bc_decoder_t seen;
static bool b_send(void *x, const uint8_t *w, size_t n, bool packet)
{
    if (packet && B.full) return false;
    bc_frame_t f;
    for (size_t i = 0; i < n; i++) {
        if (!bc_decoder_push(&seen, w[i], &f)) {
            continue;
        }
        if (f.type == BC_T_SAMPLES) {
            memcpy(B.samples, f.payload, f.len);
            B.samples_n = f.len;
            B.values += ((bc_sdr_head_t *)B.samples)->count;
        } else if (f.type != BC_T_PACKET) {
            memcpy(B.last, f.payload, f.len);
            B.last[f.len] = 0;
        }
    }
    B.sent++;
    return true;
}
static void b_baud(void *x, uint32_t b) { B.baud = b; }
static bool b_start(void *x, const bc_radio_cfg_t *c) { B.starts++; B.cfg = *c; return true; }
static void b_stop(void *x) { B.stops++; }
static bool b_update(void *x) { return true; }
static bool b_usb(void *x, const bc_usb_cfg_t *c) { return true; }
static void b_usb_stop(void *x) { B.usb_stops++; }
static bool b_type(void *x) { return true; }
static bool b_temp(void *x, float *c) { return false; }
static uint32_t b_heap(void *x) { return 0; }
static bool b_rfid(void *x, const bc_rfid_cfg_t *c) { B.rfid = *c; return true; }
static bool b_chip(void *x, bool sh1106) { return true; }
static const bc_ops_t STUB = {
    .send = b_send, .set_baud = b_baud, .radio_start = b_start, .radio_stop = b_stop, .radio_update = b_update, .usb_start = b_usb,
    .usb_stop = b_usb_stop, .usb_type = b_type, .rfid_start = b_rfid, .rfid_stop = b_stop, .display_chip = b_chip,
    .temperature = b_temp, .free_heap = b_heap, .fw = "test", .simulated = true,
};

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
        "{\"id\":1,\"op\":\"usb.test\",\"as\":\"keyboard\"}", "{\"id\":1,\"op\":\"wifi.devices\"}", "{\"id\":1,\"op\":\"wifi.monitor\"}",
        "{\"id\":1,\"op\":\"wifi.send\",\"kind\":\"probe\",\"channel\":1}", "{\"id\":1,\"op\":\"ble.scan\"}", "{\"id\":1,\"op\":\"ble.advertise\",\"name\":\"x\"}",
        "{\"id\":1,\"op\":\"ble.read\",\"address\":\"02:00:00:00:00:01\",\"addr_type\":\"public\"}", "{\"id\":1,\"op\":\"rfid.scan\"}", "{\"id\":1,\"op\":\"rfid.read\"}",
        "{\"id\":1,\"op\":\"rfid.write\"}", "{\"id\":1,\"op\":\"sdr.spectrum\",\"center_hz\":2440000000}", "{\"id\":1,\"op\":\"sdr.capture\",\"center_hz\":2440000000}"};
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

static size_t unhex(const char *h, uint8_t *out)
{
    size_t n = 0;
    for (; h[0] && h[1]; h += 2) {
        sscanf(h, "%2hhx", &out[n++]);
    }
    return n;
}

static void test_sending(void)
{
    const uint8_t to[6] = {2, 0, 0, 0xaa, 0, 1}, own[6] = {2, 0, 0, 0xbc, 0, 1};
    uint8_t f[64] = {0};
    memcpy(f + 4, to, 6);
    // No frame type that disconnects, reserves air time or answers for others.
    for (int b = 0; b < 256; b++) {
        f[0] = (uint8_t)b;
        memset(f + 24, 0, 40);
        bool ok = bc_wifi_send_refused(f, 44, to) == NULL;
        bool want = b == 0x40 || b == 0x50 || b == 0x80 || b == 0x08 || b == 0x48; // probe, answer, beacon, data, empty data
        CHECK(ok == want);
    }
    f[0] = 0xd0; // actions: only public ones without a channel switch, and vendor ones
    for (int cat = 0; cat < 256; cat++) {
        f[24] = (uint8_t)cat;
        f[25] = 9;
        CHECK((bc_wifi_send_refused(f, 44, to) == NULL) == (cat == 4 || cat == 127));
    }
    f[24] = 4; f[25] = 4;
    CHECK(bc_wifi_send_refused(f, 44, to));
    f[0] = 0x08;
    CHECK(!bc_wifi_send_refused(f, 44, to));
    f[9] ^= 1;
    CHECK(bc_wifi_send_refused(f, 44, to)); // someone else
    memset(f + 4, 0xff, 6);
    CHECK(bc_wifi_send_refused(f, 44, to)); // data to everyone
    uint8_t b[128];
    size_t n = bc_wifi_make_beacon(b, "Backchatter test", 6);
    bc_ap_t ap;
    CHECK(!bc_wifi_send_refused(b, n, to) && bc_wifi_parse_ap(b, n, &ap) && ap.channel == 6 && ap.ssid_len == 16);
    b[n++] = 37; b[n++] = 3; b[n++] = 1; b[n++] = 11; b[n++] = 1; // channel switch
    CHECK(bc_wifi_send_refused(b, n, to));
    CHECK(bc_wifi_send_refused(b, n - 1, to));
    n = bc_wifi_make_probe(b, to, "");
    CHECK(!bc_wifi_send_refused(b, n, to));
    b[2] = 0xff; b[3] = 0x7f;
    memcpy(b + 10, to, 6);
    bc_wifi_sign(b, n, own);
    CHECK(!b[2] && !b[3] && !memcmp(b + 10, own, 6));
}

static void test_ble(void)
{
    uint8_t d[40];
    bc_ble_info_t i;
    size_t n = unhex("020106" "05ffffff0102" "03030f18" "020af4" "05094c616231", d);
    bc_ble_parse(d, n, &i);
    CHECK(i.has_name && !strcmp(i.name, "Lab1") && i.company == 0xffff && i.tx == -12 && i.services == 1);
    CHECK(i.service[0].len == 2 && i.service[0].uuid[0] == 0x18 && i.service[0].uuid[1] == 0x0f);
    CHECK(!bc_ble_send_refused(d, n));
    const char *popups[] = {"0aff4c000f05c1000000ff", "06ff060003008f", "05ff750042ff", "06162cfe000102", "03032cfe"};
    for (size_t k = 0; k < sizeof(popups) / sizeof(*popups); k++) {
        CHECK(bc_ble_send_refused(d, unhex(popups[k], d)));
    }
    n = unhex("1aff4c000215000102030405060708090a0b0c0d0e0f00010002c5", d); // an iBeacon is only a beacon
    CHECK(!bc_ble_send_refused(d, n));
    CHECK(bc_ble_send_refused(d, n - 1));
}

static void test_spectrum(void)
{
    static bc_iq16_t s[8192];
    static uint8_t out[BC_BINS_MAX];
    for (size_t bins = 64; bins <= BC_BINS_MAX; bins *= 2) {
        for (int tone = -3; tone <= 3; tone += 2) { // eighths of the sample rate
            for (size_t k = 0; k < 8192; k++) {
                double turn = 2 * M_PI * tone / 8 * (double)(k % 8);
                s[k].i = (int16_t)(40 + lround(256 * cos(turn))); // with an offset, which must not show
                s[k].q = (int16_t)lround(256 * sin(turn));
            }
            CHECK(!bc_spectrum(s, 8192, bins, 512, out));
            size_t at = (size_t)((int)bins / 2 + tone * (int)bins / 8), best = 0;
            for (size_t k = 0; k < bins; k++) {
                best = out[k] < out[best] ? k : best;
            }
            CHECK(best == at);
            CHECK(out[at] >= 11 && out[at] <= 13); // half of full scale is -6 dB
            CHECK(out[bins / 2] > 90);
        }
    }
    s[5].i = 511;
    CHECK(bc_spectrum(s, 8192, 256, 512, out));
}

static void test_new_jobs(void)
{
    static bc_ctl_t c;
    bc_decoder_init(&seen);
    bc_ctl_init(&c, &STUB, 0);
    bc_ctl_radio_state(&c, BC_RADIO_READY, "test");
    cmd(&c, "{\"id\":1,\"op\":\"hello\"}");
    CHECK(HAS("\"sdr\":[{\"id\":1") && HAS("sdr.capture") && HAS("\"parts\":{\"rfid\":null"));
    cmd(&c, "{\"id\":1,\"op\":\"lab.open\",\"seconds\":900}");
    B.starts = 0;
    const char *bad[] = {
        "\"op\":\"wifi.monitor\",\"kinds\":[\"noise\"]", "\"op\":\"wifi.monitor\",\"kinds\":[]", "\"op\":\"wifi.monitor\",\"channel\":0",
        "\"op\":\"wifi.send\",\"kind\":\"beacon\",\"channel\":1", "\"op\":\"wifi.send\",\"kind\":\"probe\"",
        "\"op\":\"wifi.send\",\"kind\":\"probe\",\"channel\":1,\"count\":1000,\"every_ms\":100", "\"op\":\"wifi.send\",\"kind\":\"probe\",\"channel\":1,\"every_ms\":5",
        "\"op\":\"wifi.send\",\"kind\":\"raw\",\"channel\":1,\"frame\":\"8\"", "\"op\":\"ble.advertise\"", "\"op\":\"ble.advertise\",\"name\":\"a name that is too long to fit\"",
        "\"op\":\"ble.read\",\"address\":\"02:00:00:00:00:01\"", "\"op\":\"rfid.write\",\"blocks\":[{\"block\":4,\"data\":\"00\"}],\"uid\":\"01020304\"",
        "\"op\":\"rfid.write\",\"blocks\":[{\"block\":4,\"data\":\"00000000\"}]", "\"op\":\"rfid.write\",\"uid\":\"01020304\",\"blocks\":[{\"block\":0,\"data\":\"00000000\"}]",
        "\"op\":\"sdr.spectrum\",\"center_hz\":1000", "\"op\":\"sdr.spectrum\",\"center_hz\":2440000000,\"bins\":300",
        "\"op\":\"sdr.spectrum\",\"center_hz\":2440000000,\"bins\":2048,\"average\":9", "\"op\":\"sdr.spectrum\",\"center_hz\":2440000000,\"source\":2",
        "\"op\":\"sdr.capture\",\"center_hz\":2440000000,\"rate_hz\":5"};
    for (size_t i = 0; i < sizeof(bad) / sizeof(*bad); i++) {
        char j[300];
        snprintf(j, sizeof(j), "{\"id\":2,%s}", bad[i]);
        cmd(&c, j);
        CHECK(HAS("bad_request"));
    }
    // A disconnect frame, in hex: refused before it gets anywhere near the radio.
    cmd(&c, "{\"id\":3,\"op\":\"wifi.send\",\"kind\":\"raw\",\"channel\":1,\"target\":\"02:00:00:aa:00:01\",\"frame\":\"c0000000020000aa0001020000aa0001020000aa000100000700\"}");
    CHECK(HAS("refused") && HAS("disconnect") && B.starts == 0);
    cmd(&c, "{\"id\":4,\"op\":\"ble.advertise\",\"name\":\"Backchatter\",\"services\":[\"180f\"],\"data\":\"0102\"}");
    CHECK(HAS("\"job\":1") && B.cfg.mode == BC_MODE_BLE_ADVERTISE && B.cfg.len == 3 + 4 + 6 + 13);
    bc_radio_stats_t s = {.job = 1};
    bc_ctl_radio_stats(&c, &s);
    CHECK(HAS("\"result\":\"done\""));

    // Samples: one capture arrives in parts, the phone's link fills up, nothing is lost.
    cmd(&c, "{\"id\":5,\"op\":\"sdr.capture\",\"center_hz\":2440000000,\"rate_hz\":16000000,\"samples\":2500}");
    CHECK(HAS("\"job\":2") && B.cfg.rate == 2 && B.cfg.center_khz == 2440000 && B.cfg.samples == 2500);
    s = (bc_radio_stats_t){.job = 2, .running = 1};
    bc_ctl_radio_stats(&c, &s);
    static uint8_t m[sizeof(bc_iq_t) + 4000];
    B.values = 0;
    for (uint16_t at = 0; at < 2500; at += 1000) {
        bc_iq_t h = {.job = 2, .seq = 1, .offset = at, .count = at == 2000 ? 500 : 1000, .total = 2500};
        memcpy(m, &h, sizeof(h));
        for (uint32_t k = 0; k < h.count; k++) {
            uint32_t w = (uint32_t)(-3 & 0x3ff) | 511u << 10 | 0xabu << 20;
            memcpy(m + sizeof(h) + k * 4, &w, 4);
        }
        bc_ctl_radio_iq(&c, m, sizeof(h) + h.count * 4u);
    }
    B.full = true;
    bc_ctl_tick(&c, 10);
    CHECK(B.values == 0 && c.job);
    B.full = false;
    bc_ctl_tick(&c, 20);
    bc_iq16_t v;
    memcpy(&v, B.samples + sizeof(bc_sdr_head_t), sizeof(v));
    CHECK(B.values == 2500 && v.i == -3 && v.q == 511 && B.stops == 3 && c.phase == BC_PHASE_STOPPING);
    s.running = 0;
    bc_ctl_radio_stats(&c, &s);
    CHECK(HAS("\"result\":\"done\""));

    // RFID: what the command says is what the reader gets.
    cmd(&c, "{\"id\":6,\"op\":\"rfid.write\",\"uid\":\"deadbeef\",\"key\":\"a0a1a2a3a4a5\",\"key_type\":\"b\",\"blocks\":[{\"block\":4,\"data\":\"000102030405060708090a0b0c0d0e0f\"}]}");
    CHECK(HAS("\"job\":3") && B.rfid.uid_len == 4 && B.rfid.key_b && B.rfid.nwrite == 1 && B.rfid.write[0].data[15] == 15 && B.rfid.write[0].len == 16);
    bc_rfid_ev_t e = {.kind = BC_RFID_END, .job = 3, .result = "wrong_tag"};
    bc_ctl_rfid(&c, &e);
    CHECK(HAS("wrong_tag") && !c.job);
    // The board's own buttons follow the same rules.
    CHECK(!bc_ctl_local(&c, "{\"op\":\"wifi.survey\"}") && c.job);
    cmd(&c, "{\"id\":7,\"op\":\"lab.close\"}");
    s = (bc_radio_stats_t){.job = 4};
    bc_ctl_radio_stats(&c, &s);
    CHECK(!c.job && bc_ctl_local(&c, "{\"op\":\"wifi.survey\"}"));
}

static void test_fuzz_ctl(void)
{
    static bc_ctl_t c;
    static const char *const WORDS[] = {
        "{", "}", "[", "]", "\"id\":1", ",", ":", "\"op\":\"wifi.survey\"", "\"channels\":[1,6]", "\"op\":\"usb.test\"",
        "\"as\":\"keyboard\"", "\"op\":\"lab.open\"", "\"seconds\":900", "null", "1e999", "-1", "\"bssid\":\"zz\"", "\\", "\"",
        "\"op\":\"hello\"", "\"op\":\"job.stop\"", "\"dwell_ms\":1.5", "\"channels\":[]", "\"op\":\"radio.update\"",
        "\"op\":\"wifi.devices\"", "\"op\":\"wifi.monitor\"", "\"op\":\"wifi.send\"", "\"kind\":\"raw\"", "\"kind\":\"beacon\"", "\"ssid\":\"x\"",
        "\"frame\":\"80\"", "\"channel\":6", "\"op\":\"ble.scan\"", "\"op\":\"ble.read\"", "\"op\":\"ble.advertise\"", "\"raw\":\"020106\"",
        "\"address\":\"02:00:00:00:00:01\"", "\"addr_type\":\"random\"", "\"services\":[\"180f\",5]", "\"data\":\"00\"", "\"op\":\"rfid.read\"",
        "\"op\":\"rfid.write\"", "\"uid\":\"01020304\"", "\"keys\":[\"ffffffffffff\"]", "\"blocks\":[{\"block\":4,\"data\":\"00000000\"}]",
        "\"blocks\":7", "\"op\":\"sdr.spectrum\"", "\"op\":\"sdr.capture\"", "\"center_hz\":2440000000", "\"bins\":256", "\"op\":\"display.chip\""};
    bc_decoder_init(&seen);
    bc_ctl_init(&c, &STUB, 0);
    bc_ctl_radio_state(&c, BC_RADIO_READY, "test");
    for (int round = 0; round < 60000; round++) {
        char j[4096] = "{";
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
        bc_ctl_radio_iq(&c, m, n);
        free(m);
        if (round % 50 == 0 && c.job) { // end jobs, so that others get a turn
            bc_radio_stats_t s = {.job = c.job_id};
            bc_rfid_ev_t e = {.kind = BC_RFID_END, .job = c.job_id, .result = "done"};
            bc_ctl_radio_stats(&c, &s);
            bc_ctl_rfid(&c, &e);
        }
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
    test_sending();
    test_ble();
    test_spectrum();
    test_new_jobs();
    test_fuzz_ctl();
    printf("core: %d checks passed\n", checks);
    return 0;
}
