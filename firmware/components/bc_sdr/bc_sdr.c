#include "bc_sdr.h"
#include <math.h>
#include <string.h>

static float re[BC_BINS_MAX], im[BC_BINS_MAX], power[BC_BINS_MAX], window[BC_BINS_MAX];
static float cosine[BC_BINS_MAX / 2], sine[BC_BINS_MAX / 2];
static size_t ready_for;

static void prepare(size_t n)
{
    const float turn = 2 * (float)M_PI / (float)n;
    for (size_t i = 0; i < n; i++) {
        window[i] = 0.5f - 0.5f * cosf(turn * (float)i); // Hann
    }
    for (size_t i = 0; i < n / 2; i++) {
        cosine[i] = cosf(turn * (float)i);
        sine[i] = -sinf(turn * (float)i);
    }
    ready_for = n;
}

static void fft(size_t n)
{
    for (size_t i = 1, j = 0; i < n; i++) {
        size_t bit = n >> 1;
        for (; j & bit; bit >>= 1) {
            j ^= bit;
        }
        j ^= bit;
        if (i < j) {
            float a = re[i], b = im[i];
            re[i] = re[j]; im[i] = im[j];
            re[j] = a; im[j] = b;
        }
    }
    for (size_t half = 1; half < n; half *= 2) {
        size_t step = n / (2 * half);
        for (size_t at = 0; at < n; at += 2 * half) {
            for (size_t k = 0; k < half; k++) {
                float c = cosine[k * step], s = sine[k * step];
                size_t x = at + k, y = x + half;
                float a = re[y] * c - im[y] * s, b = re[y] * s + im[y] * c;
                re[y] = re[x] - a; im[y] = im[x] - b;
                re[x] += a; im[x] += b;
            }
        }
    }
}

bool bc_spectrum(const bc_iq16_t *s, size_t n, size_t bins, int full_scale, uint8_t *out)
{
    bool clipped = false;
    size_t groups = n / bins;
    if (ready_for != bins) {
        prepare(bins);
    }
    memset(power, 0, bins * sizeof(*power));
    for (size_t g = 0; g < groups; g++, s += bins) {
        float mi = 0, mq = 0;
        for (size_t k = 0; k < bins; k++) {
            mi += s[k].i;
            mq += s[k].q;
            clipped = clipped || s[k].i >= full_scale - 1 || s[k].i <= -full_scale || s[k].q >= full_scale - 1 || s[k].q <= -full_scale;
        }
        mi /= (float)bins; // the receiver's own offset, which would hide the middle
        mq /= (float)bins;
        for (size_t k = 0; k < bins; k++) {
            re[k] = ((float)s[k].i - mi) * window[k];
            im[k] = ((float)s[k].q - mq) * window[k];
        }
        fft(bins);
        for (size_t k = 0; k < bins; k++) {
            power[k] += re[k] * re[k] + im[k] * im[k];
        }
    }
    float full = (float)full_scale * (float)bins / 2; // a full-scale tone after the window
    float scale = groups ? 1 / (full * full * (float)groups) : 0;
    for (size_t k = 0; k < bins; k++) {
        float db = 10 * log10f(power[(k + bins / 2) % bins] * scale + 1e-20f);
        float v = roundf(-2 * db);
        out[k] = v < 0 ? 0 : v > 255 ? 255 : (uint8_t)v;
    }
    return clipped;
}
