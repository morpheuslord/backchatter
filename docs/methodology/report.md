# Report a finding

A good report lets someone who doesn't know you repeat the problem in a few minutes.

## Before you write

- Look for the company's contact: a bug bounty page, or `/.well-known/security.txt` on its website.
- Check that the finding is in scope, and that you can repeat it.
- Remove your own tokens and other people's data from the evidence. Backchatter [hides common secrets](../methods/interception.md#secret-hiding), but not every one.

## What goes in

| Part | Contents |
|---|---|
| Title | The problem and where it is, in one line |
| Affected | App, version, Android version, server |
| Steps | Numbered, starting from a fresh install or a new account |
| Result | What happened, and what should have happened |
| Evidence | The one request and answer that show it, with the time |
| Impact | Who can do what to whom. Only what you have shown |
| Setup | That you used an added certificate or a changed copy of the app |
| Fix | A suggestion, if you have one |

```text
Title     Order details readable without signing in
Affected  Example Shop 4.2.0 (package com.example.shop), Android 15, api.shop.example
Steps     1. Sign in with test account A and open order 1001.
          2. Send GET /v1/orders/1001 again without the Authorization header.
Result    The server answers 200 with name and address. Expected: 401.
Evidence  Request and answer attached, 1 January 2027, 14:02 UTC.
Impact    Anyone who knows or guesses an order number can read that order.
Setup     Traffic read through an added certificate authority on my own phone.
```

## Usually not a finding

- The app accepts a certificate you installed yourself. It can still be worth a remark for apps that handle money.
- The app has no certificate pinning.
- A public certificate, a pin, or a web address is inside the app.
- A screen can be opened by other apps, with no harm shown.

## After you send it

- Keep the details to yourself until it is fixed, or until the date you agreed on.
- Don't test further to prove a point, and don't ask for money as a condition.
- When a fix is out, repeat your steps with the new version.

To hand over evidence, a collection on [your server](../server/index.md) exports as PDF, as ZIP with the records, or as SARIF for other tools.
