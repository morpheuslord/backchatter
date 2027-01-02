# Radio methods

The phone listens to what Android reports about its surroundings. It sends nothing of its own beyond normal scans. Raw frames need the [add-on board](hardware.md#wi-fi-survey-and-capture).

## Wi-Fi scan

Lists networks with channel, strength and protection. It warns when an open network carries the name of a protected one nearby, or of one that was protected when you last saw it. That is how a copied hotspot looks.

Needs
:   Location permission, which Android asks for before it shows Wi-Fi names.

Limits
:   Android allows 4 scans in 2 minutes.
:   A copy that uses the same kind of protection isn't noticed.
:   Large places sometimes run an open and a protected network under one name.

Tested
:   <span class="is-wait">Written</span>

## Distance and place

Guesses from the signal strength how far away a Wi-Fi network or Bluetooth device is. Where an access point supports Wi-Fi RTT, the distance is measured. From one spot you get a ring around you. Walk around, and after three separate spots the map shows a probable place with a circle.

For the tower in use, the phone's timing advance gives the distance. Other towers get a guess from at least four places spread over 300 metres, or a position from BeaconDB if you turned that on. The map shows every tower heard in the last 3 months. One without a place is a dashed ring at its rough distance.

Needs
:   Location on and allowed.

Limits
:   Walls and bodies weaken a signal, so a guess can be far off.
:   From one spot the direction isn't known.
:   Something that moves can't be placed.

Tested
:   <span class="is-wait">Code tests</span>

## Bluetooth records

Reads what nearby devices announce about themselves, in the published formats of Find My, iBeacon, Eddystone, Tile, Samsung and Find Hub. Parts that are encrypted or unknown are marked as such.

Limits
:   Many devices change their address every few minutes and then count as new.
:   Kept for 1 day, on the phone and on your server.

Tested
:   <span class="is-wait">Code tests</span>

## Bluetooth tags

Recognises tracking tags by the service they announce: Apple Find My, Google Find Hub, Samsung SmartTag, Tile and Chipolo. A tag "follows" when it was near you in two places more than 300 metres apart, over more than 20 minutes.

Needs
:   Bluetooth and location permission, and a scan in both places.

Limits
:   Tags change their address. One that changes it between two places counts as two tags.
:   The distance is a guess from signal strength.
:   Sightings are kept for 1 day, on the phone and on your server.

Tested
:   <span class="is-wait">Written</span>

## Tower checks

Compares the tower in use with what is normal and with what the phone met here before.

| Sign | Why it counts |
|---|---|
| 2G | The phone can't check who it talks to |
| No neighbours | Real towers usually name some |
| Test network number, 001 or 999 | Belongs to lab equipment. This alone is enough for a warning |
| New tower, where at least 5 others are known | Something was added here |
| New area code in the same place | Fake towers often use one to make phones sign in again |

Three signs together give a warning.

Limits
:   Android shows what the modem reports. It doesn't show encryption or silent messages.
:   A temporary tower at an event looks much the same.

Tested
:   <span class="is-wait">Code tests, in part.</span> Never tried against a fake tower

## Satellite checks

Reads each satellite's strength and height above the horizon, and looks for a faked position:

- an app on the phone supplies the position
- all signals are equally strong, as if from one transmitter
- satellites below the horizon are heard
- satellite time and phone time are more than 30 seconds apart
- Wi-Fi and towers place you more than 5 km away

The warning comes when two signs hold for about 5 seconds. The first one in the list is enough by itself.

Limits
:   Needs a view of the sky.
:   A careful forgery with varied signal strengths passes some of these.

Tested
:   <span class="is-wait">Written.</span> Never tried against a forged signal
