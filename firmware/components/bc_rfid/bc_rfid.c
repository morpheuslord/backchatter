#include "bc_rfid.h"
#include <string.h>

// RC522 registers, from NXP's MFRC522 data sheet, chapter 9.
enum {
    R_COMMAND = 0x01, R_IRQ = 0x04, R_ERROR = 0x06, R_STATUS2 = 0x08, R_FIFO = 0x09, R_FIFO_LEVEL = 0x0a,
    R_CONTROL = 0x0c, R_BIT_FRAMING = 0x0d, R_COLL = 0x0e, R_MODE = 0x11, R_TX_MODE = 0x12, R_RX_MODE = 0x13,
    R_TX_CONTROL = 0x14, R_TX_ASK = 0x15, R_RF_CFG = 0x26, R_T_MODE = 0x2a, R_T_PRESCALER = 0x2b,
    R_T_RELOAD_H = 0x2c, R_T_RELOAD_L = 0x2d, R_VERSION = 0x37,
};
enum { C_IDLE = 0x00, C_TRANSCEIVE = 0x0c, C_AUTH = 0x0e, C_RESET = 0x0f };
enum { PICC_REQA = 0x26, PICC_WUPA = 0x52, PICC_HALT = 0x50, PICC_READ = 0x30, PICC_AUTH_A = 0x60, PICC_AUTH_B = 0x61,
       PICC_WRITE = 0xa0, PICC_WRITE_PAGE = 0xa2, PICC_VERSION = 0x60 };
#define ACK 0x0a

// Keys that makers ship tags with. Tags that still use them are open to anyone.
static const uint8_t FACTORY_KEYS[][6] = {
    {0xff, 0xff, 0xff, 0xff, 0xff, 0xff}, {0xa0, 0xa1, 0xa2, 0xa3, 0xa4, 0xa5}, {0xd3, 0xf7, 0xd3, 0xf7, 0xd3, 0xf7},
    {0xb0, 0xb1, 0xb2, 0xb3, 0xb4, 0xb5}, {0, 0, 0, 0, 0, 0},
};
#define NFACTORY (sizeof(FACTORY_KEYS) / 6)

static void wr(const bc_rfid_io_t *io, uint8_t reg, uint8_t v)
{
    uint8_t tx[2] = {(uint8_t)(reg << 1), v}, rx[2];
    io->spi(io->ctx, tx, rx, 2);
}

static uint8_t rd(const bc_rfid_io_t *io, uint8_t reg)
{
    uint8_t tx[2] = {(uint8_t)(0x80 | reg << 1), 0}, rx[2] = {0};
    return io->spi(io->ctx, tx, rx, 2) ? rx[1] : 0;
}

uint16_t bc_rfid_crc(const uint8_t *d, size_t n)
{
    uint16_t crc = 0x6363;
    while (n--) {
        uint8_t b = (uint8_t)(*d++ ^ crc);
        b ^= (uint8_t)(b << 4);
        crc = (uint16_t)((crc >> 8) ^ (b << 8) ^ (b << 3) ^ (b >> 4));
    }
    return crc;
}

uint8_t bc_rfid_probe(const bc_rfid_io_t *io)
{
    io->reset(io->ctx, true);
    io->sleep_ms(io->ctx, 2);
    io->reset(io->ctx, false);
    io->sleep_ms(io->ctx, 50);
    uint8_t v = rd(io, R_VERSION);
    // An empty socket reads as all zeros or all ones. Check that a register holds a value too.
    if (v == 0 || v == 0xff) {
        return 0;
    }
    for (int i = 0; i < 2; i++) {
        uint8_t want = i ? 0x5a : 0xa5;
        wr(io, R_T_RELOAD_L, want);
        if (rd(io, R_T_RELOAD_L) != want) {
            return 0;
        }
    }
    return v;
}

static void antenna(const bc_rfid_io_t *io, bool on)
{
    uint8_t v = rd(io, R_TX_CONTROL);
    wr(io, R_TX_CONTROL, on ? v | 3 : v & ~3);
}

static void start(const bc_rfid_io_t *io)
{
    wr(io, R_COMMAND, C_RESET);
    io->sleep_ms(io->ctx, 50);
    wr(io, R_TX_MODE, 0);
    wr(io, R_RX_MODE, 0);
    wr(io, R_T_MODE, 0x80); // timer starts when sending ends, 25 us steps
    wr(io, R_T_PRESCALER, 0xa9);
    wr(io, R_T_RELOAD_H, 0x03); // 25 ms
    wr(io, R_T_RELOAD_L, 0xe8);
    wr(io, R_TX_ASK, 0x40);
    wr(io, R_MODE, 0x3d);
    wr(io, R_RF_CFG, 0x60); // 43 dB, for small key fobs
    antenna(io, true);
    io->sleep_ms(io->ctx, 5);
}

// Sends and collects the answer. Returns its length in bits, or -1.
static int exchange(const bc_rfid_io_t *io, uint8_t cmd, const uint8_t *tx, size_t n, int last_bits, uint8_t *rx, size_t cap)
{
    wr(io, R_COMMAND, C_IDLE);
    wr(io, R_IRQ, 0x7f);
    wr(io, R_FIFO_LEVEL, 0x80);
    for (size_t i = 0; i < n; i++) {
        wr(io, R_FIFO, tx[i]);
    }
    wr(io, R_BIT_FRAMING, (uint8_t)last_bits);
    wr(io, R_COMMAND, cmd);
    if (cmd == C_TRANSCEIVE) {
        wr(io, R_BIT_FRAMING, (uint8_t)(last_bits | 0x80));
    }
    uint8_t done = cmd == C_AUTH ? 0x10 : 0x30, irq = 0;
    uint64_t until = io->now_ms(io->ctx) + 40;
    do {
        irq = rd(io, R_IRQ);
    } while (!(irq & (done | 1)) && io->now_ms(io->ctx) < until);
    wr(io, R_BIT_FRAMING, (uint8_t)last_bits);
    if (!(irq & done) || (rd(io, R_ERROR) & 0x1b)) { // overflow, collision, parity, protocol
        return -1;
    }
    if (cmd == C_AUTH) {
        return 0;
    }
    size_t got = rd(io, R_FIFO_LEVEL);
    int bits = rd(io, R_CONTROL) & 7;
    if (got == 0 || got > cap) {
        return -1;
    }
    for (size_t i = 0; i < got; i++) {
        rx[i] = rd(io, R_FIFO);
    }
    return (int)(got * 8) - (bits ? 8 - bits : 0);
}

// With checksums. Returns the number of data bytes, or -1.
static int talk(const bc_rfid_io_t *io, const uint8_t *tx, size_t n, uint8_t *rx, size_t cap)
{
    uint8_t out[20], in[20];
    memcpy(out, tx, n);
    uint16_t crc = bc_rfid_crc(tx, n);
    out[n] = (uint8_t)crc;
    out[n + 1] = (uint8_t)(crc >> 8);
    int bits = exchange(io, C_TRANSCEIVE, out, n + 2, 0, in, sizeof(in));
    if (bits < 24 || bits % 8) {
        return -1;
    }
    size_t got = (size_t)bits / 8 - 2;
    if (got > cap || bc_rfid_crc(in, got) != (uint16_t)(in[got] | in[got + 1] << 8)) {
        return -1;
    }
    memcpy(rx, in, got);
    return (int)got;
}

static bool talk_ack(const bc_rfid_io_t *io, const uint8_t *tx, size_t n)
{
    uint8_t out[20], in[20];
    memcpy(out, tx, n);
    uint16_t crc = bc_rfid_crc(tx, n);
    out[n] = (uint8_t)crc;
    out[n + 1] = (uint8_t)(crc >> 8);
    return exchange(io, C_TRANSCEIVE, out, n + 2, 0, in, sizeof(in)) == 4 && (in[0] & 0x0f) == ACK;
}

static void halt(const bc_rfid_io_t *io)
{
    uint8_t out[4] = {PICC_HALT, 0}, in[20];
    uint16_t crc = bc_rfid_crc(out, 2);
    out[2] = (uint8_t)crc;
    out[3] = (uint8_t)(crc >> 8);
    exchange(io, C_TRANSCEIVE, out, 4, 0, in, sizeof(in)); // silence means yes
    wr(io, R_STATUS2, rd(io, R_STATUS2) & ~0x08);          // crypto off
}

// Wakes a tag and picks it. One tag at a time: two at once collide and fail.
static bool pick(const bc_rfid_io_t *io, bc_tag_t *t)
{
    static const uint8_t LEVEL[] = {0x93, 0x95, 0x97};
    uint8_t rx[20], wake = PICC_WUPA;
    memset(t, 0, sizeof(*t));
    wr(io, R_STATUS2, rd(io, R_STATUS2) & ~0x08);
    wr(io, R_COLL, 0x80);
    if (exchange(io, C_TRANSCEIVE, &wake, 1, 7, rx, sizeof(rx)) != 16) {
        return false;
    }
    t->atqa = (uint16_t)(rx[0] | rx[1] << 8);
    for (int level = 0; level < 3; level++) {
        uint8_t ask[2] = {LEVEL[level], 0x20};
        if (exchange(io, C_TRANSCEIVE, ask, 2, 0, rx, sizeof(rx)) != 40 || (rx[0] ^ rx[1] ^ rx[2] ^ rx[3]) != rx[4]) {
            return false;
        }
        uint8_t sel[7] = {LEVEL[level], 0x70, rx[0], rx[1], rx[2], rx[3], rx[4]}, sak;
        if (talk(io, sel, 7, &sak, 1) != 1) {
            return false;
        }
        bool more = sak & 0x04;
        if (more && sel[2] != 0x88) {
            return false;
        }
        memcpy(t->uid + t->uid_len, sel + (more ? 3 : 2), more ? 3 : 4);
        t->uid_len += more ? 3 : 4;
        if (!more) {
            t->sak = sak;
            return true;
        }
    }
    return false;
}

static bool pick_same(const bc_rfid_io_t *io, const bc_tag_t *want)
{
    bc_tag_t t;
    for (int i = 0; i < 3; i++) {
        if (pick(io, &t)) {
            return t.uid_len == want->uid_len && !memcmp(t.uid, want->uid, t.uid_len);
        }
    }
    return false;
}

static void classify(const bc_rfid_io_t *io, bc_tag_t *t)
{
    t->kind = BC_TAG_OTHER;
    if (t->sak & 0x20) {
        t->kind = BC_TAG_SMARTCARD;
        return;
    }
    switch (t->sak) {
    case 0x09: t->kind = BC_TAG_MINI; t->blocks = 20; break;
    case 0x08: case 0x88: t->kind = BC_TAG_1K; t->blocks = 64; break;
    case 0x18: t->kind = BC_TAG_4K; t->blocks = 256; break;
    case 0x00: {
        uint8_t ask = PICC_VERSION, v[8];
        t->kind = BC_TAG_ULTRALIGHT;
        t->blocks = 16;
        if (talk(io, &ask, 1, v, sizeof(v)) == 8) {
            if (v[2] == 4 && (v[6] == 0x0f || v[6] == 0x11 || v[6] == 0x13)) {
                t->kind = v[6] == 0x0f ? BC_TAG_NTAG213 : v[6] == 0x11 ? BC_TAG_NTAG215 : BC_TAG_NTAG216;
                t->blocks = v[6] == 0x0f ? 45 : v[6] == 0x11 ? 135 : 231;
            } else if (v[2] == 3 && (v[6] == 0x0b || v[6] == 0x0e)) {
                t->kind = BC_TAG_ULTRALIGHT_EV1;
                t->blocks = v[6] == 0x0b ? 20 : 41;
            }
        } else {
            pick_same(io, t); // old ones go quiet when asked
        }
        break;
    }
    default: return;
    }
    t->block_bytes = t->kind <= BC_TAG_4K ? 16 : 4;
}

const char *bc_tag_name(bc_tag_kind_t k)
{
    static const char *const NAME[] = {"mifare-mini", "mifare-1k", "mifare-4k", "ultralight", "ultralight-ev1", "ntag213",
                                       "ntag215", "ntag216", "smartcard", "other"};
    return NAME[k];
}

int bc_rfid_sector(int block) { return block < 128 ? block / 4 : 32 + (block - 128) / 16; }
bool bc_rfid_is_trailer(int block) { return block < 128 ? block % 4 == 3 : block % 16 == 15; }

bool bc_rfid_trailer_ok(const uint8_t d[16])
{
    uint8_t c1 = d[7] >> 4, c2 = d[8] & 15, c3 = d[8] >> 4;
    return (d[6] & 15) == (~c1 & 15) && d[6] >> 4 == (~c2 & 15) && (d[7] & 15) == (~c3 & 15);
}

static bool unlock(const bc_rfid_io_t *io, const bc_tag_t *t, uint8_t block, const uint8_t key[6], char type)
{
    uint8_t msg[12] = {type == 'B' ? PICC_AUTH_B : PICC_AUTH_A, block};
    memcpy(msg + 2, key, 6);
    memcpy(msg + 8, t->uid + t->uid_len - 4, 4);
    return exchange(io, C_AUTH, msg, 12, 0, NULL, 0) == 0 && (rd(io, R_STATUS2) & 0x08);
}

static bool read16(const bc_rfid_io_t *io, uint8_t block, uint8_t out[16])
{
    uint8_t msg[2] = {PICC_READ, block};
    return talk(io, msg, 2, out, 16) == 16;
}

// ---- jobs ----

typedef struct {
    const bc_rfid_io_t *io;
    const bc_rfid_cfg_t *cfg;
    bool (*stop)(void *);
    void (*emit)(void *, const bc_rfid_ev_t *);
    void *ctx;
    bc_tag_t tag;
} run_t;

static void say(run_t *r, bc_rfid_ev_t ev)
{
    ev.job = r->cfg->job;
    r->emit(r->ctx, &ev);
}

static void scan(run_t *r)
{
    bc_tag_t t;
    bool here = false;
    int misses = 0;
    while (!r->stop(r->ctx)) {
        if (pick(r->io, &t)) {
            misses = 0;
            if (!here || t.uid_len != r->tag.uid_len || memcmp(t.uid, r->tag.uid, t.uid_len)) {
                classify(r->io, &t);
                r->tag = t;
                here = true;
                say(r, (bc_rfid_ev_t){.kind = BC_RFID_TAG, .tag = t});
            }
            halt(r->io);
        } else if (here && ++misses >= 3) {
            here = false;
            say(r, (bc_rfid_ev_t){.kind = BC_RFID_GONE, .tag = r->tag});
        }
        r->io->sleep_ms(r->io->ctx, 100);
    }
}

static const char *wait_tag(run_t *r)
{
    const bc_rfid_cfg_t *c = r->cfg;
    uint64_t until = r->io->now_ms(r->io->ctx) + 30000;
    bc_tag_t other = {0}; // the last tag that isn't the wanted one
    while (!r->stop(r->ctx) && r->io->now_ms(r->io->ctx) < until) {
        if (pick(r->io, &r->tag)) {
            if (c->uid_len && (c->uid_len != r->tag.uid_len || memcmp(c->uid, r->tag.uid, c->uid_len))) {
                if (other.uid_len != r->tag.uid_len || memcmp(other.uid, r->tag.uid, other.uid_len)) {
                    other = r->tag;
                    classify(r->io, &other);
                    say(r, (bc_rfid_ev_t){.kind = BC_RFID_TAG, .tag = other, .other = true});
                }
                halt(r->io);
            } else {
                classify(r->io, &r->tag);
                say(r, (bc_rfid_ev_t){.kind = BC_RFID_TAG, .tag = r->tag});
                return r->tag.block_bytes ? NULL : "not_supported";
            }
        }
        r->io->sleep_ms(r->io->ctx, 100);
    }
    return other.uid_len ? "wrong_tag" : "no_tag";
}

// The given keys come first, then the factory ones.
static const uint8_t *key_at(const bc_rfid_cfg_t *c, size_t i)
{
    return i < c->nkeys ? c->keys[i] : i - c->nkeys < NFACTORY ? FACTORY_KEYS[i - c->nkeys] : NULL;
}

static const char *read_classic(run_t *r)
{
    uint8_t last[6];
    bool have_last = false, any = false;
    for (int first = 0; first < r->tag.blocks;) {
        int n = first < 128 ? 4 : 16;
        uint32_t todo = (1u << n) - 1;
        for (int type = 'A'; type <= 'B' && todo; type++) {
            for (size_t i = 0; todo; i++) {
                const uint8_t *key = i == 0 ? (have_last ? last : key_at(r->cfg, 0)) : key_at(r->cfg, i - 1);
                if (!key) {
                    break;
                }
                if (r->stop(r->ctx)) {
                    return "stopped";
                }
                if (!unlock(r->io, &r->tag, (uint8_t)first, key, (char)type)) {
                    if (!pick_same(r->io, &r->tag)) {
                        return "no_tag";
                    }
                    continue;
                }
                bc_rfid_ev_t ev = {.kind = BC_RFID_BLOCK, .len = 16, .key_type = (char)type};
                memcpy(ev.key, key, 6);
                memcpy(last, ev.key, 6);
                have_last = any = true;
                for (int b = 0; b < n; b++) {
                    if (!(todo & 1u << b)) {
                        continue;
                    }
                    ev.block = (uint16_t)(first + b);
                    if (read16(r->io, (uint8_t)ev.block, ev.data)) {
                        todo &= ~(1u << b);
                        say(r, ev);
                    } else if (!pick_same(r->io, &r->tag)) {
                        return "no_tag";
                    } else if (!unlock(r->io, &r->tag, (uint8_t)first, last, (char)type)) {
                        return "failed";
                    }
                }
                // Before the next sector or key the tag must be picked afresh.
                if (!pick_same(r->io, &r->tag)) {
                    return "no_tag";
                }
                break; // this key type is settled; the other may read more
            }
        }
        for (int b = 0; b < n; b++) {
            if (todo & 1u << b) {
                say(r, (bc_rfid_ev_t){.kind = BC_RFID_LOCKED, .block = (uint16_t)(first + b)});
            }
        }
        first += n;
    }
    return any ? "done" : "no_key";
}

static const char *read_pages(run_t *r)
{
    for (int page = 0; page < r->tag.blocks; page++) {
        uint8_t four[16]; // a read returns four pages
        if (r->stop(r->ctx)) {
            return "stopped";
        }
        if (read16(r->io, (uint8_t)page, four)) {
            bc_rfid_ev_t ev = {.kind = BC_RFID_BLOCK, .block = (uint16_t)page, .len = 4};
            memcpy(ev.data, four, 4);
            say(r, ev);
        } else {
            if (!pick_same(r->io, &r->tag)) {
                return "no_tag";
            }
            say(r, (bc_rfid_ev_t){.kind = BC_RFID_LOCKED, .block = (uint16_t)page});
        }
    }
    return "done";
}

// Pages after these hold locks and passwords that can't be undone.
static int last_user_page(const bc_tag_t *t)
{
    return t->kind == BC_TAG_NTAG213 ? 39 : t->kind == BC_TAG_NTAG215 ? 129 : t->kind == BC_TAG_NTAG216 ? 225 : t->blocks == 41 ? 35 : 15;
}

static const char *write_blocks(run_t *r)
{
    const bc_rfid_cfg_t *c = r->cfg;
    bool classic = r->tag.block_bytes == 16;
    // Look at every block before changing the first one.
    for (int i = 0; i < c->nwrite; i++) {
        int b = c->write[i].block;
        if (c->write[i].len != r->tag.block_bytes || (classic ? b == 0 || b >= r->tag.blocks || (bc_rfid_is_trailer(b) && !(c->trailers && bc_rfid_trailer_ok(c->write[i].data)))
                    : b < 4 || b > last_user_page(&r->tag))) {
            return "not_supported";
        }
    }
    for (int i = 0; i < c->nwrite; i++) {
        uint8_t b = c->write[i].block, back[16];
        const uint8_t *data = c->write[i].data;
        if (r->stop(r->ctx)) {
            return "stopped";
        }
        size_t check = classic ? 16 : 4;
        if (classic) {
            char type = c->key_b ? 'B' : 'A';
            if (!unlock(r->io, &r->tag, b, c->keys[0], type)) {
                return pick_same(r->io, &r->tag) ? "no_key" : "no_tag";
            }
            uint8_t ask[2] = {PICC_WRITE, b};
            if (!talk_ack(r->io, ask, 2) || !talk_ack(r->io, data, 16)) {
                return "failed";
            }
        } else {
            uint8_t ask[6] = {PICC_WRITE_PAGE, b, data[0], data[1], data[2], data[3]};
            if (!talk_ack(r->io, ask, 6)) {
                return "failed";
            }
        }
        // Keys can't be read back, so a trailer is checked by its access bits.
        bool trailer = classic && bc_rfid_is_trailer(b);
        if (!trailer && (!read16(r->io, b, back) || memcmp(back, data, check))) {
            return "failed";
        }
        bc_rfid_ev_t ev = {.kind = BC_RFID_WROTE, .block = b, .len = (uint8_t)check};
        memcpy(ev.data, data, check);
        say(r, ev);
        if (classic && !pick_same(r->io, &r->tag)) {
            return i + 1 == c->nwrite ? "done" : "no_tag";
        }
    }
    return "done";
}

void bc_rfid_run(const bc_rfid_io_t *io, const bc_rfid_cfg_t *cfg, bool (*stop)(void *), void (*emit)(void *, const bc_rfid_ev_t *), void *ctx)
{
    run_t r = {.io = io, .cfg = cfg, .stop = stop, .emit = emit, .ctx = ctx};
    const char *result = "no_reader";
    if (bc_rfid_probe(io)) {
        start(io);
        if (cfg->what == BC_RFID_SCAN) {
            scan(&r);
            result = "done";
        } else if (!(result = wait_tag(&r))) {
            result = cfg->what == BC_RFID_WRITE ? write_blocks(&r) : r.tag.block_bytes == 16 ? read_classic(&r) : read_pages(&r);
        }
        halt(io);
        antenna(io, false);
    }
    say(&r, (bc_rfid_ev_t){.kind = BC_RFID_END, .result = result});
}
