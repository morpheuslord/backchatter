import 'dart:math';

import 'board.dart';
import 'console.dart';
import 'nfc.dart';
import 'phone.dart';
import 'previews.dart';
import 'shell.dart';
import 'tool_screens.dart';
import 'tools.dart';
import 'ui.dart';
import 'usb.dart';
import 'words.dart';

const lab = [
  Tool('nfc', LucideIcons.nfc, 'NFC', 'Reads, keeps and writes tags', mode: Mode.open, lab: true),
  Tool('aux', LucideIcons.circuitBoard, 'Aux board', 'ESP32-P4 Nano on USB-C', mode: Mode.open, lab: true),
  Tool('usb', LucideIcons.usb, 'USB-C', 'What a plugged-in device says it is', mode: Mode.open, lab: true),
  Tool('shell', LucideIcons.terminal, 'Shell', 'A command line inside this app', mode: Mode.open, lab: true),
];
String labWord(String id) => toolOf(id).tells;

/// Tools with a page of their own. The others open on [RunPage].
Widget? pageOf(Tool t) => switch (t.id) {
  'nfc' => const NfcPage(), 'aux' => const BoardPage(), 'usb' => const UsbPage(), 'shell' => const ShellPage(),
  'honey' => const HoneyPage(), 'files' => const FilesPage(), 'link' => const LinkPage(), 'notif' => const NoticesPage(),
  'inspect' => const InspectPage(), 'quarantine' => const QuarantinePage(), 'console' => const ConsolePage(),
  _ => null,
};

/// What a run found, under the headline. While it runs, [d] holds only what the tool has said so far.
List<Widget> bodyOf(BuildContext context, String id, Rec d) {
  final live = d['live'] == true;
  return switch (id) {
    'wifi' => live ? const [] : [WifiBody(d)],
    'ble' => bleBody(context, d, live),
    'cell' => live ? const [] : cellBody(context, d),
    'sat' => d['sats'] == null ? const [] : [SkyBody(d, live)],
    'sound' => soundBody(context, d, live),
    'magnet' => magnetBody(context, d, live),
    'home' => live ? const [] : homeBody(context, d),
    'posture' => live ? const [] : postureBody(context, d),
    'integrity' => live ? const [] : proofBody(context, d),
    'calls' => live ? const [] : callsBody(context, d),
    _ => const [],
  };
}

// ---------- shared pieces ----------

/// A drawing as wide as the page. [label] says the same to a screen reader.
class Fig extends StatelessWidget {
  const Fig(this.height, this.label, this.draw, {super.key, this.pad = const EdgeInsets.fromLTRB(16, 8, 16, 8)});
  final double height;
  final String label;
  final void Function(Canvas, Size, Tones) draw;
  final EdgeInsets pad;
  @override
  Widget build(BuildContext context) => Semantics(label: label, image: true, child: Padding(padding: pad, child: SizedBox(height: height, width: double.infinity, child: CustomPaint(painter: _Draw(draw, context.t)))));
}

class _Draw extends CustomPainter {
  _Draw(this.f, this.t);
  final void Function(Canvas, Size, Tones) f;
  final Tones t;
  @override
  void paint(Canvas c, Size s) => f(c, s, t);
  @override
  bool shouldRepaint(_Draw o) => true;
}

/// Small print under a figure or a list.
Widget say(BuildContext c, String s, {String? state, double top = 6}) => Padding(padding: EdgeInsets.fromLTRB(16, top, 16, 6), child: Text(s, style: sans(13.5, c: state == null ? c.t.dim : c.t.state(state))));
IconData mark(String s) => switch (s) { 'ok' => LucideIcons.check, 'stop' => LucideIcons.circleAlert, 'wait' => LucideIcons.circleAlert, 'leak' => LucideIcons.eye, _ => LucideIcons.circleQuestionMark };
Widget sign(BuildContext c, String state, String text) => Line(lead: Icon(mark(state), size: 19, color: c.t.state(state)), title: text, lines: 4);
Widget figure(BuildContext c, String s) => Text(s, style: mono(14, c: c.t.ink));

Widget _place(Future<List<Rec>> seen, String key) => FutureBuilder(future: seen, builder: (_, s) {
  final r = s.data?.where((r) => r['key'] == key).firstOrNull;
  return r == null ? const SizedBox() : Facts([('First seen', when(r['first'] as int)), ('Times seen', '${r['n']}')]);
});

// ---------- Wi-Fi ----------

class WifiBody extends StatefulWidget {
  const WifiBody(this.d, {super.key});
  final Rec d;
  @override
  State<WifiBody> createState() => _WifiBodyState();
}

class _WifiBodyState extends State<WifiBody> {
  bool? five;
  @override
  Widget build(BuildContext context) {
    final t = context.t, nets = recs(widget.d['nets']);
    int band(String b) => nets.where((n) => n['band'] == b).length;
    final two = band('2.4 GHz'), fives = band('5 GHz'), six = band('6 GHz'), on = five ?? (two == 0 && fives > 0);
    int rank(Rec n) => n['copy'] != null ? 0 : n['using'] == true ? 1 : 2;
    nets.sort((a, b) { final r = rank(a) - rank(b); return r != 0 ? r : (b['level'] as num).compareTo(a['level'] as num); });
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (two + fives > 0) ...[
        Chips({false: '2.4 GHz  $two', true: '5 GHz  $fives'}, on, (v) => setState(() => five = v)),
        Fig(210, '${on ? fives : two} networks by channel and strength', (c, s, t) => channels(c, Rect.fromLTRB(on ? 0 : s.width * .07, 0, s.width, s.height), nets, t, five: on)),
        say(context, 'Each hump is a network on its channel. Taller is stronger.${six > 0 ? ' $six more on 6 GHz ${six == 1 ? 'is' : 'are'} only in the list.' : ''}', top: 0),
      ],
      if (widget.d['old'] == true) const Note('Android refused a fresh scan, so this is the last one it made. It allows 4 scans in 2 minutes.'),
      const SizedBox(height: 4),
      for (final n in nets) Line(
        icon: n['copy'] != null ? LucideIcons.copy : _open(n) ? LucideIcons.lockOpen : LucideIcons.lock,
        title: _name(n), sub: n['copy'] as String? ?? '${n['using'] == true ? 'You’re on it. ' : ''}${_guard(n['security'] as String)}, channel ${n['channel']}',
        lines: n['copy'] == null ? 1 : 2, subColor: n['copy'] != null ? t.stop : _open(n) ? t.wait : null, end: strength(context, n['level'] as num), onTap: () => _show(n),
      ),
      if (nets.isEmpty) const Empty(LucideIcons.wifiOff, 'No networks heard', 'Nothing near sends Wi-Fi right now.'),
    ]);
  }

  static bool _open(Rec n) => n['security'] == 'Open' || n['security'] == 'WEP';
  static String _name(Rec n) => (n['ssid'] as String).isEmpty ? 'Hidden network' : n['ssid'] as String;
  static String _guard(String s) => switch (s) { 'Open' => 'No protection', 'WEP' => 'WEP, which is broken', 'Enterprise' => 'Work or school login', 'Enhanced open' => 'No password, but encrypted', _ => s };

  void _show(Rec n) {
    final seen = Phone.rows('seen', 'wifi');
    sheet(context, _name(n), (c) => [
      if (n['copy'] != null) Note('${n['copy']}. A copy can read and change what you send.', state: 'stop'),
      Facts([('Protection', _guard(n['security'] as String)), ('Strength', '${n['level']} dBm'), ('Channel', '${n['channel']}, ${n['band']}'), ('Address', n['bssid'] as String)]),
      _place(seen, n['bssid'] as String),
    ]);
  }
}

// ---------- Bluetooth ----------

List<Widget> bleBody(BuildContext context, Rec d, bool live) {
  final t = context.t, l = recs(d['devices']);
  if (d['devices'] == null) return const [];
  int rank(Rec r) => r['follows'] == true ? 0 : r['tag'] == true ? 1 : r['name'] != null ? 2 : r['kind'] != 'Unknown device' ? 3 : 4;
  l.sort((a, b) { final r = rank(a) - rank(b); return r != 0 ? r : (b['level'] as num).compareTo(a['level'] as num); });
  String name(Rec r) => (r['name'] as String?)?.trim().isNotEmpty == true ? r['name'] as String : r['kind'] as String;
  void show(Rec r) { final seen = Phone.rows('seen', 'ble'); sheet(context, name(r), (c) => [
    if (r['follows'] == true) const Note('It was near you in several places. Look in your bag, coat and car.', state: 'stop')
    else if (r['tag'] == true) const Note('A tag away from its owner. It may be lost, or someone’s near you. Backchatter warns when it turns up with you in two places.', state: 'wait'),
    Facts([('Kind', r['kind'] as String), ('Distance', 'About ${r['metres']} m'), ('Strength', '${r['level']} dBm'), ('Places', (r['places'] as int? ?? 0) > 0 ? '${r['places']}' : null), ('With you since', r['since'] == null ? null : when(r['since'] as int)), ('Address', r['key'] as String)]),
    _place(seen, r['key'] as String),
    say(c, 'Most devices change their address every few minutes, so that nobody can follow them.'),
  ]); }
  return [
    Fig(190, '${l.length} devices by distance', (c, s, t) => near(c, Offset.zero & s, l, t)),
    say(context, 'You are on the left. Distances are guessed from the signal, and walls make them look longer.', top: 0),
    if (!live && d['located'] == false) const Note('Turn on Location and allow it, so that Backchatter can notice a tag that goes where you go.'),
    for (final r in l) Line(
      lead: Icon(deviceIcon(r['kind'] as String), size: 20, color: r['follows'] == true ? t.stop : r['tag'] == true ? t.wait : t.ink), title: name(r),
      sub: r['follows'] == true ? 'With you in ${r['places']} places' : r['tag'] == true ? 'Away from its owner' : r['name'] == null ? 'Gives no name' : r['kind'] as String,
      subColor: r['follows'] == true ? t.stop : r['tag'] == true ? t.wait : null, end: figure(context, '${r['metres']} m'), onTap: live ? null : () => show(r),
    ),
    if (!live && l.isEmpty) const Empty(LucideIcons.bluetoothOff, 'Nothing near', 'No Bluetooth device answered in 12 seconds.'),
  ];
}

// ---------- towers ----------

List<Widget> cellBody(BuildContext context, Rec d) {
  final t = context.t, l = recs(d['towers'])..sort((a, b) { int r(Rec x) => x['odd'] == true ? 0 : x['own'] == true ? 1 : 2; final k = r(a) - r(b); return k != 0 ? k : (b['level'] as num).compareTo(a['level'] as num); });
  String name(Rec r) => r['cell'] == null ? '${r['gen']} tower' : '${r['gen']} ${r['cell']}';
  String level(Rec r) => (r['level'] as num) <= -140 ? 'Not given' : '${r['level']} dBm';
  void show(Rec r) { final seen = Phone.rows('seen', 'cell'); sheet(context, name(r), (c) => [
    for (final s in (r['signs'] as List? ?? const []).cast<String>()) sign(c, r['odd'] == true ? 'stop' : 'wait', s),
    Facts([('Operator', r['operator'] as String?), ('In use', r['own'] == true ? 'Yes' : 'No, only heard'), ('Strength', level(r)), ('Band', r['band'] == null ? null : '${r['gen'] == '5G' ? 'n' : 'B'}${r['band']}'), ('Area code', r['area'] == null ? null : '${r['area']}'), ('Cell number', r['cell'] == null ? 'Not given' : '${r['cell']}'), ('Network', r['mcc'] == null ? null : '${r['mcc']} ${r['mnc'] ?? ''}'), ('Radio channel', r['channel'] == null ? null : '${r['channel']}'), ('Radio code', r['code'] == null ? null : '${r['code']}')]),
    if (r['cell'] != null) _place(seen, '${r['mcc']}-${r['mnc']}-${r['area']}-${r['cell']}'),
    if (r['cell'] == null) say(c, 'Neighbours often don’t say who they are until the phone uses them.'),
  ]); }
  return [
    Fig(max(3, min(l.length, 5)) * 38, 'Towers by strength', (c, s, t) => towers(c, Offset.zero & s, l, t)),
    say(context, 'The filled bar is the tower in use. Longer is stronger.', top: 0),
    for (final r in l) Line(
      lead: Icon(LucideIcons.radioTower, size: 20, color: r['odd'] == true ? t.stop : t.ink), title: name(r),
      sub: r['odd'] == true ? 'Looks odd: ${(r['signs'] as List).first}' : [r['own'] == true ? 'In use' : 'Heard', if (r['operator'] != null && '${r['operator']}'.isNotEmpty) '${r['operator']}', if (r['band'] != null) 'band ${r['gen'] == '5G' ? 'n' : 'B'}${r['band']}'].join(', '),
      subColor: r['odd'] == true ? t.stop : null, lines: r['odd'] == true ? 2 : 1, end: figure(context, (r['level'] as num) <= -140 ? '' : '${r['level']} dBm'), onTap: () => show(r),
    ),
    const Note('Towers aren’t compared with a public map. Backchatter goes by how a tower behaves, and by the ones you’ve met here before.'),
  ];
}

// ---------- satellites ----------

class SkyBody extends StatefulWidget {
  const SkyBody(this.d, this.live, {super.key});
  final Rec d;
  final bool live;
  @override
  State<SkyBody> createState() => _SkyBodyState();
}

class _SkyBodyState extends State<SkyBody> {
  String sys = 'all';
  @override
  Widget build(BuildContext context) {
    final d = widget.d, all = recs(d['sats']).where((s) => (s['db'] as num) > 0).toList(), names = {for (final s in all) s['sys'] as String};
    final l = all.where((s) => sys == 'all' || s['sys'] == sys).toList()..sort((a, b) => (b['db'] as num).compareTo(a['db'] as num));
    final top = l.take(12).toList(), signs = [...?(d['signs'] as List?)?.cast<String>()], acc = d['accuracy'] as num?;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Fig(320, '${l.length} satellites in the sky above you', (c, s, t) => sky(c, s.center(Offset.zero), min(s.width, s.height) / 2 - 22, l, t, names: true)),
      Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 4), child: Wrap(spacing: 14, runSpacing: 4, alignment: WrapAlignment.center, children: [
        for (final (n, s) in const [('GPS', 'GPS'), ('Galileo', 'Galileo'), ('GLONASS', 'GLONASS'), ('BeiDou', 'BeiDou')]) if (names.contains(s)) Row(mainAxisSize: MainAxisSize.min, spacing: 5, children: [
          SizedBox(width: 14, height: 14, child: CustomPaint(painter: _Draw((c, z, t) => sky(c, z.center(Offset.zero), 0, [{'sys': s, 'el': 90, 'az': 0, 'used': true}], t), context.t))), Text(n, style: sans(12.5, c: context.t.dim)),
        ]),
      ])),
      say(context, 'The centre is straight up, the edge is the horizon. Filled ones are in use.', top: 0),
      Totals([('In use', '${all.where((s) => s['used'] == true).length}'), ('Heard', '${all.length}'), ('Accuracy', acc == null ? 'No position' : '${acc.round()} m')]),
      if (names.length > 1) Chips({'all': 'All', for (final n in names) n: n}, sys, (v) => setState(() => sys = v)),
      if (top.isNotEmpty) Fig(130, 'Signal strength of ${top.length} satellites', (c, s, t) {
        final b = s.width / max(8, top.length);
        for (final (i, x) in top.indexed) {
          final h = ((x['db'] as num) / 55).clamp(.03, 1) * (s.height - 40), mid = b * (i + .5), used = x['used'] == true;
          final r = RRect.fromRectAndRadius(Rect.fromLTWH(mid - b * .34, s.height - 20 - h, b * .68, h), const Radius.circular(2));
          c.drawRRect(r, used ? (Paint()..color = t.ink) : (Paint()..color = t.dim..style = PaintingStyle.stroke..strokeWidth = 1.2));
          text(c, '${(x['db'] as num).round()}', Offset(mid, s.height - 38 - h), sans(11.5, c: t.dim), center: true); text(c, '${x['id']}', Offset(mid, s.height - 17), sans(11.5, c: t.dim), center: true);
        }
      }),
      if (top.isNotEmpty) say(context, 'Strength of each signal in dB, by satellite number.', top: 0),
      if (!widget.live) ...[
        const Head('Is the position real?'),
        for (final s in signs) sign(context, signs.length > 1 || s.startsWith('An app') ? 'stop' : 'wait', s),
        if (signs.isEmpty) sign(context, d['lat'] == null ? 'none' : 'ok', d['lat'] == null ? 'Too few satellites for a position. Try again outdoors.' : 'The signals, the time and the position fit together'),
        if (d['lat'] != null) Facts([('Position', '${(d['lat'] as num).toStringAsFixed(5)}, ${(d['lon'] as num).toStringAsFixed(5)}')]),
        if (d['lat'] != null) say(context, 'The position stays on this phone, and on your own server if you linked one.'),
      ],
    ]);
  }
}

// ---------- sound and magnets ----------

List<Widget> soundBody(BuildContext context, Rec d, bool live) {
  final bars = [...?(d['bars'] as List?)?.cast<num>()], khz = (d['khz'] as num?)?.toDouble();
  if (bars.isEmpty) return const [];
  return [
    Fig(230, khz == null ? 'Loudness from 0 to 24 kHz' : 'Loudness, with a tone at $khz kHz', (c, s, t) => spectrum(c, Offset.zero & s, bars, khz, t)),
    say(context, 'Low sounds on the left, high ones on the right. Most adults don’t hear the shaded part.', top: 0),
    if (!live) Facts([('Strongest', khz == null ? 'No clear tone above 17 kHz' : '$khz kHz'), ('Stands out by', d['over'] == null ? null : '${d['over']} dB'), ('Counts from', '18 dB')]),
    say(context, 'The sound is measured and thrown away. Nothing is recorded.'),
  ];
}

List<Widget> magnetBody(BuildContext context, Rec d, bool live) {
  final v = [...?(d['values'] as List?)?.cast<num>()], start = d['start'] as num?, ut = live ? d['ut'] as num? : d['max'] as num?;
  if (v.isEmpty || ut == null) return const [];
  final up = ut - (start ?? ut);
  return [
    Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: Text.rich(TextSpan(text: '$ut', children: [TextSpan(text: ' µT', style: sans(20, c: context.t.dim))]), style: sans(52, w: 700, c: context.t.ink, h: 1.1))),
    Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 4), child: Text(live ? (up > 60 ? 'Much stronger than where you started' : up > 15 ? 'Stronger than where you started' : up < -15 ? 'Weaker than where you started' : 'About the same as where you started') : 'The highest in this run', style: sans(15, c: context.t.ink))),
    Fig(150, 'Field strength over time', (c, s, t) => line(c, Rect.fromLTWH(0, 8, s.width, s.height - 16), v, t)),
    if (!live) Facts([('At the start', '$start µT'), ('Highest', '${d['max']} µT')]),
    say(context, live ? 'Move the top of the phone slowly along the wall or table. A sharp rise means metal, wiring or a magnet.' : 'The earth itself gives 25 to 65 µT. Much more means a magnet, iron or wiring close by.'),
  ];
}

// ---------- home network ----------

/// What an open door means, for someone who never heard of ports.
String doorWords(int port) => switch (port) {
  80 || 443 || 8080 || 8443 || 5000 || 8000 => 'A web page, often its settings', 53 => 'Looks up names, as routers do', 22 => 'Remote control with encryption (SSH)', 23 => 'Remote control without encryption (Telnet)',
  21 => 'File transfer without encryption (FTP)', 139 || 445 => 'Shared files (Windows)', 548 => 'Shared files (Mac)', 554 || 8554 => 'Live video', 631 || 9100 => 'Printing', 1883 => 'Smart home messages without encryption',
  8123 => 'Home Assistant', 5555 => 'Android debugging, full control', 8008 || 8009 => 'Casting', 7000 => 'AirPlay', 62078 => 'iPhone sync', 3389 => 'Remote desktop', 5900 => 'Screen sharing', 32400 => 'Plex media', _ => 'Port $port',
};
String _bad(int p) => p == 23 || p == 5555 ? 'stop' : p == 21 || p == 1883 || p == 5900 ? 'wait' : 'none';

List<Widget> homeBody(BuildContext context, Rec d) {
  final t = context.t, gate = d['gate'] as String?, l = recs(d['devices']);
  if (l.isEmpty) return const [];
  List<Rec> ports(Rec r) => recs(r['ports']);
  String worst(Rec r) { final s = ports(r).map((p) => _bad(p['port'] as int)); return s.contains('stop') ? 'stop' : r['new'] == true ? 'wait' : 'none'; }
  int rank(Rec r) => worst(r) == 'stop' ? 0 : r['new'] == true ? 1 : r['ip'] == gate ? 2 : 3;
  l.sort((a, b) { final k = rank(a) - rank(b); return k != 0 ? k : int.parse((a['ip'] as String).split('.').last).compareTo(int.parse((b['ip'] as String).split('.').last)); });
  String name(Rec r) => r['name'] as String? ?? r['kind'] as String;
  String words(Rec r) { final p = {for (final x in ports(r)) x['name'] as String? ?? '${x['port']}'}; return p.isEmpty ? 'No open doors found' : p.join(', '); }
  void show(Rec r) => sheet(context, name(r), (c) => [
    if (r['new'] == true) const Note('It wasn’t there in earlier scans. If you don’t know it, change your Wi-Fi password.', state: 'wait'),
    Facts([('Kind', r['kind'] as String), ('Address', r['ip'] as String), ('Announces', (r['offers'] as List? ?? const []).map((o) => '$o'.replaceAll('_', '').replaceAll('.tcp', '')).join(', '))]),
    if (ports(r).isNotEmpty) const Head('Open doors', top: 12),
    for (final p in ports(r)) Line(lead: Icon(_bad(p['port'] as int) == 'none' ? LucideIcons.doorOpen : LucideIcons.circleAlert, size: 19, color: _bad(p['port'] as int) == 'none' ? c.t.ink : c.t.state(_bad(p['port'] as int))), title: doorWords(p['port'] as int), lines: 2, sub: 'Port ${p['port']}'),
  ]);
  final maps = d['maps'] == null ? null : recs(d['maps']);
  return [
    Fig(300, '${l.length} devices around your router', (c, s, t) => _house(c, s, l, gate, name, worst, t)),
    for (final r in l) Line(
      lead: Icon(deviceIcon(r['kind'] as String), size: 20, color: worst(r) == 'none' ? t.ink : t.state(worst(r))), title: name(r),
      sub: '${r['new'] == true ? 'New. ' : ''}${r['kind'] == 'This phone' ? 'You' : words(r)}', subColor: worst(r) == 'none' ? null : t.state(worst(r)),
      end: figure(context, '.${(r['ip'] as String).split('.').last}'), onTap: r['kind'] == 'This phone' ? null : () => show(r),
    ),
    const Head('Open to the internet'),
    if (maps == null) say(context, 'Your router doesn’t say which doors it opens for devices (UPnP is off or silent). Its own settings page shows them.', top: 0)
    else if (maps.isEmpty) sign(context, 'ok', 'No device has made your router open a door')
    else ...[
      for (final m in maps) Line(lead: Icon(LucideIcons.globe, size: 20, color: t.wait), title: 'Port ${m['out']} leads to ${m['to']}', sub: '${m['what']}'.isEmpty ? 'The device gave no reason' : 'For ${m['what']}', lines: 2),
      say(context, 'Anyone on the internet can knock there. Turn off UPnP on your router’s page if you don’t know these.'),
    ],
    say(context, 'It knocks on 27 common doors of each device. It never tries a password.'),
  ];
}

void _house(Canvas c, Size s, List<Rec> l, String? gate, String Function(Rec) name, String Function(Rec) worst, Tones t) {
  final o = s.center(Offset.zero) - const Offset(0, 6), round = l.where((r) => r['ip'] != gate).take(9).toList(), rx = s.width / 2 - 38, ry = s.height / 2 - 38;
  final spots = [for (final (i, _) in round.indexed) o + Offset(sin(i * 2 * pi / round.length) * rx, -cos(i * 2 * pi / round.length) * ry)];
  for (final (i, r) in round.indexed) { c.drawLine(o, spots[i], Paint()..color = worst(r) == 'none' ? t.p3 : t.state(worst(r))..strokeWidth = worst(r) == 'none' ? 1.2 : 2); }
  c.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: o, width: 46, height: 46), const Radius.circular(8)), Paint()..color = t.ink); icon(c, LucideIcons.router, o, 24, t.bg);
  for (final (i, r) in round.indexed) {
    final p = spots[i], k = worst(r) == 'none' ? t.ink : t.state(worst(r));
    c.drawCircle(p, 18, Paint()..color = t.bg); c.drawCircle(p, 18, Paint()..color = k..style = PaintingStyle.stroke..strokeWidth = worst(r) == 'none' ? 1.2 : 2); icon(c, deviceIcon(r['kind'] as String), p, 18, k);
    final w = min(84.0, s.width * .25), q = TextPainter(text: TextSpan(text: name(r), style: sans(12, w: 500, c: worst(r) == 'none' ? t.dim : k)), textDirection: TextDirection.ltr, maxLines: 1, ellipsis: '…')..layout(maxWidth: w);
    final at = Offset((p.dx - q.width / 2).clamp(0, s.width - q.width), p.dy + 20);
    c.drawRect(at & q.size, Paint()..color = t.bg); q.paint(c, at);
  }
  if (l.length - 1 > round.length) text(c, 'and ${l.length - 1 - round.length} more', Offset(s.width, s.height - 14), sans(12, c: t.dim), right: true);
}

// ---------- this phone ----------

List<Widget> postureBody(BuildContext context, Rec d) {
  final l = recs(d['checks']), bad = l.where((r) => r['state'] == 'stop' || r['state'] == 'wait').toList()..sort((a, b) => (a['state'] == 'stop' ? 0 : 1) - (b['state'] == 'stop' ? 0 : 1)), ok = l.where((r) => r['state'] == 'ok'), dunno = l.where((r) => r['state'] != 'ok' && !bad.contains(r));
  if (l.isEmpty) return const [];
  void open(Rec r) async { if (await Phone.ask<bool>('settings', r['settings']) != true && context.mounted) context.say('This phone has no such settings page'); }
  return [
    Fig(118, '${ok.length} of ${l.length} are fine', (c, s, t) => Preview('posture', d, t, false).paint(c, s)),
    if (bad.isNotEmpty) const Head('Needs fixing', top: 12),
    for (final r in bad) Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12), decoration: BoxDecoration(border: Border(bottom: BorderSide(color: context.t.line, width: .8))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.only(right: 12, top: 1), child: SizedBox(width: 24, child: Icon(LucideIcons.circleAlert, size: 20, color: context.t.state(r['state'] as String)))),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(r['name'] as String, style: sans(14.5, w: 600, c: context.t.ink)), Text(r['found'] as String, style: sans(13.5, c: context.t.dim)),
          if (r['settings'] != null) Padding(padding: const EdgeInsets.only(top: 8), child: Btn('Change it in settings', () => open(r), kind: Kind.outline)),
        ])),
      ]),
    ),
    if (ok.isNotEmpty) const Head('Fine'),
    for (final r in ok) Line(lead: Icon(LucideIcons.check, size: 19, color: context.t.ok), title: r['name'] as String, sub: r['found'] as String, lines: 2),
    if (dunno.isNotEmpty) const Head('Not known'),
    for (final r in dunno) Line(lead: Icon(LucideIcons.circleQuestionMark, size: 19, color: context.t.dim), title: r['name'] as String, sub: r['found'] as String, lines: 2),
  ];
}

List<Widget> proofBody(BuildContext context, Rec d) {
  final l = recs(d['steps']), chain = recs(d['chain']);
  if (l.isEmpty) return const [];
  const names = {'Key': 'A key from the chip', 'Start': 'Locked start', 'System': 'The maker’s own system', 'Update': 'Security update'};
  const why = {
    'Key': 'Backchatter made up a number and the security chip signed it. Only a genuine chip can do that, and the signature leads back to Google’s own key.',
    'Start': 'With a locked bootloader, nobody can swap the system without wiping the phone.',
    'System': 'While starting, the phone checks that the system is the one its maker signed.',
    'Update': 'The chip also signs the date of the last security update, so the system can’t lie about it.',
  };
  return [
    Fig(110, l.map((s) => '${s['name']}: ${s['text']}').join('. '), (c, s, t) => proof(c, Rect.fromLTWH(36, 4, s.width - 72, s.height - 4), l, t)),
    for (final s in l) Line(lead: Icon(s['state'] == 'ok' ? LucideIcons.check : LucideIcons.circleAlert, size: 20, color: context.t.state(s['state'] as String)), title: names[s['name']] ?? '${s['name']}', sub: s['text'] as String, lines: 2, subColor: s['state'] == 'ok' ? null : context.t.state(s['state'] as String), onTap: () => sheet(context, names[s['name']] ?? '${s['name']}', (c) => [
      say(c, why[s['name']] ?? ''), sign(c, s['state'] as String, s['text'] as String),
      if (s['name'] == 'Key') for (final (i, k) in chain.indexed) Line(icon: i == 0 ? LucideIcons.keyRound : LucideIcons.badgeCheck, title: i == 0 ? 'This phone’s key' : i == chain.length - 1 ? 'Google’s key' : 'Signed by', sub: '${k['name']}', lines: 2),
      if (s['name'] == 'System') Facts([('Start key', d['bootKey'] as String?)]),
    ])),
    say(context, 'It proves how the phone started. It can’t tell whether an app on it is harmful.'),
  ];
}

List<Widget> callsBody(BuildContext context, Rec d) {
  final t = context.t, l = recs(d['answers']), sims = recs(d['sims']), on = l.any((r) => r['to'] != null);
  if (l.isEmpty) return const [];
  return [
    Fig(120, on ? 'Calls go to someone else' : 'Calls reach you', (c, s, t) => Preview('calls', d, t, false).paint(c, s)),
    say(context, 'Forwarding sends your calls, and login codes read out by phone, to another number. Your operator keeps the setting.', top: 0),
    for (final r in l) Line(
      icon: LucideIcons.phoneForwarded, title: r['when'] as String, sub: r['to'] as String? ?? (r['said'] == null ? 'No answer from the operator' : 'Not forwarded'), subColor: r['to'] != null ? (r['code'] == '*#21#' ? t.stop : t.wait) : null,
      end: Icon(r['to'] != null ? LucideIcons.circleAlert : r['said'] == null ? LucideIcons.circleQuestionMark : LucideIcons.check, size: 18, color: r['to'] != null ? (r['code'] == '*#21#' ? t.stop : t.wait) : r['said'] == null ? t.dim : t.ok),
      onTap: () => sheet(context, r['when'] as String, (c) => [Facts([('Asked with', r['code'] as String), ('Goes to', r['to'] as String?)]), say(c, r['said'] == null ? 'The operator sent nothing back. Some, such as 4G-only networks, don’t answer these codes. You can also dial the code in your phone app.' : 'The operator said:\n${r['said']}')]),
    ),
    if (on) const Note('This can be your own voicemail. If you don’t know the number, dial ##002# to turn off all forwarding, then ask your operator who set it.', state: 'wait'),
    if (sims.isNotEmpty) const Head('SIM cards'),
    for (final s in sims) Line(icon: LucideIcons.cardSim, title: s['name'] as String? ?? 'SIM ${s['slot']}', sub: [s['operator'], '${s['country'] ?? ''}'.toUpperCase(), s['esim'] == true ? 'eSIM' : 'Slot ${s['slot']}'].where((x) => x != null && '$x'.isNotEmpty).join(', ')),
    if (sims.length > 1) say(context, 'Only the SIM you call with was asked.'),
  ];
}
