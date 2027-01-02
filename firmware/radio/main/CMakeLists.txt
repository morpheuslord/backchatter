idf_component_register(SRCS "radio_main.c" "radio_ble.c" "radio_sdr.c"
    PRIV_REQUIRES bc_core esp_hosted esp_wifi esp_phy bt ieee802154 esp_ringbuf esp_event nvs_flash esp_timer app_update)
# The sample recorder's memory must stay free of code and variables.
target_link_options(${COMPONENT_LIB} INTERFACE "-Wl,-T,${CMAKE_CURRENT_SOURCE_DIR}/samples.ld")
