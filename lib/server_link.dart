import 'dart:async';

import 'package:flutter/services.dart';

import 'captures.dart';
import 'phone.dart';
import 'ui.dart';
import 'words.dart';

const _kinds = <String, (IconData, String, String)>{
  'apps': (LucideIcons.layoutGrid, 'App records', 'Version, signing key, permissions, servers and changes of every app'),
  'net': (LucideIcons.arrowLeftRight, 'Network logs', 'Which app called which server, when, and how much'),
  'raw': (LucideIcons.lockOpen, 'Decrypted traffic', 'Holds what you typed and read. Off unless you need it.'),
  'caps': (LucideIcons.circleDot, 'Captures', 'Steps, marks, gaps, and which app was open'),
  'cell': (LucideIcons.radioTower, 'Cell towers', 'Tower, band, strength and place, once every 10 minutes'),
  'sat': (LucideIcons.satellite, 'Satellites', 'Which satellites were heard, how well, and where you were'),
  'wifi': (LucideIcons.wifi, 'Wi-Fi networks', 'Name, channel, security and place'),
  'nfc': (LucideIcons.nfc, 'NFC tags', 'Tags you read, and tags you made'),
  'ble': (LucideIcons.bluetooth, 'Bluetooth devices', 'Devices noticed near you. Sent when your server takes them, and kept there one day.'),
  'board': (LucideIcons.circuitBoard, 'Board jobs', 'What the aux board was asked to do, and what came back'),
  'radio': (LucideIcons.audioWaveform, 'Radio recordings', 'The files the aux board recorded, as Wireshark reads them'),
  'packets': (LucideIcons.package, 'Capture packet files', 'The whole capture saved as one file your server can read, as it is. Live packets already go on their own.'),
  'runs': (LucideIcons.listChecks, 'Tool results', 'Every run, with what it found'),
  'alerts': (LucideIcons.bell, 'Warnings', 'With the app they’re about'),
};

/// Packet files are the one thing that leaves as it is, so that is said each time.
Future<bool> sendsPackets(BuildContext context, String title, String yes, String no) async => await sheet<bool>(context, title, (c) => [
  Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('Packet files go as they are and your server can read them. Nothing is taken out, so a password in a connection without encryption stays readable. They also hold the encrypted packets of bank, payment and health apps.', style: sans(14, c: c.t.dim))),
  Padding(padding: const EdgeInsets.fromLTRB(16, 18, 16, 4), child: Row(spacing: 8, children: [Btn(no, () => Navigator.pop(c, false), kind: Kind.outline, wide: true), Btn(yes, () => Navigator.pop(c, true), wide: true)])),
]) ?? false;

/// The first time whole packets ever stream, the owner is asked once, since the server turning it on is what went unseen.
/// Null when they closed the question, which is no answer.
Future<bool?> sendsStream(BuildContext context) => sheet<bool>(context, 'Send whole packets?', (c) => [
  Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('Every packet your phone sends and receives goes to your server in real time, on Wi-Fi and on mobile data. Anything not encrypted inside stays readable there, and the encrypted packets of bank, payment and health apps go as they are too. They’re kept on this phone only while the server can’t be reached. You can stop this any time.', style: sans(14, c: c.t.dim))),
  Padding(padding: const EdgeInsets.fromLTRB(16, 18, 16, 4), child: Row(spacing: 8, children: [Btn('Keep off', () => Navigator.pop(c, false), kind: Kind.outline, wide: true), Btn('Send them', () => Navigator.pop(c, true), wide: true)])),
]);

/// Asks about whole packets and keeps a yes or a no. Closing the question changes nothing, so it waits on Home and here.
Future<Map?> askStream(BuildContext context) async {
  final ok = await sendsStream(context);
  if (ok == null || !context.mounted) return null;
  final r = await _ask<Map>(context, ok ? 'link.streamOk' : 'link.option', ok ? null : {'key': 'stream', 'on': false});
  await Phone.it.asks();
  return r;
}

/// A time in the middle of a sentence.
/// Packets go out within seconds, so a few always wait. Only older ones mean that the server doesn’t have everything yet.
bool packetsBehind(int oldest, int now) => oldest > 0 && now - oldest > 30000;

String _at(int ms) => day(ms) == 'Today' ? 'at ${hm(ms)}' : when(ms).replaceFirst('Yesterday', 'yesterday');

/// Asks the phone side about the server. Problems it can name are shown, and give null.
Future<T?> _ask<T>(BuildContext context, String what, [Object? args]) async {
  try { return await Phone.ask<T>(what, args); }
  on PlatformException catch (e) { if (context.mounted) context.say(e.code == 'cant' ? e.message! : 'It didn’t work: ${e.message ?? 'no reason given'}'); return null; }
}

class ServerLinkPage extends StatefulWidget {
  const ServerLinkPage({super.key});
  @override
  State<ServerLinkPage> createState() => _ServerLinkPageState();
}

class _ServerLinkPageState extends State<ServerLinkPage> {
  Rec? s;
  bool setup = false, busy = false, askedStream = false;
  int tab = 0, beats = 0;
  List<Rec> waiting = const [];
  List<Rec>? sent;
  String? quiet;
  Timer? _beat;
  final paste = TextEditingController();

  int get stage => s?['stage'] as int? ?? 0;
  bool get on => stage == 3 && s?['started'] == true;

  @override
  void initState() {
    super.initState();
    Phone.it.about('link').addListener(load);
    load().then((_) => signIns());
    _beat = Timer.periodic(const Duration(seconds: 5), (_) { beats++; if (stage == 2) confirm(); if (on && ModalRoute.of(context)?.isCurrent == true) signIns(); });
  }

  @override
  void dispose() { _beat?.cancel(); Phone.it.about('link').removeListener(load); paste.dispose(); super.dispose(); }

  Future<void> load() async { final r = await Phone.row('link.state'); if (mounted) { setState(() => s = r); maybeAskStream(); } }

  /// Asks on each visit until the owner says yes or no. In between, a note at the top of the page says that it waits.
  void maybeAskStream() {
    if (askedStream || !on || s?['streamAsk'] != true || ModalRoute.of(context)?.isCurrent != true) return;
    askedStream = true;
    confirmStream();
  }

  Future<void> confirmStream() async => _take(await askStream(context));

  /// The stop switch. Turning it on for the first time asks once; after that it just sends or stops.
  Future<void> stream(bool v) async {
    if (v && s?['streamOk'] != true) return confirmStream();
    _take(await _ask<Map>(context, 'link.option', {'key': 'stream', 'on': v}));
  }
  void _take(Map? r) { if (r != null && mounted) setState(() => s = Rec.from(r)); }

  /// Whether the digits were confirmed on the server. Asked quietly, since no answer yet is normal.
  Future<void> confirm() async { try { _take(await Phone.ask<Map>('link.check')); quiet = null; } on PlatformException catch (e) { if (mounted) setState(() => quiet = e.message); } }
  Future<void> signIns() async {
    if (!on) return;
    try { final l = await Phone.rows('link.approvals'); if (mounted) setState(() => waiting = l); } on PlatformException { /* The status already says when the server can't be reached. */ }
  }

  Future<void> pair(String code) async {
    if (code.trim().isEmpty) return;
    setState(() => busy = true);
    final r = await _ask<Map>(context, 'link.pair', code);
    if (mounted) setState(() => busy = false);
    if (r != null) paste.clear();
    _take(r);
  }

  Future<void> scan() async { final code = await _ask<String>(context, 'link.scan'); if (code != null && mounted) await pair(code); }
  Future<void> option(String key, bool on) async => _take(await _ask<Map>(context, 'link.option', {'key': key, 'on': on}));

  /// How much of the captured packets to keep here while the server is off.
  Future<void> packetSize(int cur) async {
    final opts = [64 << 20, 256 << 20, 1 << 30, 4 << 30];
    final pick = await sheet<int>(context, 'Keep up to how much?', (c) => [
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('While your server can’t be reached, captured packets wait here. Past this the oldest go first.', style: sans(14, c: c.t.dim))),
      const SizedBox(height: 6),
      for (final v in opts) Line(title: size(v), onTap: () => Navigator.pop(c, v), end: v == cur ? Icon(LucideIcons.check, size: 18, color: c.t.ok) : null),
    ]);
    if (pick != null && mounted) _take(await _ask<Map>(context, 'link.packetLimit', pick));
  }
  Future<void> kind(String k, bool on) async {
    if (k == 'raw' && on && !await sheet<bool>(context, 'Send decrypted traffic?', (c) => [
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('It holds what you read and typed in apps, in full. Passwords and session tokens are removed first. It’s locked to your passkey, so the server itself can’t read it.', style: sans(14, c: c.t.dim))),
      Padding(padding: const EdgeInsets.fromLTRB(16, 18, 16, 4), child: Row(spacing: 8, children: [Btn('Keep off', () => Navigator.pop(c, false), kind: Kind.outline, wide: true), Btn('Send it', () => Navigator.pop(c, true), wide: true)])),
    ]).then((v) => v ?? false)) { return; }
    if (!mounted) return;
    if (k == 'packets' && on && !await sendsPackets(context, 'Send packet files?', 'Send them', 'Keep off')) return;
    if (mounted) _take(await _ask<Map>(context, 'link.kind', {'kind': k, 'on': on}));
  }

  Future<void> off() async {
    final done = on || stage == 4;
    if (!await sure(context, done ? 'Disconnect your server?' : 'Stop pairing?', done ? 'The keys and everything that still waits are deleted here. What the server has stays there. Remove this phone in the server’s device list too.' : 'The keys made for this server are deleted. Nothing was sent.', done ? 'Disconnect' : 'Stop')) return;
    if (!mounted) return;
    await _ask<Object>(context, 'link.off');
    if (mounted) setState(() { tab = 0; setup = false; sent = null; waiting = const []; });
    await load();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    if (s == null) return const Page(title: 'Your server', children: []);
    if (stage == 4) {
      return Page(title: 'Your server', bottom: [Btn('Disconnect', off, kind: Kind.stop, wide: true)], children: [
        Empty(LucideIcons.serverOff, 'Your server removed this phone', 'Nothing is sent any more. Disconnect here, then pair again to go on.'),
      ]);
    }
    if (!on) return stage == 0 && !setup ? _intro(t) : _steps(t);
    return Page(
      title: 'Your server', refresh: () async { await load(); await signIns(); },
      tabs: Tabs(const [('Status', null), ('What it gets', null), ('On the server', null)], tab, (i) { setState(() => tab = i); if (i == 2) results(); }),
      bottom: tab == 0 ? [Btn(s!['busy'] == true ? 'Sending' : 'Send now', () async => _take(await _ask<Map>(context, 'link.now')), icon: LucideIcons.upload, busy: s!['busy'] == true, wide: true)] : null,
      children: [for (final w in waiting) _SignIn(w, signIns), ...switch (tab) { 0 => _status(t), 1 => _gets(t), _ => _there(t) }],
    );
  }

  // ---- before pairing ----

  Widget _intro(Tones t) => Page(
    title: 'Your server', bottom: [Btn('Set up a server', () => setState(() => setup = true), icon: LucideIcons.server, wide: true)],
    children: [
      Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 12), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Everything is on this phone', style: sans(19, w: 700, c: t.ink)), const SizedBox(height: 4),
        Text('Backchatter works fully without a server. With one, data that clears here stays there.', style: sans(14, c: t.dim)),
      ])),
      _compare(t, '', 'This phone', 'With a server', head: true),
      _compare(t, 'Network logs', '7 days', 'For good'),
      _compare(t, 'Towers, Wi-Fi, satellites, tool results', '3 months', 'For good'),
      _compare(t, 'App records', 'For good', 'For good, and safe if the phone is lost'),
      const Head('What you need'),
      const Line(icon: LucideIcons.server, title: 'A computer that stays on', sub: 'At home, or anywhere through a Cloudflare tunnel', lines: 2),
      const Line(icon: LucideIcons.container, title: 'The Backchatter server', sub: 'It shows a code for this phone under Devices', lines: 2),
      const Line(icon: LucideIcons.lock, title: 'Encrypted before it leaves', sub: 'Only your server can open it, nobody in between', lines: 2, rule: false),
    ],
  );

  Widget _compare(Tones t, String a, String b, String c, {bool head = false}) => Container(
    decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.line, width: .8))), padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, spacing: 10, children: [
      Expanded(flex: 4, child: Text(a, style: sans(13.5, c: t.ink))), Expanded(flex: 3, child: Text(b, style: sans(head ? 12.5 : 13.5, c: t.dim))),
      Expanded(flex: 4, child: Text(c, style: sans(head ? 12.5 : 13.5, w: head ? 400 : 600, c: head ? t.dim : t.ink))),
    ]),
  );

  Widget _steps(Tones t) {
    final at = switch (stage) { 1 || 2 => 2, 3 => 3, _ => 1 }, host = s!['host'] as String? ?? '', d = s!['digits'] as String? ?? '';
    return Page(
      title: 'Your server',
      bottom: [
        if (at == 3) Btn('Send the first copy', busy ? null : () async { setState(() => busy = true); final r = await _ask<Map>(context, 'link.start'); if (mounted) setState(() => busy = false); _take(r); }, icon: LucideIcons.upload, busy: busy, wide: true)
        else Btn('Back', () => at == 1 ? setState(() => setup = false) : off(), kind: Kind.outline, wide: true),
      ],
      children: [
        const SizedBox(height: 10),
        _Step(1, at, 'Find it', note: host, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('On your server, open Devices and add a phone. Scan the code it shows. It works for 5 minutes.', style: sans(14, c: t.dim)), const SizedBox(height: 12),
          Btn('Scan the code', busy ? null : scan, icon: LucideIcons.scanQrCode, busy: busy), const SizedBox(height: 18),
          Text('Or choose “Type it in instead” there, and paste the address, code and key here', style: sans(13, c: t.dim)), const SizedBox(height: 6),
          Row(spacing: 8, children: [Expanded(child: Field(controller: paste, hint: 'https://', data: true, lines: 4)), Btn('Pair', busy ? null : () => pair(paste.text), kind: Kind.outline)]),
        ])),
        _Step(2, at, 'Compare six digits', note: 'They matched on both', child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(stage == 1 ? '$host now shows six digits. Are they the same?' : 'Now confirm them on the server too. This page goes on by itself.', style: sans(14, c: t.dim)), const SizedBox(height: 10),
          Semantics(
            label: 'Six digits: ${d.split('').join(' ')}', excludeSemantics: true,
            child: Container(
              width: double.infinity, alignment: Alignment.center, padding: const EdgeInsets.symmetric(vertical: 14), decoration: BoxDecoration(border: Border.all(color: t.p3), borderRadius: BorderRadius.circular(8)),
              child: FittedBox(child: Text(d.length == 6 ? '${d.substring(0, 3)} ${d.substring(3)}' : d, style: mono(34, w: 600, c: t.ink))),
            ),
          ),
          const SizedBox(height: 12),
          if (stage == 1) Wrap(spacing: 8, runSpacing: 8, children: [
            Btn('They’re the same', () async => _take(await _ask<Map>(context, 'link.same'))),
            Btn('They’re different', () async { await _ask<Object>(context, 'link.off'); if (mounted) context.say('Stopped. Nothing was sent.'); await load(); }, kind: Kind.stop),
          ]) else Row(children: [SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: t.dim)), const SizedBox(width: 10), Expanded(child: Text(quiet ?? 'Waiting for the server', style: sans(13.5, c: quiet == null ? t.dim : t.wait)))]),
        ])),
        _Step(3, at, 'Choose what it gets', child: Text('You can change this at any time.', style: sans(14, c: t.dim))),
        if (at == 3) ..._gets(t) else const _Step(4, 0, 'Send the first copy', last: true),
      ],
    );
  }

  // ---- connected ----

  List<Widget> _gets(Tones t) {
    final on = Map<String, dynamic>.from(s!['kinds'] as Map), o = Map<String, dynamic>.from(s!['options'] as Map), n = Map<String, dynamic>.from(s!['waiting'] as Map);
    final takes = (s!['takes'] as List?)?.cast<String>() ?? const [];
    return [
      for (final e in _kinds.entries) Line(icon: e.value.$1, title: e.value.$2, sub: (n[e.key] ?? 0) > 0 ? '${many(n[e.key] as int, 'entry', 'entries')} waiting' : e.value.$3, lines: 2, end: Toggle(on[e.key] == true, (v) => kind(e.key, v), name: e.value.$2)),
      const Head('Changed before it leaves'),
      Line(icon: LucideIcons.atSign, title: 'Email addresses and phone numbers', sub: 'In decrypted traffic, replaced with a label, so you can still count them', lines: 2, end: Toggle(o['mask'] == true, (v) => option('mask', v), name: 'Replace email addresses and phone numbers')),
      Line(icon: LucideIcons.mapPin, title: 'Exact places', sub: o['round'] == true ? 'Rounded to about 1 km' : 'Sent as they are. Turn on to round them to about 1 km.', lines: 2, end: Toggle(o['round'] == true, (v) => option('round', v), name: 'Round places')),
      const Head('Never sent'),
      Line(icon: LucideIcons.keyRound, title: 'Passwords and session tokens', sub: takes.contains('packets') ? 'Except inside the whole packets, which your server gets as they are, so anything unencrypted stays readable' : null, lines: 3),
      const Line(icon: LucideIcons.landmark, title: 'Contents of bank, payment and health apps', sub: 'Only the fact that they connected. Their packets go encrypted, never the contents.', lines: 2, rule: false),
    ];
  }

  List<Widget> _status(Tones t) {
    final r = s!, o = Map<String, dynamic>.from(r['options'] as Map), n = (r['waiting'] as Map).values.fold<int>(0, (a, b) => a + (b as int)), now = DateTime.now().millisecondsSinceEpoch;
    final trouble = r['trouble'] as String?, idle = r['idle'] as String?, last = r['last'] as int, next = r['next'] as int, refused = r['refused'] as int, dropped = r['dropped'] as int, live = r['line'] as String, days = (r['days'] as List).cast<int>();
    final mobile = (r['mobile'] as List).cast<int>(), packetBytes = r['packetBytes'] as int, packetLimit = r['packetLimit'] as int, takes = (r['takes'] as List).cast<String>();
    final streams = o['stream'] == true && r['streamOk'] == true, asks = r['streamAsk'] == true, packetSent = r['packetSent'] as int, packetSentMobile = r['packetSentMobile'] as int;
    final (title, color, sub) = trouble != null && live != 'on' ? ('Can’t send right now', t.stop, trouble)
        : live == 'on' ? ('Live', t.read, 'Your server gets new entries as they happen')
        : n == 0 && streams && packetsBehind(r['packetOldest'] as int? ?? 0, now) ? ('Whole packets still to send', t.wait, '${size(packetBytes)} waits on this phone and goes out by itself')
        : n == 0 ? ('Up to date', t.ok, last == 0 ? 'Nothing to send yet' : 'Last sent ${_at(last)}')
        : idle == 'wifi' ? ('Waiting for Wi-Fi', t.wait, 'You chose to send only on Wi-Fi')
        : idle == 'charging' ? ('Waiting for the charger', t.wait, 'You chose to send only while charging')
        : idle == 'lab' ? ('Your server turns recordings away', t.wait, fromOutside(r['home'] == true))
        : idle == 'offline' ? ('Waiting for a connection', t.wait, 'This phone is offline')
        : r['busy'] == true ? ('Sending', t.ink, 'You can leave this page') : ('${many(n, 'entry', 'entries')} waiting', t.ink, last == 0 ? 'Goes out by itself' : 'Last sent ${_at(last)}');
    return [
      if (asks) Note('Your server is ready for whole packets. None are sent until you answer.', state: 'wait', action: 'Answer now', onAction: confirmStream),
      Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 10), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Semantics(liveRegion: true, child: Text(title, style: sans(19, w: 700, c: color))), const SizedBox(height: 2),
        Text(sub, style: sans(13.5, c: t.dim)),
        if (n > 0 && !title.contains('waiting')) Padding(padding: const EdgeInsets.only(top: 2), child: Text('${many(n, 'entry waits', 'entries wait')} on this phone${trouble != null && next > now ? '. Next try ${_at(next)}' : ''}', style: sans(13.5, c: t.dim))),
      ])),
      if (refused > 0) _door(t, LucideIcons.circleQuestionMark, t.wait, '${many(refused, 'entry was', 'entries were')} refused', 'See why, or send them again', () => context.go(const _Refused()).then((_) => load())),
      _door(t, LucideIcons.radio, live == 'on' ? t.read : t.dim, 'Live forwarding', o['live'] != true ? 'Off. Sends what happens during a capture at once.' : live == 'on' ? 'Traffic goes there as it happens' : live == 'trying' ? 'Connecting' : 'Starts with the next capture', () => context.go(const LiveLinkPage()).then((_) => load())),
      if (dropped > 0) Note('${many(dropped, 'entry', 'entries')} cleared on this phone before the server had them.'),
      if (days.any((d) => d > 0)) ...[
        Head('Sent per day', note: 'Today, ${size(days.last)}'),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Semantics(label: 'Today ${size(days.last)}, most in a day ${size(days.reduce((a, b) => a > b ? a : b))}', child: SizedBox(height: 84, width: double.infinity, child: CustomPaint(painter: _Bars(days, t, 4))))),
        Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 0), child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text(day(now - 13 * 86400000), style: sans(12.5, c: t.dim)), Text('Today', style: sans(12.5, c: t.dim))])),
        if (mobile.any((d) => d > 0)) Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: Text('Of today, ${size(mobile.last)} on mobile data. Live forwarding sends a second copy, so it about doubles the data used.', style: sans(13, c: t.dim))),
      ],
      if (takes.contains('packets') || packetBytes > 0 || packetSent > 0) ...[
        const Head('Network packets'),
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('Every packet of your phone’s traffic goes to your server in real time, on Wi-Fi and on mobile data, encrypted or not, so anything unencrypted inside stays readable there. They’re kept on this phone only while the server can’t be reached. The switch below stops it.', style: sans(13, c: t.dim))),
        Line(icon: LucideIcons.package, title: 'Send whole packets', sub: streams ? 'On. Goes to your server as it happens.' : asks ? 'Waiting for your go-ahead' : 'Off. Nothing is sent or kept.', lines: 2, end: Toggle(streams, stream, name: 'Send whole packets')),
        if (packetSent > 0) Line(icon: LucideIcons.upload, title: 'Sent to your server', sub: packetSentMobile > 0 ? '${size(packetSent)}, of it ${size(packetSentMobile)} on mobile data' : size(packetSent), lines: 2),
        Line(icon: LucideIcons.hardDrive, title: 'Kept here while the server is off', sub: packetBytes > 0 ? '${size(packetBytes)} waiting, up to ${size(packetLimit)}' : 'Up to ${size(packetLimit)}, then the oldest go first', lines: 2, onTap: () => packetSize(packetLimit)),
      ],
      const Head('When to send'),
      Line(icon: LucideIcons.wifi, title: 'Only on Wi-Fi', sub: o['wifi'] == true ? null : 'Also uses mobile data', end: Toggle(o['wifi'] == true, (v) => option('wifi', v), name: 'Only on Wi-Fi')),
      Line(icon: LucideIcons.batteryCharging, title: 'Only while charging', end: Toggle(o['charging'] == true, (v) => option('charging', v), name: 'Only while charging')),
      Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 0), child: Text('It sends about every minute while Backchatter watches connections, and about every 15 minutes otherwise. Network logs clear here after 7 days, sent or not.', style: sans(13, c: t.dim))),
      const Head('Server'),
      Facts([('Address', r['host'] as String?), ('Encryption', 'To your server’s own key, before it leaves'), ('Certificate', r['lab'] == true ? 'Your own authority, which you added to this phone' : 'A public one, checked by Android')]),
      Line(title: 'Disconnect', sub: 'The copy there stays', onTap: off),
    ];
  }

  Widget _door(Tones t, IconData i, Color c, String title, String sub, VoidCallback tap) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
    child: Box(onTap: tap, child: Row(children: [
      Icon(i, size: 20, color: c), const SizedBox(width: 12),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: sans(14.5, w: 600, c: t.ink)), Text(sub, style: sans(12.5, c: t.dim))])),
      Icon(LucideIcons.chevronRight, size: 17, color: t.faint),
    ])),
  );

  Future<void> results() async { final l = await _ask<List>(context, 'link.captures'); if (mounted) setState(() => sent = [for (final r in l ?? sent ?? const []) Rec.from(r as Map)]); }

  List<Widget> _there(Tones t) => [
    const Head('Your captures there', top: 8),
    if (sent == null) Padding(padding: const EdgeInsets.all(24), child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: t.dim))))
    else if (sent!.isEmpty) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('Captures appear here once the server has them, with what its analysis found.', style: sans(14, c: t.dim)))
    else for (final c in sent!) Builder(builder: (context) {
      final n = c['findings'] as int;
      final (w, k) = switch (c['state']) {
        'analysing' => ('Being analysed', t.read), 'waiting_for_you' => ('The analysis waits for your answer on the server', t.wait), 'failed' => ('The analysis failed', t.stop), 'stopped' => ('The analysis was stopped', t.dim),
        'finished' => (n == 0 ? 'Analysed, nothing found' : 'Analysed, ${many(n, 'finding')}', t.ok), _ => ('Stored, not analysed', t.dim),
      };
      return Line(title: c['name'] as String? ?? 'Capture', sub: '${when(c['start'] as int)}. $w', subColor: k, lines: 2);
    }),
    const Head('NFC tags'),
    Line(icon: LucideIcons.download, title: 'Get tags made on the server', sub: 'They join the tags in the NFC tool', onTap: () async { final n = await _ask<int>(context, 'link.tags'); if (n != null && mounted) context.say(n == 0 ? 'No new tags' : 'Got ${many(n, 'tag')}'); }),
    const Head('Sign-ins'),
    Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('When a new browser signs in to your server, it shows a number. Keep this page open and pick that number here. It asks within 5 seconds.', style: sans(14, c: t.dim))),
  ];
}

/// One numbered step with the line that leads to the next.
class _Step extends StatelessWidget {
  const _Step(this.n, this.at, this.title, {this.note, this.child, this.last = false});
  final int n, at;
  final String title;
  final String? note;
  final Widget? child;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final t = context.t, done = n < at, now = n == at;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Column(children: [
          Container(
            width: 26, height: 26, alignment: Alignment.center,
            decoration: BoxDecoration(shape: BoxShape.circle, color: now ? t.ink : null, border: now ? null : Border.all(color: done ? t.ok : t.faint, width: 1.4)),
            child: done ? Icon(LucideIcons.check, size: 15, color: t.ok, semanticLabel: 'Done') : Text('$n', textScaler: TextScaler.noScaling, style: mono(14, c: now ? t.bg : t.dim)),
          ),
          if (!last) Expanded(child: Container(width: 1.4, color: done ? t.ok : t.line)),
        ]),
        const SizedBox(width: 14),
        Expanded(child: Padding(padding: const EdgeInsets.only(top: 2, bottom: 20), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: sans(15.5, w: 600, c: now || done ? t.ink : t.dim)),
          if (done && note != null) Text(note!, style: sans(13.5, c: t.dim)),
          if (now && child != null) Padding(padding: const EdgeInsets.only(top: 4), child: child),
        ]))),
      ])),
    );
  }
}

/// A new browser wants in. One try, with the number on its screen.
class _SignIn extends StatefulWidget {
  const _SignIn(this.r, this.done);
  final Rec r;
  final VoidCallback done;
  @override
  State<_SignIn> createState() => _SignInState();
}

class _SignInState extends State<_SignIn> {
  bool busy = false;

  Future<void> answer(int? n) async {
    setState(() => busy = true);
    final r = await _ask<String>(context, 'link.approve', {'id': widget.r['id'], 'number': n});
    if (!mounted) return;
    setState(() => busy = false);
    if (r != null) context.say(r == 'approved' ? 'Signed in' : n == null ? 'Refused' : 'That was another number, so the sign-in was refused');
    widget.done();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t, r = widget.r;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
      child: Container(
        decoration: BoxDecoration(border: Border.all(color: t.wait, width: 1.4), borderRadius: BorderRadius.circular(8)), padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [Icon(LucideIcons.logIn, size: 18, color: t.wait), const SizedBox(width: 8), Expanded(child: Text('Is this you signing in?', style: sans(15, w: 600, c: t.ink)))]), const SizedBox(height: 4),
          Text('${r['browser']}, from ${r['address']}, ${r['route'] == 'lab' ? 'on your home network' : 'through the tunnel'}. Pick the number it shows.', style: sans(13.5, c: t.dim)), const SizedBox(height: 12),
          Row(spacing: 8, children: [for (final n in (r['numbers'] as List).cast<int>()) Btn('$n', busy ? null : () => answer(n), kind: Kind.outline, wide: true)]), const SizedBox(height: 8),
          Row(children: [Btn('Not me', busy ? null : () => answer(null), kind: Kind.stop, wide: true)]),
        ]),
      ),
    );
  }
}

class _Refused extends StatefulWidget {
  const _Refused();
  @override
  State<_Refused> createState() => _RefusedState();
}

class _RefusedState extends State<_Refused> {
  List<Rec>? l;
  @override
  void initState() { super.initState(); Phone.rows('link.refused').then((r) { if (mounted) setState(() => l = r); }); }

  @override
  Widget build(BuildContext context) => Page(
    title: 'Refused by your server',
    bottom: l?.isNotEmpty == true ? [Btn('Send them again', () async { await _ask<Object>(context, 'link.again'); if (context.mounted) Navigator.pop(context); }, icon: LucideIcons.upload, wide: true)] : null,
    children: [
      if (l != null && l!.isEmpty) const Empty(LucideIcons.check, 'Nothing was refused', 'When the server can’t take an entry, it’s listed here with the reason.'),
      for (final r in l ?? const <Rec>[]) Line(icon: _kinds[r['group']]?.$1, title: '${_kinds[r['group']]?.$2 ?? 'Entry'}, ${when(r['at'] as int)}', sub: '${r['why']}', lines: 2),
    ],
  );
}

/// The live copy while a capture runs.
class LiveLinkPage extends StatefulWidget {
  const LiveLinkPage({super.key});
  @override
  State<LiveLinkPage> createState() => _LiveLinkPageState();
}

class _LiveLinkPageState extends State<LiveLinkPage> with SingleTickerProviderStateMixin {
  Rec? s;
  Timer? _beat;
  int _last = 0;
  late final _move = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100), value: 1);

  @override
  void initState() { super.initState(); Phone.it.about('link').addListener(load); load(); _beat = Timer.periodic(const Duration(seconds: 2), (_) => load()); }
  @override
  void dispose() { _beat?.cancel(); Phone.it.about('link').removeListener(load); _move.dispose(); super.dispose(); }

  Future<void> load() async {
    final r = await Phone.row('link.state');
    if (!mounted || r == null) return;
    setState(() => s = r);
    final at = ((r['log'] as List).firstOrNull as Map?)?['at'] as int? ?? 0;
    // The marks cross once for each batch that was really sent.
    if (at > _last) { if (_last > 0 && !MediaQuery.disableAnimationsOf(context)) _move.forward(from: 0); _last = at; }
  }

  Future<void> turn(String key, bool on) async { final r = await _ask<Map>(context, 'link.option', {'key': key, 'on': on}); if (r != null && mounted) setState(() => s = Rec.from(r)); }

  @override
  Widget build(BuildContext context) {
    final t = context.t, r = s;
    if (r == null) return const Page(title: 'Live to your server', children: []);
    final o = r['options'] as Map, on = o['live'] == true, line = r['line'] as String, rec = r['recording'] == true, n = (r['waiting'] as Map).values.fold<int>(0, (a, b) => a + (b as int)), log = [for (final x in r['log'] as List) Rec.from(x as Map)], minute = (r['minute'] as List).cast<int>();
    final (title, color, sub) = !on ? ('Off', t.ink, 'Captures go to the server in batches, like the rest')
        : line == 'on' ? ('Live', t.read, n == 0 ? 'Nothing waits on this phone' : '${many(n, 'entry waits', 'entries wait')}, newest first')
        : line == 'trying' ? ('No connection, waiting here', t.wait, '${r['trouble'] ?? 'Trying again by itself'}')
        : rec ? ('Starting', t.ink, 'It connects within a few seconds') : ('Ready', t.ink, 'It starts by itself with the next capture');
    return Page(
      title: 'Live to your server',
      bottom: [Btn(on ? 'Turn off' : 'Turn on', () => turn('live', !on), icon: on ? LucideIcons.pause : LucideIcons.radio, kind: on ? Kind.outline : Kind.solid, wide: true)],
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 4), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Semantics(liveRegion: true, child: Text(title, style: sans(19, w: 700, c: color))), const SizedBox(height: 2), Text(sub, style: sans(13.5, c: t.dim))])),
        ExcludeSemantics(child: SizedBox(height: 150, width: double.infinity, child: AnimatedBuilder(animation: _move, builder: (_, _) => CustomPaint(painter: _Way(t, on, line, log.isEmpty ? const {} : log.first['kinds'] as Map, _move.value))))),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Wrap(spacing: 14, children: [for (final (c, w) in [(t.ink, 'Connection'), (t.read, 'Contents'), (t.dim, 'Other')]) Row(mainAxisSize: MainAxisSize.min, children: [Container(width: 3, height: 11, color: c), const SizedBox(width: 6), Text(w, style: sans(12.5, c: t.dim))])])),
        Head('Last minute', note: size(minute.reduce((a, b) => a + b))),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Semantics(label: 'Sent in the last minute: ${size(minute.reduce((a, b) => a + b))}', child: SizedBox(height: 56, width: double.infinity, child: CustomPaint(painter: _Bars(minute, t, 1.4))))),
        const Head('Last batches'),
        if (log.isEmpty) Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('Each batch the server stored is listed here.', style: sans(13.5, c: t.dim))),
        for (final b in log) Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9), decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.line, width: .8))),
          child: Row(children: [SizedBox(width: 72, child: Text(hms(b['at'] as int), style: mono(13.5, c: t.dim))), Expanded(child: Text(many(b['n'] as int, 'record'), style: sans(14, c: t.ink))), Text(size(b['bytes'] as int), style: mono(13.5, c: t.dim)), const SizedBox(width: 12), Icon(LucideIcons.check, size: 15, color: t.ok), const SizedBox(width: 4), Text('Stored', style: sans(13, c: t.ok))]),
        ),
        const Head('When'),
        Line(icon: LucideIcons.circleDot, title: 'Only while a capture runs', sub: rec ? 'One is running now' : 'None is running', onTap: rec ? null : () => context.go(const NewCapturePage())),
        Line(icon: LucideIcons.signal, title: 'Also on mobile data', end: Toggle(o['wifi'] != true, (v) => turn('wifi', !v), name: 'Also on mobile data')),
        Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 0), child: Text('This sends a copy. Your apps still connect directly, and if the server is off they don’t notice. What can’t be sent waits here and follows later.', style: sans(13, c: t.dim))),
      ],
    );
  }
}

class _Bars extends CustomPainter {
  _Bars(this.v, this.t, this.gap);
  final List<int> v;
  final Tones t;
  final double gap;

  @override
  bool shouldRepaint(_Bars o) => true;

  @override
  void paint(Canvas c, Size z) {
    final w = z.width / v.length, most = v.reduce((a, b) => a > b ? a : b);
    for (final (i, x) in v.indexed) {
      final h = most == 0 || x == 0 ? 2.0 : 4 + x / most * (z.height - 4);
      c.drawRect(Rect.fromLTWH(i * w, z.height - h, w - gap, h), Paint()..color = x == 0 ? t.p3 : t.ink);
    }
  }
}

/// The phone, the way, and the server. A mark is an entry of the last batch.
class _Way extends CustomPainter {
  _Way(this.t, this.on, this.line, this.kinds, this.at);
  final Tones t;
  final bool on;
  final String line;
  final Map kinds;
  final double at;

  @override
  bool shouldRepaint(_Way o) => true;

  @override
  void paint(Canvas c, Size z) {
    final y = z.height / 2, p = Paint()..color = t.ink..style = PaintingStyle.stroke..strokeWidth = 1.8, a = 42.0, b = z.width - 50, open = on && line == 'on';
    c.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(a, y), width: 48, height: 84), const Radius.circular(9)), p);
    c.drawLine(Offset(a - 7, y + 35), Offset(a + 7, y + 35), Paint()..color = t.dim..strokeWidth = 1.6);
    for (var i = 0; i < 3; i++) {
      final r = Rect.fromLTWH(b - 34, y - 38 + i * 27, 68, 22);
      c.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(4)), p);
      c.drawCircle(Offset(r.left + 10, r.center.dy), 2.6, Paint()..color = open ? t.ok : t.faint);
      c.drawLine(Offset(r.left + 22, r.center.dy), Offset(r.right - 10, r.center.dy), Paint()..color = t.p3..strokeWidth = 2);
    }
    final l = a + 36, r = b - 46;
    if (!open) {
      for (var x = l; x < r; x += 10) { c.drawLine(Offset(x, y), Offset((x + 4).clamp(l, r), y), Paint()..color = t.faint..strokeWidth = 1.6); }
      final m = (l + r) / 2, i = !on ? LucideIcons.pause : line == 'trying' ? LucideIcons.cloudOff : LucideIcons.circleDot, q = TextPainter(text: TextSpan(text: String.fromCharCode(i.codePoint), style: TextStyle(fontFamily: i.fontFamily, package: i.fontPackage, fontSize: 22, color: line == 'trying' && on ? t.wait : t.dim, height: 1)), textDirection: TextDirection.ltr)..layout();
      c.drawCircle(Offset(m, y), 18, Paint()..color = t.bg);
      q.paint(c, Offset(m - q.width / 2, y - q.height / 2));
      return;
    }
    for (final o in const [-26.0, 26.0]) { c.drawLine(Offset(l, y + o), Offset(r, y + o), Paint()..color = t.line); }
    if (at >= 1) return;
    final marks = [for (final e in kinds.entries) for (var i = 0; i < (e.value as int).clamp(0, 8); i++) e.key == 'net' ? t.ink : e.key == 'raw' ? t.read : t.dim];
    for (final (i, k) in marks.take(18).indexed) {
      final f = (at * 1.5 - (i * 7 % 18) / 36).clamp(0.0, 1.0);
      if (f > 0 && f < 1) c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(l + (r - l - 12) * f, y - 21 + (i * 11 % 40), 12, 3.4), const Radius.circular(1.5)), Paint()..color = k);
    }
  }
}

/// Why recordings wait, and what to do. [home]: the server has told this phone its address at home.
String fromOutside(bool home) => 'This phone reaches it through its domain, and it’s set to take no recordings that way. On the server, open Cleaning and turn on “Accept recordings through the tunnel”. ${home ? 'Or open Backchatter on your home Wi-Fi.' : 'Home Wi-Fi alone won’t help, because the server hasn’t given its address there.'} Everything else is sent, and recordings are tried again every few minutes.';
