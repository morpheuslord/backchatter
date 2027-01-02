idf_component_register(SRCS "main.c" "radio_link.c" "usb_test.c" "rfid.c" "display.c"
    PRIV_REQUIRES bc_core bc_ctl bc_rfid bc_ui esp_driver_spi esp_driver_i2c esp_driver_gpio tinyusb_dev esp_hosted esp_driver_uart esp_driver_tsens
                  esp_event esp_partition esp_timer nvs_flash usb)
