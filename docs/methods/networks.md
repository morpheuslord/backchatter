# Network and link methods

Scan only a network that is yours, or one you have permission to test.

## Home network scan

Tries the 254 addresses around the phone's own and knocks on common ports with a plain connection attempt. Devices that announce themselves over mDNS add their name and kind. The next scan marks what is new.

It warns about Telnet, Android debugging on port 5555, and a camera that wasn't there before.

Needs
:   Wi-Fi or a cable.

Limits
:   Never tries a password or an exploit.
:   Android hides hardware addresses, so a device is known by name or address and can look new after a change.
:   A sleeping device can be missed.
:   Guest networks often keep devices apart. Then the scan shows little.

Tested
:   <span class="is-wait">Written</span>

## Router port mappings

Asks the router over UPnP which of its ports lead to a device inside. Devices can set these up without asking you.

Limits
:   Only mappings made over UPnP are listed. Ones set by hand in the router may be missing.
:   No answer when UPnP is off, which is the safer setting.

Tested
:   <span class="is-wait">Written</span>

## Honeypot

The phone opens four doors that look tempting and records who knocks.

| Port | Pretends to be |
|---|---|
| 2323 | Router login |
| 2222 | SSH server |
| 8080 | Camera |
| 1883 | Smart home hub |

It writes down the visitor's address and what it typed. Every login fails.

Needs
:   **Honeypot** turned on. It can [stay on](../app/tools.md#always-on) in the background.

Limits
:   Only visitors from the local network get an answer.
:   Your own home network scan from another device sets it off too.

Tested
:   <span class="is-wait">Code tests, in part</span>

## Link check

Reads the address first, then opens it step by step without cookies and without running scripts.

It warns about a name before an `@`, a number in place of a name, mixed alphabets, names one letter away from a well-known brand, missing encryption, unusual ports, direct downloads and an invalid certificate. It stops when a link leads into your own network.

Limits
:   10 steps at most.
:   Redirects made by scripts aren't followed.
:   A site can show a scanner something else than it shows you.
:   The sites see your internet address, and a personal link tells the sender that it was opened.

Tested
:   <span class="is-wait">Code tests</span>
