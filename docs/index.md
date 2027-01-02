# Backchatter documentation

Backchatter is an Android app for security testing and for anyone who wants to know what their phone does. It records which servers each app contacts, decrypts the traffic of apps that allow it, searches app files for certificates and keys, and checks the phone and its surroundings. It needs no root and no account.

An optional server keeps the long history. An optional ESP32 board captures raw radio frames.

!!! note "Current version: 1.0.1"

    Get it on the [releases page](https://github.com/morpheuslord/backchatter/releases). NFC and the option for rooted phones have never been tried on real hardware, and the ESP32 board only in part. [Status](status.md) lists how far each part is tested, and the [changelog](changelog.md) what it holds.

## Start here

| You want to | Read |
|---|---|
| Get the app, the server and the board running | [Set up everything](setup.md) |
| Put the app on a phone | [Install](app/index.md) |
| See what apps do in the background | [First capture](app/captures.md) |
| Read an app's traffic | [Decryption](app/decryption.md) |
| Test an app for security problems | [Test an app, step by step](methodology/index.md) |
| Look up how a check works and how far to trust it | [All methods](methods/index.md) |
| Keep records for years, on your own machine | [Server](server/index.md) |
| Work on the code | [Build from source](develop.md) |

## How it fits together

| From | To | What travels |
|---|---|---|
| Apps | Their own servers | Their normal traffic. Backchatter passes it on and notes each connection |
| Backchatter | Encrypted store on the phone | Connections, decrypted requests, app records, tool results |
| Backchatter | Your server, if you set one up | An encrypted copy of the records |
| Add-on board | Backchatter, over USB-C | Raw Wi-Fi, Bluetooth and Zigbee, and RFID tags |

## What needs what

| | Needs |
|---|---|
| Connections, blocking, captures | The app, on Android 12 or newer |
| Contents of an app's traffic | An app that [accepts your certificate](methods/certificates.md#readable-apps), or a copy of it that does |
| Maps over years, comparison, AI analysis | The server |
| Raw Wi-Fi, Bluetooth and Zigbee, RFID with a reader, USB test | The board |

Test only apps, devices and networks that are yours or that you have permission to test. [Limits](reference/limits.md) has the details.
