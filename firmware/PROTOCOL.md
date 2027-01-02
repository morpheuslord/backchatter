# Aux board message format, version 1

Firmware 1.0.1 added commands, events, fields and one frame type. Nothing that
0.1.0 had was changed, so a client should ignore what it doesn't know.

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
| `10` packet | board to phone | binary, see [Packets](#packets) |
| `11` samples | board to phone | binary, see [Samples](#samples) |
| `7f` log | board to phone | plain text, for a developer view |

## Commands

`{"id":7,"op":"wifi.survey","channels":[1,6,11]}`. `id` is a whole number from
1 to 2147483647 that the phone picks. A command has at most 3584 bytes. The reply carries the same `id`:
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
| `wifi.devices` | `channels`, `dwell_ms` (default 500) | yes | finds networks and the devices using them |
| `wifi.monitor` | `channel`, or `channels` and `dwell_ms` (default 500). Optional `kinds`: list of `mgmt`, `data`, `ctrl`. Optional `address`: only frames with this device or network | yes | captures everything it hears |
| `wifi.send` | `kind`, `channel`, `count` (1 to 1000, default 1), `every_ms` (20 to 5000, default 100), for a minute at most. See [Sending](#sending) | yes | sends frames and captures the answers |
| `ble.scan` | `active`: `true` also asks each device for its second message, which often has the name | yes | finds Bluetooth LE devices |
| `ble.read` | `address`, `addr_type`: `public` or `random`, as `ble.device` gave them | yes | connects, lists what the device offers, reads what it may, disconnects. Gives up after 10 s without a connection |
| `ble.advertise` | `name`, `services` (list such as `["180f"]`), `data` (hex) with `company` (default `"0xffff"`, the number for tests), or `raw`: the whole broadcast in hex. 31 bytes at most. `every_ms`: 100 to 5000, default 500 | yes | broadcasts until stopped |
| `rfid.scan` | | yes | reports tags as they come and go |
| `rfid.read` | optional `uid`, optional `keys`: up to 16 of 6 bytes in hex | yes | waits up to 30 s for a tag and reads all of it. Your keys are tried first, then the usual factory keys |
| `rfid.write` | `uid`, `blocks`: up to 16 of `{"block":4,"data":"…"}`, `key` (default `"ffffffffffff"`), `key_type`: `a` or `b`, `trailers`: `true` to allow sector trailers | yes | writes to that one tag and reads each block back |
| `sdr.spectrum` | `center_hz`, `source` (default 1), `rate_hz` (default 80000000), `bins` (power of two, 64 to 2048, default 512), `average` (default 4; times `bins` at most 16380), `every_ms` (50 to 5000, default 200), `gain` (0 automatic, 1 to 76), `count` (0: until stopped) | yes | sends spectra |
| `sdr.capture` | `center_hz`, `source`, `rate_hz`, `gain`, `samples` (64 to 16380, default 4096), `count` (default 1, 0: until stopped), `every_ms` (default 1000) | yes | sends raw samples |
| `display.chip` | `chip`: `ssd1306` or `sh1106` | no | remembers which chip the display has |
| `zigbee.survey` | `channels`: list of 11 to 26, default all. `dwell_ms`: 100 to 5000, default 500 | yes | finds Zigbee and Thread networks |
| `zigbee.capture` | `pan`: such as `"0x1a62"`, `channel` | yes | captures that one network |
| `usb.test` | `as`: `keyboard`, `storage` or `serial`. Optional `port`: `socket` (default, the USB-A socket) or `pins` (GPIO26 and GPIO27). Optional `vid`, `pid` (`"0x1234"`), `maker`, `product`, `serial` (up to 31 plain characters) | yes | presents that USB device to the computer under test |
| `usb.type` | | yes | keyboard test only: types the fixed line `BACKCHATTER USB TEST`, without Enter |
| `radio.update` | | no | installs the bundled radio firmware on the C6 chip |

One job runs at a time. Starting another returns `busy`.

Error codes: `bad_json`, `bad_request`, `unknown_op`, `lab_closed`, `lab_open`,
`busy`, `no_job`, `radio_offline`, `radio_outdated`, `not_ready`, `refused`, `failed`.
`refused` means the board does not send that. `msg` says why, and can be shown as it is.

**Keep-alive.** While the Lab is open or the baud rate is raised, send any command at least every 5 s. After
10 s of silence the board stops the job and locks itself. It also locks when the
Lab time runs out.

## Events

Every event has `ev`, and `t`, milliseconds since the board started.

`hello`, after boot:

```json
{"ev":"hello","t":812,"proto":1,"board":"esp32-p4-nano","fw":"1.0.1","simulated":false,
 "radio":{"state":"ready","fw":"1.0.1"},"ops":["wifi.survey","wifi.capture","zigbee.survey","…"],
 "parts":{"rfid":"0x92","display":"ssd1306"},
 "sdr":[{"id":1,"name":"On-board radio (ESP32-C6)","min_hz":1950000000,"max_hz":2850000000,
         "rates_hz":[80000000,40000000,16000000],"max_samples":16380,"continuous":false,"sends":false}]}
```

- `ops` lists the jobs this firmware knows.
- `parts` says what is plugged into the header. `rfid` is the reader's version
  byte, `display` the chip that the display is driven as. `null` means not there.
- `sdr` lists the sources for samples. Today that is the on-board radio. Build
  screens from this list, because a separate SDR module would be one more entry.

`status`, every second and after every change. This is the one to draw "what the board is doing" from:

```json
{"ev":"status","t":61012,
 "lab":{"open":true,"left_s":840},
 "radio":{"state":"ready","fw":"1.0.1"},
 "parts":{"rfid":"0x92","display":null},
 "job":{"id":3,"op":"wifi.capture","phase":"running","ran_ms":12000},
 "link":{"baud":921600,"lost":0},
 "temp_c":41.5,"heap_kb":402}
```

- `job` is `null` when idle. It can also be one that was started with the board's own knob, when the phone did not ask for it. `phase` is `preparing`, `running` or `stopping`.
- `radio.state` is `starting`, `ready`, `outdated`, `updating` or `offline`. `starting` can last 15 seconds after power-on.
- `radio.fw` is `null` until the radio chip is recognised, and `"unknown"` for firmware too old to say its version. That one is `outdated` and can be updated.
- `link.lost` counts packets dropped because the USB-C link was full.
- `temp_c` is `null` if it cannot be read.

`job`, when a job ends:
`{"ev":"job","t":73000,"id":3,"op":"wifi.capture","result":"stopped","ran_ms":24000}`.
`result` is `stopped` (the phone asked), `lab_closed`, `lab_expired`, `phone_gone`, `done` or `failed`.
`done` means it finished by itself. RFID jobs can also end with `no_reader`, `no_tag`, `wrong_tag`,
`no_key` (none of the keys fits) or `not_supported` (a card or block the board leaves alone).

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
- `wifi.send` adds `sent` and `unsent`. `radio_heap_kb` is the radio chip's lowest free memory, for developers.

`wifi.ap`, a network seen in a survey, again at most once a second when its signal changes:
`{"ev":"wifi.ap","t":1,"job":1,"bssid":"02:00:00:aa:00:01","ssid":"Homelab","ssid_hex":"486f6d656c6162","channel":6,"rssi":-48,"security":"wpa2","hidden":false,"tkip":false,"pmf":"optional","wps":true,"wps_locked":false}`.
`security` is `open`, `wep`, `wpa`, `wpa2`, `wpa2/wpa3`, `wpa3`, `enterprise` or `owe`. `ssid` has unprintable bytes replaced with `?`, so use `ssid_hex` to compare names.
Since 1.0.1: `tkip` is true if the network still uses TKIP, alone or beside newer encryption. `pmf` says whether management
frames are protected: `none`, `optional`, `required`, or null for a network without WPA2 or WPA3. `wps` is true if the
network offers WPS, and only then `wps_locked` is there.

`wifi.device`, a device seen by `wifi.devices`, again at most once a second:
`{"ev":"wifi.device","t":1,"job":1,"address":"da:00:00:22:00:07","bssid":null,"channel":6,"rssi":-63,"random":true,"asks_for":"Old office","frames":2}`.
`bssid` is the network it uses, `null` if this frame didn't say. `rssi` is `null` when only the network was heard talking to it.
`asks_for` is a network name it looked for. `random` means a made-up address, which most phones use and change.

`ble.device`, one broadcast, again at most once a second when its signal changes:
`{"ev":"ble.device","t":1,"job":1,"address":"c1:00:00:00:00:01","addr_type":"random","rssi":-52,"connectable":true,"response":false,"name":"Lab band1","company":"0xffff","services":["180f"],"tx_power":null,"data":"0201060a…","frames":12}`.
`response` marks the second message, which comes as an event of its own. Merge the two by `address` and keep what the other one left `null`.

`ble.gatt`, from `ble.read`, in order:
`{"ev":"ble.gatt","t":1,"job":1,"what":"characteristic","handle":3,"uuid":"2a00","can":["read"]}`.
`what` is `connected`, `service`, `characteristic`, `value` (with `data` in hex), `refused` (it did not let us read) or `disconnected`.
Characteristics belong to the last service before them. `can` lists `broadcast`, `read`, `write_no_answer`, `write`, `notify`, `indicate`, `signed_write` and `extended`.

`rfid.tag`, a tag came or went:
`{"ev":"rfid.tag","t":1,"job":1,"here":true,"uid":"dead1001","type":"mifare-1k","blocks":64,"block_bytes":16,"atqa":"0x0004","sak":"0x08"}`.
With `"other":true` it is not the tag the job was started for, and is left alone. The job keeps waiting for the right one.
`type` is `mifare-mini`, `mifare-1k`, `mifare-4k`, `ultralight`, `ultralight-ev1`, `ntag213`, `ntag215`, `ntag216`, `smartcard` or `other`.
For the last two, `block_bytes` is 0, because the board does not read them.

`rfid.block`, one block (16 bytes) or page (4 bytes) that was read:
`{"ev":"rfid.block","t":1,"job":1,"block":4,"data":"0001…","key":"ffffffffffff","key_type":"a"}`.
`data` is `null` if no key opened it. Tags never give away key A, so it reads as zeros in a sector trailer; `key` has it if it was used.
The board keeps nothing. Saving a tag means keeping these events.

`rfid.wrote`, a block was written and checked: `{"ev":"rfid.wrote","t":1,"job":1,"block":4,"data":"0001…"}`.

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

`{"ev":"usb","t":1,"job":4,"as":"keyboard","port":"socket","vid":"0x303a","pid":"0x4001","phase":"accepted","verdict":"allowed","reads":5}`.
`reads` counts identity requests from the computer. `accepted` can still follow `refused`, for example when someone approves the device by hand.

`radio.update`: `{"ev":"radio.update","t":1,"percent":40,"phase":"writing"}`. `phase` is
`writing`, `restarting` or `failed`. It stays at 0 percent for up to 30 seconds while the radio chip clears its memory.
The board restarts itself after `restarting`, so a new `hello` follows, and the update worked if `radio.state` then
becomes `ready`. If the radio chip doesn't come back with the new firmware, `failed` follows after the restart. `failed`
can therefore arrive after a `hello`. An update that hangs is cut off after 4 minutes and also ends in `failed`.

## Packets

Sent by `wifi.capture`, `wifi.monitor`, `wifi.send` and `zigbee.capture`, one frame each:

| Bytes | Field |
|---|---|
| 1 | source: `1` Wi-Fi, `2` Zigbee or Thread |
| 1 | channel |
| 1 | signal strength in dBm, signed |
| 1 | flags: bit 0 set if the frame was cut short, bit 1 if this board sent it |
| 8 | time in microseconds since the radio chip started |
| 2 | original length |
| 2 | bytes that follow |
| n | the frame, without its checksum |

Frames up to 2,400 bytes arrive whole. Longer ones are cut and carry flag bit 0. When more is heard than the link can carry,
frames are left out and counted, but login messages (EAPOL) go first, and so do the beacons of the network `wifi.capture`
is for. The radio hears 2.4 GHz only.

PCAP link types: Wi-Fi is `105`, Zigbee and Thread is `230`.

## Samples

Sent by `sdr.spectrum` and `sdr.capture`. Little-endian:

| Bytes | Field |
|---|---|
| 1 | source: an `id` from `hello`'s `sdr` list |
| 1 | format: `1` spectrum, `2` raw samples |
| 2 | flags: bit 0 the signal was too strong to measure, bit 1 a snapshot before this one was skipped |
| 4 | number of the snapshot |
| 8 | time in microseconds since the source started |
| 8 | center frequency in Hz |
| 4 | samples per second. Also the width of a spectrum in Hz |
| 4 | values in the whole snapshot |
| 4 | index of the first value in this frame |
| 4 | values in this frame |
| n | the values |

- **Spectrum:** one byte a value, lowest frequency first. Each step is half a dB
  below full scale: 0 is the strongest, 160 is 80 dB weaker. These are not dBm.
  The on-board radio's filter lets about 54 MHz through, so at 80 MS/s the outer
  parts are quiet for that reason.
- **Raw samples:** a signed 16-bit I and a signed 16-bit Q for each value, the
  `cs16` format. The on-board radio has 10 bits, so they run from -512 to 511. A
  snapshot takes several frames.
- There is time between snapshots. Only a source with `continuous` set could
  send without gaps, and there is none yet.

## Sending

`wifi.send` has three kinds:

| `kind` | Parameters | Sends |
|---|---|---|
| `probe` | optional `ssid`, optional `target` | asks who is there. Networks answer |
| `beacon` | `ssid` | announces an open network with this name. Nobody can join it |
| `raw` | `frame`: 24 to 1400 bytes in hex, without the checksum. `target`: who it is for | that frame |

The board always puts its own address in as the sender and sets the duration to
zero. It takes beacons, probes, probe answers, public and vendor action frames,
and plain data frames. Apart from beacons and probes, a frame must be addressed
to `target`. It refuses frames that disconnect devices, move them to another
channel or tell them to stay quiet, with the error `refused`.

`ble.advertise` refuses broadcasts that make other people's devices open a
pairing window (Apple except iBeacon, Microsoft, Samsung, and Google Fast Pair).
