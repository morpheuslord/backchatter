#include "bc_frame.h"
#include <string.h>

uint32_t bc_crc32(uint32_t crc, const void *data, size_t len)
{
    const uint8_t *p = data;
    crc = ~crc;
    while (len--) {
        crc ^= *p++;
        for (int i = 0; i < 8; i++) {
            crc = (crc >> 1) ^ (0xEDB88320u & (0u - (crc & 1)));
        }
    }
    return ~crc;
}

typedef struct {
    uint8_t *out;
    size_t code_at, at;
    uint8_t code;
} cobs_t;

static void cobs_put(cobs_t *c, const void *data, size_t len)
{
    const uint8_t *p = data;
    while (len--) {
        // Open a new block only when more data follows a full one.
        if (c->code == 0xff) {
            c->out[c->code_at] = c->code;
            c->code_at = c->at++;
            c->code = 1;
        }
        if (*p) {
            c->out[c->at++] = *p;
            c->code++;
        } else {
            c->out[c->code_at] = c->code;
            c->code_at = c->at++;
            c->code = 1;
        }
        p++;
    }
}

size_t bc_frame_encode(uint8_t type, uint16_t seq, const void *payload, size_t len,
                       uint8_t *out, size_t out_cap)
{
    size_t raw = 8 + len;
    if (len > BC_MAX_PAYLOAD || out_cap < raw + raw / 254 + 2) {
        return 0;
    }
    uint8_t head[4] = {BC_PROTO_VERSION, type, (uint8_t)seq, (uint8_t)(seq >> 8)};
    uint32_t crc = bc_crc32(bc_crc32(0, head, 4), payload, len);
    uint8_t tail[4] = {(uint8_t)crc, (uint8_t)(crc >> 8), (uint8_t)(crc >> 16), (uint8_t)(crc >> 24)};
    cobs_t c = {.out = out, .code_at = 0, .at = 1, .code = 1};
    cobs_put(&c, head, 4);
    cobs_put(&c, payload, len);
    cobs_put(&c, tail, 4);
    out[c.code_at] = c.code;
    out[c.at++] = 0;
    return c.at;
}

void bc_decoder_init(bc_decoder_t *d)
{
    memset(d, 0, sizeof(*d));
}

// Decodes in place. Returns the decoded length, or 0 if malformed.
static size_t cobs_decode(uint8_t *b, size_t len)
{
    size_t in = 0, out = 0;
    while (in < len) {
        uint8_t code = b[in++];
        if (code == 0 || in + code - 1 > len) {
            return 0;
        }
        for (uint8_t i = 1; i < code; i++) {
            b[out++] = b[in++];
        }
        if (code != 0xff && in < len) {
            b[out++] = 0;
        }
    }
    return out;
}

bool bc_decoder_push(bc_decoder_t *d, uint8_t byte, bc_frame_t *out)
{
    if (byte != 0) {
        if (d->len < sizeof(d->buf)) {
            d->buf[d->len++] = byte;
        } else {
            d->overflow = true;
        }
        return false;
    }
    size_t wire = d->len;
    bool overflow = d->overflow;
    d->len = 0;
    d->overflow = false;
    if (wire == 0) {
        return false; // idle zeros between frames are fine
    }
    size_t n = overflow ? 0 : cobs_decode(d->buf, wire);
    if (n < 8 || n > BC_RAW_MAX || d->buf[0] != BC_PROTO_VERSION) {
        d->bad++;
        return false;
    }
    const uint8_t *t = d->buf + n - 4;
    uint32_t crc = t[0] | (uint32_t)t[1] << 8 | (uint32_t)t[2] << 16 | (uint32_t)t[3] << 24;
    if (crc != bc_crc32(0, d->buf, n - 4)) {
        d->bad++;
        return false;
    }
    out->type = d->buf[1];
    out->seq = (uint16_t)(d->buf[2] | d->buf[3] << 8);
    out->payload = d->buf + 4;
    out->len = n - 8;
    return true;
}
