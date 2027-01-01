# Aux board message format, version 1

How the phone and the ESP32-P4-NANO talk over the board's USB-C port. The
firmware in this folder, the simulator and the tests all use this format.

## Connection

- The USB-C port is a serial port (CH343 chip, USB ID `1a86:55d3`), 8N1.
- It always starts at **921600 baud**. `link.baud` can raise it.
- Opening the port may reset the board. Wait for the `hello` event, or send
  `hello` until it answers. Ignore bytes that do not decode: the chip prints
  boot text before the firmware starts.

## Frames

Each frame is COBS-encoded and ends with one `00` byte. Decoded, little-endian:

| Bytes | Field |
|---|---|
| 1 | format version, `1` |
| 1 | type |
| 2 | sequence number, per direction. A gap means frames were lost |
| n | payload, at most 4096 bytes |
| 4 | CRC-32 (zlib) of everything before it |

| Type | Direction | Payload |
|---|---|---|
| `01` command | phone to board | JSON |
| `02` reply | board to phone | JSON |
| `03` event | board to phone | JSON |
| `10` packet | board to phone | binary, see below |
| `7f` log | board to phone | plain text, for a developer view |

## Commands

`{"id":7,"op":"wifi.survey","channels":[1,6,11]}`. `id` is a whole number from
1 to 2147483647 that the phone picks. The reply carries the same `id`:
`{"id":7,"ok":true,"job":3}` or `{"id":7,"ok":false,"err":"lab_closed","msg":"Open the Lab first"}`.

| Command | Parameters | Needs Lab | Does |
|---|---|---|---|
| `hello` | | no | board, firmware and radio details, same fields as the `hello` event |
| `ping` | | no | keeps the Lab open |
| `status` | | no | sends a `status` event now |
| `link.baud` | `baud`: 921600, 1500000, 2000000 or 3000000 | no | replies at the old speed, then switches. Without a valid command at the new speed in 3 s it goes back to 921600. It also goes back after 10 s without a command |
| `lab.open` | `seconds`: 1 to 900 | no | unlocks the tools below. Once open, it cannot be extended |
| `lab.close` | | no | stops everything and locks |
| `job.stop` | | no | stops the running job |
| `wifi.survey` | `channels`: list of 1 to 13, default all. `dwell_ms`: 100 to 5000, default 250 | yes | finds networks, hopping through the channels until stopped |
| `wifi.capture` | `bssid`, `channel` | yes | captures every frame to or from that one network |
| `zigbee.survey` | `channels`: list of 11 to 26, default all. `dwell_ms`: 100 to 5000, default 500 | yes | finds Zigbee and Thread networks |
| `zigbee.capture` | `pan`: such as `"0x1a62"`, `channel` | yes | captures that one network |
| `usb.test` | `as`: `keyboard`, `storage` or `serial`. Optional `vid`, `pid` (`"0x1234"`), `maker`, `product`, `serial` (up to 31 plain characters) | yes | presents that USB device to the computer under test |
| `usb.type` | | yes | keyboard test only: types the fixed line `BACKCHATTER USB TEST`, without Enter |
| `radio.update` | | no | installs the bundled radio firmware on the C6 chip |

One job runs at a time. Starting another returns `busy`.

Error codes: `bad_json`, `bad_request`, `unknown_op`, `lab_closed`, `lab_open`,
`busy`, `no_job`, `radio_offline`, `radio_outdated`, `not_ready`, `failed`.

**Keep-alive.** While the Lab is open or the baud rate is raised, send any command at least every 5 s. After
10 s of silence the board stops the job and locks itself. It also locks when the
Lab time runs out.

## Events

Every event has `ev`, and `t`, milliseconds since the board started.

`hello`, after boot:

```json
{"ev":"hello","t":812,"proto":1,"board":"esp32-p4-nano","fw":"0.1.0","simulated":false,
 "radio":{"state":"ready","fw":"0.1.0"},"ops":["wifi.survey","wifi.capture","zigbee.survey","zigbee.capture","usb.test"]}
```

`status`, every second and after every change. This is the one to draw "what the board is doing" from:

```json
{"ev":"status","t":61012,
 "lab":{"open":true,"left_s":840},
 "radio":{"state":"ready","fw":"0.1.0"},
 "job":{"id":3,"op":"wifi.capture","phase":"running","ran_ms":12000},
 "link":{"baud":921600,"lost":0},
 "temp_c":41.5,"heap_kb":402}
```

- `job` is `null` when idle. `phase` is `preparing`, `running` or `stopping`.
- `radio.state` is `starting`, `ready`, `outdated`, `updating` or `offline`.
- `link.lost` counts packets dropped because the USB-C link was full.
- `temp_c` is `null` if it cannot be read.

`job`, when a job ends:
`{"ev":"job","t":73000,"id":3,"op":"wifi.capture","result":"stopped","ran_ms":24000}`.
`result` is `stopped` (the phone asked), `lab_closed`, `lab_expired`, `phone_gone`, `done` or `failed`.

`progress`, twice a second while a radio job runs:

```json
{"ev":"progress","t":62000,"job":3,"channel":6,"step":2,"steps":3,
 "frames":{"mgmt":410,"data":1822,"ctrl":377,"other":0},
 "kept":2203,"bytes":318220,"lost_radio":0,"fps":214,"rssi":-52}
```

- `frames` counts everything heard, `kept` only what matched the target.
- `step` of `steps` is the place in the channel list. `rssi` is the last frame's strength.
- Zigbee jobs use the same fields: `mgmt` is beacons and commands, `ctrl` is acknowledgements.
- Counters run from the start of the job.

`wifi.ap`, a network seen in a survey, again at most once a second when its signal changes:
`{"ev":"wifi.ap","t":1,"job":1,"bssid":"02:00:00:aa:00:01","ssid":"Homelab","ssid_hex":"486f6d656c6162","channel":6,"rssi":-48,"security":"wpa2","hidden":false}`.
`security` is `open`, `wep`, `wpa`, `wpa2`, `wpa2/wpa3`, `wpa3`, `enterprise` or `owe`. `ssid` has unprintable bytes replaced with `?`, so use `ssid_hex` to compare names.

`zigbee.pan`, a network seen in a survey:
`{"ev":"zigbee.pan","t":1,"job":2,"pan":"0x1a62","channel":15,"rssi":-61,"frames":12}`.

`usb`, each step of a USB test. `phase` moves through:

| Phase | Meaning | `verdict` |
|---|---|---|
| `waiting` | device is ready, no computer has looked yet | |
| `reading` | the computer is asking what the device is | |
| `accepted` | the computer turned the device on, so its rules allowed it | `allowed` |
| `refused` | the computer read the identity but had not turned it on 5 s later | `blocked` |
| `no_host` | nothing asked within 30 s. Check the cable | `no_host` |
| `typed` | the marker line went out | `allowed` |
| `unplugged` | the computer went away or to sleep after accepting | |

`{"ev":"usb","t":1,"job":4,"as":"keyboard","vid":"0x303a","pid":"0x4001","phase":"accepted","verdict":"allowed","reads":5}`.
`reads` counts identity requests from the computer. `accepted` can still follow `refused`, for example when someone approves the device by hand.

`radio.update`: `{"ev":"radio.update","t":1,"percent":40,"phase":"writing"}`. `phase` is
`writing`, `restarting` or `failed`. The board restarts itself after `restarting`, so a new `hello` follows, and the update
worked if `radio.state` then becomes `ready`.

## Packets

Sent only by the two capture jobs, one captured frame each:

| Bytes | Field |
|---|---|
| 1 | source: `1` Wi-Fi, `2` Zigbee or Thread |
| 1 | channel |
| 1 | signal strength in dBm, signed |
| 1 | flags: bit 0 set if the frame was cut short |
| 8 | time in microseconds since the radio chip started |
| 2 | original length |
| 2 | bytes that follow |
| n | the frame, without its checksum |

PCAP link types: Wi-Fi is `105`, Zigbee and Thread is `230`.
