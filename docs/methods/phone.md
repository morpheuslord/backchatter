# Phone methods

## Settings checkup

Reads 11 settings any app may read and compares them with fixed rules. [Phone checkup](../app/checkup.md) lists each one.

Limits
:   Shows how open the phone is, not whether someone got in.
:   A setting Android doesn't reveal is marked as unknown.

Tested
:   <span class="is-wait">Written</span>

## Device proof

Asks the security chip for a new key and a signed statement about the system it runs. Backchatter checks that the signature leads to one of Google's published root keys, that the answer belongs to this question, that the bootloader is locked, that the system is signed by the phone's maker, and that the patch date matches what Android shows.

Limits
:   Covers the system as it started. Malware in an ordinary app doesn't show up.
:   The check runs on the same phone. A system in full control of an attacker could fake the screen.
:   Leaked chip keys aren't looked up in Google's revocation list.

Tested
:   <span class="is-wait">Written</span>

## Call forwarding

Sends four codes to your operator and reads the answer: `*#21#` for every call, `*#67#` when busy, `*#61#` without an answer, `*#62#` when the phone is off.

Needs
:   A working SIM and phone permission.

Limits
:   Operators word their answers differently. The original text is shown too.
:   Some operators don't answer these codes.
:   Forwarding to your voicemail is normal.

Tested
:   <span class="is-wait">Code tests</span> with sample answers

## Notification count

Reads from Android's usage record which app interrupted you, and when.

Needs
:   Usage access.

Limits
:   Shows no text. Backchatter doesn't ask for notification access.
:   Android keeps these events for a few days.

Tested
:   <span class="is-wait">Written</span>

## Planted files

Puts a file with a tempting name and made-up contents into Downloads, such as an old password list. Then it watches whether the file is opened, moved or deleted.

Limits
:   Android doesn't say which app did it. Backchatter notes the app on the screen at that moment.
:   A file manager, a backup app or a virus scanner can set it off.

Tested
:   <span class="is-wait">Written</span>
