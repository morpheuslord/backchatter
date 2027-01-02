// Radio data shared by the radio chip (C6) and the main chip (P4): what they
// say to each other, and safe parsers for frames heard over the air.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// BLE and GATT records only travel between the two chips.
enum { BC_SRC_WIFI = 1, BC_SRC_ZIGBEE = 2, BC_SRC_BLE = 3, BC_SRC_GATT = 4 };
enum { BC_KIND_MGMT, BC_KIND_DATA, BC_KIND_CTRL, BC_KIND_OTHER, BC_KIND_COUNT };

#define BC_REC_TRUNCATED 0x01
#define BC_REC_SENT 0x02 // this board sent it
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
    BC_RADIO_IQ = 0x4283,      // bc_iq_t + raw words, C6 to P4
};

typedef enum {
    BC_MODE_WIFI_SURVEY = 1, // hop, hand over beacons
    BC_MODE_WIFI_DEVICES,    // hop, hand over what shows who is talking
    BC_MODE_WIFI_CAPTURE,    // one network
    BC_MODE_WIFI_MONITOR,    // everything, on one channel or hopping
    BC_MODE_WIFI_SEND,       // send data, hand over what answers
    BC_MODE_ZB_SURVEY,
    BC_MODE_ZB_CAPTURE,
    BC_MODE_BLE_SCAN,
    BC_MODE_BLE_READ,        // connect to one device and list what it offers
    BC_MODE_BLE_ADVERTISE,   // broadcast data
    BC_MODE_SDR,             // snapshots of raw samples
} bc_mode_t;

#define BC_TX_MAX 1400
#define BC_IQ_MAX 16380

typedef struct __attribute__((packed)) {
    uint32_t job;
    uint8_t mode;         // bc_mode_t
    uint8_t addr_type;    // BLE target: 0 public, 1 random
    uint16_t dwell_ms;
    uint32_t channels;    // bit n set means channel n
    uint8_t target[6];    // network, Wi-Fi device or BLE device
    uint16_t pan;         // Zigbee capture target
    uint8_t kinds;        // monitor: bit per BC_KIND_*
    uint8_t active;       // BLE scan: also ask for the scan response
    uint16_t count;       // sends, or sample snapshots (0: until stopped)
    uint16_t every_ms;
    uint32_t center_khz;
    uint8_t rate;         // SDR: 0 80 MS/s, 1 40 MS/s, 2 16 MS/s
    uint8_t gain;         // SDR: 0 automatic, else gain step
    uint16_t samples;
    uint16_t len;         // bytes of data used
    uint8_t data[BC_TX_MAX];
} bc_radio_cfg_t;
#define BC_RADIO_CFG_HEAD offsetof(bc_radio_cfg_t, data)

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
    uint32_t sent;
    uint32_t unsent; // the radio did not take it
    uint16_t heap_kb; // lowest free memory so far
} bc_radio_stats_t;

// One part of a snapshot. Words follow: I in bits 0-9, Q in bits 10-19, signed.
typedef struct __attribute__((packed)) {
    uint32_t job, seq;
    uint64_t t_us;
    uint16_t offset, count, total;
} bc_iq_t;

// Payload of a BC_SRC_BLE record, before the advertising data.
typedef struct __attribute__((packed)) {
    uint8_t type;      // 0 connectable, 1 directed, 2 scannable, 3 broadcast only, 4 scan response
    uint8_t addr_type; // 0 public, 1 random
    uint8_t addr[6];   // as people write it
} bc_ble_adv_t;

// Payload of a BC_SRC_GATT record, before the value.
enum { BC_GATT_CONNECTED, BC_GATT_SERVICE, BC_GATT_CHARACTERISTIC, BC_GATT_VALUE, BC_GATT_REFUSED, BC_GATT_LOST };
typedef struct __attribute__((packed)) {
    uint8_t what; // BC_GATT_*
    uint16_t handle;
    uint8_t props;
    uint8_t uuid_len; // 2, 4 or 16, 0 for none
    uint8_t uuid[16]; // as people write it
} bc_gatt_t;

typedef struct {
    uint8_t bssid[6];
    uint8_t ssid[32];
    uint8_t ssid_len;
    uint8_t channel; // 0 if the network did not say
    bool hidden;
    const char *security;
    uint8_t ciphers;  // BC_CIPHER_*, between one device and the network
    uint8_t group;    // BC_CIPHER_*, for everyone at once
    uint8_t pmf;      // protected management frames: 0 no, 1 offered, 2 required
    bool rsn;         // pmf means something
    bool wpa1;        // the old WPA element is there
    bool wps, wps_locked;
} bc_ap_t;
enum { BC_CIPHER_WEP = 1, BC_CIPHER_TKIP = 2, BC_CIPHER_CCMP = 4, BC_CIPHER_GCMP = 8 };

int bc_wifi_kind(const uint8_t *f, size_t len);
// True for a beacon or probe response that parsed cleanly.
bool bc_wifi_parse_ap(const uint8_t *f, size_t len, bc_ap_t *out);
// True if the frame was sent to, by, or inside this network.
bool bc_wifi_matches(const uint8_t *f, size_t len, const uint8_t bssid[6]);

// True for a message of a login (EAPOL: the 4-way handshake and 802.1X). Only the
// readable ones. Key changes inside a running connection are encrypted.
bool bc_wifi_is_login(const uint8_t *f, size_t len);
// True for what a capture can't do without: logins, and the beacons of the one
// network it is for. These go first when the link is full.
bool bc_wifi_must_keep(uint8_t mode, const uint8_t *f, size_t len);

// True if this job hands the frame over. keep is how many bytes of it. own is
// this board's address. Both the radio chip and the simulator decide with this.
bool bc_wifi_wanted(const bc_radio_cfg_t *cfg, const uint8_t own[6], const uint8_t *f, size_t len, size_t *keep);

// Who is using Wi-Fi, seen from one frame.
typedef struct {
    uint8_t mac[6];
    uint8_t bssid[6];
    bool joined;      // bssid is set
    bool heard;       // the frame came from the device itself, so its signal counts
    uint8_t ssid[32]; // network it asked for
    uint8_t ssid_len;
} bc_sta_t;
bool bc_wifi_parse_device(const uint8_t *f, size_t len, bc_sta_t *out);

// What may be sent. The main chip checks before it accepts a command and the
// radio chip checks again before it sends. Returns NULL, or why not.
const char *bc_wifi_send_refused(const uint8_t *f, size_t len, const uint8_t target[6]);
// Puts the board's own address in as the sender, so it can't pose as another device.
void bc_wifi_sign(uint8_t *f, size_t len, const uint8_t own[6]);
size_t bc_wifi_make_probe(uint8_t *f, const uint8_t to[6], const char *ssid);
size_t bc_wifi_make_beacon(uint8_t *f, const char *ssid, uint8_t channel);

typedef struct {
    char name[30]; // plain characters only, cut if longer
    bool has_name, has_company, has_tx;
    uint16_t company;
    int8_t tx;
    uint8_t services; // how many of these are set
    struct { uint8_t len; uint8_t uuid[16]; } service[6]; // as people write it
} bc_ble_info_t;
void bc_ble_parse(const uint8_t *d, size_t len, bc_ble_info_t *out);
const char *bc_ble_send_refused(const uint8_t *d, size_t len);

int bc_zb_kind(const uint8_t *f, size_t len);
// Reads the network ids in a frame. Returns how many (0 to 2).
int bc_zb_pans(const uint8_t *f, size_t len, uint16_t pans[2]);
bool bc_zb_matches(const uint8_t *f, size_t len, uint16_t pan);
