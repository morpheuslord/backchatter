# Limits

Some things can't be done on a phone without root. Others can, and were left out on purpose.

## What Android doesn't allow

- Reading the contents of most apps' traffic. See [which apps can be read](../app/decryption.md#which-apps-can-be-read), and why [a recorded handshake doesn't help](../methodology/handshake.md).
- Running beside another VPN.
- Seeing exactly which app used the camera or microphone.
- Freezing another app, or taking away its permissions, without your tap in Android's settings.
- Copying the ID of an NFC card.
- Posing as a USB device. The [add-on board](../board/index.md) does that.

## What Backchatter won't do

- Ask for accessibility access. It could read and tap every screen, and so could anyone who found a bug.
- Need ADB, Shizuku or root. Developer options can stay off. One optional method, the [system certificate](../methods/certificates.md#system-certificate), uses root if the phone has it.
- Decrypt more than one app at a time, or for longer than 15 minutes.
- Jam, disconnect or imitate other people's devices.
- Track other people's phones.

## Before you capture

Record your own devices and networks, or ones you have permission to test. An app on your own phone still talks to someone else's servers: changing and resending requests there needs the company's permission, or a disclosure policy that covers it. Intercepting other people's traffic is a crime in many countries. In India, the Telecommunications Act sets up to three years in prison, a fine of up to ₹2 crore, or both.
