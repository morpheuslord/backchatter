// Turns raw radio samples into a spectrum. Knows nothing about where the
// samples come from, so a separate SDR module can feed it later.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define BC_BINS_MAX 2048

enum { BC_SDR_SPECTRUM = 1, BC_SDR_IQ16 = 2 };
#define BC_SDR_CLIPPED 0x0001 // the signal was too strong to measure
#define BC_SDR_GAP 0x0002     // time is missing since the one before

// Starts every samples frame to the phone. Little endian.
typedef struct __attribute__((packed)) {
    uint8_t source; // id from hello's "sdr" list
    uint8_t format; // BC_SDR_SPECTRUM: bytes, half dB steps below full scale. BC_SDR_IQ16: int16 I, int16 Q
    uint16_t flags;
    uint32_t seq;   // one number per snapshot
    uint64_t t_us;
    uint64_t center_hz;
    uint32_t rate_hz; // samples per second, which is also the spectrum's width
    uint32_t total;   // values in the snapshot
    uint32_t offset;  // first value in this frame
    uint32_t count;
} bc_sdr_head_t;
_Static_assert(sizeof(bc_sdr_head_t) == 40, "part of the protocol");

typedef struct { int16_t i, q; } bc_iq16_t;

// bins: a power of two from 64 to 2048. Averages every whole group of that many
// samples. Lowest frequency first. Returns true if the samples clipped.
bool bc_spectrum(const bc_iq16_t *s, size_t n, size_t bins, int full_scale, uint8_t *out);
