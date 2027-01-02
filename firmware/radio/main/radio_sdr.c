// The C6 as a receiver for raw samples. Receive only, and experimental.
//
// Espressif doesn't document the recorder used here. The ESP-SDR project
// (https://github.com/ESPARGOS/esp-sdr) found out how it works and published
// the registers; this file is our own code written from those findings. The
// chip's receiver writes one word per sample into a fixed piece of memory,
// then the processor reads it.
#include "eh_cp_feat_peer_data.h"
#include "esp_check.h"
#include "esp_rom_sys.h"
#include "esp_timer.h"
#include "esp_wifi.h"
#include "heap_memory_layout.h"
#include "radio.h"
#include "soc/soc.h"
#include <string.h>

// While the recorder runs, this whole block is out of the processor's reach.
#define BLOCK 0x40840000
SOC_RESERVE_MEMORY_REGION(BLOCK, BLOCK + SDR_MEMORY, bc_samples);
uint8_t *const sdr_memory = (uint8_t *)BLOCK;
#define WORDS ((volatile uint32_t *)BLOCK)

#define REG_MEMORY_OWNER 0x60095004 // bits 8-11: one 128 KB block each for the recorder
#define REG_CLOCKS_A 0x600a9804
#define REG_CLOCKS_B 0x600a980c
#define REG_CLOCKS_C 0x600a9814
#define REG_RECORD 0x600a9004 // 0-14 count, 15-16 rate, 18 done, 19 start, 31 on
#define REG_SOURCE 0x600a9008 // 15-18: what starts a recording, 15 is software
#define REG_LANES 0x600a9014  // four 6-bit signal numbers, 0 to 3 are I and Q
#define REG_BT_GATE 0x600a20b4
#define REG_GAIN 0x600a702c   // 8-14 highest step, 23 manual, 24-31 step
#define DONE (1u << 18)
#define START (1u << 19)
#define ON (1u << 31)
#define UNWRITTEN 0xa5a0055au

// In Espressif's radio library, without a header.
extern void chip_v7_set_chan(unsigned mhz, unsigned mode);
extern void phy_set_freq(unsigned mhz, int offset_khz);
extern void ram_stop_tx_tone(unsigned);
extern void pbus_workmode(void);
extern void rom_pbus_xpd_tx_off(void);
extern void ram_pbus_xpd_rx_on(unsigned);
extern void set_rxclk_en(unsigned);
extern unsigned rom_chip_i2c_readReg(unsigned block, unsigned host, unsigned reg);
extern void rom_chip_i2c_writeReg(unsigned block, unsigned host, unsigned reg, unsigned value);

static uint32_t seq;
static int64_t next_at;

// Below 2210 MHz the tuner only locks with its divider set to 5/6.
static void divider(bool five_sixths)
{
    unsigned v = rom_chip_i2c_readReg(0x62, 1, 16);
    rom_chip_i2c_writeReg(0x62, 1, 16, five_sixths ? v | 8 : v & ~8u);
}

static void tune(uint32_t khz)
{
    bool low = khz < 2210000;
    uint32_t pll = low ? khz / 5 * 6 + khz % 5 * 6 / 5 : khz;
    divider(false);
    chip_v7_set_chan(2412, 0); // calibrates on a real channel first
    phy_set_freq(pll / 1000, (int)(pll % 1000));
    ram_stop_tx_tone(1);
    pbus_workmode();
    rom_pbus_xpd_tx_off(); // the transmitter stays off in this mode
    ram_pbus_xpd_rx_on(1);
    set_rxclk_en(1);
    uint32_t g = REG_READ(REG_GAIN) & 0x007fffff, top = (g >> 8) & 0x7f;
    if (cfg.gain && top && top < 80) {
        uint32_t want = cfg.gain < top ? cfg.gain : top;
        // The step only takes effect when it changes while manual is on.
        REG_WRITE(REG_GAIN, g | 1u << 23 | (want - 1) << 24);
        esp_rom_delay_us(2);
        REG_WRITE(REG_GAIN, g | 1u << 23 | want << 24);
        esp_rom_delay_us(2);
    } else {
        REG_WRITE(REG_GAIN, g);
    }
    divider(low);
    esp_rom_delay_us(3000);
}

static bool record(unsigned n)
{
    static const uint32_t RATE[] = {0, 1, 3}; // 80 MS/s divided by 1, 2 and 5
    for (unsigned i = 0; i < n; i++) {
        WORDS[i] = UNWRITTEN;
    }
    uint32_t owner = REG_READ(REG_MEMORY_OWNER), ctrl = n | RATE[cfg.rate] << 15;
    REG_WRITE(REG_CLOCKS_A, 0xffffffff);
    REG_WRITE(REG_CLOCKS_C, 0x7ffff);
    REG_WRITE(REG_CLOCKS_B, 0xffffffff);
    REG_WRITE(REG_RECORD, 0);
    REG_WRITE(REG_LANES, (REG_READ(REG_LANES) & ~0x01ffffffu) | 1u << 6 | 2u << 12 | 3u << 18);
    REG_WRITE(REG_SOURCE, (REG_READ(REG_SOURCE) & ~(15u << 15)) | 15u << 15);
    REG_WRITE(REG_BT_GATE, REG_READ(REG_BT_GATE) & ~1u);
    REG_WRITE(REG_MEMORY_OWNER, (owner & ~0xf00u) | 1u << 10);
    __asm__ volatile("fence rw,rw");
    REG_READ(REG_MEMORY_OWNER);

    REG_WRITE(REG_RECORD, ctrl | DONE); // clears the flag of the last one
    REG_WRITE(REG_RECORD, ctrl | ON);
    REG_WRITE(REG_RECORD, ctrl | ON | START);
    REG_WRITE(REG_RECORD, ctrl | ON);
    int64_t until = esp_timer_get_time() + 20000;
    bool done = false;
    while (!done && esp_timer_get_time() < until) {
        done = REG_READ(REG_RECORD) & DONE;
    }

    REG_WRITE(REG_RECORD, 0);
    REG_WRITE(REG_MEMORY_OWNER, owner);
    __asm__ volatile("fence rw,rw");
    REG_READ(REG_MEMORY_OWNER);
    for (unsigned i = 0; done && i < n; i++) {
        done = WORDS[i] != UNWRITTEN;
    }
    return done;
}

esp_err_t sdr_on(void)
{
    wifi_init_config_t init = WIFI_INIT_CONFIG_DEFAULT();
    init.nvs_enable = 0;
    init.static_rx_buf_num = 4; // nothing is decoded in this mode
    ESP_RETURN_ON_FALSE(cfg.rate < 3 && cfg.samples >= 64 && cfg.samples <= BC_IQ_MAX, ESP_ERR_INVALID_ARG, "sdr", "settings");
    ESP_RETURN_ON_ERROR(esp_wifi_init(&init), "sdr", "init");
    ESP_RETURN_ON_ERROR(esp_wifi_set_mode(WIFI_MODE_NULL), "sdr", "mode");
    ESP_RETURN_ON_ERROR(esp_wifi_start(), "sdr", "start");
    ESP_RETURN_ON_ERROR(esp_wifi_set_ps(WIFI_PS_NONE), "sdr", "power");
    // No frames may be queued from here on: the queue's memory is about to be used.
    ESP_RETURN_ON_ERROR(esp_wifi_set_promiscuous_rx_cb(NULL), "sdr", "callback");
    ESP_RETURN_ON_ERROR(esp_wifi_set_promiscuous(true), "sdr", "receive");
    ESP_RETURN_ON_ERROR(esp_wifi_set_channel(1, WIFI_SECOND_CHAN_NONE), "sdr", "channel");
    tune(cfg.center_khz);
    seq = 0;
    next_at = 0;
    return ESP_OK;
}

void sdr_poll(void)
{
    enum { EACH = 1000 };
    static uint8_t msg[sizeof(bc_iq_t) + EACH * 4];
    static int misses;
    int64_t now = esp_timer_get_time();
    if (now < next_at) {
        return;
    }
    next_at = now + cfg.every_ms * 1000LL;
    if (!record(cfg.samples)) {
        st.lost++;
        if (++misses >= 5) {
            misses = 0;
            radio_done(true);
        }
        return;
    }
    misses = 0;
    bc_iq_t h = {.job = cfg.job, .seq = ++seq, .t_us = (uint64_t)now, .total = cfg.samples};
    for (unsigned at = 0; at < cfg.samples; at += EACH) {
        h.offset = (uint16_t)at;
        h.count = (uint16_t)(cfg.samples - at < EACH ? cfg.samples - at : EACH);
        memcpy(msg, &h, sizeof(h));
        memcpy(msg + sizeof(h), sdr_memory + at * 4, h.count * 4u);
        if (eh_cp_feat_peer_data_send(BC_RADIO_IQ, msg, sizeof(h) + h.count * 4u) != ESP_OK) {
            st.lost++;
            return; // the P4 drops the unfinished snapshot
        }
    }
    st.kept++;
    st.bytes += cfg.samples * 4u;
}

void sdr_off(void)
{
    REG_WRITE(REG_GAIN, REG_READ(REG_GAIN) & 0x007fffff);
    divider(false);
    esp_wifi_set_promiscuous(false);
    esp_wifi_stop();
    esp_wifi_deinit();
}
