# Test an app

The path from picking a target to a finding you can report. Each step names the methods it uses and what you should have at the end.

| Step | You end up with |
|---|---|
| [1. Scope](#1-scope) | Permission, and a list of what you may touch |
| [2. Look at the app file](#2-look-at-the-app-file) | Trackers, keys, open parts, and what the app trusts |
| [3. Watch it from outside](#3-watch-it-from-outside) | Every server it contacts, and when |
| [4. Find out if it can be read](#4-find-out-if-it-can-be-read) | A way in, or the reason there is none |
| [5. Read its traffic](#5-read-its-traffic) | Its endpoints and the data it sends |
| [6. Probe](#6-probe) | How the server reacts to changed requests |
| [7. Confirm](#7-confirm) | Findings that hold up a second time |
| [8. Report and clean up](#8-report-and-clean-up) | A report, and a phone in its normal state |

## 1. Scope

- Read the company's disclosure policy or bug bounty rules. Write down which apps, hosts and kinds of tests they allow.
- Without a policy, stay with steps 2 to 4 on your own phone, and check what the law and the app's terms allow where you live. Steps 5 and 6 involve someone else's servers, so ask first.
- Create test accounts, two if the rules allow it. Don't use your own money or anyone else's data.
- Note the app's version. A finding without a version is hard to reproduce.

## 2. Look at the app file

This needs no traffic and no contact with the company.

1. Run [package analysis](../methods/certificates.md#package-analysis). Note trackers, permissions that don't fit the app's purpose, and parts other apps can open.
2. Read its [network security config](../methods/certificates.md#network-security-config). Look for domains that allow unencrypted connections, and for pins that have expired.
3. Run the [deep search](../methods/certificates.md#deep-search). A private key is a finding. A key store deserves a closer look on a computer.
4. [Export the app](../methods/certificates.md#app-export) if you want to read its code.

## 3. Watch it from outside

Connections alone say a lot, and every app shows them.

1. Record a capture with the starting point **Test one app**: use it, wait, then lock the phone.
2. Tap **Mark** before each important action, such as signing in or paying. Later you can see which connections belong to it.
3. Record once more without a signed-in account, and once overnight.

Look for connections without encryption, [trackers](../methods/traffic.md#tracker-matching) that start before you agree to anything, and regular [contact in the background](../methods/traffic.md#background-contact).

## 4. Find out if it can be read

Check the app under [Readable apps](../methods/certificates.md#readable-apps), then follow the row that fits.

| Result | Do this |
|---|---|
| Accepts your certificate | Go to step 5 |
| Needs a copy | Make a [clone](../methods/certificates.md#clone) or a [test copy](../methods/certificates.md#test-copy), and use that in step 5 |
| Built with Unity | Try a copy. Whether it opens depends on the app |
| Flutter, pins in code, or native TLS | Stop here on the phone. Keep the results of steps 2 and 3, or continue on a separate rooted test phone with other tools |
| Protected by Google Play | The same. A copy opens Play's licence page |
| Checks its own signature | The same. Backchatter doesn't work around such checks |

An app that refuses your certificate behaves correctly. That isn't a finding.

## 5. Read its traffic

1. Install the certificate and [start decrypting](../app/decryption.md#decrypt-an-app).
2. Go through the app's functions one at a time: sign up, sign in, change something, pay, sign out.
3. Open **Endpoints** for a map of its addresses, and **Personal** for the data that leaves.
4. To use Burp instead, [forward the app to it](../app/decryption.md#send-an-app-to-burp).
5. Read **What happened last time**. A server missing from your list may have refused the certificate.

Questions to answer for each request:

- Does it send more than the function needs?
- Does personal data go to a company other than the app's own?
- Is a token or password part of the web address, where servers log it?
- Is anything still sent after you sign out or withdraw consent?

## 6. Probe

Only with permission, and only with your own test accounts.

Use [Resend](../methods/interception.md#resend) for one request at a time, and [Hold](../methods/interception.md#hold-and-edit) for messages that work only once.

| Try | A safe server |
|---|---|
| The request without its token | Refuses it |
| The same request after signing out | Refuses it |
| Account A's request with the ID of account B's record | Refuses it |
| A changed price, amount or role | Calculates it itself, or refuses |
| The same one-time code twice | Accepts it once |

Stop as soon as the problem is proven. Don't open further records to see how many there are.

## 7. Confirm

1. Repeat it in a new session.
2. Rule out your own setup. Does the same happen in the original app, without decryption?
3. Keep evidence: the request and answer, the time, the app's version, and the capture.
4. Check what the evidence proves. A timing match between two connections is a hint. A quoted value is proof that it was sent.

On the server, a collection keeps the records together and protects them from nightly cleaning. [AI analysis](../methods/server.md#ai-analysis) can look for patterns you missed. Treat its findings as suggestions.

## 8. Report and clean up

[Write the report](report.md) and send it the way the company asks.

Then remove the certificate in Backchatter and in Android's settings, uninstall the copy, put the original back, and delete data you no longer need.

## What this covers

The groups are those of [OWASP MASVS](https://mas.owasp.org/MASVS/), a common checklist for app security. Backchatter covers the network side well and others only in part.

| Group | Backchatter | Still needed |
|---|---|---|
| Network | Connections, encryption, pins, contents of readable apps | HTTP/2, WebSocket contents, other protocols |
| Privacy | Trackers, personal data, background contact | The privacy policy, to compare with |
| Platform | Permissions, parts open to other apps | Testing those parts from a second app |
| Code | Target version, debug build, signer | Reading the code |
| Crypto | Private keys and key stores in the app | How the app uses them |
| Auth | Requests with changed or missing tokens | Login on the phone itself |
| Storage | Whether backups are allowed | The app's private files, which need root or a debug build |
| Resilience | Whether the app notices a changed signature | Everything else |
