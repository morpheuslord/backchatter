# Interception methods

These read the contents of one chosen app's traffic. [Decryption](../app/decryption.md) has the steps on the phone.

## TLS interception

Backchatter answers the app in place of the server, with a certificate signed by the authority you installed. A second connection goes to the real server. In between, both directions are readable.

```text
app <-- your certificate --> Backchatter <-- real certificate --> server
```

The real server's certificate and name are checked as strictly as a browser would. HTTP/3 is blocked for the chosen app, so it falls back to a connection that can be read.

Needs
:   An app that [accepts your certificate](certificates.md#readable-apps).
:   Backchatter's certificate installed in Android's settings.

Limits
:   One app at a time, for 15 minutes or until the screen locks.
:   Ports 443 and 8443 for TLS, and 80, 8000 and 8080 for plain HTTP. Other ports pass unread.
:   HTTP/1.1 only. An app that insists on HTTP/2, as gRPC does, won't work while it is read.
:   Up to 2 MB of each body is kept.
:   WebSockets are passed on and listed, not read.
:   If the app refuses, its next connection to that server passes untouched.

Tested
:   <span class="is-ok">Phone</span>, with an app that accepts added certificates

## Hold and edit

Matching requests, answers or both wait until you send them on, edit them or drop them. A filter limits this to some hosts.

Limits
:   After 5 minutes a message goes on unchanged.
:   The app may give up sooner.
:   Messages over 2 MB aren't held.

Tested
:   <span class="is-wait">Code tests</span>

## Resend

Sends a recorded request again, with your edits, over a new connection. Hidden secrets are put back first, so the server sees the signed-in account.

Limits
:   Requests that carry a one-time token or a signature over their contents are usually refused.
:   One request at a time. There is no fuzzing or automated attack.

Tested
:   <span class="is-wait">Written</span>

!!! danger "This acts on someone else's server"

    A resent request can place an order or delete data. Get the company's permission first.

## Personal data search

Requests and answers are searched for email addresses, coordinates, advertising IDs, device IDs, phone numbers, Wi-Fi names and phone models. Emails are found anywhere. The others need a telling field name beside them, such as `lat` or `gaid`.

Limits
:   Data that is encoded, compressed inside a field, or encrypted again by the app isn't found.
:   At most 40 finds per message.

Tested
:   <span class="is-wait">Code tests</span>

## Secret hiding

Passwords, PINs, one-time codes, card numbers, session tokens and login headers are replaced by a numbered note wherever a request is shown. Backchatter knows them by header name, by field name in JSON, forms and XML, and by the shape of a JSON Web Token.

Limits
:   A secret under an unusual field name stays visible. Look before you share a screenshot.

Tested
:   <span class="is-wait">Code tests</span>

## Decode

Paste a value and see it as Base64, hex, URL text, gzip, a token's header and contents, a time, or formatted JSON.

Limits
:   It doesn't check a token's signature and doesn't decrypt.

Tested
:   <span class="is-wait">Written</span>

## TLS key log

!!! note "Planned, not built"

A key log holds the session secrets of TLS connections. Wireshark uses it to open a packet file. Android apps ignore the `SSLKEYLOGFILE` setting that works for browsers on a computer, so the keys have to come from somewhere else:

| Source of the keys | Covers | Needs |
|---|---|---|
| Backchatter's own connections | Only what it can decrypt already | Nothing more |
| A [test copy](certificates.md#test-copy) with a logging library inside | Possibly Flutter apps too | A copy that still starts |
| A tool that reads them from the running app | Most TLS libraries | A rooted phone |

[Why a recorded handshake can't be decrypted](../methodology/handshake.md) explains what the keys are for.
