# Server methods

These work on records the phone sent to [your server](../server/index.md).

## Second cleaning

The phone hides secrets first. The server searches again, by field name and by shape, in JSON, forms, XML and text that was cut off. Card numbers must pass their checksum. Email addresses and phone numbers become numbered labels, so you can still tell that two records name the same person.

Limits
:   A secret under an unusual name can pass.
:   Packet files aren't cleaned.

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
:   Needs orbit data from around that time. Its download hasn't been tried.

Tested
:   <span class="is-wait">Containers</span>

## AI analysis

A model searches a fixed, cleaned set of records with read-only tools. Each finding it suggests must quote a record, and the server rejects the finding when the quote isn't in it. [AI analysis](../server/ai.md) describes a run.

Limits
:   A matching quote proves the text exists, not that the conclusion is right.
:   Gaps in the recording are gaps for the model too.

Tested
:   <span class="is-wait">Simulated models.</span> No real Ollama or cloud key yet
