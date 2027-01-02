// The board's brain: Lab lock, commands, jobs and events. Plain C plus cJSON,
// so the same code runs on the P4 and in the simulator. Single-threaded: the
// caller makes every call from one task.
#pragma once
#include "bc_air.h"
#include "bc_frame.h"
#include "bc_rfid.h"
#include "bc_sdr.h"

#define BC_LAB_MAX_S 900
#define BC_SILENCE_MS 10000
#define BC_BAUD_DEFAULT 921600

typedef enum { BC_RADIO_STARTING, BC_RADIO_READY, BC_RADIO_OUTDATED, BC_RADIO_UPDATING, BC_RADIO_OFFLINE } bc_radio_state_t;
typedef enum { BC_USB_KEYBOARD, BC_USB_STORAGE, BC_USB_SERIAL } bc_usb_as_t;
typedef enum { BC_USB_EV_SETUP, BC_USB_EV_MOUNTED, BC_USB_EV_GONE, BC_USB_EV_TYPED } bc_usb_event_t;
typedef enum { BC_UPDATE_WRITING, BC_UPDATE_RESTARTING, BC_UPDATE_FAILED } bc_update_phase_t;

typedef struct {
    bc_usb_as_t as;
    bool pins; // the header pins instead of the USB-A socket
    uint16_t vid, pid;
    char maker[32], product[32], serial[32];
} bc_usb_cfg_t;

// What the hardware (or the simulator) provides. Functions return false if the
// action could not be started.
typedef struct {
    // packet: the frame may be dropped if the link is full. Returns false if it was.
    bool (*send)(void *ctx, const uint8_t *wire, size_t len, bool packet);
    void (*set_baud)(void *ctx, uint32_t baud); // after everything sent so far is out
    bool (*radio_start)(void *ctx, const bc_radio_cfg_t *cfg);
    void (*radio_stop)(void *ctx);
    bool (*radio_update)(void *ctx);
    bool (*usb_start)(void *ctx, const bc_usb_cfg_t *cfg);
    void (*usb_stop)(void *ctx);
    bool (*usb_type)(void *ctx);
    bool (*rfid_start)(void *ctx, const bc_rfid_cfg_t *cfg);
    void (*rfid_stop)(void *ctx);
    bool (*display_chip)(void *ctx, bool sh1106); // remembers which chip the display has
    bool (*temperature)(void *ctx, float *celsius);
    uint32_t (*free_heap)(void *ctx);
    const char *fw;
    bool simulated;
    void *ctx;
} bc_ops_t;

typedef enum {
    BC_JOB_NONE, BC_JOB_WIFI_SURVEY, BC_JOB_WIFI_CAPTURE, BC_JOB_ZB_SURVEY, BC_JOB_ZB_CAPTURE, BC_JOB_USB,
    BC_JOB_WIFI_DEVICES, BC_JOB_WIFI_MONITOR, BC_JOB_WIFI_SEND, BC_JOB_BLE_SCAN, BC_JOB_BLE_READ,
    BC_JOB_BLE_ADVERTISE, BC_JOB_RFID_SCAN, BC_JOB_RFID_READ, BC_JOB_RFID_WRITE, BC_JOB_SDR_SPECTRUM,
    BC_JOB_SDR_CAPTURE, BC_JOB_COUNT,
} bc_job_kind_t;
typedef enum { BC_PHASE_PREPARING, BC_PHASE_RUNNING, BC_PHASE_STOPPING } bc_phase_t;

#define BC_SEEN_MAX 128
#define BC_CMD_MAX 3584
#define BC_NOTES 32

// The latest finds, for the board's own display.
typedef struct {
    uint8_t key[8];
    char text[24];
    int8_t rssi; // 0 when there is none
} bc_note_t;

typedef struct {
    bc_ops_t ops;
    uint64_t now;
    uint16_t seq;
    bc_decoder_t dec;
    uint8_t wire[BC_WIRE_MAX];

    bool lab_open;
    uint64_t lab_until, last_cmd;
    uint64_t last_status;
    bool status_due;

    uint32_t baud, baud_next;
    uint64_t baud_confirm_by; // 0 when settled
    uint32_t lost;

    bc_radio_state_t radio;
    char radio_fw[32];

    bc_job_kind_t job;
    bc_phase_t phase;
    uint32_t job_id;
    uint64_t job_start, phase_since, last_stats, last_progress;
    const char *result; // why the job is stopping
    bc_radio_stats_t stats;
    uint32_t fps_frames;
    uint64_t fps_at;

    bc_usb_cfg_t usb;
    const char *usb_phase;
    uint64_t usb_since;
    uint32_t usb_reads;
    bool usb_mounted;

    struct {
        uint8_t key[8]; // address, or PAN and channel, then which kind of message
        int8_t rssi;
        uint64_t sent;
        uint32_t frames;
    } seen[BC_SEEN_MAX];
    size_t seen_n;

    bc_note_t note[BC_NOTES];
    size_t notes;
    uint32_t noted; // goes up with every change

    char cmd[BC_CMD_MAX + 1];
    bc_radio_cfg_t cfg;
    bc_rfid_cfg_t rfid;
    uint8_t rfid_chip;     // version byte, 0 without a reader
    const char *display;   // NULL without one

    bc_iq16_t iq[BC_IQ_MAX]; // one snapshot
    uint32_t iq_seq, iq_have, iq_total, iq_sent;
    uint64_t iq_t;
    uint16_t iq_bins, iq_left; // spectrum width, and snapshots still to deliver (0: no end)
    bool iq_busy, iq_gap;
    uint8_t spectrum[BC_BINS_MAX]; // the latest, for the display
    uint32_t spectra;
} bc_ctl_t;

void bc_ctl_init(bc_ctl_t *c, const bc_ops_t *ops, uint64_t now_ms);
// Call at least every 50 ms.
void bc_ctl_tick(bc_ctl_t *c, uint64_t now_ms);
void bc_ctl_rx(bc_ctl_t *c, const uint8_t *bytes, size_t len);
void bc_ctl_log(bc_ctl_t *c, const char *text, size_t len);

void bc_ctl_radio_state(bc_ctl_t *c, bc_radio_state_t state, const char *fw);
void bc_ctl_radio_records(bc_ctl_t *c, const uint8_t *data, size_t len);
void bc_ctl_radio_stats(bc_ctl_t *c, const bc_radio_stats_t *s);
void bc_ctl_update_progress(bc_ctl_t *c, bc_update_phase_t phase, int percent);
void bc_ctl_usb_event(bc_ctl_t *c, bc_usb_event_t ev);
void bc_ctl_radio_iq(bc_ctl_t *c, const uint8_t *data, size_t len);
void bc_ctl_rfid(bc_ctl_t *c, const bc_rfid_ev_t *ev);
// What is plugged into the header. display is NULL without one.
void bc_ctl_parts(bc_ctl_t *c, uint8_t rfid_chip, const char *display);
// Runs a command from the board's own buttons. Returns NULL, or why not.
const char *bc_ctl_local(bc_ctl_t *c, const char *json);
const char *bc_ctl_job_name(const bc_ctl_t *c);
