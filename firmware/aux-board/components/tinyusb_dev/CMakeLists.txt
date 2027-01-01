# TinyUSB's device side only, straight from source, so each test can choose its
# own identity at run time.
set(t ../../../deps/tinyusb/src)
idf_component_register(
    SRCS ${t}/tusb.c ${t}/common/tusb_fifo.c ${t}/device/usbd.c
         ${t}/portable/synopsys/dwc2/dcd_dwc2.c ${t}/portable/synopsys/dwc2/dwc2_common.c
         ${t}/class/hid/hid_device.c ${t}/class/msc/msc_device.c ${t}/class/cdc/cdc_device.c
    INCLUDE_DIRS ${t} .
    REQUIRES freertos esp_hw_support soc
    PRIV_REQUIRES esp_mm)
target_compile_options(${COMPONENT_LIB} PRIVATE -Wno-implicit-fallthrough)
