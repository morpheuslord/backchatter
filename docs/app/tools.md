# Tools

Each tile shows what its tool found last. Tap a tile to open the tool. [All methods](../methods/index.md) explains how each one reaches its result. Android asks for a permission the first time a tool needs one.

Wi-Fi, Bluetooth, cell towers and satellites scan live until you tap **Stop**.

## Around you

| Tool | What it tells you |
|---|---|
| [NFC tags and cards](nfc.md) | What a tag says, and how to make your own |
| [RFID and radio](nfc.md#rfid-cards) | Scans and records key fobs and cards, and shows which radio bands need extra hardware |
| Wi-Fi | Networks nearby, and any unprotected network that uses the name of a protected one |
| Bluetooth | Devices nearby, and whether a tracking tag was near you in several places |
| Cell towers | Every tower the phone hears, on a map, with a history of 3 months. Signs that the one you use isn't normal |
| Satellites | What the phone hears, and signs of a faked position |

Tower checks get better with time, because they compare with what the phone saw before. A new tower alone is no cause for alarm. The app warns when a tower uses a test network number, or when three signs come together.

Towers, Wi-Fi networks and Bluetooth devices also appear on a map. From one spot each is a ring at its rough distance. [Walk around](../methods/radio.md#distance-and-place), and the map shows where it probably stands. Streets load from OpenStreetMap only after you allow it. Its server then sees your internet address and roughly which area you look at. Looking up tower positions at BeaconDB is a separate switch.

## Your networks

| Tool | What it tells you |
|---|---|
| Home network | Devices on your Wi-Fi, their open ports, and ports your router opens to the internet |
| Honeypot | Who scans your network. The phone pretends to be a router, a camera and a smart home hub |
| Links and QR | Every stop of a link before you open it |
| Console | Answers to typed questions, such as `busy` or `who example.com`. Type `help` for the list |

The home network scan only knocks on ports. It never tries a password. Run it only on a network that is yours.

Links and QR opens each stop without cookies and runs nothing on it. Those sites still see your internet address.

## This phone

| Tool | What it tells you |
|---|---|
| [Phone checkup](checkup.md) | 11 settings that decide how open the phone is |
| Device proof | Whether the phone's security chip confirms an untouched system |
| Calls and SIM | Whether your operator forwards your calls to another number |
| Notifications | Which apps interrupt you, and when. Never what they say |
| Planted files | Whether something opened a file that looks worth stealing |

Calls and SIM sends four codes to your operator, such as `*#21#`. They ask for the current state and change nothing.

Android doesn't say which app opened a planted file. Your file manager or a backup app can set it off too.

## An app

**Readable apps** shows which installed apps can be [decrypted](decryption.md#which-apps-can-be-read), which need a test copy, and why the rest stay closed.

**Package** looks inside an installed app or an APK file, without running it. It lists trackers, permissions, the signer and parts that other apps can open.

**Quarantine** explains how to put an app into Android's Private space, which needs Android 15. Backchatter can't move apps there, and can't see inside.

## Lab

The Lab opens with your fingerprint for 15 minutes, or until the screen goes off.

| Tool | What it does |
|---|---|
| [Aux board](../board/index.md) | Runs the add-on board: Wi-Fi, Bluetooth, Zigbee, RFID cards, spectrum and USB test |
| USB-C | Shows what a stick, cable or adapter says it is, and warns when it could also type or carry your traffic |
| Shell | A command line without internet, root or a view of your files |

USB-C hasn't been tried with real devices. Android can accept a keyboard the moment you plug it in, so keep unknown sticks away from a phone you need.

## Always on

Cell towers, Honeypot and Planted files can keep watching while you use other apps. Turn them on in **Settings**, under **Always on**. You get a warning when they find something.

## Sweeps

A sweep runs several tools in a row for one situation: a new room, before joining a Wi-Fi, after someone had your phone, or a travel day.

## Findings

Anything that needs your attention waits under **Findings** until you settle it.

- **Accept** keeps it quiet, even when a tool finds it again.
- **Mark as fixed** closes it. If it comes back, it opens again.

**History** lists every run of the last 3 months.
