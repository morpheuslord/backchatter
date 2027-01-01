idf_component_register(SRCS "radio_main.c"
    PRIV_REQUIRES bc_core esp_hosted esp_wifi ieee802154 esp_ringbuf esp_event nvs_flash esp_timer app_update)
