// A pretend RC522 with pretend tags, at register level, for the simulator and
// the tests. It follows the data sheets, not our driver, so that it can
// disagree with it.
#pragma once
#include "bc_rfid.h"

typedef struct {
    uint8_t uid[7], uid_len, sak;
    uint16_t atqa;
    uint8_t mem[1024];
    uint16_t pages;    // 0 for MIFARE Classic 1K
    uint8_t version[8]; // Ultralight and NTAG, version[1] set when it answers
} fake_tag_t;

typedef struct {
    bool fitted;
    fake_tag_t *tag; // on the reader now, or NULL
    uint64_t (*now)(void);
    void (*sleep)(int ms);
    uint8_t reg[64], fifo[64];
    size_t fifo_n, fifo_at;
    int state; // 0 off, 1 idle, 2 ready, 3 active, 4 halted
    int level;
    int authed_sector, write_block;
    bool auth_b;
} fake_rc522_t;

void fake_tag_classic(fake_tag_t *t);
void fake_tag_ntag213(fake_tag_t *t);
bc_rfid_io_t fake_rc522_io(fake_rc522_t *f);
