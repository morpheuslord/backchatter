// The RC522 driver against a pretend reader and pretend tags.
#include "fake_rc522.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int checks;
#define CHECK(x) do { checks++; if (!(x)) { printf("FAILED %s:%d: %s\n", __FILE__, __LINE__, #x); exit(1); } } while (0)

static uint64_t t_now;
static uint64_t now(void) { return t_now += 1; }
static void sleep_ms(int ms) { t_now += (uint64_t)ms; }
static fake_rc522_t rf = {.fitted = true, .now = now, .sleep = sleep_ms};
static bc_rfid_ev_t ev[400];
static int n, budget;
static bool stop(void *ctx) { return budget >= 0 && budget-- == 0; }
static void emit(void *ctx, const bc_rfid_ev_t *e) { CHECK(n < 400); ev[n++] = *e; }

static const char *run(const bc_rfid_cfg_t *c, int stops)
{
    bc_rfid_io_t io = fake_rc522_io(&rf);
    n = 0;
    budget = stops;
    bc_rfid_run(&io, c, stop, emit, NULL);
    CHECK(n && ev[n - 1].kind == BC_RFID_END && ev[n - 1].job == c->job);
    return ev[n - 1].result;
}
static int count(bc_rfid_ev_kind_t k)
{
    int c = 0;
    for (int i = 0; i < n; i++) {
        c += ev[i].kind == k;
    }
    return c;
}
#define IS(a, b) CHECK(!strcmp(a, b))

int main(void)
{
    fake_tag_t card, sticker;
    bc_rfid_cfg_t scan = {.job = 7, .what = BC_RFID_SCAN}, read = {.job = 8, .what = BC_RFID_READ};

    // ISO 14443-3 annex B examples
    CHECK(bc_rfid_crc((uint8_t[]){0, 0}, 2) == 0x1ea0);
    CHECK(bc_rfid_crc((uint8_t[]){0x12, 0x34}, 2) == 0xcf26);

    rf.fitted = false;
    IS(run(&scan, 5), "no_reader");
    rf.fitted = true;
    IS(run(&read, -1), "no_tag");

    fake_tag_classic(&card);
    rf.tag = &card;
    IS(run(&scan, 6), "done");
    CHECK(count(BC_RFID_TAG) == 1 && ev[0].tag.kind == BC_TAG_1K && ev[0].tag.uid_len == 4 && !memcmp(ev[0].tag.uid, card.uid, 4));

    IS(run(&read, -1), "done");
    CHECK(count(BC_RFID_BLOCK) == 60 && count(BC_RFID_LOCKED) == 4); // sector 5 stays shut
    CHECK(!memcmp(ev[2].data, "Door test card 1", 16) && ev[2].block == 1 && ev[2].key_type == 'A');
    memcpy(read.keys[0], "\x11\x22\x33\x44\x55\x66", 6);
    read.nkeys = 1;
    IS(run(&read, -1), "done");
    CHECK(count(BC_RFID_BLOCK) == 64 && count(BC_RFID_LOCKED) == 0);
    memcpy(read.keys[0], "\x66\x55\x44\x33\x22\x11", 6); // only the B key
    IS(run(&read, -1), "done");
    CHECK(count(BC_RFID_BLOCK) == 64);

    bc_rfid_cfg_t w = {.job = 9, .what = BC_RFID_WRITE, .uid_len = 4, .nkeys = 1, .nwrite = 2, .write = {{.len = 16}, {.len = 16}}};
    memcpy(w.uid, card.uid, 4);
    memset(w.keys[0], 0xff, 6);
    w.write[0].block = 4;
    memcpy(w.write[0].data, "changed by test!", 16);
    w.write[1].block = 9;
    IS(run(&w, -1), "done");
    CHECK(count(BC_RFID_WROTE) == 2 && !memcmp(card.mem + 64, "changed by test!", 16));
    fake_tag_t before = card;
    w.write[1].block = 0; // the maker's block: nothing at all is written
    memset(w.write[0].data, 1, 16);
    IS(run(&w, -1), "not_supported");
    w.write[1].block = 7; // trailer, not allowed
    IS(run(&w, -1), "not_supported");
    w.trailers = true; // allowed, but these access bits would ruin the sector
    IS(run(&w, -1), "not_supported");
    w.uid[0] ^= 1;
    IS(run(&w, -1), "wrong_tag");
    CHECK(n == 2 && ev[0].kind == BC_RFID_TAG && ev[0].other); // said once, then left alone
    CHECK(!memcmp(&before, &card, sizeof(card)));
    w.uid[0] ^= 1;
    w.nwrite = 1;
    w.write[0].block = 7;
    memcpy(w.write[0].data, "\1\2\3\4\5\6\xff\x07\x80\x69\xff\xff\xff\xff\xff\xff", 16);
    IS(run(&w, -1), "done");
    CHECK(!memcmp(card.mem + 7 * 16, "\1\2\3\4\5\6", 6));
    IS(run(&w, -1), "no_key");

    fake_tag_ntag213(&sticker);
    rf.tag = &sticker;
    IS(run(&read, -1), "done");
    CHECK(ev[0].tag.kind == BC_TAG_NTAG213 && ev[0].tag.uid_len == 7 && count(BC_RFID_BLOCK) == 45 && ev[5].len == 4);
    bc_rfid_cfg_t p = {.job = 10, .what = BC_RFID_WRITE, .uid_len = 7, .nwrite = 1, .write = {{.block = 39, .len = 4, .data = {1, 2, 3, 4}}}};
    memcpy(p.uid, sticker.uid, 7);
    IS(run(&p, -1), "done");
    CHECK(!memcmp(sticker.mem + 39 * 4, "\1\2\3\4", 4));
    p.write[0].len = 16; // a Classic block doesn't fit a page
    IS(run(&p, -1), "not_supported");
    p.write[0].len = 4;
    p.write[0].block = 42; // its password settings
    IS(run(&p, -1), "not_supported");
    memset(sticker.version, 0, 8);
    sticker.pages = 16;
    IS(run(&read, -1), "done"); // the first Ultralight doesn't know the version question
    CHECK(ev[0].tag.kind == BC_TAG_ULTRALIGHT && count(BC_RFID_BLOCK) == 16);

    fake_tag_classic(&card);
    card.sak = 0x20;
    rf.tag = &card;
    IS(run(&read, -1), "not_supported");
    CHECK(ev[0].tag.kind == BC_TAG_SMARTCARD && n == 2);
    card.sak = 0x28; // a bank or transit card that also has a Classic side
    IS(run(&read, -1), "not_supported");

    // Every trailer a maker ships passes, every single flipped access bit fails.
    uint8_t tr[16] = {0};
    memcpy(tr + 6, "\xff\x07\x80", 3);
    CHECK(bc_rfid_trailer_ok(tr));
    for (int b = 0; b < 24; b++) {
        tr[6 + b / 8] ^= (uint8_t)(1 << b % 8);
        CHECK(!bc_rfid_trailer_ok(tr));
        tr[6 + b / 8] ^= (uint8_t)(1 << b % 8);
    }
    printf("rfid: %d checks passed\n", checks);
    return 0;
}
