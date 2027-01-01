// Everything here reads bytes sent by strangers. Every access is bounds-checked
// and the host tests fuzz these functions under AddressSanitizer.
#include "bc_air.h"
#include <string.h>

static uint16_t rd16(const uint8_t *p)
{
    return (uint16_t)(p[0] | p[1] << 8);
}

int bc_wifi_kind(const uint8_t *f, size_t len)
{
    if (len < 2) {
        return BC_KIND_OTHER;
    }
    switch ((f[0] >> 2) & 3) {
    case 0: return BC_KIND_MGMT;
    case 1: return BC_KIND_CTRL;
    case 2: return BC_KIND_DATA;
    default: return BC_KIND_OTHER;
    }
}

bool bc_wifi_matches(const uint8_t *f, size_t len, const uint8_t bssid[6])
{
    int kind = bc_wifi_kind(f, len);
    if (len >= 10 && !memcmp(f + 4, bssid, 6)) {
        return true;
    }
    if (len >= 16 && !memcmp(f + 10, bssid, 6)) {
        return true;
    }
    return kind != BC_KIND_CTRL && len >= 22 && !memcmp(f + 16, bssid, 6);
}

// Bits for the key types a security element offers.
enum { AKM_PSK = 1, AKM_SAE = 2, AKM_OWE = 4, AKM_ENT = 8 };

static int rsn_akms(const uint8_t *b, size_t len)
{
    static const uint8_t oui[3] = {0x00, 0x0f, 0xac};
    size_t at = 2 + 4; // version, group cipher
    if (at + 2 > len) {
        return 0;
    }
    at += 2 + 4 * (size_t)rd16(b + at); // pairwise ciphers
    if (at + 2 > len) {
        return 0;
    }
    size_t n = rd16(b + at);
    at += 2;
    int akms = 0;
    for (; n && at + 4 <= len; n--, at += 4) {
        if (memcmp(b + at, oui, 3)) {
            continue;
        }
        switch (b[at + 3]) {
        case 2: case 4: case 6: akms |= AKM_PSK; break;
        case 8: case 9: case 24: case 25: akms |= AKM_SAE; break;
        case 18: akms |= AKM_OWE; break;
        default: akms |= AKM_ENT; break;
        }
    }
    return akms;
}

bool bc_wifi_parse_ap(const uint8_t *f, size_t len, bc_ap_t *out)
{
    // 24 header + 8 timestamp + 2 interval + 2 capabilities
    if (len < 36 || (f[0] != 0x80 && f[0] != 0x50)) {
        return false;
    }
    memset(out, 0, sizeof(*out));
    memcpy(out->bssid, f + 16, 6);
    bool privacy = rd16(f + 34) & 0x10;
    bool rsn = false, wpa = false, seen_ssid = false;
    int akms = 0;
    for (size_t at = 36; at + 2 <= len;) {
        uint8_t id = f[at];
        size_t n = f[at + 1];
        const uint8_t *b = f + at + 2;
        if (at + 2 + n > len) {
            break; // cut short: keep what came before
        }
        if (id == 0 && !seen_ssid) {
            if (n > 32) {
                return false;
            }
            seen_ssid = true;
            out->hidden = true;
            for (size_t i = 0; i < n; i++) {
                out->hidden = out->hidden && b[i] == 0;
            }
            if (!out->hidden) {
                memcpy(out->ssid, b, n);
                out->ssid_len = (uint8_t)n;
            }
        } else if (id == 3 && n == 1 && b[0] >= 1 && b[0] <= 14) {
            out->channel = b[0];
        } else if (id == 48) {
            rsn = true;
            akms = rsn_akms(b, n);
        } else if (id == 221 && n >= 4 && !memcmp(b, "\x00\x50\xf2\x01", 4)) {
            wpa = true;
        }
        at += 2 + n;
    }
    if (!seen_ssid) {
        return false;
    }
    if (rsn) {
        if (akms & AKM_OWE) {
            out->security = "owe";
        } else if ((akms & AKM_SAE) && (akms & AKM_PSK)) {
            out->security = "wpa2/wpa3";
        } else if (akms & AKM_SAE) {
            out->security = "wpa3";
        } else if (akms == AKM_ENT) {
            out->security = "enterprise";
        } else {
            out->security = "wpa2";
        }
    } else {
        out->security = wpa ? "wpa" : privacy ? "wep" : "open";
    }
    return true;
}

int bc_zb_kind(const uint8_t *f, size_t len)
{
    if (len < 2) {
        return BC_KIND_OTHER;
    }
    switch (f[0] & 7) {
    case 0: case 3: return BC_KIND_MGMT; // beacon, command
    case 1: return BC_KIND_DATA;
    case 2: return BC_KIND_CTRL; // acknowledgement
    default: return BC_KIND_OTHER;
    }
}

int bc_zb_pans(const uint8_t *f, size_t len, uint16_t pans[2])
{
    int kind = bc_zb_kind(f, len);
    if (kind != BC_KIND_MGMT && kind != BC_KIND_DATA) {
        return 0;
    }
    uint16_t fc = rd16(f);
    bool compress = fc & 0x40, no_seq = fc & 0x100;
    int version = (fc >> 12) & 3, dst = (fc >> 10) & 3, src = (fc >> 14) & 3;
    if (version == 3 || dst == 1 || src == 1) {
        return 0;
    }
    size_t at = 2 + !(version == 2 && no_seq);
    bool dst_pan = dst != 0, src_pan = src != 0 && !compress;
    if (version == 2) { // 802.15.4-2015, table 7-2
        if (!dst && !src) {
            dst_pan = compress;
            src_pan = false;
        } else if (dst && !src) {
            dst_pan = !compress;
        } else if (!dst && src) {
            src_pan = !compress;
        } else if (dst == 3 && src == 3) {
            dst_pan = !compress;
            src_pan = false;
        }
    }
    int n = 0;
    if (dst_pan) {
        if (at + 2 > len) {
            return 0;
        }
        pans[n] = rd16(f + at);
        n += pans[n] != 0xffff; // broadcast names no network
        at += 2;
    }
    at += dst == 0 ? 0 : dst == 2 ? 2 : 8;
    if (src_pan) {
        if (at + 2 > len) {
            return n;
        }
        pans[n] = rd16(f + at);
        n += pans[n] != 0xffff;
    }
    return n;
}

bool bc_zb_matches(const uint8_t *f, size_t len, uint16_t pan)
{
    uint16_t pans[2];
    int n = bc_zb_pans(f, len, pans);
    return (n > 0 && pans[0] == pan) || (n > 1 && pans[1] == pan);
}
