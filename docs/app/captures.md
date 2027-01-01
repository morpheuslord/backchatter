# First capture

A capture records everything that happens between start and stop: connections, the open app, and when the screen was off. It keeps running while you use other apps or lock the phone.

## Record one

1. On Home, tap **Record**.
2. Pick a starting point, or build your own list of steps.
3. Choose all apps or only some, and when it should stop by itself.
4. Tap **Start recording**, then use the phone.

| Starting point | What it does |
|---|---|
| Everything, until I stop | All apps, no steps |
| What apps do behind my back | Waits, then has you lock the phone |
| Test one app | Use it, wait, lock |
| Overnight | Phone locked for 8 hours |

To open the capture in Wireshark later, turn on **Packets** before you start. It keeps up to 64 MB of raw packets, encrypted ones included.

## Steer it from the notification

The notification shows the current step and a running clock.

- **Mark** puts a marker at this moment, for example right after you tap "log in".
- **Next** goes to the next step. If that step opens an app, the tap opens it.
- **Stop** ends the capture.

Waiting and locking end by themselves. A step where you use an app lasts until you tap **Next**, because Android doesn't let a background app open another one.

## Read the result

The app sorts out what deserves a look and shows the connections behind it:

- connections without encryption, which anyone on the network can read
- contact with known trackers
- contact while the screen was off, or while the app was closed

Some time may be missing. If Android stopped the app, or there was no network, the capture shows the gap and its reason. A gap never counts as silence.

Captures clear after 7 days.
