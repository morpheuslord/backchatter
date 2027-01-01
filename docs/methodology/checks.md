# Other checks

Three shorter procedures that don't start from one app.

## A night with the phone

Finds out which apps are active while you sleep.

1. Turn on usage access and background use, and charge the phone.
2. Record a capture with the starting point **Overnight**, then lock the phone.
3. In the morning, check for gaps first. A gap isn't silence.
4. Sort by contacts. Look at apps you haven't opened for days, then at trackers, then at connections without encryption.
5. Set **No trackers** or **Only while open** for an app that bothers you, and repeat the night. Compare the two.

One night is a sample. Updates and backups often run on a schedule, so a quiet night proves little.

Uses [connection record](../methods/traffic.md#connection-record), [background contact](../methods/traffic.md#background-contact), [tracker matching](../methods/traffic.md#tracker-matching) and [blocking rules](../methods/traffic.md#blocking-rules).

## A network you run

1. Scan the [home network](../methods/networks.md#home-network-scan) and give every device a name you recognise. What is left over is the interesting part.
2. Close Telnet and Android debugging wherever they show up.
3. Check the [router's port mappings](../methods/networks.md#router-port-mappings). Each one needs a reason.
4. Look for a [copy of your Wi-Fi name](../methods/radio.md#wi-fi-scan) without protection.
5. Leave the [honeypot](../methods/networks.md#honeypot) on for a week. Nothing should knock.

## A phone you are unsure about

1. Run [device proof](../methods/phone.md#device-proof). If it fails and you didn't unlock the phone yourself, stop here and don't trust the phone.
2. Run the [checkup](../methods/phone.md#settings-checkup). Accessibility access, notification access and device admin apps matter most, because spying apps need them.
3. List apps from outside a store, and apps whose [signer changed](../methods/certificates.md#signer-and-version-history).
4. Check [call forwarding](../methods/phone.md#call-forwarding).
5. Record a night, as above.

!!! warning "If someone may be watching you"

    Removing a spying app can alert the person who installed it. If you fear for your safety, get advice first, from a phone they can't reach.

Backchatter can't prove that a phone is clean. It can't look into other apps' private data or into Android's own parts.
