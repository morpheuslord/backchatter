// The display's screens. With a folder as argument, also saves each as a PBM picture.
#include "bc_ui.h"
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int checks;
#define CHECK(x) do { checks++; if (!(x)) { printf("FAILED %s:%d: %s\n", __FILE__, __LINE__, #x); exit(1); } } while (0)

static bc_ctl_t c;
static bc_ui_t u;
static const char *dir;
static int starts, stops;

static bool send(void *x, const uint8_t *w, size_t n, bool d) { return true; }
static void baud(void *x, uint32_t b) {}
static bool start(void *x, const bc_radio_cfg_t *r) { starts++; return true; }
static void stop(void *x) { stops++; }
static bool rfid(void *x, const bc_rfid_cfg_t *r) { starts++; return true; }
static bool temp(void *x, float *t) { return false; }
static uint32_t heap(void *x) { return 0; }

static void shot(const char *name)
{
    char path[200];
    bc_ui_draw(&u, &c);
    CHECK(!bc_ui_draw(&u, &c)); // nothing new, nothing to send
    if (!dir) {
        return;
    }
    snprintf(path, sizeof(path), "%s/%s.pbm", dir, name);
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    FILE *f = fd < 0 ? NULL : fdopen(fd, "w");
    CHECK(f);
    fprintf(f, "P1 128 64\n");
    for (int y = 0; y < 64; y++) {
        for (int x = 0; x < 128; x++) {
            fputs(u.picture[y / 8 * 128 + x] >> y % 8 & 1 ? "0 " : "1 ", f);
        }
        fputs("\n", f);
    }
    fclose(f);
}

static void hear(const uint8_t *frame, size_t n, int8_t rssi, uint8_t source)
{
    uint8_t b[300];
    bc_rec_t r = {.source = source, .channel = 6, .rssi = rssi, .orig_len = (uint16_t)n, .len = (uint16_t)n};
    memcpy(b, &r, sizeof(r));
    memcpy(b + sizeof(r), frame, n);
    bc_ctl_radio_records(&c, b, sizeof(r) + n);
}

int main(int argc, char **argv)
{
    static const bc_ops_t ops = {.send = send, .set_baud = baud, .radio_start = start, .radio_stop = stop, .rfid_start = rfid, .rfid_stop = stop,
                                 .temperature = temp, .free_heap = heap, .fw = "1.0.1"};
    dir = argc > 1 ? argv[1] : NULL;
    bc_ctl_init(&c, &ops, 0);
    bc_ctl_radio_state(&c, BC_RADIO_READY, "1.0.1");
    shot("1-locked");
    bc_ui_input(&u, &c, BC_UI_CONFIRM);
    bc_ui_input(&u, &c, BC_UI_CONFIRM);
    CHECK(u.screen == BC_UI_MENU && u.why && !starts); // the knob can't get past the Lab
    shot("2-refused");
    bc_ui_input(&u, &c, BC_UI_BACK);
    CHECK(!bc_ctl_local(&c, "{\"op\":\"lab.open\",\"seconds\":840}"));
    bc_ctl_parts(&c, 0x92, "ssd1306");
    shot("3-open");
    bc_ui_input(&u, &c, BC_UI_RIGHT);
    bc_ui_input(&u, &c, BC_UI_LEFT);
    CHECK(u.choice == 5);
    bc_ui_input(&u, &c, BC_UI_RIGHT);
    shot("4-menu");
    bc_ui_input(&u, &c, BC_UI_PUSH);
    CHECK(starts == 1 && c.job == BC_JOB_WIFI_SURVEY);
    shot("5-listening");
    bc_radio_stats_t s = {.job = 1, .running = 1};
    bc_ctl_radio_stats(&c, &s);
    for (int i = 0; i < 9; i++) {
        char name[20];
        uint8_t f[128];
        snprintf(name, sizeof(name), i == 3 ? "A very long name 3" : "Network %d", i);
        size_t n = bc_wifi_make_beacon(f, name, 6);
        uint8_t mac[6] = {2, 0, 0, 0, 0, (uint8_t)i};
        bc_wifi_sign(f, n, mac);
        hear(f, n, (int8_t)(-40 - 7 * i), BC_SRC_WIFI);
    }
    shot("6-networks");
    for (int i = 0; i < 20; i++) {
        bc_ui_input(&u, &c, BC_UI_RIGHT);
    }
    CHECK(u.scroll == 3);
    bc_ui_input(&u, &c, BC_UI_BACK);
    shot("7-home-busy");
    CHECK(c.job && u.screen == BC_UI_HOME);
    bc_ui_input(&u, &c, BC_UI_PUSH);
    bc_ui_input(&u, &c, BC_UI_CONFIRM);
    CHECK(stops == 1);
    s.running = 0;
    bc_ctl_radio_stats(&c, &s);
    shot("8-ended");
    CHECK(u.screen == BC_UI_RESULT);

    CHECK(!bc_ctl_local(&c, "{\"op\":\"sdr.spectrum\",\"center_hz\":2441000000,\"bins\":256}"));
    shot("9-waiting");
    CHECK(u.screen == BC_UI_JOB);
    c.spectra = 1;
    for (int i = 0; i < 256; i++) {
        int d = abs(i - 90) < 16 ? 60 : i == 200 ? 30 : 150;
        c.spectrum[i] = (uint8_t)(d + rand() % 12);
    }
    shot("10-spectrum");
    s = (bc_radio_stats_t){.job = 2};
    bc_ctl_radio_stats(&c, &s);
    CHECK(!bc_ctl_local(&c, "{\"op\":\"rfid.scan\"}"));
    bc_rfid_ev_t e = {.kind = BC_RFID_TAG, .job = 3, .tag = {.uid = {0xde, 0xad, 0x10, 1}, .uid_len = 4, .kind = BC_TAG_1K}};
    shot("11-hold");
    bc_ctl_rfid(&c, &e);
    shot("12-tag");

    // A knob: four changes a step, bounces in between, either way.
    bc_knob_t k = {.was = 3};
    int sum = 0;
    const uint8_t cw[] = {1, 3, 1, 0, 1, 0, 2, 3}, ccw[] = {2, 0, 1, 3};
    for (int n = 0; n < 5; n++) {
        for (size_t i = 0; i < sizeof(cw); i++) {
            sum += bc_knob_read(&k, cw[i] >> 1, cw[i] & 1);
        }
    }
    CHECK(sum == 5 || sum == -5);
    for (int n = 0; n < 5; n++) {
        for (size_t i = 0; i < sizeof(ccw); i++) {
            sum += bc_knob_read(&k, ccw[i] >> 1, ccw[i] & 1);
        }
    }
    CHECK(sum == 0);
    bc_button_t b = {0};
    int presses = 0;
    for (int i = 0; i < 200; i++) {
        presses += bc_button_read(&b, i < 100 && (i > 8 || i % 2));
    }
    CHECK(presses == 1);
    printf("ui: %d checks passed\n", checks);
    return 0;
}
