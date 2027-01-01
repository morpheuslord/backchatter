# Install the app

Backchatter needs Android 12 or newer on a 64-bit ARM phone.

!!! warning "No release yet"

    Version 1.0.0 is being tested. Until it is on the [releases page](https://github.com/morpheuslord/backchatter/releases), [build the app yourself](../develop.md).

## Install from a release

1. On your phone, open the [releases page](https://github.com/morpheuslord/backchatter/releases) and download `backchatter-<version>-arm64.apk`.
2. Open the file. Android asks whether your browser may install apps. Allow it, install, then take that permission away again.
3. Open Backchatter.

To check the file on a computer first, download the `.sha256` file next to it and run:

```sh
sha256sum -c backchatter-1.0.0-arm64.apk.sha256
```

## Three permissions

The first screen asks for each one separately. You can skip any of them and add it later in Settings.

| Permission | Why the app wants it | Without it |
|---|---|---|
| Watch connections | Android's VPN slot shows every connection with its app, server, time and size | No recording |
| Usage access | Tells which app was open, so background traffic stands out | Findings about background use are missing |
| Background use | Android may stop a long recording to save battery | A capture overnight may end early |

"VPN" here means the slot, not a service. Backchatter reads connection details on the phone and sends the traffic on its normal way. Only one app can hold the slot, so another VPN can't run at the same time.

## Usage access is greyed out

Android 13 and newer block this setting for apps installed from a file. Clear it once:

1. Open Android's settings page for Backchatter. The first screen has a link to it.
2. Tap the three dots, then **Allow restricted settings**.
3. Go back and turn on usage access.

## Start with the phone

In Android's VPN settings, open the gear next to Backchatter and turn on **Always-on VPN**.

Leave **Block connections without VPN** off unless you want the phone to go offline whenever Backchatter isn't running.
