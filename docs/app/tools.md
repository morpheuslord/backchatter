# Tools

Each tile shows what its tool found last. Tap the play button to run it, or the tile to open it. For now you see the result in one line plus any findings; the detailed pages are still being built. Android asks for a permission the first time a tool needs one.

## Around you

| Tool | What it tells you | Time |
|---|---|---|
| Wi-Fi | Networks nearby, and any unprotected network that uses the name of a protected one | 10 s |
| Bluetooth | Devices nearby, and whether a tracking tag was near you in several places | 12 s |
| Cell towers | The tower you use, and signs that it isn't a normal one | 5 s |
| Satellites | What the phone hears, and signs of a faked position | 1 min, best outdoors |
| Sound beacons | Sounds above your hearing that shops and ads use to spot phones | 15 s |
| Magnets | Magnets and wiring behind a wall or under a table | Until you stop |

Wi-Fi, Bluetooth and tower checks get better with time, because they compare with what the phone saw before. A new tower alone is no cause for alarm. The app warns when a tower uses a test network number, or when three signs come together.

## Your networks and this phone

| Tool | What it tells you |
|---|---|
| Home network | Devices on your Wi-Fi, their open ports, and ports your router opens to the internet |
| Honeypot | Who scans your network. The phone pretends to be a router, a camera and a smart home hub |
| [Phone checkup](checkup.md) | 11 settings that decide how open the phone is |
| Device proof | Whether the phone's security chip confirms an untouched system |
| Calls and SIM | Whether your operator forwards your calls to another number |

The home network scan only knocks on ports. It never tries a password. Run it only on a network that is yours.

Calls and SIM sends four codes to your operator, such as `*#21#`. They ask for the current state and change nothing.

## Keep watching

Cell towers and Honeypot can stay on while you use other apps. Switch them on at the tile. A notification shows that they run, and you get a warning when they find something.

## Sweeps

A sweep runs several tools in a row for one situation.

| Sweep | Runs |
|---|---|
| New room | Wi-Fi, Bluetooth, sound beacons, cell towers |
| Before joining a Wi-Fi | Wi-Fi, cell towers |
| Someone had my phone | Phone checkup, device proof, calls and SIM |
| Travel day | Bluetooth, cell towers, satellites |

## Findings

Anything that needs your attention waits under **Findings** until you settle it.

- **Accept** keeps it quiet, even when a tool finds it again.
- **Mark as fixed** closes it. If it comes back, it opens again.

**History** lists every run.

## Still being built

Links and QR, Console, Notifications, Planted files, Package, Quarantine and the four Lab tools (NFC, aux board, USB-C and Shell) have a tile, but you can't use them yet. [Status](../status.md) has the current state.
