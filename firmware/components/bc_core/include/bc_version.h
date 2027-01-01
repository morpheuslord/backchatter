#pragma once
// One version for both chips. tools/build.sh stamps it into the radio image.
#define BC_FW_VERSION "0.1.0"
// The radio firmware reports itself as this prefix plus the version, which is
// how the main chip tells it from the factory firmware.
#define BC_RADIO_PREFIX "bc-"
