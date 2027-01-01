# Sign-in

There are no passwords. You sign in with a passkey, and your phone confirms each new browser.

## First time

1. Open your domain in the browser.
2. Enter the code from the `api` container's log. Only someone with access to the machine can read it.
3. Create a passkey.
4. Save the eight recovery codes somewhere safe. They are shown once.

## A new browser

After the passkey, the browser shows a number. Your paired phone shows three, and you tap the matching one. You get one try, within 3 minutes. Until a phone is paired, the passkey alone is enough.

Choose how long to trust the browser: 7, 30 or 90 days. Without that, it is signed out after an hour without use.

## On your own network

At the plain address, such as `http://192.168.1.5:3333`, browsers don't allow passkeys. Your paired phone signs you in alone, with the same three numbers. A recovery code works too.

This sign-in counts only there, and only for the same device. Setup, pairing, passkeys, new recovery codes and decrypted contents need your [domain](install.md#at-home-and-from-outside).

Nothing is encrypted at that address, so others on the network could listen.

## Extra steps for sensitive things

| Action | Needs |
|---|---|
| Open decrypted contents | Your passkey again. They lock after 15 minutes |
| Start a cloud AI run | Your passkey within the last 5 minutes |
| Add or remove a passkey, make new recovery codes | Your passkey within the last 5 minutes |

The server can't open decrypted contents by itself. Their key is locked with your passkey and opened in your browser.

## Locked out

Use a recovery code. Each works once. With `SETUP_ON_LAB_ONLY=true`, they don't work through the tunnel. Then open your domain and add a new passkey under **Access**, where you can also sign out browsers you don't know.
