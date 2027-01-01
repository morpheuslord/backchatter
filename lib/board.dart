import 'dart:async';
import 'dart:math';

import 'captures.dart';
import 'iso.dart';
import 'lab.dart';
import 'phone.dart';
import 'previews.dart';
import 'tools.dart';
import 'ui.dart';
import 'usb.dart';
import 'words.dart';

/// What the board can do: its own name for it, ours, and whether it needs one network to listen to.
const _jobs = <(String, String, IconData, bool)>[
  ('wifi.survey', 'Find Wi-Fi networks', LucideIcons.wifi, false), ('wifi.capture', 'Capture one Wi-Fi network', LucideIcons.radar, true),
  ('zigbee.survey', 'Find Zigbee and Thread', LucideIcons.hexagon, false), ('zigbee.capture', 'Capture one Zigbee network', LucideIcons.hexagon, true),
  ('usb.test', 'Test a computer’s USB rules', LucideIcons.usb, false),
];
const _poses = {'keyboard': 'Keyboard', 'storage': 'Drive', 'serial': 'Serial'};
const _untried = 'This hasn’t been tried on a real board yet, only on a simulated one.';
String _pose(Object? as) => switch (as) { 'storage' => 'drive', 'serial' => 'serial port', _ => 'keyboard' };
String _safe(Object? s) => switch (s) { 'open' => 'open', 'enterprise' => 'company login', 'owe' => 'open, encrypted', null || '' => '', _ => '$s'.toUpperCase() };
String _called(Rec n) => n['name'] as String? ?? (n['wifi'] == true ? 'Hidden network' : 'Network ${n['key']}');

class BoardPage extends StatelessWidget {
  const BoardPage({super.key});
  @override
  Widget build(BuildContext context) => LabGate(title: 'Aux board', why: 'The board listens to radio and poses as USB devices.', build: (chip) => _Board(chip));
}

class _Board extends StatefulWidget {
  const _Board(this.chip);
  final Widget chip;
  @override
  State<_Board> createState() => _BoardState();
}

class _BoardState extends State<_Board> {
  Rec s = const {};
  List<Rec> files = const [];
  final nets = <String, Rec>{};
  int op = 0, tab = 0;
  Rec? target;
  String as = 'keyboard', vid = '', pid = '', product = '';
  bool tried = false, busy = false, later = false;
  StreamSubscription? _sub;

  Rec get job => Rec.from(s['job'] as Map? ?? const {});
  bool get runs => s['job'] != null;
  Rec get status => Rec.from(s['status'] as Map? ?? const {});
  String get radio => (status['radio'] as Map?)?['state'] as String? ?? 'starting';

  @override
  void initState() {
    super.initState();
    _sub = Phone.it.said.stream.listen((m) { if (m['new'] == 'board') { take({...s, ...m}); } else if (m['new'] == 'usb') { look(); } });
    look();
  }
  @override
  void dispose() { _sub?.cancel(); super.dispose(); }

  void take(Rec m) {
    if (!mounted) return;
    for (final n in recs(m['found'])) { if (nets.length < 600 || nets.containsKey(n['key'])) nets[n['key'] as String] = n; }
    if (m['at'] == 'none') { tried = false; later = false; }
    if (m['at'] != 'ready' && m['at'] != 'silent') m['job'] = null;
    final ended = s['job'] != null && m['job'] == null;
    if (m['job'] != null) op = _jobs.indexWhere((j) => j.$1 == (m['job'] as Map)['op']).clamp(0, 4);
    setState(() => s = m);
    if (ended) { tab = 0; load(); }
  }

  Future<void> look() async {
    final r = await attempt(context, () async { take({...?await Phone.row('board.look')}); });
    if (!r) return;
    await load();
    // Android already allowed it, so there is nothing to ask.
    if (s['at'] == 'plugged' && !tried) await open();
  }
  Future<void> load() async { try { final l = await Phone.rows('board.files'); if (mounted) setState(() => files = l); } catch (_) {} }
  Future<void> open() async { if (busy || !mounted) return; tried = true; setState(() => busy = true); await attempt(context, () async => take({...?await Phone.row('board.open')})); if (mounted) setState(() => busy = false); }

  Future<void> start() async {
    final (id, _, _, needs) = _jobs[op];
    if (needs && target == null) return pick();
    setState(() { busy = true; tab = 0; });
    await attempt(context, () async {
      if (runs) {
        await Phone.ask('board.stop');
        for (var i = 0; i < 40 && runs; i++) { await Future.delayed(const Duration(milliseconds: 100)); }
      }
      take({...?await Phone.row('board.start', {
        'op': id, 'name': needs ? _called(target!) : '',
        'args': needs ? {id.startsWith('wifi') ? 'bssid' : 'pan': target!['key'], 'channel': target!['channel']} : id == 'usb.test' ? {'as': as, if (vid.isNotEmpty) 'vid': '0x$vid', if (pid.isNotEmpty) 'pid': '0x$pid', if (product.isNotEmpty) 'product': product} : const <String, Object>{},
      })});
    });
    if (mounted) setState(() => busy = false);
  }

  Future<void> choose() async {
    if (runs) return context.say('The board does one job at a time');
    final v = await sheet<int>(context, 'What should the board do?', (c) => [
      for (final (i, j) in _jobs.indexed) Line(icon: j.$3, title: j.$2, sub: j.$4 ? 'Needs one network you name' : null, end: i == op ? const Icon(LucideIcons.check, size: 18) : null, onTap: () => Navigator.pop(c, i)),
    ]);
    if (v != null && mounted) { setState(() { op = v; target = null; }); if (_jobs[v].$4) pick(); }
  }

  Future<void> pick() async {
    final wifi = op == 1, l = nets.values.where((n) => (n['wifi'] == true) == wifi).toList()..sort((a, b) => (b['level'] as int) - (a['level'] as int));
    final v = await sheet<Object>(context, 'Which network?', (c) => l.isEmpty ? [
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('The board captures one network at a time. Let it look around first, then pick yours.', style: sans(14, c: c.t.dim))),
      Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 4), child: Row(children: [Btn('Find networks', () => Navigator.pop(c, 'find'), icon: wifi ? LucideIcons.wifi : LucideIcons.hexagon, wide: true)])),
    ] : [
      Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('Only pick a network you own or may test.', style: sans(14, c: c.t.dim))),
      for (final n in l.take(100)) _net(c, n, () => Navigator.pop(c, n)),
    ]);
    if (!mounted) return;
    if (v == 'find') { setState(() => op = wifi ? 0 : 2); await start(); } else if (v is Rec) { setState(() => target = v); }
  }

  Widget _net(BuildContext c, Rec n, VoidCallback tap) => Line(
    icon: n['wifi'] != true ? LucideIcons.hexagon : n['security'] == 'open' ? LucideIcons.lockOpen : LucideIcons.wifi, title: _called(n),
    sub: ['Channel ${n['channel']}', if (_safe(n['security']).isNotEmpty) _safe(n['security']), if (n['name'] != null || n['wifi'] == true) n['key']].join(', '), onTap: tap,
    end: Row(mainAxisSize: MainAxisSize.min, spacing: 8, children: [Text('${n['level']}', style: mono(13, c: c.t.dim)), strength(c, n['level'] as num)]),
  );

  Future<void> one(Rec n) async {
    final go = await sheet<bool>(context, _called(n), (c) => [
      Facts([(n['wifi'] == true ? 'Address' : 'Network ID', n['key'] as String), ('Channel', '${n['channel']}'), ('Signal', '${n['level']} dBm'), ('Protection', _safe(n['security']))]),
      Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: Text('A capture keeps every frame to and from this network. Encrypted ones stay encrypted. Only capture a network you own or may test.', style: sans(14, c: c.t.dim))),
      Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 4), child: Row(children: [Btn('Capture it', () => Navigator.pop(c, true), icon: LucideIcons.radar, wide: true)])),
    ]);
    if (go == true && mounted) { setState(() { target = n; op = n['wifi'] == true ? 1 : 3; }); await start(); }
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

  Future<void> file(Rec f) => sheet(context, f['name'] as String, (c) {
    Future<void> act(String what, [String? said]) async { Navigator.pop(c); if (await attempt(context, () => Phone.ask(what, f['name'])) && mounted && said != null) context.say(said); await load(); }
    return [
      Facts([('Size', size(f['size'] as num)), ('Made', when(f['at'] as int)), ('Opens in', 'Wireshark')]),
      const SizedBox(height: 8),
      Line(icon: LucideIcons.download, title: 'Save to Downloads', onTap: () => act('board.save', 'Saved to Downloads')),
      Line(icon: LucideIcons.share2, title: 'Share', sub: 'Puts a copy in Downloads first', onTap: () => act('board.share')),
      Line(icon: LucideIcons.trash2, title: 'Delete', onTap: () => act('board.delete', 'Deleted')),
    ];
  });

  @override
  Widget build(BuildContext context) {
    final at = s['at'] as String?, t = context.t;
    if (at == null) return Page(title: 'Aux board', actions: [widget.chip], children: const []);
    if (at != 'ready') return Page(title: 'Aux board', actions: [widget.chip], children: [_Figure(s: s), ..._absent(at), ..._captures()]);
    if (!later && !runs && (radio == 'outdated' || radio == 'updating' || s['update'] != null || s['updateFailed'] == true)) return Page(title: 'Aux board', actions: [widget.chip], children: [_Figure(s: s), ..._update()]);
    final (id, name, icon, _) = _jobs[op];
    return Page(
      title: 'Aux board', actions: [widget.chip],
      bottom: [
        Expanded(child: InkWell(onTap: runs ? null : choose, borderRadius: BorderRadius.circular(8), child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 46), child: Row(children: [
          const SizedBox(width: 6), Icon(icon, size: 20, color: t.ink), const SizedBox(width: 12),
          Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(14.5, w: 600, c: t.ink)),
            runs ? Ticking(builder: (_, now) => Text([clock(now - (job['at'] as int)), if (job['size'] != null) size(job['size'] as num)].join(', '), style: sans(12.5, c: t.dim))) : Text('Tap to change', style: sans(12.5, c: t.dim)),
          ])),
          if (!runs) Icon(LucideIcons.chevronsUpDown, size: 17, color: t.dim), const SizedBox(width: 4),
        ])))),
        runs ? Btn('Stop', () => attempt(context, () => Phone.ask('board.stop')), icon: LucideIcons.square, kind: Kind.stop) : Btn('Start', start, icon: LucideIcons.play, busy: busy),
      ],
      children: [
        _Figure(s: s),
        if (runs) ...[
          Tabs([(id == 'usb.test' ? 'Test' : 'Radio', null), ('Board and phone', null)], tab, (i) => setState(() => tab = i)),
          if (tab == 1) _draw(330, _Talk(recs2(s['talked']), t), 'The last messages between the board and the phone') else ..._running(id),
        ] else ..._idle(id),
      ],
    );
  }

  Widget _draw(double h, CustomPainter p, String label) => Semantics(label: label, child: SizedBox(height: h, width: double.infinity, child: CustomPaint(painter: p)));

  List<Widget> _absent(String at) {
    final (title, text, act, go) = switch (at) {
      'none' => ('Plug in the board', 'An ESP32-P4 Nano, from its USB-C port to the phone.', 'Look again', look),
      'wrong' => ('That isn’t the board', 'Something is plugged in, but it isn’t an ESP32-P4 Nano.', 'See what it is', () async => context.go(const UsbPage())),
      'ask' => ('The board is here', 'Android asks once per plug whether Backchatter may use it.', 'Connect', open),
      'silent' => ('The board doesn’t answer', 'Unplug it, wait a few seconds and plug it in again. Some cables only carry power.', 'Try again', open),
      'blank' => ('The board needs its firmware', 'It is running, but not the Backchatter firmware. Put that on once from a computer. The steps are in the docs, under Add-on board.', 'Try again', open),
      'version' => ('The versions don’t match', 'The board’s firmware is made for another version of this app. Update both.', 'Try again', open),
      _ => ('Connecting', 'The board may restart when the phone connects.', '', open),
    };
    final wait = busy || at == 'opening';
    return [
      Padding(padding: const EdgeInsets.fromLTRB(24, 10, 24, 16), child: Column(children: [
        Text(wait ? 'Connecting' : title, textAlign: TextAlign.center, style: sans(20, w: 600, c: context.t.ink)), const SizedBox(height: 4),
        Text(wait ? 'The board may restart when the phone connects.' : text, textAlign: TextAlign.center, style: sans(14.5, c: context.t.dim)), const SizedBox(height: 18),
        if (wait) const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)) else Btn(act.isEmpty ? 'Connect' : act, go, icon: at == 'wrong' ? LucideIcons.usb : null),
      ])),
      if (s['ended'] != null && (s['ended'] as Map)['result'] == 'unplugged') _ended(),
      const Note(_untried),
    ];
  }

  List<Widget> _update() {
    final pc = s['update'] as int?, t = context.t, failed = s['updateFailed'] == true, going = pc != null || radio == 'updating';
    return [
      Padding(padding: const EdgeInsets.fromLTRB(24, 12, 24, 8), child: Text(failed ? 'The radio update failed' : pc == 100 ? 'The board is restarting' : going ? '${pc ?? 0}%' : 'The radio needs an update', textAlign: TextAlign.center, style: sans(going && pc != 100 ? 30 : 19, w: 600, c: failed ? t.stop : t.ink))),
      if (going) _draw(44, _Bars((pc ?? 0) / 100, t), 'Radio update, ${pc ?? 0} percent'),
      Padding(padding: const EdgeInsets.fromLTRB(24, 4, 24, 18), child: Text(going ? 'Keep the cable in.' : failed ? 'The old firmware is still there. You can try again.' : 'The chip that listens runs ${(status['radio'] as Map?)?['fw'] ?? 'other'} firmware. The right one is on the board, ready to install.', textAlign: TextAlign.center, style: sans(14.5, c: t.dim))),
      if (!going) Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Row(spacing: 8, children: [
        Btn('Later', () => setState(() => later = true), kind: Kind.outline, wide: true),
        Btn('Update radio', () => attempt(context, () => Phone.ask('board.update')), wide: true),
      ])),
    ];
  }

  Widget _ended() {
    final e = Rec.from(s['ended'] as Map), f = files.where((f) => f['name'] == e['file']).firstOrNull;
    final why = e['why'] as String? ?? switch (e['result']) { 'unplugged' => 'The cable came out.', 'lab_closed' || 'lab_expired' => 'The Lab closed.', 'phone_gone' => 'The board lost the phone.', 'failed' => 'The board stopped by itself.', _ => null };
    return Line(icon: e['state'] == 'wait' ? LucideIcons.circleAlert : LucideIcons.circleCheck, title: e['line'] as String, lines: 2, sub: why ?? (f == null ? 'Last job' : 'Kept on this phone. Tap to save or share it.'), subColor: why == null ? null : context.t.wait, onTap: f == null ? null : () => file(f));
  }

  List<Widget> _captures() => [
    if (files.isNotEmpty) Head('Captures', note: 'Kept for 3 months'),
    for (final f in files) Line(icon: LucideIcons.fileDigit, title: f['name'] as String, sub: '${size(f['size'] as num)}, ${when(f['at'] as int).toLowerCase()}', onTap: () => file(f)),
  ];

  List<Widget> _idle(String id) {
    final t = context.t, temp = status['temp'] as num?, lost = (status['lost'] as int? ?? 0) + (s['gaps'] as int? ?? 0), usb = id == 'usb.test', found = recs(s['found']);
    final l = found.isNotEmpty && id.startsWith((found.first['wifi'] == true) ? 'wifi' : 'zigbee') ? found : const <Rec>[];
    return [
      if (usb) ...[
        Tabs([for (final v in _poses.values) (v, null)], _poses.keys.toList().indexOf(as), (i) => setState(() => as = _poses.keys.elementAt(i))),
        _draw(246, _Wires(t), 'Wiring: GND to ground, GPIO27 to D plus, GPIO26 to D minus. Leave the 5 volt wire off.'),
        Line(icon: LucideIcons.hash, data: true, title: '${vid.isEmpty ? '303a' : vid}:${pid.isEmpty ? {'keyboard': '4001', 'storage': '4002', 'serial': '4003'}[as] : pid}', sub: product.isEmpty ? 'USB ID it will show' : 'USB ID it will show, as “$product”', onTap: identity),
      ] else if (_jobs[op].$4) Line(icon: target == null ? LucideIcons.crosshair : id.startsWith('wifi') ? LucideIcons.wifi : LucideIcons.hexagon, title: target == null ? 'Choose a network' : _called(target!), sub: target == null ? 'The board captures one at a time' : 'Channel ${target!['channel']}', onTap: pick),
      if (s['ended'] != null) _ended(),
      Totals([('Chip', temp == null ? 'Unknown' : '${temp.round()} °C'), ('Radio', switch (radio) { 'ready' => 'Ready', 'outdated' => 'Old', 'offline' => 'Silent', _ => 'Starting' }), ('Lost packets', '$lost')]),
      if (radio == 'offline' && !usb) const Note('The board’s radio chip doesn’t answer. Unplug the board and plug it in again. The USB test still works.', state: 'wait', icon: LucideIcons.circleAlert),
      if (radio == 'outdated' && !usb) Note('Radio jobs need the radio update.', state: 'wait', icon: LucideIcons.circleAlert, action: 'Update radio', onAction: () => setState(() => later = false)),
      if (l.isNotEmpty) ...[Head('Found last', note: many(l.length, 'network')), for (final n in l) _net(context, n, () => one(n))],
      ..._captures(),
      const Head('The board'),
      Facts([('Board', (s['hello'] as Map?)?['board'] as String?), ('Firmware', (s['hello'] as Map?)?['fw'] as String?), ('Radio firmware', (status['radio'] as Map?)?['fw'] as String?), ('Link speed', status['baud'] == null ? null : '${status['baud']} baud'), ('Free memory', status['heap'] == null ? null : '${status['heap']} KB'), if ((s['hello'] as Map?)?['simulated'] == true) ('Kind', 'Simulator. What it hears is made up.')]),
      if ((s['hello'] as Map?)?['simulated'] != true) const Note(_untried),
    ];
  }

  List<Widget> _running(String id) {
    final t = context.t, p = Rec.from(s['progress'] as Map? ?? const {}), found = recs(s['found']);
    if (id == 'usb.test') {
      final u = Rec.from(s['usb'] as Map? ?? const {}), phase = u['phase'] as String? ?? 'waiting', v = u['verdict'] as String?, n = _pose(job['as']);
      return [
        _draw(262, _Computer(phase, v, job['as'] as String? ?? 'keyboard', t), 'The computer: $phase'),
        Padding(padding: const EdgeInsets.fromLTRB(24, 4, 24, 12), child: Text(
          switch (phase) { 'reading' => 'The computer is asking what this is', 'accepted' => 'Its rules let this $n in', 'typed' => 'The test line went out. Look for it on the computer.', 'refused' => 'It read the $n’s name and kept it out', 'no_host' => 'No computer asked within 30 seconds', 'unplugged' => 'The computer went away', _ => 'Plug the test cable into your computer' },
          textAlign: TextAlign.center, style: sans(15.5, w: 600, c: v == 'allowed' ? t.wait : v == 'blocked' ? t.ok : t.ink),
        )),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: Text(switch (phase) { 'no_host' => 'Check the cable and its wires.', 'refused' => 'If someone approves it by hand, this changes.', 'accepted' => 'Anyone who plugs in a $n like this gets as far.', _ => 'Only test a computer you own.' }, textAlign: TextAlign.center, style: sans(14, c: t.dim))),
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
      _draw(150, _Rain([for (final r in s['rain'] as List? ?? const []) (r as List).cast<int>()], (s['kinds'] as List? ?? const [0, 0, 0]).cast<int>(), t), 'Frames as they arrive'),
      for (final r in recs(s['recent'])) Line(
        lead: null, title: r['hex'] as String, data: true, sub: '${switch (r['kind']) { 'd' => 'Data', 'a' => 'Acknowledgement', _ => 'Network upkeep' }}, ${r['rssi']} dBm${r['cut'] == true ? ', cut short' : ''}', end: Text('${r['size']}', style: mono(13.5, c: t.ink)),
      ),
      if (recs(s['recent']).isEmpty) Padding(padding: const EdgeInsets.all(24), child: Text('Nothing from this network yet.', textAlign: TextAlign.center, style: sans(14, c: t.dim))),
    ];
  }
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
    final s = widget.s, t = context.t, at = s['at'], job = s['job'] as Map?, op = job?['op'] as String? ?? '', radio = op.startsWith('wifi') || op.startsWith('zigbee');
    final update = s['update'] != null, works = at == 'ready' && (job != null || update), calm = MediaQuery.disableAnimationsOf(context), here = !const {'none', 'wrong', null}.contains(at);
    if (works && !calm) { if (!move.isAnimating) move.repeat(); } else { move.stop(); }
    final phase = ((s['status'] as Map?)?['job'] as Map?)?['phase'];
    final says = at != 'ready' ? '' : update ? 'Writing the radio chip' : job == null ? 'Idle' : phase == 'stopping' ? 'Stopping' : op.endsWith('survey') ? 'Hopping through the channels' : radio ? 'Listening to ${job['name']}' : 'Posing as a ${_pose(job['as'])}';
    return LayoutBuilder(builder: (_, box) => Column(children: [
      if (at == 'ready') Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 0), child: Row(children: [
        Expanded(child: Text(says, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(15, w: 600, c: t.ink))),
        Container(width: 8, height: 8, decoration: BoxDecoration(color: works ? t.read : t.ink, shape: BoxShape.circle)), const SizedBox(width: 7), Text(works ? 'Working' : 'Connected', style: sans(13, c: t.dim)),
      ])),
      Semantics(
        label: 'The ESP32-P4 Nano board. $says', image: true,
        child: SizedBox(height: min(box.maxWidth * .62, 300), width: double.infinity, child: RepaintBoundary(child: CustomPaint(
          painter: BoardPainter(t, plugged: here, on: {if (radio || update) 'c6', if (op == 'usb.test') 'pins'}, lit: {if (works) ...['p4', 'usb']}),
          foregroundPainter: works ? _Flow(move, t, radio, op != 'usb.test') : null,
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
    text(c, 'Board pins', const Offset(16, 8), sans(13, c: t.dim)); text(c, 'Cable to your computer', Offset(z.width - 16, 8), sans(13, c: t.dim), right: true);
    c..drawRRect(RRect.fromLTRBR(16, 32, 108, 200, const Radius.circular(8)), fill(t.p1))..drawRRect(RRect.fromLTRBR(16, 32, 108, 200, const Radius.circular(8)), pen(t.dim))..drawRRect(RRect.fromLTRBR(bx, 32, z.width - 16, 200, const Radius.circular(8)), pen(t.dim));
    for (final (i, (wire, pin, on)) in const [('Ground', 'GND', true), ('D+', 'GPIO27', true), ('D−', 'GPIO26', true), ('5 V', 'No wire', false)].indexed) {
      final y = 54.0 + i * 41, k = on ? t.ink : t.p3;
      for (final x in [101.0, bx - 7]) { c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, y - 7, 14, 14), const Radius.circular(3)), fill(k)); }
      text(c, pin, Offset(94, y - 9), sans(12.5, c: on ? t.ink : t.dim), right: true); text(c, wire, Offset(bx + 14, y - 9), sans(13, w: 600, c: on ? t.ink : t.stop));
      if (on) { c.drawLine(Offset(115, y), Offset(bx - 7, y), pen(i == 0 ? t.ink : t.read, 2.4)); } else { dashes(c, Offset(115, y), Offset(bx - 7, y), t.p3); c.drawCircle(Offset((115 + bx - 7) / 2, y), 12, fill(t.stop)); icon(c, LucideIcons.x, Offset((115 + bx - 7) / 2, y), 15, t.bg); }
    }
    text(c, 'Leave the 5 V wire off. The phone powers the board.', Offset(z.width / 2, 214), sans(13, c: t.dim), center: true, most: z.width - 24);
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
