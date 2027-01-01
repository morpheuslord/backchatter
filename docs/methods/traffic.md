# Traffic methods

These see that a connection took place. They don't see its contents.

## Connection record

Android hands every packet of the phone to the app that holds the VPN slot. Backchatter reads the address and port, opens an ordinary connection to the same place, and passes the data along. It notes app, server, port, start, duration and bytes each way. Nothing is sent through another server.

Needs
:   The VPN slot, so no other VPN can run.

Limits
:   Backchatter's own traffic is left out.
:   After 4,000 open connections, the quietest one is closed.
:   If Android stops the app, the gap is shown with its reason.

Tested
:   <span class="is-ok">Phone</span>

## App attribution

For each new connection, Android is asked which user ID owns it. That ID leads to the installed app.

Needs
:   The VPN slot.

Limits
:   Apps that share one ID can't be told apart.
:   Android's own parts are all listed as "Android".
:   An app that downloads through Android's download service shows up under that service.

Tested
:   <span class="is-ok">Phone</span>

## Server names

Three sources, in this order of arrival:

1. An earlier DNS answer that gave this address.
2. The server name in the first TLS message, which is sent in the clear.
3. The `Host` line of a plain HTTP request.

Limits
:   An app that hides its DNS and encrypts the server name shows only an address.
:   HTTP/3 connections get a name only from DNS.

Tested
:   <span class="is-ok">Phone</span>, and code tests with damaged input

## Tracker matching

The host is compared with a built-in list of domains from advertising, analytics and tracking companies. `ads.example.com` matches an entry for `example.com`, but `notexample.com` doesn't.

Limits
:   A tracker that runs under the app maker's own domain isn't recognised.
:   The list comes from the companies' own integration guides, so small firms can be missing.

Tested
:   <span class="is-wait">Code tests</span>

## Background contact

Connection times are laid over the times an app was on the screen and the screen was on. What remains happened without you.

Needs
:   Usage access.

Limits
:   A short contact just after you leave an app is often the app finishing its work.
:   Without usage access, the app can't say what was in the background.

Tested
:   <span class="is-wait">Code tests</span>

## Packet file

A capture can keep the raw packets in PCAP format. Wireshark opens it.

Needs
:   **Packets** turned on before the capture starts.

Limits
:   64 MB. Recording packets stops there, so the file has no hidden holes.
:   Encrypted contents stay encrypted. A server can open [whole packets](server.md#key-log-import) if you have the keys.

Tested
:   <span class="is-wait">Code tests</span>

## Blocking rules

A connection that a rule forbids is refused when it opens, or cut as soon as its name is known. Use it to see what an app does without a certain server.

Needs
:   **Watch connections** on. **Only while open** also needs usage access.

Limits
:   Rules apply to an app, not to single servers, apart from **No trackers**.
:   An unconfirmed rule goes back after 5 minutes.
:   Android, the home screen, keyboard, phone, messages and money apps [can't be blocked](../app/apps.md#block-an-apps-connections).

Tested
:   <span class="is-wait">Written</span>
