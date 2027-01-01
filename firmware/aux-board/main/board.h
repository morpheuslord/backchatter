// Glue between the hardware files. Every post_* call is safe from any task.
#pragma once
#include "bc_ctl.h"

void post_radio_state(bc_radio_state_t state, const char *fw);
void post_radio_records(const uint8_t *data, size_t len);
void post_radio_stats(const bc_radio_stats_t *s);
void post_update(bc_update_phase_t phase, int percent);
void post_usb(bc_usb_event_t ev);

// radio_link.c. None of these block.
void radio_link_start(void);
bool radio_link_run(const bc_radio_cfg_t *cfg);
void radio_link_stop(void);
bool radio_link_update(void);

// usb_test.c
bool usb_test_start(const bc_usb_cfg_t *cfg);
void usb_test_stop(void);
bool usb_test_type(void);
