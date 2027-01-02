// The HW-787AB module on the header: a 128x64 OLED on I2C, a knob that can be
// pushed, and two buttons. Optional, and may be plugged in at any time.
#include "board.h"
#include "driver/gpio.h"
#include "driver/i2c_master.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/task.h"
#include "nvs.h"
#include <string.h>

static i2c_master_bus_handle_t bus;
static i2c_master_dev_handle_t oled;
static QueueHandle_t inputs, pictures;
static esp_timer_handle_t sampler;
static volatile bool there, sh1106;

const char *display_chip(void) { return !there ? NULL : sh1106 ? "sh1106" : "ssd1306"; }

// Every millisecond while a display is there.
static void sample(void *arg)
{
    static bc_knob_t knob = {.was = 3};
    static bc_button_t push, confirm, back;
    bc_ui_input_t in;
    int step = bc_knob_read(&knob, gpio_get_level(PIN_KNOB_A), gpio_get_level(PIN_KNOB_B));
    if (step) {
        in = step > 0 ? BC_UI_RIGHT : BC_UI_LEFT;
        xQueueSend(inputs, &in, 0);
    }
    if (bc_button_read(&push, !gpio_get_level(PIN_KNOB_PUSH))) {
        in = BC_UI_PUSH;
        xQueueSend(inputs, &in, 0);
    }
    if (bc_button_read(&confirm, !gpio_get_level(PIN_CONFIRM))) {
        in = BC_UI_CONFIRM;
        xQueueSend(inputs, &in, 0);
    }
    if (bc_button_read(&back, !gpio_get_level(PIN_BACK))) {
        in = BC_UI_BACK;
        xQueueSend(inputs, &in, 0);
    }
}

// SSD1306 start-up. An SH1106 takes the same, and ignores what it lacks.
static const uint8_t SETUP[] = {
    0x00, 0xae, 0xd5, 0x80, 0xa8, 0x3f, 0xd3, 0x00, 0x40, 0x8d, 0x14, 0xa1, 0xc8, 0xda, 0x12,
    0x81, 0x8f, 0xd9, 0xf1, 0xdb, 0x40, 0xa4, 0xa6, 0x20, 0x02, 0xaf,
};

static bool attach(void)
{
    uint8_t address = i2c_master_probe(bus, 0x3c, 20) == ESP_OK ? 0x3c : i2c_master_probe(bus, 0x3d, 20) == ESP_OK ? 0x3d : 0;
    i2c_device_config_t dev = {.dev_addr_length = I2C_ADDR_BIT_LEN_7, .device_address = address, .scl_speed_hz = 400000};
    if (!address || i2c_master_bus_add_device(bus, &dev, &oled) != ESP_OK) {
        return false;
    }
    vTaskDelay(pdMS_TO_TICKS(100)); // it may have just got power
    if (i2c_master_transmit(oled, SETUP, sizeof(SETUP), 50) != ESP_OK) {
        i2c_master_bus_rm_device(oled);
        return false;
    }
    return true;
}

static bool paint(const uint8_t *picture)
{
    uint8_t row[133] = {0x40};
    for (int page = 0; page < 8; page++) {
        // An SH1106 is 132 dots wide inside, with the glass in the middle.
        uint8_t at[] = {0x00, (uint8_t)(0xb0 | page), sh1106 ? 2 : 0, 0x10};
        memcpy(row + 1, picture + page * 128, 128);
        if (i2c_master_transmit(oled, at, sizeof(at), 50) != ESP_OK || i2c_master_transmit(oled, row, 129, 50) != ESP_OK) {
            return false;
        }
    }
    return true;
}

static void task(void *arg)
{
    static uint8_t picture[BC_UI_BYTES], last[BC_UI_BYTES];
    int64_t setup_at = 0;
    for (;;) {
        if (!there) {
            if (attach()) {
                there = true;
                esp_timer_start_periodic(sampler, 1000);
            } else {
                vTaskDelay(pdMS_TO_TICKS(2000));
            }
            continue;
        }
        bool fresh = xQueueReceive(pictures, picture, pdMS_TO_TICKS(1000));
        if (fresh) {
            memcpy(last, picture, sizeof(last));
        }
        // Without news the last picture goes out again. That reaches a display
        // that lost power for a moment, and notices one that is gone.
        if (!fresh && esp_timer_get_time() - setup_at > 5000000) {
            setup_at = esp_timer_get_time();
            i2c_master_transmit(oled, SETUP, sizeof(SETUP), 50);
        }
        if (!paint(last)) {
            there = false;
            esp_timer_stop(sampler);
            i2c_master_bus_rm_device(oled);
        }
    }
}

void display_start(void)
{
    i2c_master_bus_config_t cfg = {
        .i2c_port = -1, .sda_io_num = PIN_OLED_SDA, .scl_io_num = PIN_OLED_SCL, .clk_source = I2C_CLK_SRC_DEFAULT,
        .glitch_ignore_cnt = 7, .flags.enable_internal_pullup = true,
    };
    gpio_config_t in = {
        .pin_bit_mask = 1ULL << PIN_KNOB_PUSH | 1ULL << PIN_KNOB_A | 1ULL << PIN_KNOB_B | 1ULL << PIN_CONFIRM | 1ULL << PIN_BACK,
        .mode = GPIO_MODE_INPUT, .pull_up_en = GPIO_PULLUP_ENABLE,
    };
    esp_timer_create_args_t every = {.callback = sample, .name = "knob"};
    nvs_handle_t h;
    uint8_t v = 0;
    if (nvs_open("display", NVS_READONLY, &h) == ESP_OK) {
        nvs_get_u8(h, "sh1106", &v);
        nvs_close(h);
    }
    sh1106 = v;
    inputs = xQueueCreate(16, sizeof(bc_ui_input_t));
    pictures = xQueueCreate(1, BC_UI_BYTES);
    esp_log_level_set("i2c.master", ESP_LOG_NONE); // no display is not an error
    if (!inputs || !pictures || gpio_config(&in) != ESP_OK || i2c_new_master_bus(&cfg, &bus) != ESP_OK || esp_timer_create(&every, &sampler) != ESP_OK) {
        ESP_LOGE("display", "the pins for the display could not be set up");
        return;
    }
    xTaskCreatePinnedToCore(task, "display", 4096, NULL, 4, NULL, 0);
}

bool display_set_chip(bool sh)
{
    nvs_handle_t h;
    if (nvs_open("display", NVS_READWRITE, &h) != ESP_OK) {
        return false;
    }
    bool ok = nvs_set_u8(h, "sh1106", sh) == ESP_OK && nvs_commit(h) == ESP_OK;
    nvs_close(h);
    sh1106 = sh;
    return ok;
}

bool display_input(bc_ui_input_t *in) { return inputs && xQueueReceive(inputs, in, 0) == pdTRUE; }
void display_show(const uint8_t picture[BC_UI_BYTES]) { xQueueOverwrite(pictures, picture); }
