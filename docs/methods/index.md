# All methods

Every way Backchatter finds something out, by what it looks at. Each entry says how it works, what it needs, where it stops and how far it has been tested.

## What "tested" means

| Label | Meaning |
|---|---|
| <span class="is-ok">Phone</span> | Has worked on a real phone |
| <span class="is-wait">Code tests</span> | Automated tests cover the logic. The result hasn't been confirmed on a real phone |
| <span class="is-wait">Written</span> | Built into the app, with no test of its result yet |
| <span class="is-no">No hardware yet</span> | Never tried with the real tag, board or device |
| <span class="is-no">Planned</span> | Not built |

Server methods were tested in running containers, with made-up data. None of them has received a real phone's records yet.

## Traffic

| Method | Answers | Tested |
|---|---|---|
| [Connection record](traffic.md#connection-record) | Who connects where, when and how much | <span class="is-ok">Phone</span> |
| [App attribution](traffic.md#app-attribution) | Which app opened a connection | <span class="is-ok">Phone</span> |
| [Server names](traffic.md#server-names) | Which host is behind an address | <span class="is-ok">Phone</span> |
| [Tracker matching](traffic.md#tracker-matching) | Which servers belong to ad and analytics firms | <span class="is-wait">Code tests</span> |
| [Background contact](traffic.md#background-contact) | What an app does while nobody uses it | <span class="is-wait">Code tests</span> |
| [Packet file](traffic.md#packet-file) | Raw packets for Wireshark | <span class="is-wait">Code tests</span> |
| [Blocking rules](traffic.md#blocking-rules) | Whether an app works without some servers | <span class="is-wait">Written</span> |

## Interception

| Method | Answers | Tested |
|---|---|---|
| [TLS interception](interception.md#tls-interception) | What one app sends and receives | <span class="is-ok">Phone</span> |
| [Hold and edit](interception.md#hold-and-edit) | How app and server react to a changed message | <span class="is-wait">Code tests</span> |
| [Resend](interception.md#resend) | How the server reacts to a changed request | <span class="is-wait">Written</span> |
| [Personal data search](interception.md#personal-data-search) | Which personal data leaves the phone | <span class="is-wait">Code tests</span> |
| [Secret hiding](interception.md#secret-hiding) | Keeps passwords and tokens off the screen | <span class="is-wait">Code tests</span> |
| [Decode](interception.md#decode) | What an encoded value says | <span class="is-wait">Written</span> |
| [Forward to Burp](interception.md#forward-to-burp) | Hands one app's traffic to your own proxy | <span class="is-wait">Code tests</span> |
| [Rebuilt packet file](interception.md#rebuilt-packet-file) | Opens decrypted requests in Wireshark | <span class="is-wait">Code tests</span> |
| [TLS key log](interception.md#tls-key-log) | Gets the keys that open the original packets | <span class="is-no">Planned</span> |

## Certificates and app files

| Method | Answers | Tested |
|---|---|---|
| [Readable apps](certificates.md#readable-apps) | Which apps can be decrypted, and why not | <span class="is-ok">Phone</span> |
| [Network security config](certificates.md#network-security-config) | What an app accepts, per server | <span class="is-wait">Code tests</span> |
| [Server certificate](certificates.md#server-certificate) | What a server presents, and whether it changed | <span class="is-wait">Code tests</span> |
| [Deep search](certificates.md#deep-search) | Certificates, keys, key stores and pins in an app | <span class="is-wait">Code tests</span> |
| [Pin confirmation](certificates.md#pin-confirmation) | Which certificate a pin belongs to | <span class="is-wait">Code tests</span> |
| [Test copy](certificates.md#test-copy) | Makes an app accept your certificate | <span class="is-wait">Phone, in part</span> |
| [Clone](certificates.md#clone) | The same, beside the original | <span class="is-wait">Code tests</span> |
| [System certificate](certificates.md#system-certificate) | Makes system-trusting apps accept yours, on a rooted phone | <span class="is-no">Never run on one</span> |
| [Package analysis](certificates.md#package-analysis) | Trackers, permissions, open parts, signer | <span class="is-wait">Code tests</span> |
| [Signer and version history](certificates.md#signer-and-version-history) | Whether an app was replaced | <span class="is-wait">Written</span> |
| [App export](certificates.md#app-export) | The APK, for tools on a computer | <span class="is-wait">Written</span> |

## Radio

| Method | Answers | Tested |
|---|---|---|
| [Wi-Fi scan](radio.md#wi-fi-scan) | Networks nearby, and copies of known ones | <span class="is-wait">Written</span> |
| [Distance and place](radio.md#distance-and-place) | How far a transmitter is, and where it stands | <span class="is-wait">Code tests</span> |
| [Bluetooth records](radio.md#bluetooth-records) | What nearby devices announce | <span class="is-wait">Code tests</span> |
| [Bluetooth tags](radio.md#bluetooth-tags) | Whether a tracking tag travels with you | <span class="is-wait">Written</span> |
| [Tower checks](radio.md#tower-checks) | Signs of a fake cell tower | <span class="is-wait">Code tests, in part</span> |
| [Satellite checks](radio.md#satellite-checks) | Signs of a faked position | <span class="is-wait">Written</span> |

## Networks and links

| Method | Answers | Tested |
|---|---|---|
| [Home network scan](networks.md#home-network-scan) | Devices, open ports, what is new | <span class="is-wait">Written</span> |
| [Router port mappings](networks.md#router-port-mappings) | What the router opens to the internet | <span class="is-wait">Written</span> |
| [Honeypot](networks.md#honeypot) | Who scans your network | <span class="is-wait">Code tests, in part</span> |
| [Link check](networks.md#link-check) | Where a link really goes | <span class="is-wait">Code tests</span> |

## The phone

| Method | Answers | Tested |
|---|---|---|
| [Settings checkup](phone.md#settings-checkup) | How open the phone is | <span class="is-wait">Written</span> |
| [Device proof](phone.md#device-proof) | Whether the system was altered | <span class="is-wait">Written</span> |
| [Call forwarding](phone.md#call-forwarding) | Whether calls go to another number | <span class="is-wait">Code tests</span> |
| [Notification count](phone.md#notification-count) | Which apps interrupt you, and when | <span class="is-wait">Written</span> |
| [Planted files](phone.md#planted-files) | Whether something opens tempting files | <span class="is-wait">Written</span> |

## Tags, USB and the board

| Method | Answers | Tested |
|---|---|---|
| [Tag reading and writing](hardware.md#tag-reading-and-writing) | What an NFC tag or card says | <span class="is-no">No hardware yet</span> |
| [USB descriptors](hardware.md#usb-descriptors) | What a stick or cable claims to be | <span class="is-no">No hardware yet</span> |
| [Wi-Fi survey and capture](hardware.md#wi-fi-survey-and-capture) | Raw 2.4 GHz frames | <span class="is-ok">The survey works on a real board</span> |
| [Decrypting a Wi-Fi capture](hardware.md#decrypting-a-wi-fi-capture) | What a device sent over your own network | <span class="is-wait">Code tests</span> |
| [Wi-Fi devices and monitor](hardware.md#wi-fi-devices-and-monitor) | Who is in range, and everything on a channel | <span class="is-no">No hardware yet</span> |
| [Wi-Fi sending](hardware.md#wi-fi-sending) | How networks and devices answer your frames | <span class="is-no">No hardware yet</span> |
| [Bluetooth LE on the board](hardware.md#bluetooth-le-on-the-board) | What a device broadcasts and offers | <span class="is-ok">Scans work on a real board</span> |
| [RFID with the RC522](hardware.md#rfid-with-the-rc522) | The blocks of a 13.56 MHz tag | <span class="is-ok">Reading and writing text work on a real board</span> |
| [Radio spectrum](hardware.md#radio-spectrum) | Signal strength around 2.4 GHz | <span class="is-wait">Records samples on a real board,</span> not checked |
| [Zigbee and Thread capture](hardware.md#zigbee-and-thread-capture) | Raw smart home frames | <span class="is-no">No hardware yet</span> |
| [USB policy test](hardware.md#usb-policy-test) | Whether a computer blocks unknown USB devices | <span class="is-no">No hardware yet</span> |

## On the server

| Method | Answers | Tested |
|---|---|---|
| [Second cleaning](server.md#second-cleaning) | Removes secrets the phone missed | <span class="is-wait">Containers</span> |
| [Whole packets](server.md#whole-packets) | Every packet, field by field | <span class="is-wait">Containers</span> |
| [Key log import](server.md#key-log-import) | What stored packets say, if you have the keys | <span class="is-wait">Containers</span> |
| [Places from signal strength](server.md#places-from-signal-strength) | Where a transmitter probably stands | <span class="is-wait">Containers</span> |
| [Recording translation](server.md#recording-translation) | What each byte of a radio frame means | <span class="is-wait">Containers</span> |
| [Comparison](server.md#comparison) | What changed between two versions or devices | <span class="is-wait">Containers</span> |
| [Satellite positions](server.md#satellite-positions) | Where each satellite was at a moment | <span class="is-wait">Containers</span> |
| [AI analysis](server.md#ai-analysis) | Patterns in a set of records, with quotes | <span class="is-wait">Simulated models</span> |
