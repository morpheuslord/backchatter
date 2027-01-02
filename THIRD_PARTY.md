# Third-party parts

Backchatter's own code is under the [GNU General Public License, version 3](https://github.com/morpheuslord/backchatter/blob/main/LICENSE). These parts come from others and keep their own licences.

## In this repository

| Part | Used for | Licence |
|---|---|---|
| [Archivo](https://github.com/Omnibus-Type/Archivo) | Text, and the lettering of the banner | [OFL 1.1](https://github.com/morpheuslord/backchatter/blob/main/assets/fonts/Archivo-OFL.txt) |
| [Iosevka](https://github.com/be5invis/Iosevka) | Code and numbers | [OFL 1.1](https://github.com/morpheuslord/backchatter/blob/main/assets/fonts/Iosevka-OFL.txt) |
| [Lucide](https://github.com/lucide-icons/lucide) | Icons | [ISC, and MIT for icons from Feather](https://github.com/morpheuslord/backchatter/blob/main/overrides/.icons/lucide/LICENSE) |
| [Natural Earth](https://www.naturalearthdata.com/) | Coastlines and borders | Public domain |
| [GeoNames](https://www.geonames.org/) | Cities on the server's map | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) |
| [Gradle Wrapper](https://github.com/gradle/gradle) | Building the app | Apache 2.0 |
| [Skills for designing boards](https://github.com/morpheuslord/backchatter/blob/main/.claude/skills/README.md), from four makers | Helping Claude Code with circuit boards. Not in any release | MIT |

## In the app

| Part | Licence |
|---|---|
| Flutter and its packages | BSD 3-Clause |
| lucide_icons_flutter | MIT |
| AndroidX, Kotlin, apksig, ZXing | Apache 2.0 |
| Bouncy Castle | MIT |
| SQLCipher | BSD 3-Clause |

## In the server's containers

| Part | Licence |
|---|---|
| Next.js, React, qrcode-generator | MIT |
| MapLibre GL JS, PMTiles | BSD 3-Clause |
| sharp, and the libvips it uses | Apache 2.0, LGPL 3.0 or later |
| FastAPI, redis-py, PyJWT, sgp4, hpack | MIT |
| Uvicorn, HTTPX, webauthn, NumPy | BSD 3-Clause |
| cryptography | Apache 2.0 or BSD 3-Clause |
| Psycopg | LGPL 3.0 |
| Libraries for Claude, OpenAI and Gemini | Apache 2.0 |
| certifi | MPL 2.0 |
| pyscard | LGPL 2.1 or later |
| Caddy and its Cloudflare module | Apache 2.0 |
| age | BSD 3-Clause |
| PostgreSQL's backup tools | PostgreSQL Licence |

The containers start from the official Python, Node.js and Caddy images, which hold further software under its own licences. We haven't checked every system package inside them. PostgreSQL, Redis and cloudflared run as separate containers from their own makers.

The full lists with versions are in [`uv.lock`](https://github.com/morpheuslord/backchatter/blob/main/server/backend/uv.lock), [`package-lock.json`](https://github.com/morpheuslord/backchatter/blob/main/server/web/package-lock.json) and [`pubspec.lock`](https://github.com/morpheuslord/backchatter/blob/main/pubspec.lock).

## In the board's firmware

| Part | Licence |
|---|---|
| ESP-IDF, ESP-Hosted, Apache NimBLE | Apache 2.0 |
| Espressif's Wi-Fi and radio libraries | Apache 2.0, given out only as compiled files |
| FreeRTOS, TinyUSB, cJSON | MIT |

The radio spectrum uses a part of the chip that the [ESP-SDR](https://github.com/ESPARGOS/esp-sdr) project worked out and documented. The code is our own.

Espressif's compiled libraries come without source code. An [extra permission](https://github.com/morpheuslord/backchatter/blob/main/firmware/LICENSE-EXCEPTION.md), for the firmware only, lets you pass on builds that contain them.

## On the docs site

The [flasher](https://morpheuslord.github.io/backchatter/board/flash/) uses these. They are fetched when the site is built, and their licence texts lie next to them.

| Part | Used for | Licence |
|---|---|---|
| [esptool-js](https://github.com/espressif/esptool-js), with Espressif's flasher stubs | Writing to the board | Apache 2.0 |
| [pako](https://github.com/nodeca/pako), atob-lite, inside esptool-js | Packing the data | MIT |
| [web-serial-polyfill](https://github.com/google/web-serial-polyfill) | Reaching the board from Android | Apache 2.0 |

## Fetched while you use it

Street maps are made from [OpenStreetMap](https://www.openstreetmap.org/copyright), under the Open Database License. The server gets them from [OpenFreeMap](https://openfreemap.org/). Tower places come from [BeaconDB](https://beacondb.net/), and satellite orbits from [CelesTrak](https://celestrak.org/). None of this data is in the repository. Released containers hold a recent copy of the orbits.
