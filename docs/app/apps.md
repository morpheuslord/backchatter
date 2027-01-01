# Apps and traffic

<div class="shots">
<figure><img class="in-light" src="../../assets/shots/app/apps-light.webp" alt="List of apps with a 24-hour strip and contact counts" width="824" height="1784"><img class="in-dark" src="../../assets/shots/app/apps-dark.webp" alt="List of apps with a 24-hour strip and contact counts" width="824" height="1784"><figcaption>Apps, sorted by contacts</figcaption></figure>
<figure><img class="in-light" src="../../assets/shots/app/report-light.webp" alt="One app's record with findings and a 24-hour chart" width="824" height="1784"><img class="in-dark" src="../../assets/shots/app/report-dark.webp" alt="One app's record with findings and a 24-hour chart" width="824" height="1784"><figcaption>One app's record</figcaption></figure>
</div>

!!! note "These pictures show the design"

    They are filled with sample data. The app has the record and the blocking rules, but not the scores and findings you see on the right.

## App records

Every installed app gets a record that stays, even after you uninstall the app.

- **Servers:** each one it contacted, how often, when last, and whether it is a known tracker.
- **Permissions:** the ones Android makes you confirm, and which are allowed.
- **History:** new versions, a changed installer, and a changed signing key.

!!! danger "A changed signing key needs a look"

    Updates from the same developer carry the same key. A new key usually means the app was replaced by someone else's copy.

Search finds apps by name, package, server or tracker. Filters narrow the list to apps with trackers, apps from outside a store, and apps whose signer or store changed.

## Block an app's connections

Open an app's record and choose under **Network access**:

| Rule | Effect |
|---|---|
| Allowed | Nothing is blocked |
| No trackers | Connections to known trackers are blocked |
| Only while open | The app can connect only while it is on the screen. Needs usage access |
| Blocked | No connections at all |

A new rule goes back by itself after 5 minutes unless you tap **Keep**. If it breaks something, just wait. Rules work only while **Watch connections** is on.

Some apps can't be blocked, because it could lock you out of your phone: parts of Android, Google Play, your home screen, keyboard, phone and messages apps. Banking, payment, password and health apps can't be blocked either.

## Traffic

Traffic lists connections as they happen. Each one has its app, server, port, size and duration. Filter by trackers, missing encryption, open connections or no answer. Scroll down to read while new ones keep arriving: the list stays where it is and shows how many wait at the top.

Server names come from the start of the encrypted handshake, from plain HTTP requests, or from an earlier DNS answer. When none of these gives a name, you see the address.

The app shows that a connection took place, not what it contained. For contents, see [Decryption](decryption.md).
