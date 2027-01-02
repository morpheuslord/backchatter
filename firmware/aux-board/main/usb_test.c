// USB policy test. Presents one harmless device to the computer under test on
// the USB-A socket (high speed), or on the header pins: D- on GPIO26, D+ on
// GPIO27 (full speed). The cable's 5 V wire must be cut either way: the board
// has power from the phone, and the socket always puts out 5 V of its own.
#include "board.h"
#include "class/hid/hid_device.h"
#include "esp_log.h"
#include "esp_private/usb_phy.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "tusb.h"
#include <string.h>

static const char *TAG = "usb_test";

// The only thing the keyboard can ever type. No Enter, so nothing runs.
static const char MARKER[] = "BACKCHATTER USB TEST";

#define PORT (cfg.pins ? 0 : 1) // the chip's two USB controllers

static usb_phy_handle_t phy;
static bc_usb_cfg_t cfg;
static volatile bool stop_asked;
static volatile int type_at = -1; // next step of the marker, or -1
static SemaphoreHandle_t stopped;

// ---- who we say we are ----

uint8_t const *tud_descriptor_device_cb(void)
{
    static tusb_desc_device_t d;
    d = (tusb_desc_device_t){
        .bLength = sizeof(d), .bDescriptorType = TUSB_DESC_DEVICE, .bcdUSB = 0x0200,
        .bDeviceClass = cfg.as == BC_USB_SERIAL ? TUSB_CLASS_MISC : 0,
        .bDeviceSubClass = cfg.as == BC_USB_SERIAL ? MISC_SUBCLASS_COMMON : 0,
        .bDeviceProtocol = cfg.as == BC_USB_SERIAL ? MISC_PROTOCOL_IAD : 0,
        .bMaxPacketSize0 = CFG_TUD_ENDPOINT0_SIZE, .idVendor = cfg.vid, .idProduct = cfg.pid, .bcdDevice = 0x0100,
        .iManufacturer = 1, .iProduct = 2, .iSerialNumber = 3, .bNumConfigurations = 1,
    };
    return (uint8_t const *)&d;
}

static uint8_t const hid_report[] = {TUD_HID_REPORT_DESC_KEYBOARD()};

// Packet sizes and timing depend on the speed the computer chose.
static uint8_t const *describe(bool high, uint8_t type)
{
    static uint8_t d[TUD_CONFIG_DESC_LEN + TUD_CDC_DESC_LEN];
    uint16_t bulk = high ? 512 : 64;
    uint8_t const keyboard[] = {
        TUD_CONFIG_DESCRIPTOR(1, 1, 0, TUD_CONFIG_DESC_LEN + TUD_HID_DESC_LEN, 0, 100),
        TUD_HID_DESCRIPTOR(0, 0, HID_ITF_PROTOCOL_KEYBOARD, sizeof(hid_report), 0x81, CFG_TUD_HID_EP_BUFSIZE, high ? 7 : 8),
    };
    uint8_t const storage[] = {
        TUD_CONFIG_DESCRIPTOR(1, 1, 0, TUD_CONFIG_DESC_LEN + TUD_MSC_DESC_LEN, 0, 100),
        TUD_MSC_DESCRIPTOR(0, 0, 0x01, 0x81, bulk),
    };
    uint8_t const serial[] = {
        TUD_CONFIG_DESCRIPTOR(1, 2, 0, TUD_CONFIG_DESC_LEN + TUD_CDC_DESC_LEN, 0, 100),
        TUD_CDC_DESCRIPTOR(0, 0, 0x81, 8, 0x02, 0x82, bulk),
    };
    switch (cfg.as) {
    case BC_USB_KEYBOARD: memcpy(d, keyboard, sizeof(keyboard)); break;
    case BC_USB_STORAGE: memcpy(d, storage, sizeof(storage)); break;
    default: memcpy(d, serial, sizeof(serial)); break;
    }
    d[1] = type;
    return d;
}

uint8_t const *tud_descriptor_configuration_cb(uint8_t index)
{
    return describe(tud_speed_get() == TUSB_SPEED_HIGH, TUSB_DESC_CONFIGURATION);
}

// What we would be at the other speed. Computers ask on the fast port only.
uint8_t const *tud_descriptor_other_speed_configuration_cb(uint8_t index)
{
    return cfg.pins ? NULL : describe(tud_speed_get() != TUSB_SPEED_HIGH, TUSB_DESC_OTHER_SPEED_CONFIG);
}

uint8_t const *tud_descriptor_device_qualifier_cb(void)
{
    static tusb_desc_device_qualifier_t q;
    tusb_desc_device_t const *d = (tusb_desc_device_t const *)tud_descriptor_device_cb();
    q = (tusb_desc_device_qualifier_t){
        .bLength = sizeof(q), .bDescriptorType = TUSB_DESC_DEVICE_QUALIFIER, .bcdUSB = d->bcdUSB,
        .bDeviceClass = d->bDeviceClass, .bDeviceSubClass = d->bDeviceSubClass, .bDeviceProtocol = d->bDeviceProtocol,
        .bMaxPacketSize0 = d->bMaxPacketSize0, .bNumConfigurations = 1,
    };
    return cfg.pins ? NULL : (uint8_t const *)&q;
}

uint16_t const *tud_descriptor_string_cb(uint8_t index, uint16_t langid)
{
    static uint16_t d[33];
    const char *s = index == 1 ? cfg.maker : index == 2 ? cfg.product : index == 3 ? cfg.serial : NULL;
    size_t n = 1;
    if (index == 0) {
        d[1] = 0x0409; // English
    } else if (!s) {
        return NULL;
    } else {
        for (n = 0; n < 32 && s[n]; n++) {
            d[n + 1] = (uint8_t)s[n];
        }
    }
    d[0] = (uint16_t)(TUSB_DESC_STRING << 8 | (2 * n + 2));
    return d;
}

// ---- keyboard ----

uint8_t const *tud_hid_descriptor_report_cb(uint8_t itf) { return hid_report; }
uint16_t tud_hid_get_report_cb(uint8_t itf, uint8_t id, hid_report_type_t type, uint8_t *buf, uint16_t len) { return 0; }
void tud_hid_set_report_cb(uint8_t itf, uint8_t id, hid_report_type_t type, uint8_t const *buf, uint16_t len) {}

// Each letter is two reports: key down, then all keys up.
static void type_step(void)
{
    static uint8_t const keys[128][2] = {HID_ASCII_TO_KEYCODE};
    int at = type_at;
    if (at < 0 || !tud_hid_ready()) {
        return;
    }
    uint8_t ch = (uint8_t)MARKER[at / 2];
    uint8_t key[6] = {at % 2 ? 0 : keys[ch][1]};
    if (!tud_hid_keyboard_report(0, !(at % 2) && keys[ch][0] ? KEYBOARD_MODIFIER_LEFTSHIFT : 0, key)) {
        return;
    }
    if (++at == 2 * (int)(sizeof(MARKER) - 1)) {
        at = -1;
        post_usb(BC_USB_EV_TYPED);
    }
    type_at = at;
}

// ---- storage: a tiny read-only FAT12 disk with one text file ----

#define SECTORS 64

static void disk_sector(uint32_t lba, uint8_t out[512])
{
    static const char TEXT[] = "This drive is a Backchatter USB policy test. It holds nothing else.\r\n";
    static const uint8_t BOOT[62] = {
        0xeb, 0x3c, 0x90, 'B', 'A', 'C', 'K', 'C', 'H', 'A', 'T', 0, 2, 1, 1, 0, 1, 16, 0, SECTORS, 0, 0xf8, 1, 0,
        1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x80, 0, 0x29, 1, 0, 0, 0,
        'B', 'C', ' ', 'T', 'E', 'S', 'T', ' ', ' ', ' ', ' ', 'F', 'A', 'T', '1', '2', ' ', ' ', ' ',
    };
    memset(out, 0, 512);
    if (lba == 0) {
        memcpy(out, BOOT, sizeof(BOOT));
        out[510] = 0x55;
        out[511] = 0xaa;
    } else if (lba == 1) { // FAT: two reserved entries, then the file's single cluster
        memcpy(out, (uint8_t[]){0xf8, 0xff, 0xff, 0xff, 0x0f}, 5);
    } else if (lba == 2) { // root directory
        memcpy(out, "BC TEST    \x08", 12);
        memcpy(out + 32, "README  TXT\x01", 12);
        out[32 + 26] = 2;
        out[32 + 28] = sizeof(TEXT) - 1;
    } else if (lba == 3) {
        memcpy(out, TEXT, sizeof(TEXT) - 1);
    }
}

uint32_t tud_msc_inquiry2_cb(uint8_t lun, scsi_inquiry_resp_t *r, uint32_t size)
{
    memcpy(r->vendor_id, "BackChat", 8);
    memcpy(r->product_id, "Policy test disk", 16);
    memcpy(r->product_rev, "1.0 ", 4);
    return sizeof(*r);
}
bool tud_msc_test_unit_ready_cb(uint8_t lun) { return true; }
void tud_msc_capacity_cb(uint8_t lun, uint32_t *count, uint16_t *size) { *count = SECTORS; *size = 512; }
bool tud_msc_is_writable_cb(uint8_t lun) { return false; }
int32_t tud_msc_write10_cb(uint8_t lun, uint32_t lba, uint32_t offset, uint8_t *buf, uint32_t size) { return -1; }
int32_t tud_msc_scsi_cb(uint8_t lun, uint8_t const cmd[16], void *buf, uint16_t size) { return -1; }
int32_t tud_msc_read10_cb(uint8_t lun, uint32_t lba, uint32_t offset, void *buf, uint32_t size)
{
    uint8_t s[512];
    if (lba >= SECTORS || offset >= 512) {
        return -1;
    }
    disk_sector(lba, s);
    uint32_t n = size < 512 - offset ? size : 512 - offset;
    memcpy(buf, s + offset, n);
    return (int32_t)n;
}

// ---- serial: swallows whatever arrives ----

void tud_cdc_rx_cb(uint8_t itf) { tud_cdc_read_flush(); }

// ---- what the computer does to us ----

void tud_mount_cb(void) { post_usb(BC_USB_EV_MOUNTED); }
void tud_umount_cb(void) { post_usb(BC_USB_EV_GONE); }
// Without the 5 V wire, an unplugged cable looks like a sleeping computer.
void tud_suspend_cb(bool remote_wakeup) { post_usb(BC_USB_EV_GONE); }
void tud_resume_cb(void)
{
    if (tud_mounted()) {
        post_usb(BC_USB_EV_MOUNTED);
    }
}

static volatile uint32_t setups;
void tud_event_hook_cb(uint8_t rhport, uint32_t event, bool in_isr)
{
    if (event == 6) { // DCD_EVENT_SETUP_RECEIVED; often in an interrupt, so only count
        setups++;
    }
}

static void usb_task(void *arg)
{
    uint32_t told = setups;
    while (!stop_asked) {
        tud_task_ext(10, false);
        // While we are being identified every request matters; afterwards they do not.
        for (; told != setups; told++) {
            if (!tud_mounted()) {
                post_usb(BC_USB_EV_SETUP);
            }
        }
        type_step();
    }
    xSemaphoreGive(stopped);
    vTaskDelete(NULL);
}

bool usb_test_start(const bc_usb_cfg_t *c)
{
    cfg = *c;
    stop_asked = false;
    type_at = -1;
    if (!stopped && !(stopped = xSemaphoreCreateBinary())) {
        return false;
    }
    usb_phy_config_t p = {
        .controller = USB_PHY_CTRL_OTG, .target = cfg.pins ? USB_PHY_TARGET_INT : USB_PHY_TARGET_UTMI,
        .otg_mode = USB_OTG_MODE_DEVICE, .otg_speed = cfg.pins ? USB_PHY_SPEED_FULL : USB_PHY_SPEED_HIGH,
    };
    if (usb_new_phy(&p, &phy) != ESP_OK) {
        ESP_LOGE(TAG, "USB port did not start");
        return false;
    }
    tusb_rhport_init_t init = {.role = TUSB_ROLE_DEVICE, .speed = cfg.pins ? TUSB_SPEED_FULL : TUSB_SPEED_HIGH};
    if (!tusb_rhport_init(PORT, &init)) {
        usb_del_phy(phy);
        return false;
    }
    if (xTaskCreatePinnedToCore(usb_task, "usb_test", 4096, NULL, 9, NULL, 0) != pdPASS) {
        tusb_deinit(PORT);
        usb_del_phy(phy);
        return false;
    }
    return true;
}

void usb_test_stop(void)
{
    stop_asked = true;
    xSemaphoreTake(stopped, portMAX_DELAY);
    tud_disconnect();
    vTaskDelay(pdMS_TO_TICKS(20));
    tusb_deinit(PORT);
    usb_del_phy(phy);
}

bool usb_test_type(void)
{
    if (type_at >= 0) {
        return false;
    }
    type_at = 0;
    return true;
}
