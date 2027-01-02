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

static uint8_t cipher(const uint8_t *b, const uint8_t oui[3])
{
    if (memcmp(b, oui, 3)) {
        return 0;
    }
    switch (b[3]) {
    case 1: case 5: return BC_CIPHER_WEP;
    case 2: return BC_CIPHER_TKIP;
    case 4: case 10: return BC_CIPHER_CCMP;
    case 8: case 9: return BC_CIPHER_GCMP;
    default: return 0;
    }
}

// The RSN element, and after its four extra bytes the WPA one, share a layout:
// version, group cipher, pairwise ciphers, key types, and RSN's capabilities.
static int parse_suites(const uint8_t *b, size_t len, const uint8_t oui[3], bc_ap_t *out, bool rsn)
{
    size_t at = 2 + 4;
    if (at > len) {
        return 0;
    }
    uint8_t group = cipher(b + 2, oui);
    out->group |= group;
    if (at + 2 > len) {
        return 0;
    }
    size_t n = rd16(b + at);
    at += 2;
    for (; n && at + 4 <= len; n--, at += 4) {
        bool same = !memcmp(b + at, oui, 3) && b[at + 3] == 0; // "use the group cipher"
        out->ciphers |= same ? group : cipher(b + at, oui);
    }
    if (n || at + 2 > len) {
        return 0;
    }
    n = rd16(b + at);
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
    if (rsn && !n && at + 2 <= len) {
        uint16_t caps = rd16(b + at);
        out->pmf = caps & 0x40 ? 2 : caps & 0x80 ? 1 : 0;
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
    static const uint8_t ieee[3] = {0x00, 0x0f, 0xac}, microsoft[3] = {0x00, 0x50, 0xf2};
    bool privacy = rd16(f + 34) & 0x10;
    bool seen_ssid = false;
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
            out->rsn = true;
            akms = parse_suites(b, n, ieee, out, true);
        } else if (id == 221 && n >= 4 && !memcmp(b, "\x00\x50\xf2\x01", 4)) {
            out->wpa1 = true;
            parse_suites(b + 4, n - 4, microsoft, out, false);
        } else if (id == 221 && n >= 4 && !memcmp(b, "\x00\x50\xf2\x04", 4)) {
            out->wps = true;
            for (size_t i = 4; i + 4 <= n;) { // big-endian: type, length, value
                size_t k = (size_t)b[i + 2] << 8 | b[i + 3];
                if (i + 4 + k > n) {
                    break;
                }
                if (b[i] == 0x10 && b[i + 1] == 0x57 && k == 1) {
                    out->wps_locked = b[i + 4] == 1;
                }
                i += 4 + k;
            }
        }
        at += 2 + n;
    }
    if (!seen_ssid) {
        return false;
    }
    if (out->rsn) {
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
        out->security = out->wpa1 ? "wpa" : privacy ? "wep" : "open";
        if (privacy && !out->wpa1) {
            out->ciphers = out->group = BC_CIPHER_WEP;
        }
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

// ---- who is talking ----

static bool group(const uint8_t *mac) { return mac[0] & 1; }

bool bc_wifi_parse_device(const uint8_t *f, size_t len, bc_sta_t *out)
{
    memset(out, 0, sizeof(*out));
    if (len < 24) {
        return false;
    }
    int type = (f[0] >> 2) & 3, sub = f[0] >> 4, ds = f[1] & 3;
    const uint8_t *a1 = f + 4, *a2 = f + 10, *a3 = f + 16;
    if (type == 0 && (sub == 4 || sub == 0 || sub == 2 || sub == 11)) { // probe, join, rejoin, sign in
        if (group(a2) || (sub == 11 && !memcmp(a2, a3, 6))) {
            return false; // the network's side of signing in
        }
        memcpy(out->mac, a2, 6);
        out->heard = true;
        if (sub != 4) {
            memcpy(out->bssid, a3, 6);
            out->joined = !group(a3);
            return true;
        }
        if (len >= 26 && f[24] == 0 && f[25] >= 1 && f[25] <= 32 && 26u + f[25] <= len) {
            out->ssid_len = f[25];
            memcpy(out->ssid, f + 26, f[25]);
        }
        return true;
    }
    if (type != 2 || (ds != 1 && ds != 2)) {
        return false;
    }
    const uint8_t *mac = ds == 1 ? a2 : a1, *bssid = ds == 1 ? a1 : a2;
    if (group(mac) || group(bssid)) {
        return false;
    }
    memcpy(out->mac, mac, 6);
    memcpy(out->bssid, bssid, 6);
    out->joined = true;
    out->heard = ds == 1;
    return true;
}

// ---- sending Wi-Fi ----

static const uint8_t EVERYONE[6] = {0xff, 0xff, 0xff, 0xff, 0xff, 0xff};

const char *bc_wifi_send_refused(const uint8_t *f, size_t len, const uint8_t target[6])
{
    if (len < 24 || len > BC_TX_MAX) {
        return "A frame has 24 to 1400 bytes";
    }
    int type = (f[0] >> 2) & 3, sub = f[0] >> 4;
    if (f[0] & 3) {
        return "Unknown frame version";
    }
    if (type == 0 && (sub == 10 || sub == 12)) {
        return "This board doesn't send frames that disconnect devices";
    }
    bool beacon = type == 0 && sub == 8, probe = type == 0 && sub == 4;
    if (!beacon && !probe && !(type == 0 && (sub == 5 || sub == 13)) && !(type == 2 && (sub == 0 || sub == 4))) {
        return "Only beacons, probes, action frames and plain data frames can be sent";
    }
    if (type == 2 && (f[1] & 3) == 3) {
        return "Frames between access points can't be sent";
    }
    bool everyone = !memcmp(f + 4, EVERYONE, 6);
    if (!((beacon || probe) && everyone) && ((f[4] & 1) || memcmp(f + 4, target, 6))) {
        return "The frame must be addressed to the target you named";
    }
    size_t elements = 0;
    if (type == 0 && sub == 13) {
        // Vendor actions, and public ones other than a channel switch. The rest
        // can move a device off its network.
        if (len < 26 || !(f[24] == 127 || (f[24] == 4 && f[25] != 4))) {
            return "Only public and vendor action frames can be sent";
        }
    } else if (beacon || sub == 5) {
        elements = type == 0 ? 36 : 0;
    } else if (probe) {
        elements = 24;
    }
    if (elements && elements > len) {
        return "The frame is cut short";
    }
    for (size_t at = elements; elements && at < len;) {
        if (at + 2 > len || at + 2 + f[at + 1] > len) {
            return "The frame's elements don't add up";
        }
        if (f[at] == 37 || f[at] == 40 || f[at] == 60) { // channel switch, quiet, extended switch
            return "This board doesn't tell devices to switch channel or stay quiet";
        }
        at += 2u + f[at + 1];
    }
    return NULL;
}

void bc_wifi_sign(uint8_t *f, size_t len, const uint8_t own[6])
{
    if (len < 24) {
        return;
    }
    int type = (f[0] >> 2) & 3, sub = f[0] >> 4;
    f[2] = f[3] = 0; // never reserve air time
    memcpy(f + 10, own, 6);
    // Where the network's address repeats the sender's.
    if ((type == 0 && (sub == 8 || sub == 5)) || (type == 2 && (f[1] & 3) == 2)) {
        memcpy(f + 16, own, 6);
    }
}

static size_t put_ssid_rates(uint8_t *f, size_t n, const char *ssid)
{
    static const uint8_t rates[] = {1, 8, 0x82, 0x84, 0x8b, 0x96, 0x0c, 0x12, 0x18, 0x24};
    size_t k = strlen(ssid);
    k = k > 32 ? 32 : k;
    f[n++] = 0;
    f[n++] = (uint8_t)k;
    memcpy(f + n, ssid, k);
    memcpy(f + n + k, rates, sizeof(rates));
    return n + k + sizeof(rates);
}

size_t bc_wifi_make_probe(uint8_t *f, const uint8_t to[6], const char *ssid)
{
    memset(f, 0, 24);
    f[0] = 0x40;
    memcpy(f + 4, to, 6);
    memcpy(f + 16, to, 6);
    return put_ssid_rates(f, 24, ssid);
}

size_t bc_wifi_make_beacon(uint8_t *f, const char *ssid, uint8_t channel)
{
    memset(f, 0, 36);
    f[0] = 0x80;
    memset(f + 4, 0xff, 6);
    f[32] = 100; // interval
    f[34] = 0x01;
    size_t n = put_ssid_rates(f, 36, ssid);
    f[n++] = 3;
    f[n++] = 1;
    f[n++] = channel;
    return n;
}

// ---- Bluetooth LE ----

static void add_service(bc_ble_info_t *o, const uint8_t *p, uint8_t n)
{
    if (o->services == sizeof(o->service) / sizeof(*o->service)) {
        return;
    }
    o->service[o->services].len = n;
    for (int i = 0; i < n; i++) {
        o->service[o->services].uuid[i] = p[n - 1 - i];
    }
    o->services++;
}

void bc_ble_parse(const uint8_t *d, size_t len, bc_ble_info_t *o)
{
    memset(o, 0, sizeof(*o));
    for (size_t at = 0; at + 1 < len && d[at];) {
        size_t n = d[at] - 1u;
        uint8_t type = d[at + 1];
        const uint8_t *b = d + at + 2;
        if (at + 2 + n > len) {
            return;
        }
        uint8_t each = type == 2 || type == 3 ? 2 : type == 4 || type == 5 ? 4 : type == 6 || type == 7 ? 16 : 0;
        if (each) {
            for (size_t i = 0; i + each <= n; i += each) {
                add_service(o, b + i, each);
            }
        } else if ((type == 8 || type == 9) && n && (!o->has_name || type == 9)) {
            size_t k = n < sizeof(o->name) - 1 ? n : sizeof(o->name) - 1;
            for (size_t i = 0; i < k; i++) {
                o->name[i] = b[i] >= 0x20 && b[i] < 0x7f ? (char)b[i] : '?';
            }
            o->name[k] = 0;
            o->has_name = true;
        } else if (type == 0xff && n >= 2 && !o->has_company) {
            o->company = rd16(b);
            o->has_company = true;
        } else if (type == 0x0a && n == 1) {
            o->tx = (int8_t)b[0];
            o->has_tx = true;
        } else if (type == 0x16 && n >= 2) {
            add_service(o, b, 2);
        }
        at += 2 + n;
    }
}

const char *bc_ble_send_refused(const uint8_t *d, size_t len)
{
    if (len < 2 || len > 31) {
        return "A broadcast has 2 to 31 bytes";
    }
    for (size_t at = 0; at < len;) {
        size_t n = d[at];
        if (!n || at + 1 + n > len) {
            return "The broadcast's parts don't add up";
        }
        uint8_t type = d[at + 1];
        const uint8_t *b = d + at + 2;
        uint16_t id = n >= 3 ? rd16(b) : 0;
        // Broadcasts that make strangers' phones show a pairing window.
        bool ibeacon = id == 0x004c && n >= 5 && b[2] == 0x02 && b[3] == 0x15;
        if (type == 0xff && ((id == 0x004c && !ibeacon) || id == 0x0006 || id == 0x0075)) {
            return "This board doesn't send broadcasts that open pairing windows on other people's devices";
        }
        if ((type == 0x16 || type == 2 || type == 3)) {
            for (size_t i = 0; i + 2 <= n - 1 && (i == 0 || type != 0x16); i += 2) {
                if (rd16(b + i) == 0xfe2c) {
                    return "This board doesn't send broadcasts that open pairing windows on other people's devices";
                }
            }
        }
        at += 1 + n;
    }
    return NULL;
}

bool bc_wifi_is_login(const uint8_t *f, size_t len)
{
    static const uint8_t llc[8] = {0xaa, 0xaa, 0x03, 0, 0, 0, 0x88, 0x8e};
    // Data frames with a body that is not encrypted.
    if (len < 24 || (f[0] & 0x4c) != 0x08 || (f[1] & 0x40)) {
        return false;
    }
    size_t at = 24 + ((f[1] & 3) == 3 ? 6 : 0);
    if (f[0] & 0x80) { // with a priority, and then maybe the HT field
        if (at + 2 > len) {
            return false;
        }
        bool bundled = f[at] & 0x80; // several packets in one frame, each with its own header
        at += 2 + (f[1] & 0x80 ? 4 : 0) + (bundled ? 14 : 0);
    }
    return at + sizeof(llc) <= len && !memcmp(f + at, llc, sizeof(llc));
}

bool bc_wifi_must_keep(uint8_t mode, const uint8_t *f, size_t len)
{
    return bc_wifi_is_login(f, len) || (mode == BC_MODE_WIFI_CAPTURE && len && f[0] == 0x80);
}

// ---- what a job keeps ----

bool bc_wifi_wanted(const bc_radio_cfg_t *cfg, const uint8_t own[6], const uint8_t *f, size_t len, size_t *keep)
{
    static const uint8_t none[6];
    int kind = bc_wifi_kind(f, len);
    bool named = memcmp(cfg->target, none, 6);
    *keep = len;
    switch (cfg->mode) {
    case BC_MODE_WIFI_SURVEY: return len && (f[0] == 0x80 || f[0] == 0x50);
    case BC_MODE_WIFI_DEVICES:
        if (kind == BC_KIND_DATA && len > 24) {
            *keep = 24; // who, not what
        }
        return kind == BC_KIND_MGMT || kind == BC_KIND_DATA;
    case BC_MODE_WIFI_CAPTURE: return bc_wifi_matches(f, len, cfg->target);
    case BC_MODE_WIFI_MONITOR: return (cfg->kinds & 1 << kind) && (!named || bc_wifi_matches(f, len, cfg->target));
    case BC_MODE_WIFI_SEND: return (len >= 10 && !memcmp(f + 4, own, 6)) || (named && bc_wifi_matches(f, len, cfg->target));
    default: return false;
    }
}
