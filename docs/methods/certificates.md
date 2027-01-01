# Certificate and app file methods

These read what Android lets any app read: another app's installed APK files. They don't touch its private data.

## Readable apps

Sorts every installed app by whether its traffic can be decrypted. It reads each app's settings and the names of its native libraries.

| Group | Rule |
|---|---|
| Readable now | A browser, a debug build, an app whose [network settings](#network-security-config) accept user certificates, or one built for Android 6 or older |
| Needs a copy | Only its network settings refuse |
| Check by itself | Built with Unity, which may bring its own network code |
| Closed | Contains `libflutter.so`, which ignores added certificates, or Google Play's protection (PairIP), found by its library or by its name in the app's manifest |
| Never | Android's own parts and Backchatter itself |

Limits
:   An app that pins keys in its own code can land under "Needs a copy" and still stay closed.
:   React Native isn't a blocker, because it follows the network settings.

Tested
:   <span class="is-ok">Phone</span>

## Network security config

Reads the file in which an app says which certificates it accepts, per domain: Android's own, yours, or ones it brings along. It also shows pinned keys with their expiry, and domains that allow connections without encryption. Without such a file, Android's defaults for the app's target version apply.

Limits
:   Code can be stricter or looser than this file.

Tested
:   <span class="is-wait">Code tests</span>

## Server certificate

Starts a TLS handshake with a server the app has contacted, notes the chain it presents and hangs up. It then checks the chain against Android's own authorities. The next time, it compares: same issuer means a renewal, another issuer deserves a look.

Limits
:   This is the server's answer to Backchatter. A server may answer the app differently.
:   The server sees one connection from you.
:   The certificate is public. It [decrypts nothing](../methodology/handshake.md).

Tested
:   <span class="is-wait">Code tests</span>

## Deep search

Opens every file in the APK and looks for certificates by content. File names don't matter, because shrunk apps rename them.

| Finds | Also when |
|---|---|
| Certificates | embedded in code, as PEM, Base64 or hex, stored as UTF-16, or XORed with one byte |
| Private keys | PKCS#8, PKCS#1 or SEC1 |
| Key stores | JKS, JCEKS, BKS or PKCS#12 |
| Pinned keys | written as `sha256/…` or as a bare hash |

Zip and gzip files inside the app are opened too, three levels deep.

Limits
:   Stops at 2 minutes or 512 MB, and reads 48 MB of each file. You can stop it sooner. The result says when it is incomplete.
:   Encrypted assets and values that are put together at run time aren't found.
:   Key stores are listed and saved, not opened.
:   A bare hash can be something else entirely. See pin confirmation.

Tested
:   <span class="is-wait">Code tests</span>

!!! tip "What is worth reporting"

    Certificates and pins are public. A private key that ships in the app is a finding: everyone who downloads the app has it. Backchatter adds each one to **Findings**.

## Pin confirmation

Hashes the public key of every certificate found in the app and compares it with the pins. A match shows which certificate that pin stands for.

Limits
:   Only certificates inside the app are compared. A pin for a server's own key stays unnamed here. The page of a [server certificate](#server-certificate) shows whether that server matches a pin.

Tested
:   <span class="is-wait">Code tests</span>

## Test copy

Builds the same app with new network settings: it accepts Android's certificates, yours and the app's own, and pins nothing in those settings. The code stays as it is. The copy is signed with a key made on your phone and takes the original's place. Several copies can exist at once, and each original is kept until you delete it.

Needs
:   Permission to test the app.
:   Three times the app's size, plus 50 MB of free space.
:   The original uninstalled, which deletes its data on the phone.

Limits
:   Doesn't help against pins in code, Flutter, or native TLS code.
:   Google sign-in and push messages usually fail, because the signature is new.
:   Apps that check their signature or use Play Integrity may refuse to work.
:   Apps with Google Play's protection open its licence page instead. Backchatter warns first and asks again.
:   System apps, and apps that share their data with others of the same maker, can't be copied.

Tested
:   <span class="is-wait">Phone, in part.</span> Copies were built and installed. Decrypted traffic from one hasn't been confirmed yet

## Clone

A test copy under the original package name plus `.bcclone`. It installs beside the original, which keeps its data. Permissions and provider names are renamed as well, so the two don't clash.

Needs
:   Permission to test the app.
:   Twice the app's size, plus 50 MB of free space.

Limits
:   Starts empty. Android doesn't let anyone move the original's data into it without root.
:   Everything that stops a test copy stops a clone too. An app that compares its package name may also refuse.
:   Its data can't be browsed or saved yet.

Tested
:   <span class="is-wait">Code tests</span>

## System certificate

On a rooted phone, adds Backchatter's certificate to Android's own for a short session. Apps that trust only the system then accept it, with no copy needed. Without root, this stays hidden.

| Android | How |
|---|---|
| 14 and newer | Mounts a copy of the certificate folder with yours added, over the original |
| 13 and older | Writes one file to the system partition |

Before it mounts anything, it checks that none of the phone's own certificates is missing from the copy. It refuses if another module already mounts over that folder.

Needs
:   Root, and your consent when the root tool asks.

Limits
:   Every app trusts the certificate meanwhile, not only the chosen one.
:   15 minutes, or until the screen locks. If Backchatter was closed before that, it cleans up the next time it starts.
:   Doesn't help against pins, Flutter or native TLS code.

Check afterwards
:   Look for the certificate under **System** in Android's list of trusted credentials. On Android 14 and newer a restart removes what is left. On older versions the file survives a restart.

Tested
:   <span class="is-no">Never run on a rooted phone.</span> Code tests cover its decisions only

## Package analysis

Looks into an installed app or an APK file without running it: tracking libraries by their class names, far-reaching permissions, web addresses in the code, native libraries, and screens, services and receivers that other apps can open without permission. It flags debug builds, the public Android debug key, an old target version and unencrypted traffic.

Limits
:   Shrunk code can hide a library's name.
:   An open part is a place to look, not a vulnerability.
:   APK files up to 1 GB.

Tested
:   <span class="is-wait">Code tests</span> for the code search

## Signer and version history

Keeps the signer, version and installer of each app and logs every change.

Limits
:   Starts when Backchatter first sees the app.

Tested
:   <span class="is-wait">Written</span>

## App export

Saves the app as `.apk`, or as `.apks` when it has several parts. Use it with jadx, apktool or MobSF on a computer.

Limits
:   Contains the app, not its data.

Tested
:   <span class="is-wait">Written</span>
