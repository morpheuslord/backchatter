// Radio data shared by the radio chip (C6) and the main chip (P4): what they
// say to each other, and safe parsers for frames heard over the air.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum { BC_SRC_WIFI = 1, BC_SRC_ZIGBEE = 2 };
enum { BC_KIND_MGMT, BC_KIND_DATA, BC_KIND_CTRL, BC_KIND_OTHER, BC_KIND_COUNT };

#define BC_REC_TRUNCATED 0x01
#define BC_SNAPLEN 2400

// One captured frame. Also the exact payload of a packet frame to the phone.
typedef struct __attribute__((packed)) {
    uint8_t source;
    uint8_t channel;
    int8_t rssi;
    uint8_t flags;
    uint64_t t_us;
    uint16_t orig_len;
    uint16_t len;
} bc_rec_t;
_Static_assert(sizeof(bc_rec_t) == 16, "packet header is part of the protocol");

// Messages between the two chips (ESP-Hosted peer data ids).
enum {
    BC_RADIO_START = 0x4201,   // bc_radio_cfg_t, P4 to C6
    BC_RADIO_STOP = 0x4202,    // empty, P4 to C6
    BC_RADIO_RECORDS = 0x4281, // bc_rec_t + bytes, repeated, C6 to P4
    BC_RADIO_STATS = 0x4282,   // bc_radio_stats_t, C6 to P4
};

typedef struct __attribute__((packed)) {
    uint32_t job;
    uint8_t source;     // BC_SRC_*
    uint8_t survey;     // 1: hop and report networks, 0: capture the target
    uint16_t dwell_ms;
    uint32_t channels;  // bit n set means channel n
    uint8_t bssid[6];   // Wi-Fi capture target
    uint16_t pan;       // Zigbee capture target
} bc_radio_cfg_t;

typedef struct __attribute__((packed)) {
    uint32_t job;
    uint8_t running;
    uint8_t failed;
    uint8_t channel;
    uint8_t step, steps;
    int8_t rssi;
    uint32_t frames[BC_KIND_COUNT];
    uint32_t kept;
    uint32_t bytes;
    uint32_t lost;
} bc_radio_stats_t;

typedef struct {
    uint8_t bssid[6];
    uint8_t ssid[32];
    uint8_t ssid_len;
    uint8_t channel; // 0 if the network did not say
    bool hidden;
    const char *security;
} bc_ap_t;

int bc_wifi_kind(const uint8_t *f, size_t len);
// True for a beacon or probe response that parsed cleanly.
bool bc_wifi_parse_ap(const uint8_t *f, size_t len, bc_ap_t *out);
// True if the frame was sent to, by, or inside this network.
bool bc_wifi_matches(const uint8_t *f, size_t len, const uint8_t bssid[6]);

int bc_zb_kind(const uint8_t *f, size_t len);
// Reads the network ids in a frame. Returns how many (0 to 2).
int bc_zb_pans(const uint8_t *f, size_t len, uint16_t pans[2]);
bool bc_zb_matches(const uint8_t *f, size_t len, uint16_t pan);
