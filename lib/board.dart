import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import 'captures.dart';
import 'iso.dart';
import 'lab.dart';
import 'phone.dart';
import 'previews.dart';
import 'tools.dart';
import 'ui.dart';
import 'usb.dart';
import 'weak.dart';
import 'words.dart';

part 'board_air.dart';
part 'board_bytes.dart';
part 'board_cards.dart';
part 'board_record.dart';
part 'board_serial.dart';
part 'board_write.dart';

const _poses = {'keyboard': 'Keyboard', 'storage': 'Drive', 'serial': 'Serial'};
const _untried = 'The connection and reading a MIFARE card worked on a real board. Wi-Fi, Bluetooth and the spectrum have only run on a simulated one so far.';
const _yours = 'Only for devices and networks you own or may test.';
String _pose(Object? as) => switch (as) { 'storage' => 'drive', 'serial' => 'serial port', _ => 'keyboard' };
String _safe(Object? s) => switch (s) { 'open' => 'open', 'enterprise' => 'company login', 'owe' => 'open, encrypted', null || '' => '', _ => '$s'.toUpperCase() };
String _called(Rec n) => n['name'] as String? ?? (n['wifi'] == true ? 'Hidden network' : 'Network ${n['key']}');

/// What the board is doing, in a few words.
String _doing(Rec job) => switch (job['op']) {
  'wifi.survey' => 'Finding Wi-Fi networks', 'wifi.devices' => 'Finding Wi-Fi devices', 'wifi.monitor' => 'Listening to all Wi-Fi', 'wifi.send' => 'Sending over Wi-Fi', 'zigbee.survey' => 'Finding Zigbee and Thread',
  'wifi.capture' || 'zigbee.capture' => 'Listening to ${'${job['name'] ?? ''}'.isEmpty ? 'one network' : job['name']}', 'ble.scan' => 'Finding Bluetooth devices', 'ble.read' => 'Reading ${'${job['name'] ?? ''}'.isEmpty ? 'a device' : job['name']}', 'ble.advertise' => 'Broadcasting over Bluetooth',
  'rfid.scan' => 'Watching for cards', 'rfid.read' => 'Reading a card', 'rfid.write' => 'Writing a card', 'sdr.spectrum' => 'Watching the air', 'sdr.capture' => 'Recording the air', 'usb.test' => 'Posing as a ${_pose(job['as'])}', _ => 'Working',
};

/// The board as the screens see it. One for all of them, because it does one job at a time.
class Bench extends ChangeNotifier {
  Bench._();
  static final it = Bench._();
  Rec s = const {};
  List<Rec> files = const [];
  /// Kept between jobs, because finding something comes before using it.
  final nets = <String, Rec>{}, devices = <String, Rec>{}, ble = <String, Rec>{};
  /// How many values a Bluetooth device gave without pairing, by address.
  final gave = <String, int>{};
  /// The newest spectra, and the strongest each frequency has been.
  final rows = <Uint8List>[];
  Uint8List? top;
  int ended = 0;
  bool tried = false, busy = false;
  StreamSubscription? _sub;
  int _row = -1;

  bool get on => s['at'] == 'ready';
  Rec get job => Rec.from(s['job'] as Map? ?? const {});
  bool get runs => s['job'] != null;
  bool runsOne(Set<String> ops) => runs && ops.contains(job['op']);
  Rec get status => Rec.from(s['status'] as Map? ?? const {});
  Rec get hello => Rec.from(s['hello'] as Map? ?? const {});
  Rec get progress => Rec.from(s['progress'] as Map? ?? const {});
  String get radio => (status['radio'] as Map?)?['state'] as String? ?? 'starting';
  bool knows(String op) => (hello['ops'] as List? ?? const []).contains(op);
  /// Null when the firmware is too old to say.
  Map? get parts => status['parts'] as Map?;
  List<Rec> get sources => recs(hello['sdr']);

  void listen() => _sub ??= Phone.it.said.stream.listen((m) { if (m['new'] == 'board') { take({...s, ...m}); } else if (m['new'] == 'usb' && hasListeners) { look(); } });

  void take(Rec m) {
    for (final (key, to) in [('found', nets), ('devices', devices), ('ble', ble)]) { for (final n in recs(m[key])) { if (to.length < 600 || to.containsKey(n['key'])) to[n['key'] as String] = n; } }
    if (m['at'] == 'none') tried = false;
    if (m['at'] != 'ready' && m['at'] != 'silent') { m['job'] = null; nets.clear(); devices.clear(); ble.clear(); }
    if (m['spectrum'] case final Map x when x['n'] != _row) {
      final v = x['values'] as Uint8List;
      _row = x['n'] as int;
      if (rows.isNotEmpty && rows.last.length != v.length) clean();
      rows.add(v); if (rows.length > 160) rows.removeAt(0);
      final t = top ??= Uint8List.fromList(v);
      for (var i = 0; i < v.length; i++) { if (v[i] < t[i]) t[i] = v[i]; }
    }
    final over = s['job'] != null && m['job'] == null;
    s = m;
    if (over) { ended++; load(); }
    notifyListeners();
  }
  void clean() { rows.clear(); top = null; }
  /// For tests.
  void reset() { s = const {}; files = const []; nets.clear(); devices.clear(); ble.clear(); gave.clear(); clean(); _row = -1; tried = busy = false; }

  Future<void> load() async { try { files = await Phone.rows('board.files'); notifyListeners(); } catch (_) {} }
  Future<void> look() async {
    try { take({...?await Phone.row('board.look')}); } on PlatformException { return; }
    await load();
  }
  Future<void> open() async { if (busy) return; tried = busy = true; notifyListeners(); try { take({...?await Phone.row('board.open')}); } finally { busy = false; notifyListeners(); } }

  /// Starts a job. One that runs is ended first, because asking for another says so.
  Future<void> start(String op, {String name = '', Map<String, Object?> args = const {}}) async {
    busy = true; notifyListeners();
    try {
      if (runs) {
        await Phone.ask('board.stop');
        for (var i = 0; i < 40 && runs; i++) { await Future.delayed(const Duration(milliseconds: 100)); }
      }
      if (op.startsWith('sdr.')) { clean(); _row = -1; }
      switch (op) { case 'wifi.survey' || 'zigbee.survey': nets.removeWhere((_, n) => n['wifi'] == op.startsWith('wifi')); case 'wifi.devices': devices.clear(); case 'ble.scan': ble.clear(); }
      take({...?await Phone.row('board.start', {'op': op, 'name': name, 'args': args})});
    } finally { busy = false; notifyListeners(); }
  }
  /// Starts a job and waits for its end. Returns how it ended.
  Future<Rec> run(String op, {String name = '', Map<String, Object?> args = const {}}) async {
    final was = ended;
    await start(op, name: name, args: args);
    // Over before the phone could say that it ran.
    if (!runs) return Rec.from(s['ended'] as Map? ?? const {});
    final over = Completer<void>();
    void see() { if (ended != was && !runs && !over.isCompleted) over.complete(); }
    addListener(see); see();
    try { await over.future; } finally { removeListener(see); }
    return Rec.from(s['ended'] as Map? ?? const {});
  }
}

/// A page for the board: behind the Lab's lock, always showing what the board says now.
class BenchPage extends StatefulWidget {
  const BenchPage({super.key, required this.title, this.needs, required this.build});
  final String title;
  /// The job this page is for. Older firmware may not know it.
  final String? needs;
  final Widget Function(BuildContext context, Widget chip, Bench b) build;
  @override
  State<BenchPage> createState() => _BenchPageState();
}

class _BenchPageState extends State<BenchPage> {
  @override
  Widget build(BuildContext context) => LabGate(title: widget.title, why: 'The board listens to radio, reads cards, sends, and poses as USB devices.', build: (chip) => _Live(widget, chip));
}

class _Live extends StatefulWidget {
  const _Live(this.page, this.chip);
  final BenchPage page;
  final Widget chip;
  @override
  State<_Live> createState() => _LiveState();
}

class _LiveState extends State<_Live> {
  final b = Bench.it;
  @override
  void initState() { super.initState(); b.listen(); b.addListener(_new); look(); }
  @override
  void dispose() { b.removeListener(_new); super.dispose(); }
  void _new() { if (mounted) setState(() {}); }
  Future<void> look() async { await b.look(); if (b.s['at'] == 'plugged' && !b.tried) await open(); }
  // Android already allowed it, so there is nothing to ask.
  Future<void> open() async { if (mounted) await attempt(context, b.open); }

  @override
  Widget build(BuildContext context) {
    final at = b.s['at'] as String?, p = widget.page;
    if (at == null) return Page(title: p.title, actions: [widget.chip], children: const []);
    if (at != 'ready') return Page(title: p.title, actions: [widget.chip], children: [_Figure(s: b.s), ..._absent(at), if (!const {'none', 'wrong', 'ask'}.contains(at)) const _Strip(), if (p.needs == null) ..._captures(context)]);
    if (p.needs != null && !b.knows(p.needs!)) return Page(title: p.title, actions: [widget.chip], children: [Empty(LucideIcons.circuitBoard, 'The board needs newer firmware', 'This came with firmware 1.0.1, and the board has ${b.hello['fw'] ?? 'an older one'}. Put the new one on from a computer. The steps are in the docs, under Add-on board.')]);
    return p.build(context, widget.chip, b);
  }

  List<Widget> _absent(String at) {
    final (title, text, act, go) = switch (at) {
      'none' => ('Plug in the board', 'An ESP32-P4 Nano, from its USB-C port to the phone.', 'Look again', look),
      'wrong' => ('That isn’t the board', 'Something is plugged in, but it isn’t an ESP32-P4 Nano.', 'See what it is', () async => context.go(const UsbPage())),
      'ask' => ('The board is here', 'Android asks once per plug whether Backchatter may use it.', 'Connect', open),
      'silent' => ('The board doesn’t answer', 'Unplug it, wait a few seconds and plug it in again. Some cables only carry power.', 'Try again', open),
      'blank' => ('The board needs its firmware', 'It is running, but not the Backchatter firmware. Put that on once from a computer. The steps are in the docs, under Add-on board.', 'Try again', open),
      'loop' => ('The chip starts over and over', 'Most likely it has the firmware file for the other chip version. This chip needs the file ending in ${b.s['needs']}.bin. Put it on from a computer.', 'Try again', open),
      'version' => ('The versions don’t match', 'The board’s firmware is made for another version of this app. Update both.', 'Try again', open),
      _ => ('Connecting', 'The board may restart when the phone connects.', '', open),
    };
    final wait = b.busy || at == 'opening';
    return [
      Padding(padding: const EdgeInsets.fromLTRB(24, 10, 24, 16), child: Column(children: [
        Text(wait ? 'Connecting' : title, textAlign: TextAlign.center, style: sans(20, w: 600, c: context.t.ink)), const SizedBox(height: 4),
        Text(wait ? 'The board may restart when the phone connects.' : text, textAlign: TextAlign.center, style: sans(14.5, c: context.t.dim)), const SizedBox(height: 18),
        if (wait) const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)) else Btn(act.isEmpty ? 'Connect' : act, go, icon: at == 'wrong' ? LucideIcons.usb : null),
      ])),
      if (b.s['ended'] != null && (b.s['ended'] as Map)['result'] == 'unplugged') ?_ended(context),
      const Note(_untried),
    ];
  }
}

/// The bar at the bottom: what runs and Stop, or this page's own button. A job of another page shows here too.
List<Widget> _bar(BuildContext context, List<Widget> idle) {
  final b = Bench.it, t = context.t, j = b.job;
  if (!b.runs) return idle;
  return [
    Expanded(child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 46), child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(_doing(j), maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(14.5, w: 600, c: t.ink)),
      Ticking(builder: (_, now) => Text([clock(max(0, now - (j['at'] as int? ?? now))), if (j['size'] != null) size(j['size'] as num), if (j['knob'] == true) 'started on the board'].join(', '), maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(12.5, c: t.dim))),
    ]))),
    Btn('Stop', () => attempt(context, () => Phone.ask('board.stop')), icon: LucideIcons.square, kind: Kind.stop),
  ];
}
Widget _go(BuildContext context, String label, Future<void> Function()? act, {IconData icon = LucideIcons.play}) => Btn(label, act == null ? null : () => attempt(context, act), icon: icon, wide: true, busy: Bench.it.busy);
Widget _draw(double h, CustomPainter p, String label) => Semantics(label: label, child: SizedBox(height: h, width: double.infinity, child: CustomPaint(painter: p)));
Widget _say(BuildContext c, String s, {double top = 10}) => Padding(padding: EdgeInsets.fromLTRB(16, top, 16, 6), child: Text(s, style: sans(14, c: c.t.dim)));

/// How the last job ended, unless another page's job did.
Widget? _ended(BuildContext context, [Set<String>? ops]) {
  final b = Bench.it, e = Rec.from(b.s['ended'] as Map? ?? const {});
  if (e.isEmpty || ops != null && !ops.contains(e['op'])) return null;
  final f = b.files.where((f) => f['name'] == e['file']).firstOrNull;
  final why = e['why'] as String? ?? switch (e['result']) { 'unplugged' => 'The cable came out.', 'lab_closed' || 'lab_expired' => 'The Lab closed.', 'phone_gone' => 'The board lost the phone.', 'failed' => 'The board stopped by itself.', _ => null };
  return Line(icon: e['state'] == 'wait' || e['state'] == 'stop' ? LucideIcons.circleAlert : LucideIcons.circleCheck, title: e['line'] as String, lines: 2, sub: why ?? (f == null ? 'Last job' : 'Kept on this phone. Tap to open it.'), subColor: why == null ? null : context.t.wait, onTap: f == null ? null : () => _file(context, f));
}

bool _isCard(Rec f) => (f['name'] as String).endsWith('.json');
Future<void> _file(BuildContext context, Rec f) {
  final name = f['name'] as String;
  if (_isCard(f)) return context.go(CardPage(name));
  if (name.endsWith('.cs16')) return context.go(RecordingPage(name));
  return sheet(context, name, (c) {
    Future<void> act(String what, [String? said]) async { Navigator.pop(c); if (await attempt(context, () => Phone.ask(what, name)) && context.mounted && said != null) context.say(said); await Bench.it.load(); }
    return [
      Facts([('Size', size(f['size'] as num)), ('Made', when(f['at'] as int)), ('Opens in', 'Wireshark')]),
      const SizedBox(height: 8),
      Line(icon: LucideIcons.download, title: 'Save to Downloads', onTap: () => act('board.save', 'Saved to Downloads')),
      Line(icon: LucideIcons.share2, title: 'Share', sub: 'Puts a copy in Downloads first', onTap: () => act('board.share')),
      Line(icon: LucideIcons.trash2, title: 'Delete', onTap: () => act('board.delete', 'Deleted')),
    ];
  });
}
List<Widget> _captures(BuildContext context, {String? end, String title = 'Captures'}) {
  final l = [for (final f in Bench.it.files) if (end == null || (f['name'] as String).endsWith(end)) f];
  return [
    if (l.isNotEmpty) Head(title, note: 'Kept for 3 months'),
    for (final f in l) Line(icon: _isCard(f) ? LucideIcons.creditCard : (f['name'] as String).endsWith('.cs16') ? LucideIcons.audioWaveform : LucideIcons.fileDigit, title: f['name'] as String, sub: '${size(f['size'] as num)}, ${uncap(when(f['at'] as int))}', onTap: () => _file(context, f)),
  ];
}

Widget _net(BuildContext c, Rec n, VoidCallback tap) => Line(
  icon: n['wifi'] != true ? LucideIcons.hexagon : n['security'] == 'open' || n['security'] == 'wep' ? LucideIcons.lockOpen : LucideIcons.wifi, title: _called(n),
  sub: ['Channel ${n['channel']}', if (_safe(n['security']).isNotEmpty) _safe(n['security']), if (n['wifi'] == true) for (final w in weak(n)) if (w.bad && w.name == w.name.toUpperCase() && n['security'] != 'wep') w.name, if (n['name'] != null || n['wifi'] == true) n['key']].join(', '),
  subColor: n['wifi'] == true && weak(n).any((w) => w.bad) ? c.t.wait : null, onTap: tap,
  end: Row(mainAxisSize: MainAxisSize.min, spacing: 8, children: [Text('${n['level']}', style: mono(13, c: c.t.dim)), strength(c, n['level'] as num)]),
);

/// The board itself: what it is doing, what is on its pins, and the way to each of its tools.
class BoardPage extends StatefulWidget {
  const BoardPage({super.key});
  @override
  State<BoardPage> createState() => _BoardPageState();
}

class _BoardPageState extends State<BoardPage> {
  final b = Bench.it;
  bool later = false, talk = false;
  Rec get s => b.s;
  Rec get status => b.status;
  String get radio => b.radio;

  @override
  Widget build(BuildContext context) => BenchPage(title: 'Aux board', build: (context, chip, _) {
    if (!later && !b.runs && (radio == 'outdated' || radio == 'updating' || s['update'] != null || s['updateFailed'] == true)) return Page(title: 'Aux board', actions: [chip], children: [_Figure(s: s), ..._update(), const _Strip()]);
    final temp = status['temp'] as num?, lost = (status['lost'] as int? ?? 0) + (s['gaps'] as int? ?? 0), parts = b.parts;
    void go(Widget p) => context.go(p);
    Widget tool(IconData i, String name, String tells, String op, Widget p) => Line(icon: i, title: name, sub: b.knows(op) ? tells : 'Needs firmware 1.0.1 on the board', onTap: () => go(p));
    return Page(title: 'Aux board', actions: [chip], bottom: b.runs ? _bar(context, const []) : null, children: [
      _Figure(s: s),
      ?_ended(context),
      if (s['updateAt'] == 'done') const Note('The radio update worked.', state: 'ok', icon: LucideIcons.circleCheck),
      if (radio == 'starting') const Note('The board’s radio is starting. This can take 15 seconds after it’s plugged in.', state: 'wait', icon: LucideIcons.hourglass),
      if (radio == 'offline') const Note('The board’s radio chip doesn’t answer. Unplug the board and plug it in again. Cards and the USB test still work.', state: 'wait', icon: LucideIcons.circleAlert),
      if (radio == 'outdated') Note('Radio jobs need the radio update.', state: 'wait', icon: LucideIcons.circleAlert, action: 'Update radio', onAction: () => setState(() => later = false)),
      const Head('Wi-Fi'),
      tool(LucideIcons.wifi, 'Networks', 'Every 2.4 GHz network, and a capture of one', 'wifi.survey', const JobPage('wifi.survey')),
      tool(LucideIcons.laptop, 'Devices', 'Who uses which network', 'wifi.devices', const WifiDevicesPage()),
      tool(LucideIcons.radar, 'Monitor mode', 'Every frame in the air, as a file', 'wifi.monitor', const MonitorPage()),
      tool(LucideIcons.send, 'Send packets', 'Ask, announce, or your own frame', 'wifi.send', const SendPage()),
      const Head('Bluetooth LE'),
      tool(LucideIcons.bluetooth, 'Devices', 'Find them, and read what they offer', 'ble.scan', const BlePage()),
      tool(LucideIcons.radioTower, 'Broadcast', 'Send your own short message', 'ble.advertise', const BroadcastPage()),
      const Head('Cards and the air'),
      tool(LucideIcons.nfc, 'RFID cards', parts != null && parts['rfid'] == null ? 'The RC522 reader isn’t plugged in' : 'Read, keep and write with the RC522', 'rfid.read', const CardsPage()),
      tool(LucideIcons.audioWaveform, 'Spectrum', b.sources.firstOrNull?['name'] as String? ?? 'See and record the radio waves', 'sdr.spectrum', const SpectrumPage()),
      const Head('Smart home and USB'),
      tool(LucideIcons.hexagon, 'Zigbee and Thread', 'Networks, and a capture of one', 'zigbee.survey', const JobPage('zigbee.survey')),
      tool(LucideIcons.usb, 'A computer’s USB rules', 'Poses as a keyboard, drive or serial port', 'usb.test', const JobPage('usb.test')),
      if (parts != null) ...[
        const Head('On its pins'),
        Line(icon: LucideIcons.nfc, title: 'RC522 card reader', sub: parts['rfid'] == null ? 'Not plugged in' : 'Plugged in', subColor: parts['rfid'] == null ? null : context.t.ok, subIcon: parts['rfid'] == null ? null : LucideIcons.check, onTap: () => go(const CardsPage())),
        Line(icon: LucideIcons.monitor, title: 'Display and knob', sub: parts['display'] == null ? 'Not plugged in. Everything works without it' : 'Plugged in', subColor: parts['display'] == null ? null : context.t.ok, subIcon: parts['display'] == null ? null : LucideIcons.check, onTap: parts['display'] == null ? null : () => _display(context, parts['display'] as String)),
      ],
      ..._captures(context),
      const Head('The board'),
      Totals([('Chip', temp == null ? 'Unknown' : '${temp.round()} °C'), ('Radio', switch (radio) { 'ready' => 'Ready', 'outdated' => 'Old', 'offline' => 'Silent', _ => 'Starting' }), ('Lost packets', '$lost')]),
      Facts([('Board', b.hello['board'] as String?), ('Firmware', b.hello['fw'] as String?), ('Radio firmware', (status['radio'] as Map?)?['fw'] as String? ?? 'Not known yet'), ('Link speed', status['baud'] == null ? null : '${status['baud']} baud'), ('Free memory', status['heap'] == null ? null : '${status['heap']} KB'), if (b.hello['simulated'] == true) ('Kind', 'Simulator. What it hears is made up.')], first: true),
      Line(icon: LucideIcons.cable, title: 'Live serial', sub: 'Every message, as text, hex or binary', onTap: () => go(const SerialPage())),
      Line(icon: LucideIcons.messagesSquare, title: talk ? 'Hide the messages' : 'Show what the board and phone say', end: const SizedBox(), onTap: () => setState(() => talk = !talk)),
      if (talk) _draw(330, _Talk(recs2(s['talked']), context.t), 'The last messages between the board and the phone'),
      if (b.hello['simulated'] != true) const Note(_untried),
    ]);
  });

  Future<void> _display(BuildContext context, String now) => sheet(context, 'Which chip is in the display?', (c) => [
    _say(c, 'The two kinds look the same. If the picture is shifted to the side, pick the other one.', top: 0),
    for (final v in const ['ssd1306', 'sh1106']) Line(icon: LucideIcons.monitor, title: v.toUpperCase(), end: v == now ? const Icon(LucideIcons.check, size: 18) : const SizedBox(), onTap: () async { Navigator.pop(c); await attempt(context, () => Phone.ask('board.chip', v)); }),
  ]);

  List<Widget> _update() {
    final pc = s['update'] as int?, t = context.t, failed = s['updateFailed'] == true, going = !failed && (pc != null || radio == 'updating'), back = s['updateAt'] == 'restarting' || s['updateAt'] == 'waiting';
    return [
      Padding(padding: const EdgeInsets.fromLTRB(24, 12, 24, 8), child: Text(failed ? 'The radio update failed' : back ? s['updateAt'] == 'waiting' ? 'Starting the radio' : 'The board is restarting' : going ? '${pc ?? 0}%' : 'The radio needs an update', textAlign: TextAlign.center, style: sans(going && !back ? 30 : 19, w: 600, c: failed ? t.stop : t.ink))),
      if (going) _draw(44, _Bars((pc ?? 0) / 100, t), 'Radio update, ${pc ?? 0} percent'),
      Padding(padding: const EdgeInsets.fromLTRB(24, 4, 24, 18), child: Text(going ? back ? 'Keep the cable in. This takes up to a minute.' : 'Keep the cable in.' : failed ? s['updateWhy'] as String? ?? 'You can try again.' : 'The chip that listens runs other firmware than the board expects. The right one is on the board, ready to install.', textAlign: TextAlign.center, style: sans(14.5, c: t.dim))),
      if (!going) Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Row(spacing: 8, children: [
        Btn('Later', () => setState(() => later = true), kind: Kind.outline, wide: true),
        Btn('Update radio', () => attempt(context, () => Phone.ask('board.update')), wide: true),
      ])),
    ];
  }
}

/// Finding networks, listening to one, and the USB test.
class JobPage extends StatefulWidget {
  const JobPage(this.op, {super.key, this.target});
  final String op;
  final Rec? target;
  @override
  State<JobPage> createState() => _JobPageState();
}

class _JobPageState extends State<JobPage> {
  final b = Bench.it;
  String as = 'keyboard', port = 'pins', vid = '', pid = '', product = '';
  Rec get s => b.s;
  Rec get job => b.job;
  Rec get status => b.status;
  String get id => widget.op;
  bool get wifi => id.startsWith('wifi');

  Future<void> start() => b.start(id, name: widget.target == null ? '' : _called(widget.target!), args: {
    if (widget.target case final n?) ...{wifi ? 'bssid' : 'pan': n['key'], 'channel': n['channel']},
    if (id == 'usb.test') ...{'as': as, 'port': port, if (vid.isNotEmpty) 'vid': '0x$vid', if (pid.isNotEmpty) 'pid': '0x$pid', if (product.isNotEmpty) 'product': product},
  });

  Future<void> one(Rec n) async {
    final go = await sheet<bool>(context, _called(n), (c) => [
      Facts([(n['wifi'] == true ? 'Address' : 'Network ID', n['key'] as String), ('Channel', '${n['channel']}'), ('Signal', '${n['level']} dBm'), ('Protection', _safe(n['security']))]),
      if (n['wifi'] == true) for (final w in weak(n)) Note(w.says, state: w.bad ? 'wait' : null, icon: w.bad ? LucideIcons.shieldAlert : LucideIcons.info),
      _say(c, 'A capture keeps every frame to and from this network. Encrypted ones stay encrypted. Only capture a network you own or may test.'),
      Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 4), child: Row(children: [Btn('Capture it', () => Navigator.pop(c, true), icon: LucideIcons.radar, wide: true)])),
    ]);
    if (go == true && mounted) await context.go(JobPage(n['wifi'] == true ? 'wifi.capture' : 'zigbee.capture', target: n));
  }

  Future<void> identity() async {
    final a = TextEditingController(text: vid), b = TextEditingController(text: pid), p = TextEditingController(text: product);
    final hex = RegExp(r'^([0-9a-fA-F]{4})?$'), plain = RegExp(r'^[ -~]{0,31}$');
    await sheet<void>(context, 'What the board says it is', (c) => [
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('Some computers allow only known devices. Fill in the numbers of one they know, to see if that is enough to get in. Leave a field empty for the board’s own.', style: sans(14, c: c.t.dim))),
      Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 0), child: Row(spacing: 8, children: [Expanded(child: Field(controller: a, hint: 'Maker, 303a', data: true)), Expanded(child: Field(controller: b, hint: 'Product, 4001', data: true))])),
      Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 14), child: Field(controller: p, hint: 'Product name')),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Row(children: [Btn('Use these', () {
        if (!hex.hasMatch(a.text) || !hex.hasMatch(b.text)) return c.say('The numbers take 4 digits, 0 to 9 and a to f');
        if (!plain.hasMatch(p.text)) return c.say('The name takes up to 31 plain letters');
        setState(() { vid = a.text.toLowerCase(); pid = b.text.toLowerCase(); product = p.text; });
        Navigator.pop(c);
      }, wide: true)])),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final title = switch (id) { 'wifi.survey' => 'Wi-Fi networks', 'zigbee.survey' => 'Zigbee and Thread', 'usb.test' => 'USB rules', _ => _called(widget.target!) };
    return BenchPage(title: title, needs: id, build: (context, chip, _) => Page(
      title: title, actions: [chip],
      bottom: _bar(context, [_go(context, switch (id) { 'usb.test' => 'Start the test', 'wifi.survey' || 'zigbee.survey' => 'Find networks', _ => 'Capture it' }, start)]),
      children: b.runsOne({id}) ? _running() : _idle(),
    ));
  }

  List<Widget> _idle() {
    final t = context.t, l = [for (final n in b.nets.values) if ((n['wifi'] == true) == wifi) n]..sort((a, b) => (b['level'] as int) - (a['level'] as int));
    return [
      if (id == 'usb.test') ...[
        Tabs([for (final v in _poses.values) (v, null)], _poses.keys.toList().indexOf(as), (i) => setState(() => as = _poses.keys.elementAt(i))),
        const Head('How the computer is connected'),
        Chips(const {'pins': 'Header pins', 'socket': 'USB-A socket'}, port, (v) => setState(() => port = v)),
        _say(context, port == 'pins' ? 'Cut one end off a USB cable and put its wires on the board’s pins. The board’s USB-C port can’t do this. It only talks to this phone.' : 'Use a USB-A to USB-A cable with its red wire cut, from the board’s USB-A socket to the computer. The board’s USB-C port can’t do this.'),
        if (port == 'pins') _wiring(t, port) else const Note('Never use a cable with the red wire intact. The board would push power into the computer’s port.', state: 'stop', icon: LucideIcons.triangleAlert),
        Line(icon: LucideIcons.hash, data: true, title: '${vid.isEmpty ? '303a' : vid}:${pid.isEmpty ? {'keyboard': '4001', 'storage': '4002', 'serial': '4003'}[as] : pid}', sub: product.isEmpty ? 'USB ID it will show' : 'USB ID it will show, as “$product”', onTap: identity),
        ?_ended(context, {id}),
      ] else if (id.endsWith('survey')) ...[
        ?_ended(context, {id}),
        _draw(190, _Hop(!wifi, 0, l, t), '${many(l.length, 'network')} found'),
        if (l.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Text(wifi ? 'The board hears 2.4 GHz, channels 1 to 13.' : 'Lamps, sensors and hubs at 2.4 GHz.', textAlign: TextAlign.center, style: sans(14, c: t.dim))),
        for (final n in l) _net(context, n, () => one(n)),
      ] else ...[
        Facts([(wifi ? 'Address' : 'Network ID', widget.target!['key'] as String), ('Channel', '${widget.target!['channel']}'), ('Protection', _safe(widget.target!['security']))], first: true),
        ?_ended(context, {id}),
        ..._captures(context, end: '.pcap'),
      ],
    ];
  }

  Widget _wiring(Tones t, Object? port) => port == 'socket' ? const Note('From the board’s USB-A socket to the computer, with the red wire of the cable cut.', icon: LucideIcons.cable) : _draw(246, _Wires(t), 'Wiring: black wire to GND, green D plus to GPIO27, white D minus to GPIO26. Leave the red 5 volt wire off.');

  List<Widget> _running() {
    final t = context.t, p = Rec.from(s['progress'] as Map? ?? const {}), found = recs(s['found']);
    if (id == 'usb.test') {
      final u = Rec.from(s['usb'] as Map? ?? const {}), phase = u['phase'] as String? ?? 'waiting', v = u['verdict'] as String?, n = _pose(job['as']);
      return [
        _draw(262, _Computer(phase, v, job['as'] as String? ?? 'keyboard', t), 'The computer: $phase'),
        Padding(padding: const EdgeInsets.fromLTRB(24, 4, 24, 12), child: Text(
          switch (phase) { 'reading' => 'The computer is asking what this is', 'accepted' => 'Its rules let this $n in', 'typed' => 'The test line went out. Look for it on the computer.', 'refused' => 'It read the $n’s name and kept it out', 'no_host' => 'No computer asked within 30 seconds', 'unplugged' => 'The computer went away', _ => u.isNotEmpty && u['port'] == null && job['port'] == 'socket' ? 'This firmware can’t use the USB-A socket' : 'Plug the test cable into your computer' },
          textAlign: TextAlign.center, style: sans(15.5, w: 600, c: v == 'allowed' ? t.wait : v == 'blocked' ? t.ok : t.ink),
        )),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: Text(switch (phase) { 'no_host' => job['port'] == 'socket' ? 'Is it an A to A cable with data wires? Charging cables have none.' : 'Check the three wires below. If they’re right, swap the green and the white one, because some cables use other colours. Charging cables have no data wires at all.', _ when u.isNotEmpty && u['port'] == null && job['port'] == 'socket' => 'Put newer firmware on the board, or stop and use the header pins.', 'refused' => 'If someone approves it by hand, this changes.', 'accepted' => 'Anyone who plugs in a $n like this gets as far.', _ => 'Only test a computer you own.' }, textAlign: TextAlign.center, style: sans(14, c: t.dim))),
        if (phase == 'waiting' || phase == 'no_host') ...[const SizedBox(height: 10), _wiring(t, job['port'])],
        if (job['as'] == 'keyboard') Padding(padding: const EdgeInsets.fromLTRB(16, 18, 16, 4), child: Row(children: [Btn('Type the test line', phase == 'accepted' || phase == 'typed' ? () => attempt(context, () => Phone.ask('board.type')) : null, icon: LucideIcons.keyboard, wide: true)])),
        if (job['as'] == 'keyboard') Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: Text('It types BACKCHATTER USB TEST, without Enter.', textAlign: TextAlign.center, style: sans(13, c: t.dim))),
      ];
    }
    if (id.endsWith('survey')) return [
      _draw(190, _Hop(id.startsWith('zigbee'), p['channel'] as int? ?? 0, found, t), 'Channel ${p['channel'] ?? 'not known yet'}, ${many(found.length, 'network')} found'),
      if (found.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Text('Networks show up here as the board hears them.', textAlign: TextAlign.center, style: sans(14, c: t.dim))),
      for (final n in found) _net(context, n, () => one(n)),
    ];
    final lost = (status['lost'] as int? ?? 0) + (p['missed'] as int? ?? 0) + (s['gaps'] as int? ?? 0);
    return [
      Totals([('Frames', '${job['frames'] ?? 0}'), ('Per second', '${p['fps'] ?? 0}'), ('Lost', '$lost')]),
      ..._frames(context),
    ];
  }
}

/// Frames as they arrive, and the newest ones in full view.
List<Widget> _frames(BuildContext context) {
  final s = Bench.it.s, t = context.t;
  return [
    _draw(150, _Rain([for (final r in s['rain'] as List? ?? const []) (r as List).cast<int>()], (s['kinds'] as List? ?? const [0, 0, 0]).cast<int>(), t), 'Frames as they arrive'),
    for (final r in recs(s['recent'])) Line(
      lead: null, title: r['hex'] as String, data: true, sub: '${r['sent'] == true ? 'Sent by the board: ' : ''}${switch (r['kind']) { 'd' => 'Data', 'a' => 'Acknowledgement', _ => 'Network upkeep' }}, ${r['rssi']} dBm${r['cut'] == true ? ', cut short' : ''}', end: Text('${r['size']}', style: mono(13.5, c: t.ink)),
    ),
    if (recs(s['recent']).isEmpty) Padding(padding: const EdgeInsets.all(24), child: Text('Nothing heard yet.', textAlign: TextAlign.center, style: sans(14, c: t.dim))),
  ];
}

List<(bool, String)> recs2(Object? l) => [for (final r in l as List? ?? const []) ((r as List)[0] == 'b', r[1] as String)];

/// The board with the working chip lit, and what it is doing in words.
class _Figure extends StatefulWidget {
  const _Figure({required this.s});
  final Rec s;
  @override
  State<_Figure> createState() => _FigureState();
}

class _FigureState extends State<_Figure> with SingleTickerProviderStateMixin {
  late final move = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400));
  @override
  void dispose() { move.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    final s = widget.s, t = context.t, at = s['at'], job = s['job'] as Map?, op = job?['op'] as String? ?? '', radio = !op.startsWith('usb') && !op.startsWith('rfid');
    final update = s['update'] != null, works = at == 'ready' && (job != null || update), calm = MediaQuery.disableAnimationsOf(context), here = !const {'none', 'wrong', null}.contains(at);
    if (works && !calm) { if (!move.isAnimating) move.repeat(); } else { move.stop(); }
    final phase = ((s['status'] as Map?)?['job'] as Map?)?['phase'];
    final says = at != 'ready' ? '' : update ? s['updateAt'] == 'writing' ? 'Writing the radio chip' : 'Restarting' : job == null ? 'Idle' : phase == 'stopping' ? 'Stopping' : _doing(Rec.from(job));
    return LayoutBuilder(builder: (_, box) => Column(children: [
      if (at == 'ready') Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 0), child: Row(children: [
        Expanded(child: Text(says, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(15, w: 600, c: t.ink))),
        Container(width: 8, height: 8, decoration: BoxDecoration(color: works ? t.read : t.ink, shape: BoxShape.circle)), const SizedBox(width: 7), Text(works ? 'Working' : 'Connected', style: sans(13, c: t.dim)),
      ])),
      Semantics(
        label: 'The ESP32-P4 Nano board. $says', image: true,
        child: SizedBox(height: min(box.maxWidth * .62, 300), width: double.infinity, child: RepaintBoundary(child: CustomPaint(
          painter: BoardPainter(t, plugged: here, on: {if (op.isNotEmpty && radio || update) 'c6', if (op.isNotEmpty && !radio) 'pins'}, lit: {if (works) ...['p4', 'usb']}),
          foregroundPainter: works ? _Flow(move, t, radio, radio) : null,
        ))),
      ),
    ]));
  }
}

/// Waves at the antenna while it listens, and data on its way to the phone.
class _Flow extends CustomPainter {
  _Flow(this.at, this.t, this.waves, this.radio) : super(repaint: at);
  final Animation<double> at;
  final Tones t;
  final bool waves, radio;
  @override
  bool shouldRepaint(_Flow o) => o.t != t || o.waves != waves || o.radio != radio;
  @override
  void paint(Canvas c, Size z) {
    final (ant, p4, usb) = BoardPainter.spots(c, t, z);
    final from = radio ? ant : p4, u = z.width / 412;
    if (waves) { for (var i = 0; i < 3; i++) { final q = (at.value + i / 3) % 1; c.drawArc(Rect.fromCenter(center: ant - Offset(0, 6 * u), width: (28 + q * 130) * u, height: (16 + q * 66) * u), pi * 1.08, pi * .84, false, Paint()..color = t.read.withValues(alpha: (1 - q) * .9)..style = PaintingStyle.stroke..strokeWidth = 1.6); } }
    for (var i = 0; i < 4; i++) { final q = (at.value + i / 4) % 1; c.drawCircle(q < .5 ? Offset.lerp(from, p4, q * 2)! : Offset.lerp(p4, usb + Offset(70, 36) * u, q * 2 - 1)!, 3, Paint()..color = t.ink); }
  }
}

abstract class _Still extends CustomPainter {
  _Still(this.t);
  final Tones t;
  Paint pen(Color k, [double w = 1.5]) => Paint()..color = k..style = PaintingStyle.stroke..strokeWidth = w;
  Paint fill(Color k) => Paint()..color = k;
  @override
  bool shouldRepaint(covariant CustomPainter o) => true;
}

class _Bars extends _Still {
  _Bars(this.part, super.t);
  final double part;
  @override
  void paint(Canvas c, Size z) { const n = 40; final w = (z.width - 48) / n; for (var i = 0; i < n; i++) { c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(24 + i * w, 8, w - 2.5, 26), const Radius.circular(2)), fill(i / n < part ? t.ink : t.p2)); } }
}

/// Every channel the board can hear, the one it's on, and a hump for each network.
class _Hop extends _Still {
  _Hop(this.zigbee, this.now, this.nets, super.t);
  final bool zigbee;
  final int now;
  final List<Rec> nets;
  @override
  void paint(Canvas c, Size z) {
    final first = zigbee ? 11 : 1, n = zigbee ? 16 : 13, w = (z.width - 32) / n, base = z.height - 28;
    for (var i = 0; i < n; i++) {
      final ch = first + i, x = 16 + (i + .5) * w;
      if (ch == now) c.drawRect(Rect.fromLTWH(x - w / 2, 10, w, base - 10), fill(t.read.withValues(alpha: .16)));
      text(c, '$ch', Offset(x, base + 5), sans(12, w: ch == now ? 700 : 500, c: ch == now ? t.read : t.dim), center: true);
    }
    c.drawLine(Offset(16, base), Offset(z.width - 16, base), pen(t.p3));
    for (final v in nets) {
      final x = 16 + ((v['channel'] as int) - first + .5) * w, h = (((v['level'] as int) + 98) / 60).clamp(.04, 1) * (base - 22), half = zigbee ? w * .5 : w * 2.1;
      final p = Path()..moveTo(x - half, base);
      for (var q = -1.0; q <= 1.01; q += .05) { p.lineTo(x + q * half, base - h * (1 - pow(q.abs(), 3))); }
      c..save()..clipRect(Rect.fromLTRB(16, 0, z.width - 16, base))..drawPath(p, fill(t.ink.withValues(alpha: .07)))..drawPath(p, pen(t.ink, 1.4))..restore();
    }
  }
}

/// The newest frames on the right: how long each was, and what kind.
class _Rain extends _Still {
  _Rain(this.l, this.counts, super.t);
  final List<List<int>> l;
  final List<int> counts;
  @override
  void paint(Canvas c, Size z) {
    final right = z.width - 64, now = l.isEmpty ? 0 : l.last[2];
    for (final (i, (code, name, k)) in [(110, 'Network', t.read), (97, 'Ack', t.dim), (100, 'Data', t.ink)].indexed) {
      final y = 24.0 + i * 46;
      text(c, name, Offset(16, y - 9), sans(13, c: t.dim)); text(c, '${counts[i]}', Offset(z.width - 16, y - 9), mono(13, c: t.ink), right: true);
      c.drawLine(Offset(84, y + 21), Offset(right, y + 21), pen(t.line, 1));
      for (final f in l) { if (f[0] != code) continue; final x = right - 3 - (now - f[2]) * .05; if (x < 84) continue; final h = 6 + sqrt(min(f[1], 1600)) * .72; c.drawRect(Rect.fromLTWH(x, y - h / 2, 2.2, h), fill(k)); }
    }
  }
}

/// The last messages, newest on top, each from who said it to who heard it.
class _Talk extends _Still {
  _Talk(this.l, super.t);
  final List<(bool, String)> l;
  @override
  void paint(Canvas c, Size z) {
    final a = 60.0, b = z.width - 60;
    for (final (x, i, s) in [(a, LucideIcons.smartphone, 'Phone'), (b, LucideIcons.cpu, 'Board')]) { icon(c, i, Offset(x, 30), 24, t.ink); text(c, s, Offset(x, 46), sans(13, c: t.dim), center: true); c.drawLine(Offset(x, 72), Offset(x, z.height), pen(t.p3)); }
    for (final (i, (board, s)) in l.indexed) {
      final y = 106 + i * 32.0, k = (board ? t.ink : t.read).withValues(alpha: 1 - i * .1), to = board ? a : b;
      c..drawLine(Offset(a, y), Offset(b, y), pen(k, 1.6))..drawCircle(Offset(to, y), 4, fill(k));
      text(c, s, Offset(z.width / 2, y - 18), mono(12.5, c: k), center: true, most: b - a - 20);
    }
  }
}

/// How the test cable is wired to the board's pins.
class _Wires extends _Still {
  _Wires(super.t);
  @override
  void paint(Canvas c, Size z) {
    final bx = z.width - 92;
    text(c, 'Board pins', const Offset(16, 8), sans(13, c: t.dim)); text(c, 'Cut USB cable', Offset(z.width - 16, 8), sans(13, c: t.dim), right: true);
    c..drawRRect(RRect.fromLTRBR(16, 32, 108, 200, const Radius.circular(8)), fill(t.p1))..drawRRect(RRect.fromLTRBR(16, 32, 108, 200, const Radius.circular(8)), pen(t.dim))..drawRRect(RRect.fromLTRBR(bx, 32, z.width - 16, 200, const Radius.circular(8)), pen(t.dim));
    for (final (i, (wire, pin, on)) in const [('Black', 'GND', true), ('Green', 'GPIO27', true), ('White', 'GPIO26', true), ('Red', 'No wire', false)].indexed) {
      final y = 54.0 + i * 41, k = on ? t.ink : t.p3;
      for (final x in [101.0, bx - 7]) { c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, y - 7, 14, 14), const Radius.circular(3)), fill(k)); }
      text(c, pin, Offset(94, y - 9), sans(12.5, c: on ? t.ink : t.dim), right: true); text(c, wire, Offset(bx + 14, y - 9), sans(13, w: 600, c: on ? t.ink : t.stop));
      if (on) { c.drawLine(Offset(115, y), Offset(bx - 7, y), pen(i == 0 ? t.ink : t.read, 2.4)); } else { dashes(c, Offset(115, y), Offset(bx - 7, y), t.p3); c.drawCircle(Offset((115 + bx - 7) / 2, y), 12, fill(t.stop)); icon(c, LucideIcons.x, Offset((115 + bx - 7) / 2, y), 15, t.bg); }
    }
    text(c, 'Leave the red 5 V wire off. The phone powers the board.', Offset(z.width / 2, 214), sans(13, c: t.dim), center: true, most: z.width - 24);
  }
}

/// The computer under test, and how far it got.
class _Computer extends _Still {
  _Computer(this.phase, this.verdict, this.as, super.t);
  final String phase, as;
  final String? verdict;
  @override
  void paint(Canvas c, Size z) {
    final x = z.width / 2, step = verdict != null ? 2 : phase == 'reading' ? 1 : 0, k = verdict == 'allowed' ? t.wait : verdict == 'blocked' ? t.ok : verdict != null ? t.stop : t.ink, screen = RRect.fromLTRBR(x - 106, 20, x + 106, 156, const Radius.circular(8));
    c..drawRRect(screen, fill(t.p1))..drawRRect(screen, pen(step == 2 ? k : t.dim))..drawLine(Offset(x, 156), Offset(x, 174), pen(t.dim, 2))..drawLine(Offset(x - 30, 174), Offset(x + 30, 174), pen(t.dim, 2));
    if (phase == 'typed') { text(c, 'BACKCHATTER USB TEST', Offset(x, 78), mono(14, c: t.ink), center: true); } else {
      icon(c, as == 'keyboard' ? LucideIcons.keyboard : as == 'storage' ? LucideIcons.hardDrive : LucideIcons.cable, Offset(x, 76), 40, k);
      text(c, step == 0 ? 'Waiting' : step == 1 ? 'Reading the name' : verdict == 'allowed' ? 'Let in' : verdict == 'blocked' ? 'Kept out' : 'Nothing', Offset(x, 112), sans(14, w: 600, c: step == 2 ? k : t.dim), center: true);
    }
    final gap = (z.width - 120) / 2;
    for (final (i, s) in const ['Waiting', 'Reading', 'Verdict'].indexed) {
      final at = 60 + i * gap, done = i <= step;
      if (i > 0) c.drawLine(Offset(at - gap + 14, 210), Offset(at - 14, 210), pen(done ? t.ink : t.p3, 2));
      c.drawCircle(Offset(at, 210), 12, fill(done ? (i == 2 ? k : t.ink) : t.p2));
      if (done) icon(c, i < 2 ? LucideIcons.check : verdict == 'blocked' ? LucideIcons.shieldCheck : LucideIcons.triangleAlert, Offset(at, 210), 13, t.bg);
      text(c, s, Offset(at, 228), sans(13, c: t.dim), center: true);
    }
  }
}
