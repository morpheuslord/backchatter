// Shared by the radio chip's files. Only radio_task starts and stops modes.
#pragma once
#include "bc_air.h"
#include "esp_err.h"

extern bc_radio_cfg_t cfg;
extern bc_radio_stats_t st;
extern volatile bool listening;

// Hands a record to the P4. From any task, not from an interrupt.
void radio_hand(const bc_rec_t *head, const void *first, size_t first_len, const void *rest, size_t rest_len);
// Ends the job from inside a mode.
void radio_done(bool failed);

// radio_ble.c
esp_err_t ble_on(void);
void ble_off(void);

// radio_sdr.c
esp_err_t sdr_on(void);
void sdr_poll(void);
void sdr_off(void);
// Memory the sample recorder writes to. The frame queue lives there in all
// other modes.
extern uint8_t *const sdr_memory;
#define SDR_MEMORY (128 * 1024)
