# Tag, USB and board methods

Of these, the board's Wi-Fi and Bluetooth scans, reading a card with its RC522 and recording raw samples have run on real hardware so far.

## Tag reading and writing

The phone's NFC chip reads a tag's type, ID, contents and raw bytes at 13.56 MHz. It can write contents to a blank tag, or show a saved tag to another phone. [NFC and RFID](../app/nfc.md) has the steps. A USB reader that types like a keyboard adds cards at other frequencies.

The phone also notes the whole exchange: every command sent, every answer, and how long the tag stayed.

Limits
:   Copies contents, never the ID or a secret key.
:   Of bank cards and passports, only the kind is kept.
:   Writing works at 13.56 MHz only. Nothing is sent at other frequencies.

Tested
:   <span class="is-wait">Code tests</span> for the formats. <span class="is-no">No hardware yet</span>

## USB descriptors

Every USB device describes itself. Backchatter lists those claims and warns when something that looks like a stick or a cable also says it is a keyboard or a network card.

Needs
:   The Lab open, and a device on the USB-C port.

Limits
:   A malicious device can wait before it shows its second side.
:   Android can accept a keyboard before you see the warning.

Tested
:   <span class="is-no">No hardware yet</span>

## Wi-Fi survey and capture

The board hops through the 2.4 GHz channels and lists networks with their encryption. Since firmware 1.0.1, the list also shows old TKIP encryption, WPS, and whether management frames are protected. Then it stays on one channel and records every frame to or from the one network you name, as PCAP.

Needs
:   The [add-on board](../board/index.md) and the Lab open.

Limits
:   It can't disconnect a device to force a new handshake.
:   No 5 or 6 GHz.
:   Contents of protected networks stay encrypted, unless you [enter the network's password](#decrypting-a-wi-fi-capture).
:   WPS can be switched on without being open to attack. The list only says that it is there.

Tested
:   <span class="is-ok">The survey works on a real board.</span> Capture was tested in the simulator only

## Decrypting a Wi-Fi capture

Opens a saved capture in the app and decrypts it with the network's own password or WEP key. During the capture, the app shows which of the four sign-in (EAPOL) messages it has for each device. Those messages and the password together give the device's key.

Needs
:   App 1.0.1, a capture made with the board, and the password of a network that is yours or that you may test.
:   A complete sign-in of the device. If it was already connected, turn its Wi-Fi off and on again during the capture.

Limits
:   WEP, WPA and WPA2 with a shared password only. WPA3, OWE, company sign-in and fast roaming stay closed, because their keys can't be worked out from a password.
:   It doesn't guess passwords, and it doesn't save the one you enter.
:   Traffic inside is often encrypted again, with TLS.

Tested
:   <span class="is-wait">Code tests</span> and a simulated board. <span class="is-no">No real capture yet</span>

## Wi-Fi devices and monitor

Lists the devices in range, the network each one uses, and the networks they ask for. The monitor records everything on one or more channels, sorted by kind or device if you like.

Needs
:   The board with firmware 1.0.1 or newer, and app 1.0.1 or [a computer](../board/computer.md).

Limits
:   Most phones use made-up addresses and change them.
:   It hears one channel at a time, so it misses what happens on the others.
:   It hears everyone in range. Use it only where you may.

Tested
:   Tests in the simulator. <span class="is-no">No hardware yet</span>

## Wi-Fi sending

Sends probes, beacons with a name of your choice, or a frame you wrote yourself, and records the answers.

Needs
:   The board with firmware 1.0.1 or newer, and app 1.0.1 or a computer.

Limits
:   The board's own address is always the sender.
:   Frames that disconnect devices, move them or keep them quiet are refused.
:   At most 50 frames a second, for a minute.

Tested
:   Tests in the simulator. <span class="is-no">No hardware yet</span>

## Bluetooth LE on the board

Finds devices with what they broadcast. It can connect to one, list its services and read the open values. The app then says how many values the device gave away without pairing. It can also send a broadcast of your own, up to 31 bytes.

Needs
:   The board with firmware 1.0.1 or newer, and app 1.0.1 or a computer.

Limits
:   Never pairs, and never writes to a device.
:   Refuses broadcasts that open pairing windows on other people's devices.
:   Can't follow a connection between two other devices.

Tested
:   <span class="is-ok">Finding devices works on a real board.</span> Reading one and broadcasting were tested in the simulator only

## RFID with the RC522

Finds, reads and writes MIFARE Classic, Ultralight and NTAG tags. It tries the keys you give it first, then the usual factory keys, and reads every block back after writing.

The app keeps a card you read for 3 months. You can change one block, write the copy to another card, or put a text or link on a card as NFC data. Before it writes, the app reads the card, keeps a copy, and picks the key that fits each sector. You can add keys of your own. It names the blocks it can't write and why, writes the rest, and says at which block a write stopped. A new MIFARE Classic card needs the public NFC keys for text or a link, and the app warns you first.

To put text or a link on a MIFARE Classic card that is in use, or has keys of its own, use **Write anyway**. It first shows which blocks and keys will change.

!!! danger "Write anyway can ruin a card"

    The old contents are overwritten. A wrong key or access rule can lock a sector for good.

You can also save a card as an `.mfd` or `.bin` image once every block and key is known. Blocks show as hex, binary or text, and tapping one names its parts: ID, maker's data, keys, access rules and NFC data.

Needs
:   The board with firmware 1.0.1 or newer, a [wired RC522 reader](../board/wiring.md#rc522-reader), and app 1.0.1 or a computer.

Limits
:   13.56 MHz only. Unknown keys aren't broken.
:   Writes only to the tag whose ID you name, and never to the block with the ID. Copying a card leaves out keys, locks and passwords. Only setting up a MIFARE Classic card for text or a link changes keys.
:   Bank, transit and other cards with a processor are only named.

Tested
:   <span class="is-ok">Reading a card and writing text to it work on a real board,</span> with one MIFARE Classic 1K. Copying a whole card, **Write anyway** and the other tags were tested with a simulated reader only

## Radio spectrum

Shows how strong the signals around 2.4 GHz are, or records raw samples. The curve and the waterfall also run while it records. A saved recording opens in the app, with zoom, frequency and time, and with the gaps marked. You can share it as SigMF, in one `.sigmf` file, or as bare `.cs16` samples. This is experimental, because the chip's maker doesn't document the part it uses.

Needs
:   The board with firmware 1.0.1 or newer, and app 1.0.1 or a computer.

Limits
:   1.95 to 2.85 GHz, up to about 54 MHz at once. Receives only.
:   Short snapshots of up to 16,380 samples, with gaps in between. The width can't be changed during a recording.

Tested
:   <span class="is-wait">Records raw samples on a real board.</span> Whether they show real signals isn't checked. The live spectrum was tested in the simulator only

## Zigbee and Thread capture

The same on channels 11 to 26, for smart home devices.

Limits
:   Wi-Fi and Zigbee take turns, because they share one radio chip.
:   Contents stay encrypted.

Tested
:   Tests in the simulator. <span class="is-no">No hardware yet</span>

## USB policy test

The board poses as a keyboard, a drive or a serial port, and reports what the computer did.

| Result | Meaning |
|---|---|
| Allowed | The computer turned the device on |
| Blocked | The computer read its identity and hadn't turned it on 5 seconds later |
| No host | Nothing asked within 30 seconds |

Needs
:   A [USB-A cable with its 5 V wire cut](../board/wiring.md#usb-test-cable), or wires on the header pins.

Limits
:   The keyboard types one fixed line and never presses Enter. The drive is read-only.
:   Only for a computer that is yours, or that you may test.

Tested
:   Tests in the simulator. <span class="is-no">No hardware yet</span>
