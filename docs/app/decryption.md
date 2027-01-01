# Decryption

Decryption shows what one app sends, for 15 minutes at a time. [Interception methods](../methods/interception.md) explains how it works underneath.

!!! note "These pictures show the design"

    They are filled with sample data, and the finished screens differ in places.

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
| Most other apps | <span class="is-no">No.</span> They trust only Android's own certificates. Some open with a [test copy](#test-copy) |
| Apps built with Flutter, and apps that check certificates in their own native code | <span class="is-no">No,</span> not even with a test copy |

**Readable apps**, under Tools, sorts every installed app into these groups and gives the reason. It changes nothing.

When an app refuses the certificate, its next connection to that server passes untouched, so the app keeps working.

!!! danger "Banking, payment, password and health apps"

    You can pick these too. Their traffic can hold passwords, one-time codes and payment details, and Backchatter records it, encrypted on this phone, for 7 days. Use a test account where you can. The company's servers aren't yours: test them only with its permission or under its disclosure policy.

## Decrypt an app

Open **Interception** on the Home screen.

1. **Target:** pick one app from the list under **Can be read**.
2. **Certificate:** create it and save it to Downloads. In Android's settings, search for "CA certificate", tap **Install anyway** and pick that file.
3. **Decrypt:** tap **Start decrypting**, then use the app you picked.

Reading ends after 15 minutes, when the screen locks, or when you tap **Stop**. Meanwhile HTTP/3 is blocked for that app, so it falls back to a connection that can be read. All other apps connect as usual.

If nothing shows up, look at **What happened last time** on the same page. It lists each connection and how it ended, so you can tell whether the app refused, a step is missing or Backchatter failed. You can save the list as a file.

## Look at an app's certificates

An app's record has a **Certificates** page. It shows which certificates its servers use, which ones the app brings along, and what it accepts. You can save each one as a `.pem` file.

**Deep search by content** goes through every file of the app and finds certificates, private keys, key stores and pinned keys, even under changed file names. You can save what it finds.

The search stops after 2 minutes or 512 MB, or when you tap **Stop**, and then says that it is incomplete.

Certificates and pinned keys are public. They show what the app trusts, but [decrypt nothing by themselves](../methodology/handshake.md). A private key inside an app is a real finding.

## Test copy

If an app refuses your certificate, Backchatter can make a copy that accepts it. Only do this with an app that is yours, or whose owner agreed, such as in a bug bounty.

!!! danger "The original has to go first"

    Android allows only one of the two. Uninstalling the original deletes its accounts, settings and files on this phone, unless they are stored online.

Backchatter keeps the original's installer, so you can put the app back when you are done. It starts empty.

A copy often doesn't work:

- Google sign-in and push messages usually fail.
- Apps that check their own signature may stop or hide parts.
- Servers whose keys are pinned in the app's code stay closed.

Before you uninstall anything, read the warnings listed under **Found in this app**.

### Keep the original

**Clone beside the original** builds the same kind of copy under another package name. The original stays installed and keeps its data. The clone starts empty, and the limits above apply to it too.

!!! bug "Not finished"

    No clone has been installed on a phone yet. The buttons that browse, save and restore a clone's data don't work in this version. Apps recognised as banking, payment, password or health can't be cloned.

## The certificate

- Each phone makes its own. It expires after 7 days, and its key stays in the secure hardware.
- **Settings**, then **Backchatter certificate**, shows its state. **Renew** makes a new one. **Remove** deletes the key, so the old one is useless at once.
- Remove it in Android's settings too when you are done.
- The connection to the real server is checked as usual. If the server's certificate isn't valid, decryption stops for that server.

!!! danger "Treat an open session with care"

    While the certificate is installed, browsers trust anything signed with its key. Keep sessions short and remove the certificate every time.

## Work with the requests

Decrypted requests appear under **Traffic**.

| Tab | What you do there |
|---|---|
| Requests | Search and read requests and answers. **Resend** sends one again with your edits |
| Held | Stop messages on their way, then edit, drop or send them on. After 5 minutes they go on unchanged |
| Endpoints | See each address an app calls, and how often |
| Personal | See which personal data went out, and to which servers |

Personal data means email addresses, location, advertising and device IDs, phone numbers and Wi-Fi names.

Passwords and session tokens are hidden wherever a request is shown. When you resend, the app puts them back, so the request reaches the real server as the signed-in account.

Backchatter reads HTTP/1.1 and keeps up to 2 MB of each body. Requests clear after 7 days.

Live connections such as WebSockets are listed, but their contents aren't read.
