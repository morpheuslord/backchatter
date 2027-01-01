idf_component_register(SRCS "main.c" "radio_link.c" "usb_test.c"
    PRIV_REQUIRES bc_core bc_ctl tinyusb_dev esp_hosted esp_driver_uart esp_driver_tsens
                  esp_event esp_partition esp_timer nvs_flash usb)
