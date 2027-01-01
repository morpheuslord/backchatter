# Tag, USB and board methods

None of these has been tried with the real thing yet: no tag, no USB device, no board.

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

The board hops through the 2.4 GHz channels and lists networks. Then it stays on one channel and records every frame to or from the one network you name, as PCAP.

Needs
:   The [add-on board](../board/index.md) and the Lab open.

Limits
:   Receives only. It can't disconnect a device to force a new handshake.
:   No 5 or 6 GHz.
:   Contents of protected networks stay encrypted.

Tested
:   Tests in the simulator. <span class="is-no">No hardware yet</span>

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

Limits
:   The keyboard types one fixed line and never presses Enter. The drive is read-only.
:   Only for a computer that is yours, or that you may test.

Tested
:   Tests in the simulator. <span class="is-no">No hardware yet</span>
