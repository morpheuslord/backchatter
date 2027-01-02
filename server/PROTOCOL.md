# What the phone and the server say to each other, version 1

Source of truth for the app and for `backend/backchatter/ingest.py`. `backend/tests/phone.py` is a working sender in
Python. `vectors/envelope.json` has fixed keys and exact bytes to check an implementation against.

Base64 is urlsafe without padding, unless a field says "standard". Times are UTC in milliseconds.

## The envelope

1. Gzip the contents.
2. Encrypt with HPKE (RFC 9180), base mode: DHKEM(X25519, HKDF-SHA256) `0x0020`, HKDF-SHA256 `0x0001`,
   ChaCha20-Poly1305 `0x0003`. The AAD is empty. The result is `enc` (32 bytes) followed by the ciphertext.
3. The HPKE `info` is the text `backchatter/1 {purpose} {device} {id} {time}`, in UTF-8.
4. Sign the text `backchatter/1 {purpose} {device} {id} {time} {sha256 of the body, lowercase hex}` with the phone's P-256 key
   (ECDSA, SHA-256, DER). With no body, use the SHA-256 of nothing.

Every request except pairing has these headers:

| Header | Value |
|---|---|
| `X-BC-Device` | The id from pairing |
| `X-BC-Id` | The batch's id for a batch (a UUID), otherwise any new id |
| `X-BC-Time` | The time |
| `X-BC-Signature` | The signature |

Batches and file parts may be sent late, so their time is not checked. For the other requests it must be within 10 minutes of the server's clock.

## Pairing

The QR code holds `{"backchatter":1,"url":"https://...","key":"<server public key>","code":"<one-time code>","lan":"http://192.168.1.5:3333"}`. The code works once, for 5 minutes.
`lan` is there only when the server knows its address at home. Pair over `url`, never over `lan`.

`POST /ingest/v1/pair`, JSON, not encrypted:

    {"code":"...","sign_key":"<P-256 public key, SubjectPublicKeyInfo DER>","seal_key":"<X25519 public key, 32 bytes>",
     "name":"Pixel 9","kind":"phone","model":"Pixel 9","approves":true}

`approves` says whether this phone may approve new browsers. The answer:

    {"device":"ph_...","digits":"482913","server_key":"...","contents_key":"..."}

Check that `server_key` equals the key in the QR code, and stop if it doesn't. Both screens then show six digits. Work them out on the phone,
don't show the ones in the answer: SHA-256 over five parts, each with its length in front (4 bytes, big-endian): the text
`backchatter/1 pair`, the server key, the code, the signing key, the seal key. Read the first 8 bytes as a big-endian number, modulo 1,000,000, and
pad to six digits.

Until the owner confirms on the server, every request gets 409.

## Batches

`POST /ingest/v1/batches`, purpose `batch`. The contents are one JSON object per line, at most 5,000 lines and 8 MB encrypted. The answer is plain JSON:

    {"batch":"...","stored":2,"duplicate":1,"refused":1,"records":[{"id":"...","is":"stored"},{"id":"...","is":"refused","why":"..."}]}

Sending the same batch again gives the same answer. Don't send a refused record again unless it changed.

| Status | Meaning |
|---|---|
| 400 | The batch can't be read. Sending it again won't help |
| 401 | Wrong signature, or the device was removed. Pair again |
| 409 | Waiting for the owner to confirm the digits |
| 413 | Too large. Split it |
| 429, 5xx | Try again later, with growing pauses |

## A record

    {"id":"<UUIDv7>","kind":"flow","v":1,"rev":0,"at":1798781095646,"session":"<uuid>","labels":["location"],
     "place":{"lat":52.52,"lon":13.40,"rounded_m":1000},"body":{...},"files":["sha256:<hex>"],"sealed":"<standard base64>"}

Only `id`, `kind`, `at` and `body` are required. A body is at most 256 KB. `session`, `finding`, `app`, `nfc.tag` and `wifi.link` may change: send the same
`id` with a higher `rev`, and the newer one replaces the older.

| Kind | Fields of `body` (bold: required) |
|---|---|
| `flow` | **app**, version, host, ip, port, proto, tls, out, in (bytes), ms, screen (true when on), tracker (its name), browser (true for a browser), blocked, link (see [Wi-Fi connections](#wi-fi-connections)) |
| `http` | **app**, **host**, **method**, version, path, status, type, out, in, ms, browser, tracker, category |
| `app` | **pkg**, name, version, signer, installer, permissions, trackers, category |
| `app.change` | pkg, what, from, to, version |
| `app.use` | **action** (`opened`, `closed`, `screen_on`, `screen_off`), app |
| `cert` | host, app, subject, issuer, from, to, sha256, pinned |
| `server` | host, ip, country, owner, tls |
| `tower.seen` | radio, mcc, mnc, tac, cid, dbm, operator, ta (timing advance in steps, LTE and GSM), cell_lat, cell_lon (only when the cell sends its position, or another source knows it), cell_m (its circle in metres), cell_from (who says so, such as `BeaconDB`) |
| `wifi.seen` | ssid, bssid, channel, band (`2.4 GHz`, `5 GHz` or `6 GHz`, needed to tell 6 GHz from the others), dbm, security |
| `wifi.link` | ssid, bssid, security, channel, joined, left, why, signal, portal. See [Wi-Fi connections](#wi-fi-connections) |
| `ble.seen` | **address**, name, dbm, tx, company, type, own, tag, raw (standard base64), fields, unknown. See [Bluetooth](#bluetooth) |
| `sat.seen` | sats: a list of {system, svid, cn0, az, el, used}. `system` is `GPS`, `GLONASS`, `Galileo`, `BeiDou`, `QZSS` or `SBAS` |
| `sat.fix` | accuracy_m, ttff_ms, satellites |
| `tower.alert`, `sat.alert`, `wifi.alert`, `alert` | title, detail, app |
| `nfc.read` | type, chip, uid, ndef (standard base64), locked, tag, fields, unknown, steps. See [NFC reads](#nfc-reads) |
| `nfc.reader` | title, detail |
| `nfc.tag` | **name**, **ndef** (standard base64), type, lock, written |
| `capture` | name, source, format (`pcap`, `ndef`, `cu8`, `cf32`, `sigmf`), freq, channel, start, ms, frames, rate (samples per second) |
| `board.job` | name, title, detail |
| `event` | title, detail, app |
| `tool.run` | tool, title, detail, app, new, gone |
| `session` | **name**, intent, analyse, apps, steps, start, end, ended, quality |
| `finding` | **title**, detail, severity (`stop`, `leak`, `wait`, `ok`), area, app, target, state, by, model, tool, facts, next, evidence |

Send a boolean as a boolean and a number as a number. Extra fields are kept and shown.

### Wi-Fi connections

One `wifi.link` for each time the phone is joined to an access point, sent when it joins, again whenever something changed, and a last time when it leaves:

    {"id":"<uuid>","kind":"wifi.link","rev":4,"at":1798781095646,"place":{...},"body":{"ssid":"TestLab","bssid":"02:11:22:33:44:55","security":"WPA2","channel":6,
     "joined":1798781095646,"left":1798784695646,"why":"lost","signal":[[1798781095646,-52],[1798781105650,-54]]}}

- `at` is `joined`, and both stay the same. Each time send the whole record, with all of `signal`: pairs of time and dBm, about every 10 seconds, at most 2,000.
- `left` and `why` (`lost`, or `changed` for another access point) are there only once it ended. After 5 minutes without a reading, or when a newer connection
  of the same phone exists, the server says "last heard of" and not "connected now".
- `security` is `Open`, `Enhanced open`, `WEP`, `WPA2`, `WPA3`, `Enterprise` or `unknown`. `portal` is true when the network asked for a sign-in, and may be left out.

`link` in a `flow` is the `id` of the `wifi.link` it ran over, or `"mobile"`. Take it when the flow opens, because a flow often ends just after its network is
gone. Leave it out when the phone doesn't know. Such a flow is shown as "Not known", and the server never works it out from the time.

The phone may use its own row number in place of a UUID: `"id":"wifi:12"` for the record, and `12` (or `"12"`, or `"wifi:12"`) in a flow. The server makes the same
id from the device and the number for both, and its receipt names the record as the phone did. A number must never be used twice on one device.

AI packs hold no `wifi.link` and no `link`.

### Bluetooth

    {"address":"D4:3A:2C:10:9F:01","name":"Keys","dbm":-61,"tx":4,"company":"Apple","type":"Find My tag","own":true,"tag":"AirTag",
     "raw":"Hv9MABIZ...","fields":{"Status":"With its owner","Battery":"Full"},"unknown":["Rotating key"]}

`raw` is the whole advertisement, `fields` what the phone decoded from it, `unknown` the names of the parts that are encrypted or not understood. `own` is true
for the owner's own devices, `tag` is the kind of tracker and is left out for everything else. Send a record for a device whenever `raw` or `fields`
changes, otherwise one a minute, with the `place`.

The server deletes each of these records 1 day after its `at`, whenever it arrived, and refuses one that is older already. This can't be changed. They are in
no backup, search, export, collection or AI pack, can't be marked as evidence, and `files`, `session` and `labels` are ignored. Nothing in them is cleaned.

### NFC reads

    {"type":"NTAG215","uid":"04A1B2C3D4E5F6","tag":"04A1B2C3D4E5F6","ndef":"...","locked":false,"fields":{"Counter":12},"unknown":["Pages 130 to 134"],
     "steps":[{"name":"Read the counter","sent":"OQI=","got":"DAAA","ok":true,"ms":3}]}

`tag` is the same each time the same tag is read. `steps` is the whole exchange in order, `sent` and `got` in standard base64, `got` null without an answer.
A field whose name means a secret, such as `Password` or `Signature`, loses its value as everywhere else. The bytes in `steps` are kept as they are.

A bank card is sent as its `type` only, with the words "payment" or "bank card" in it. Should anything else come along, the server drops it, the place too.

### Contents of decrypted requests

Headers and bodies never go in `body`. Gzip this JSON, encrypt it to the **contents key** from pairing, and put it in `sealed`:

    {"req":{"headers":{"Accept":"*/*"},"body":"..."},"res":{"headers":{},"body":"..."}}

The `info` is `backchatter/1 contents {device} {record id} {the record's at}`. The server can't open it. The owner's passkey can. Requests from every
app are accepted. Passwords, one-time codes, PINs, tokens and account numbers that the server recognises are removed whenever it opens the contents.

## Files

A file is named by its SHA-256 and goes in parts of 8 MB (8,388,608 bytes, the last one shorter). Parts are encrypted but not gzipped.

- `GET /ingest/v1/files/{sha}`, purpose `file:{sha}`: `{"known":true,"complete":false,"missing":[3,4]}`. When `known` is false, send every part.
- `PUT /ingest/v1/files/{sha}/{part}?size={bytes}&parts={count}`, purpose `part:{sha}:{part}`: `{"complete":false,"missing":[4]}`

Files are taken on every way in. 403 means the owner limited them to their own network, which includes `lan`. 422 means the finished file doesn't match its name, so start again.

## The live copy

`WS /ingest/v1/live`, opened with the same headers, purpose `live`, and no body. Each binary message is:

    2 bytes: length of the header, big-endian
    header:  {"id":"<uuid>","time":1798781095646,"sig":"..."}
    body:    an envelope like a batch's, with the purpose `live`

The server answers each one with `{"id":"...","stored":12,"duplicate":0,"refused":[...]}`. Keep a batch until its answer arrives. Send an empty batch
(no lines) every 60 seconds when there is nothing else, because the server hangs up after 120 seconds.

### Scans while they run

A message on the live copy may also hold lines of the kind `scan`, which show what a tool hears right now:

    {"kind":"scan","tool":"sat","at":1798781095646,"place":{"lat":52.52,"lon":13.40},"body":{"sats":[...]}}

| tool | body |
|---|---|
| `sat` | sats: items as in `sat.seen` |
| `cell` | cells: a list of items as in `tower.seen` |
| `wifi` | networks: a list of items as in `wifi.seen` |
| `ble` | devices: a list of items as in `ble.seen` |
| any other, 2 to 12 letters | title, detail |

They need no `id`, are never stored and are not counted in the answer. Open pages show them at once, and the server forgets them after 30 seconds. Send one a
second at most for each tool, always with everything heard now, and drop one that has to wait when a newer one is ready. End with `"ended":true`. A line of more
than 64 KB (256 KB for `ble`), or more than a minute old, is ignored. The finished scan still goes as its usual records.

## Whole packets

Every packet of the phone's own traffic, encrypted or not, as it passes the VPN. `WS /ingest/v1/packets` is opened and framed like the live copy, `X-BC-Mac`
included, with the purpose `packets` everywhere. A message holds at most 1 second or 1 MB of packets. Inside its envelope, gzipped as usual, is one line of JSON:

    {"run":"<uuid>","seq":17,"lost":0,"flows":[{"n":5,"id":"<uuid of its flow record>","app":"com.x","host":"a.example"}]}

After the newline come the packets, one behind the other, little-endian:

| Bytes | Meaning |
|---|---|
| 4 | `n` of the connection it belongs to |
| 8 | Time in microseconds since 1970 |
| 4 | Its real length |
| 4 | How many bytes of it follow |
| | The bytes, from the IP header on |

- `run` is new each time the VPN starts. `seq` counts 1, 2, 3 within a run, without holes.
- `lost` is how many packets the phone dropped since the message before.
- `"skipped":9` means that the phone deleted the 9 messages just before this one, unsent, for example because its storage was full. The server counts them as
  received, so `have` moves past them. Put the packets they held in `lost`. Without `skipped`, `have` stops in front of a hole.
- `"keys":["CLIENT_RANDOM <hex> <hex>"]` may be in the first line too: lines of a TLS key log (SSLKEYLOGFILE), for any connection, before or after its packets, in any
  message. The server keeps them encrypted, opens what they fit, and deletes them with those packets, or after 7 days if none came. Lines it can't use are skipped.
- A connection is in `flows` the first time it appears in a run, and again when its host becomes known. Its flow record follows when it ends.

The answer is `{"id":"...","run":"...","have":17}`. Everything up to `have` is on disk, and the phone may delete its copy. Up to 8 messages may wait for an
answer. The same message twice does no harm. One that comes too early is stored, but `have` stays at the last one before the hole. Runs can arrive side by side,
on one connection or on several, and each is counted alone.

With `"full":true` the owner's limit is reached and the oldest packets are being deleted. Go on sending.

An answer with `id` and `error` means this message can't be read and is not stored. Sending it again won't help. For a message the phone can't or won't send any more, send
its `seq` with no packets and the number dropped in `lost`, so the run has no hole. An error without an `id` ends the connection: keep everything and connect again later.

An empty envelope is a sign of life, as on the live copy, and its answer is `{"id":"..."}`.

`GET /ingest/v1/packets/{run}`, purpose `packets:{run}`, answers `{"have":17}`, and 0 for a run the server doesn't know. Ask after every new connection and go on from there.

Backups hold no packets, so a server that was restored answers 0, or less than what the phone has already deleted. Start a new run then, and send what is still on
the phone in it, numbered from 1.

The server keeps packets for 7 days and at most 20 GB, unless the owner changes that. `tests/packet_phone.py` has all of this in Python.

## At home, over plain HTTP

A phone may send to `lan` first and fall back to `url`. `GET /ingest/v1/server`, purpose `server`, answers like the three below with
`{"lan":"http://192.168.1.5:3333","takes":["scan","ble","packets","wifi.link"]}`. `lan` is null while the address isn't known. `takes` lists what this server
accepts that older ones don't. Without the list, or without an entry in it, don't send that.

Everything the phone sends is encrypted and signed, so plain HTTP gives away only its id, sizes and times. But anyone on the network could answer in the
server's place and say "stored". So every answer to a signed request, errors too, has the header `X-BC-Answer`:

    key    = HKDF-SHA256(secret = X25519(phone's seal key, server key), salt = none, info = "backchatter/1 answer {device}", 32 bytes)
    answer = HMAC-SHA256(key, "backchatter/1 answer {purpose} {device} {id} {time} {status} {sha256 of the answer's body, lowercase hex}")

`purpose`, `id` and `time` are those of the request. Over `lan`, treat an answer without the right `X-BC-Answer` as no answer, whatever its status, and use `url`.
Some refusals come before the signature is checked and carry none, such as a 401 for an unknown device.

On the live copy, send the header `X-BC-Mac: 1` when opening. Each answer then is `{answer}.{json}`, with the purpose `live`, the message's id and time, and the
status 200. An answer that is only JSON is an error and proves nothing. `tests/test_lan.py` has both in Python.

## Answers only this phone can read

`GET /ingest/v1/sessions`, `/tags` and `/approvals`, with the purposes `sessions`, `tags` and `approvals`. The answer is an envelope for the phone's seal key. Its
`info` is `backchatter/1 re:{purpose} {device} {id} {time}` with the id and time of the request. Inside is gzipped JSON:

- sessions: `[{"session":"...","state":"received|waiting_for_you|analysing|finished|failed|stopped","findings":3}]`
- tags: `[{"id":"...","name":"...","type":"...","rev":1,"lock":false,"written":0,"ndef":"<standard base64>","changed":...}]`
- approvals: `[{"id":"...","browser":"Firefox on Windows","address":"...","route":"lab|tunnel","at":...,"numbers":[17,42,88]}]`

To approve, the owner picks the number their browser shows. `POST /ingest/v1/approvals/{id}`, purpose `approve:{id}`, body `{"number":42}` as plain JSON, or
`{"number":null}` to refuse. There is one try.
