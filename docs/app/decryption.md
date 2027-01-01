# Decryption

!!! warning "Not in the app yet"

    The engine that decrypts is written and has tests. The screens below are the design, and nothing in the app opens them so far.

<div class="shots">
<figure><img class="in-light" src="../../assets/shots/app/acquire-light.webp" alt="Three steps: target, certificate, decrypt" width="824" height="1784"><img class="in-dark" src="../../assets/shots/app/acquire-dark.webp" alt="Three steps: target, certificate, decrypt" width="824" height="1784"><figcaption>Pick a target, install the certificate</figcaption></figure>
<figure><img class="in-light" src="../../assets/shots/app/exchange-light.webp" alt="A POST request with its JSON body" width="824" height="1784"><img class="in-dark" src="../../assets/shots/app/exchange-dark.webp" alt="A POST request with its JSON body" width="824" height="1784"><figcaption>Read one request</figcaption></figure>
</div>

## Which apps can be read

An app's traffic can be decrypted only if that app trusts a certificate you add yourself.

| App | Contents |
|---|---|
| Browsers | <span class="is-ok">Mostly yes</span> |
| Apps you build, when their network settings trust user certificates | <span class="is-ok">Yes</span> |
| Most other apps | <span class="is-no">No.</span> They trust only Android's own certificates |
| Bank, payment, password, authenticator and health apps | <span class="is-no">Never.</span> There is no switch for this |

When an app refuses the certificate, its next connection to that server passes untouched, so the app keeps working.

## The certificate

- Each phone makes its own. It expires after 7 days.
- Android makes you install it by hand in its settings. Remove it when you are done.
- The connection to the real server is checked as usual. If the server's certificate isn't valid, decryption stops for that server.

!!! danger "Treat an open session with care"

    While the certificate is installed, browsers trust anything signed with its key. Keep sessions short and remove the certificate every time.

## What the engine does

- Reads HTTP/1.1 requests and answers, and keeps up to 2 MB of each body.
- Holds a message so you can edit or drop it. After 5 minutes it goes on unchanged.
- Sends a request again with your changes.
- Marks personal data: email addresses, location, advertising and device IDs, phone numbers, Wi-Fi names.
- Hides passwords and session tokens wherever a request is shown.

Live connections such as WebSockets are listed, but their contents aren't read.
