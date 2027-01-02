// Framing for the phone link. See PROTOCOL.md. Plain C, no ESP-IDF.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define BC_PROTO_VERSION 1
#define BC_MAX_PAYLOAD 4096
#define BC_RAW_MAX (4 + BC_MAX_PAYLOAD + 4)
// COBS adds one byte per 254, plus one, plus the closing zero.
#define BC_WIRE_MAX (BC_RAW_MAX + BC_RAW_MAX / 254 + 2)

enum {
    BC_T_CMD = 0x01,
    BC_T_REPLY = 0x02,
    BC_T_EVENT = 0x03,
    BC_T_PACKET = 0x10,
    BC_T_SAMPLES = 0x11,
    BC_T_LOG = 0x7f,
};

uint32_t bc_crc32(uint32_t crc, const void *data, size_t len);

// Writes one complete wire frame. Returns its length, or 0 if it does not fit.
size_t bc_frame_encode(uint8_t type, uint16_t seq, const void *payload, size_t len,
                       uint8_t *out, size_t out_cap);

typedef struct {
    uint8_t type;
    uint16_t seq;
    const uint8_t *payload; // valid until the next push
    size_t len;
} bc_frame_t;

typedef struct {
    uint8_t buf[BC_WIRE_MAX];
    size_t len;
    bool overflow;
    uint32_t bad; // frames thrown away
} bc_decoder_t;

void bc_decoder_init(bc_decoder_t *d);
// Feed one byte. Returns true when it completes a valid frame.
bool bc_decoder_push(bc_decoder_t *d, uint8_t byte, bc_frame_t *out);
