// RC522 on the header. All the card logic is in components/bc_rfid.
#include "board.h"
#include "driver/gpio.h"
#include "driver/spi_master.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/task.h"
#include <string.h>

static spi_device_handle_t spi;
static QueueHandle_t jobs;
static volatile bool stopping;

static bool io_spi(void *ctx, const uint8_t *tx, uint8_t *rx, size_t len)
{
    spi_transaction_t t = {.length = len * 8, .flags = SPI_TRANS_USE_TXDATA | SPI_TRANS_USE_RXDATA};
    if (len > 4) {
        return false;
    }
    memcpy(t.tx_data, tx, len);
    if (spi_device_polling_transmit(spi, &t) != ESP_OK) {
        return false;
    }
    memcpy(rx, t.rx_data, len);
    return true;
}
static void io_reset(void *ctx, bool held) { gpio_set_level(PIN_RFID_RST, !held); }
static void io_sleep(void *ctx, int ms) { vTaskDelay(pdMS_TO_TICKS(ms)); }
static uint64_t io_now(void *ctx) { return (uint64_t)esp_timer_get_time() / 1000; }
static const bc_rfid_io_t IO = {.spi = io_spi, .reset = io_reset, .sleep_ms = io_sleep, .now_ms = io_now};

static bool asked_to_stop(void *ctx) { return stopping; }
static void emit(void *ctx, const bc_rfid_ev_t *ev) { post_rfid(ev); }

static void task(void *arg)
{
    static bc_rfid_cfg_t cfg;
    for (;;) {
        // While idle, see now and then if a reader has been plugged in.
        post_rfid_chip(bc_rfid_probe(&IO));
        if (xQueueReceive(jobs, &cfg, pdMS_TO_TICKS(3000))) {
            bc_rfid_run(&IO, &cfg, asked_to_stop, emit, NULL);
        }
    }
}

void rfid_start(void)
{
    spi_bus_config_t bus = {
        .mosi_io_num = PIN_RFID_MOSI, .miso_io_num = PIN_RFID_MISO, .sclk_io_num = PIN_RFID_SCK,
        .quadwp_io_num = -1, .quadhd_io_num = -1, .max_transfer_sz = 32,
    };
    // 4 MHz: the chip takes 10, loose wires often don't.
    spi_device_interface_config_t dev = {.clock_speed_hz = 4000000, .mode = 0, .spics_io_num = PIN_RFID_SS, .queue_size = 1};
    gpio_config_t out = {.pin_bit_mask = 1ULL << PIN_RFID_RST, .mode = GPIO_MODE_OUTPUT};
    jobs = xQueueCreate(1, sizeof(bc_rfid_cfg_t));
    if (!jobs || gpio_config(&out) != ESP_OK || spi_bus_initialize(SPI2_HOST, &bus, SPI_DMA_DISABLED) != ESP_OK
            || spi_bus_add_device(SPI2_HOST, &dev, &spi) != ESP_OK) {
        ESP_LOGE("rfid", "the pins for the reader could not be set up");
        return;
    }
    gpio_set_pull_mode(PIN_RFID_MISO, GPIO_PULLDOWN_ONLY); // reads as zeros without a reader
    xTaskCreatePinnedToCore(task, "rfid", 6144, NULL, 5, NULL, 0);
}

bool rfid_run(const bc_rfid_cfg_t *cfg)
{
    stopping = false;
    return spi && xQueueSend(jobs, cfg, 0) == pdTRUE;
}
void rfid_stop(void) { stopping = true; }
