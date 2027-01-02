#include "fake_rc522.h"
#include <string.h>

void fake_tag_classic(fake_tag_t *t)
{
    *t = (fake_tag_t){.uid = {0xde, 0xad, 0x10, 0x01}, .uid_len = 4, .sak = 0x08, .atqa = 0x0004};
    for (int s = 0; s < 16; s++) {
        uint8_t *b = t->mem + s * 64;
        memset(b + 48, 0xff, 6);
        memcpy(b + 54, "\xff\x07\x80\x69", 4);
        memset(b + 58, 0xff, 6);
    }
    memcpy(t->mem, t->uid, 4);
    t->mem[4] = t->uid[0] ^ t->uid[1] ^ t->uid[2] ^ t->uid[3];
    memcpy(t->mem + 16, "Door test card 1", 16);
    memcpy(t->mem + 5 * 64 + 48, "\x11\x22\x33\x44\x55\x66", 6); // sector 5 has keys of its own
    memcpy(t->mem + 5 * 64 + 58, "\x66\x55\x44\x33\x22\x11", 6);
}

void fake_tag_ntag213(fake_tag_t *t)
{
    *t = (fake_tag_t){.uid = {0x04, 1, 2, 3, 4, 5, 6}, .uid_len = 7, .atqa = 0x0044, .pages = 45, .version = {0, 4, 4, 2, 1, 0, 0x0f, 3}};
    memcpy(t->mem, "\x04\x01\x02\x8f\x03\x04\x05\x06\x04\x48\0\0\xe1\x10\x12\0", 16);
    memcpy(t->mem + 16, "\x03\x0b\xd1\x01\x07\x55\x04" "a.test\xfe", 14);
}

static void answer(fake_rc522_t *f, const uint8_t *d, size_t n, int odd_bits, bool crc)
{
    memcpy(f->fifo, d, n);
    if (crc) {
        uint16_t c = bc_rfid_crc(d, n);
        f->fifo[n++] = (uint8_t)c;
        f->fifo[n++] = (uint8_t)(c >> 8);
    }
    f->fifo_n = n;
    f->fifo_at = 0;
    f->reg[0x0c] = (uint8_t)odd_bits;
    f->reg[0x04] |= 0x30;
}
static void ack(fake_rc522_t *f, uint8_t code) { answer(f, &code, 1, 4, false); }

static void tag_hears(fake_rc522_t *f, const uint8_t *m, size_t n, int bits)
{
    fake_tag_t *t = f->tag;
    bool encrypted = f->reg[0x08] & 8;
    if (!t || (f->reg[0x14] & 3) != 3) {
        return;
    }
    if (n == 1 && bits == 7) {
        if ((m[0] == 0x26 && f->state == 1) || (m[0] == 0x52 && (f->state == 1 || f->state == 4))) {
            f->state = 2;
            f->level = 0;
            f->write_block = -1;
            f->authed_sector = -1;
            uint8_t a[2] = {(uint8_t)t->atqa, (uint8_t)(t->atqa >> 8)};
            answer(f, a, 2, 0, false);
        } else if (f->state > 1) {
            f->state = f->state == 4 ? 4 : 1; // an unexpected wake-up drops it
        }
        return;
    }
    if (f->state == 2) {
        int levels = t->uid_len == 7 ? 2 : 1;
        uint8_t part[5];
        if (levels == 2 && f->level == 0) {
            part[0] = 0x88;
            memcpy(part + 1, t->uid, 3);
        } else {
            memcpy(part, t->uid + (levels == 2 ? 3 : 0), 4);
        }
        part[4] = part[0] ^ part[1] ^ part[2] ^ part[3];
        uint8_t code = f->level ? 0x95 : 0x93;
        if (n == 2 && m[0] == code && m[1] == 0x20) {
            answer(f, part, 5, 0, false);
        } else if (n == 9 && m[0] == code && m[1] == 0x70 && !memcmp(m + 2, part, 5) && bc_rfid_crc(m, 9) == 0) {
            uint8_t sak = ++f->level < levels ? 0x04 : t->sak;
            f->state = f->level < levels ? 2 : 3;
            answer(f, &sak, 1, 0, true);
        } else {
            f->state = 1;
        }
        return;
    }
    if (f->state != 3 || n < 3 || bc_rfid_crc(m, n) != 0) {
        return;
    }
    n -= 2;
    if (m[0] == 0x50 && n == 2) {
        f->state = 4;
        return;
    }
    if (t->pages) {
        if (m[0] == 0x30 && n == 2 && m[1] < t->pages) {
            uint8_t d[16];
            for (int i = 0; i < 16; i++) {
                d[i] = t->mem[(m[1] * 4 + i) % (t->pages * 4)];
            }
            answer(f, d, 16, 0, true);
        } else if (m[0] == 0xa2 && n == 6 && m[1] >= 4 && m[1] < t->pages) {
            memcpy(t->mem + m[1] * 4, m + 2, 4);
            ack(f, 0x0a);
        } else if (m[0] == 0x60 && n == 1 && t->version[1]) {
            answer(f, t->version, 8, 0, true);
        } else {
            f->state = 1;
            ack(f, 0);
        }
        return;
    }
    if (!encrypted || f->authed_sector < 0) {
        f->state = 1; // in the clear, a Classic only takes the sign-in
        return;
    }
    if (f->write_block >= 0) {
        if (n == 16) {
            memcpy(t->mem + f->write_block * 16, m, 16);
            ack(f, 0x0a);
        } else {
            ack(f, 1);
        }
        f->write_block = -1;
    } else if (n == 2 && m[1] / 4 == f->authed_sector && m[0] == 0x30) {
        uint8_t d[16];
        memcpy(d, t->mem + m[1] * 16, 16);
        if (m[1] % 4 == 3) {
            memset(d, 0, 6);
        }
        answer(f, d, 16, 0, true);
    } else if (n == 2 && m[1] / 4 == f->authed_sector && m[0] == 0xa0 && m[1]) {
        f->write_block = m[1];
        ack(f, 0x0a);
    } else {
        f->state = 1;
        ack(f, 4);
    }
}

static void sign_in(fake_rc522_t *f)
{
    fake_tag_t *t = f->tag;
    const uint8_t *m = f->fifo;
    f->reg[0x04] |= 0x01; // the timer, unless it works out
    if (!t || t->pages || f->state != 3 || f->fifo_n != 12 || m[1] > 63) {
        return;
    }
    const uint8_t *key = t->mem + m[1] / 4 * 64 + 48 + (m[0] == 0x61 ? 10 : 0);
    if (!memcmp(m + 2, key, 6) && !memcmp(m + 8, t->uid + t->uid_len - 4, 4)) {
        f->reg[0x08] |= 8;
        f->reg[0x04] |= 0x10;
        f->authed_sector = m[1] / 4;
    } else {
        f->state = 1;
        f->authed_sector = -1;
    }
    f->fifo_n = 0;
}

static void write_reg(fake_rc522_t *f, uint8_t a, uint8_t v)
{
    switch (a) {
    case 0x01:
        if ((v & 15) == 0x0f) {
            uint8_t ver = f->reg[0x37];
            memset(f->reg, 0, sizeof(f->reg));
            f->reg[0x37] = ver;
            f->reg[0x14] = 0x80;
        } else if ((v & 15) == 0x0e) {
            sign_in(f);
        }
        f->reg[1] = v;
        return;
    case 0x04: // the top bit says whether the marked bits are set or cleared
        f->reg[4] = v & 0x80 ? f->reg[4] | (v & 0x7f) : f->reg[4] & ~v;
        return;
    case 0x08: f->reg[8] = (uint8_t)((v & ~8) | (f->reg[8] & v & 8)); return; // crypto can only be switched off
    case 0x09:
        if (f->fifo_n < 64) {
            f->fifo[f->fifo_n++] = v;
        }
        return;
    case 0x0a:
        if (v & 0x80) {
            f->fifo_n = f->fifo_at = 0;
        }
        return;
    case 0x0d:
        f->reg[a] = v & 0x7f;
        if (v & 0x80 && (f->reg[1] & 15) == 0x0c) {
            uint8_t m[64];
            size_t n = f->fifo_n;
            memcpy(m, f->fifo, n);
            f->fifo_n = 0;
            f->reg[4] |= 1;
            tag_hears(f, m, n, v & 7);
        }
        return;
    case 0x37: return;
    default: f->reg[a] = v;
    }
}

static bool spi(void *ctx, const uint8_t *tx, uint8_t *rx, size_t n)
{
    fake_rc522_t *f = ctx;
    uint8_t a = (tx[0] >> 1) & 0x3f;
    if (!f->fitted) {
        memset(rx, 0, n);
        return true;
    }
    if (!(tx[0] & 0x80)) {
        write_reg(f, a, tx[1]);
    } else if (a == 0x09) {
        rx[1] = f->fifo_at < f->fifo_n ? f->fifo[f->fifo_at++] : 0;
    } else if (a == 0x0a) {
        rx[1] = (uint8_t)(f->fifo_n - f->fifo_at);
    } else {
        rx[1] = f->reg[a];
    }
    return true;
}
static void reset(void *ctx, bool held)
{
    fake_rc522_t *f = ctx;
    if (held) {
        memset(f->reg, 0, sizeof(f->reg));
        f->reg[0x37] = 0x92;
    }
    f->state = 1;
}
static void sleep_ms(void *ctx, int ms) { ((fake_rc522_t *)ctx)->sleep(ms); }
static uint64_t now_ms(void *ctx) { return ((fake_rc522_t *)ctx)->now(); }

bc_rfid_io_t fake_rc522_io(fake_rc522_t *f)
{
    return (bc_rfid_io_t){.spi = spi, .reset = reset, .sleep_ms = sleep_ms, .now_ms = now_ms, .ctx = f};
}
