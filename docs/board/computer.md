# Use it from a computer

For single commands, the [live view](flash.md#live-view) in the browser needs no installation. The script below can also save captures.

`firmware/tools/bcctl.py` drives the board over USB. It needs `pyserial`. On Windows, use the board's port, such as `COM13`, in place of `/dev/ttyACM0`.

```sh
tools/bcctl.py /dev/ttyACM0 hello
tools/bcctl.py /dev/ttyACM0 wifi.survey --for 20
tools/bcctl.py /dev/ttyACM0 wifi.capture bssid=02:00:00:aa:00:01 channel=6 --for 30 --pcap home.pcap
tools/bcctl.py /dev/ttyACM0 wifi.devices --for 30
tools/bcctl.py /dev/ttyACM0 wifi.monitor channel=6 --pcap all.pcap
tools/bcctl.py /dev/ttyACM0 wifi.send kind=probe channel=6 --pcap answers.pcap
tools/bcctl.py /dev/ttyACM0 ble.scan active=true
tools/bcctl.py /dev/ttyACM0 ble.read address=c1:00:00:00:00:01 addr_type=random
tools/bcctl.py /dev/ttyACM0 rfid.read --tag card.json
tools/bcctl.py /dev/ttyACM0 sdr.spectrum center_hz=2440000000
tools/bcctl.py /dev/ttyACM0 usb.test as=keyboard --for 15
tools/bcctl.py /dev/ttyACM0 usb.test as=keyboard port=pins --for 15
tools/bcctl.py /dev/ttyACM0 log --for 40
```

`log` shows what the board reports about itself, to find a fault. The other answers are JSON, one object per line:

```json
{"ev": "wifi.ap", "t": 3235, "job": 1, "bssid": "02:00:00:aa:00:01", "ssid": "Homelab", "channel": 6, "rssi": -46, "security": "wpa3", "hidden": false}
```

Every command is listed in [Phone to board](../reference/phone-board.md#commands).

## Without a board

The simulator runs the same protocol code against invented networks. It needs Linux and an ESP-IDF checkout, for one library.

```sh
cd firmware
make sim
out/bcsim
```

It prints a port such as `/dev/pts/3`. Use that in place of `/dev/ttyACM0`.

`--radio outdated` and `--host block` show what happens when things go wrong.
