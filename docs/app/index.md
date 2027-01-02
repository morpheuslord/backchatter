# Install the app

Backchatter needs Android 12 or newer on a 64-bit ARM phone.

## Install

1. On your phone, open the [releases page](https://github.com/morpheuslord/backchatter/releases) and download the newest file ending in `-arm64.apk`.
2. Open the file. Android asks whether your browser may install apps. Allow it, install, then take that permission away again.
3. Open Backchatter.

If the install stops with a warning from Play Protect, see [Play Protect blocks the install](#play-protect-blocks-the-install).

A later version installs over this one and keeps your data. If you [built the app yourself](../develop.md), Android refuses the release until you uninstall your build, which deletes its data.

To check the file on a computer first, download the `.sha256` file next to it and run:

```sh
sha256sum -c backchatter-*-arm64.apk.sha256
```

## Play Protect blocks the install

Since 2 January 2027, Google Play Protect has blocked Backchatter on a phone it was tried on, version 1.0.0 included. The message is:

> This app can install potentially harmful apps without your permission

Google uses it for apps that [could download and install other apps](https://developers.google.com/android/play-protect/phacategories). It doesn't say what triggered it here. A likely reason is that Backchatter can build a changed copy of an app on your phone and install it, for [reading its traffic](decryption.md). It downloads no apps, and Android asks you before every install. The [source code](https://github.com/morpheuslord/backchatter) is public, so you can check that.

Whether you trust the app more than the warning is your decision. If you do:

1. Use only the file from our [releases page](https://github.com/morpheuslord/backchatter/releases), and check its SHA-256 as shown above.
2. Open the Play Store, tap your profile picture, then **Play Protect**, then the gear icon.
3. Turn off **Scan apps with Play Protect**.
4. Install Backchatter, and nothing else.
5. Turn **Scan apps with Play Protect** back on right away. It protects you from other apps.

!!! warning "Google may still act later"

    Play Protect [can warn again, switch the app off or remove it](https://support.google.com/googleplay/answer/2812853). Removing it deletes its data on the phone. Updates may be blocked the same way.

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
