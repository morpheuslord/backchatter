// RC522 reader (13.56 MHz) and the tags it can work with: MIFARE Classic,
// Ultralight and NTAG. Plain C over a few hardware functions, so the tests run
// the same code against a pretend reader.
//
// Cards with a processor (bank cards, transit cards, passports, DESFire) are
// named when they turn up and never talked to further.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    bool (*spi)(void *ctx, const uint8_t *tx, uint8_t *rx, size_t len); // one chip-select, mode 0
    void (*reset)(void *ctx, bool held);
    void (*sleep_ms)(void *ctx, int ms);
    uint64_t (*now_ms)(void *ctx);
    void *ctx;
} bc_rfid_io_t;

typedef enum { BC_RFID_SCAN, BC_RFID_READ, BC_RFID_WRITE } bc_rfid_what_t;
typedef enum {
    BC_TAG_MINI, BC_TAG_1K, BC_TAG_4K, BC_TAG_ULTRALIGHT, BC_TAG_ULTRALIGHT_EV1, BC_TAG_NTAG213,
    BC_TAG_NTAG215, BC_TAG_NTAG216, BC_TAG_SMARTCARD, BC_TAG_OTHER,
} bc_tag_kind_t;

#define BC_RFID_KEYS 16
#define BC_RFID_WRITES 16

typedef struct {
    uint32_t job;
    bc_rfid_what_t what;
    uint8_t uid[10], uid_len; // 0: any tag (not for writing)
    uint8_t keys[BC_RFID_KEYS][6], nkeys;
    bool key_b;    // writing: keys[0] is a B key
    bool trailers; // writing: sector trailers are allowed
    struct { uint8_t block, data[16], len; } write[BC_RFID_WRITES];
    uint8_t nwrite;
} bc_rfid_cfg_t;

typedef struct {
    uint8_t uid[10], uid_len, sak;
    uint16_t atqa;
    bc_tag_kind_t kind;
    uint16_t blocks;     // 16-byte blocks, or 4-byte pages
    uint8_t block_bytes; // 16, 4, or 0 when its memory is left alone
} bc_tag_t;

typedef enum { BC_RFID_TAG, BC_RFID_GONE, BC_RFID_BLOCK, BC_RFID_LOCKED, BC_RFID_WROTE, BC_RFID_END } bc_rfid_ev_kind_t;
typedef struct {
    bc_rfid_ev_kind_t kind;
    uint32_t job;
    bc_tag_t tag;       // TAG, GONE
    bool other;         // TAG: not the one this job is for, left alone
    uint16_t block;     // BLOCK, LOCKED, WROTE
    uint8_t data[16], len;
    uint8_t key[6];
    char key_type;      // 'A', 'B' or 0
    const char *result; // END: done, no_reader, no_tag, wrong_tag, not_supported, no_key, failed
} bc_rfid_ev_t;

// Returns the chip's version byte, or 0 if no reader answers.
uint8_t bc_rfid_probe(const bc_rfid_io_t *io);
// Runs one job to its end. stop() is asked often; emit() gets every event.
void bc_rfid_run(const bc_rfid_io_t *io, const bc_rfid_cfg_t *cfg, bool (*stop)(void *), void (*emit)(void *, const bc_rfid_ev_t *), void *ctx);

const char *bc_tag_name(bc_tag_kind_t kind);
int bc_rfid_sector(int block);
bool bc_rfid_is_trailer(int block);
// True if a sector trailer's access bits agree with their inverted copies. A
// sector with bits that don't is lost for good.
bool bc_rfid_trailer_ok(const uint8_t data[16]);
uint16_t bc_rfid_crc(const uint8_t *d, size_t n);
