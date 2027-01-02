// Glue between the hardware files. Every post_* call is safe from any task.
#pragma once
#include "bc_ctl.h"
#include "bc_ui.h"

// Header pins. The wiring table in ../README.md and docs/board/wiring.md says
// the same. Nothing else on the board uses these, except 7 and 8: that bus also
// has the sound chip, at another address.
#define PIN_RFID_SS 20
#define PIN_RFID_SCK 21
#define PIN_RFID_MOSI 22
#define PIN_RFID_MISO 32
#define PIN_RFID_RST 33
#define PIN_OLED_SDA 7
#define PIN_OLED_SCL 8
#define PIN_KNOB_PUSH 23
#define PIN_KNOB_A 4
#define PIN_KNOB_B 5
#define PIN_CONFIRM 2
#define PIN_BACK 3

void post_radio_state(bc_radio_state_t state, const char *fw);
void post_radio_records(const uint8_t *data, size_t len);
void post_radio_iq(const uint8_t *data, size_t len);
void post_radio_stats(const bc_radio_stats_t *s);
void post_update(bc_update_phase_t phase, int percent);
void post_usb(bc_usb_event_t ev);
void post_rfid(const bc_rfid_ev_t *ev);
void post_rfid_chip(uint8_t version);

// radio_link.c. None of these block.
void radio_link_start(void);
bool radio_link_run(const bc_radio_cfg_t *cfg);
void radio_link_stop(void);
bool radio_link_update(void);

// usb_test.c
bool usb_test_start(const bc_usb_cfg_t *cfg);
void usb_test_stop(void);
bool usb_test_type(void);

// rfid.c
void rfid_start(void);
bool rfid_run(const bc_rfid_cfg_t *cfg);
void rfid_stop(void);

// display.c. Looks for the display every two seconds, so it can be plugged in
// or left out. Nothing waits for it.
void display_start(void);
const char *display_chip(void); // NULL without one
bool display_set_chip(bool sh1106);
bool display_input(bc_ui_input_t *in); // the next turn or press, if any
void display_show(const uint8_t picture[BC_UI_BYTES]);
