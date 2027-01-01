# Server methods

These work on records the phone sent to [your server](../server/index.md).

## Second cleaning

The phone hides secrets first. The server searches again, by field name and by shape, in JSON, forms, XML and text that was cut off. Card numbers must pass their checksum. Email addresses and phone numbers become numbered labels, so you can still tell that two records name the same person.

Limits
:   A secret under an unusual name can pass.
:   Packet files, whole packets and Bluetooth aren't cleaned.

Tested
:   <span class="is-wait">Containers</span>

## Whole packets

The phone sends every packet of its traffic as it happens, encrypted or not. The server shows each one field by field, and saves a connection or a time span as a file for Wireshark.

Needs
:   **Watch connections** and **Send whole packets** on.

Limits
:   Kept for 7 days and up to 20 GB, unless you change that.
:   Without a connection to the server, the phone keeps 256 MB and then deletes the oldest. You can change that too.
:   Gaps are counted and shown.
:   Encrypted contents stay encrypted, unless you [import the keys](#key-log-import).

Tested
:   <span class="is-wait">Containers</span>, with a simulated phone

## Key log import

Opens stored packets with the session secrets of their connections, whatever the app. Under **Traffic**, **Import key log** takes a file in the `SSLKEYLOGFILE` format from any tool. You see which connections it opened, and why others stayed closed. The Wireshark download can include the keys.

Needs
:   The keys, from [one end of the connection](interception.md#tls-key-log). Backchatter doesn't extract them from other apps.
:   The first packets of the connection.

Limits
:   TLS 1.2 and 1.3. QUIC, which HTTP/3 uses, isn't decrypted here. Wireshark can try the download.
:   Up to 5 MB for each import.
:   Keys that match nothing yet wait for 7 days.

Tested
:   <span class="is-wait">Containers</span>

!!! tip "On the phone too"

    **Interception** has **Import TLS keys**. It opens only packets that still wait on the phone. Once they are sent, use the server.

## Places from signal strength

Works out where a tower, Wi-Fi network or Bluetooth device probably stands, from the readings of all your phones together.

Limits
:   A rough guess, drawn with a circle. From one spot only the distance is known, not the direction.
:   Walls and moving devices distort it.

Tested
:   <span class="is-wait">Containers</span>

## Recording translation

Splits a recorded frame into fields and says what each one means: Wi-Fi, Zigbee, NFC contents, and simple remote controls that switch a carrier on and off. You can edit a copy, with its length put right, and describe your own message format as a decoder.

Limits
:   Recordings are read in a separate process without access to files or network, for 30 seconds at most.
:   Nothing can be transmitted.
:   Recordings of remote controls must come from other equipment.

Tested
:   <span class="is-wait">Containers</span>

## Comparison

Lists the servers that two versions of an app contacted, or two devices, side by side.

Limits
:   Shows what was recorded. A server missing on one side may just not have been used.

Tested
:   <span class="is-wait">Containers</span>

## Satellite positions

Calculates where each navigation satellite was at a given time from published orbit data, and sets that beside what the phone heard.

Limits
:   Needs orbit data from around that time. The server holds a recent copy and downloads newer data every 6 hours.

Tested
:   <span class="is-wait">Containers</span>

## AI analysis

A model searches a fixed, cleaned set of records with read-only tools. Each finding it suggests must quote a record, and the server rejects the finding when the quote isn't in it. [AI analysis](../server/ai.md) describes a run.

Limits
:   A matching quote proves the text exists, not that the conclusion is right.
:   Gaps in the recording are gaps for the model too.

Tested
:   <span class="is-wait">Simulated models.</span> No real Ollama or cloud key yet
