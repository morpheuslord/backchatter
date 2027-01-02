part of 'board.dart';

/// What crosses the cable, fetched while something shows it.
class Feed extends ChangeNotifier {
  static final it = Feed();
  final rows = <Rec>[];
  int? ear;
  int _last = 0, _eyes = 0;
  Timer? _tick;
  bool _asks = false;

  void watch(VoidCallback f) { addListener(f); _eyes++; _tick ??= Timer.periodic(const Duration(milliseconds: 300), (_) => poll()); poll(); }
  void leave(VoidCallback f) { removeListener(f); if (--_eyes == 0) { _tick?.cancel(); _tick = null; } }

  Future<void> poll() async {
    if (_asks) return;
    _asks = true;
    try {
      final m = await Phone.row('board.log', _last), l = recs(m?['rows']), was = ear;
      ear = m?['ear'] as int?;
      if (l.isNotEmpty) { _last = l.last['n'] as int; rows.addAll(l); if (rows.length > 4000) rows.removeRange(0, rows.length - 3000); }
      if (l.isNotEmpty || was != ear) notifyListeners();
    } on PlatformException { /* The Lab closed. The page shows that itself. */ } finally { _asks = false; }
  }
  Future<void> clear() async { await Phone.ask('board.log.clear'); rows.clear(); notifyListeners(); }
  /// For tests.
  void reset() { rows.clear(); _last = 0; ear = null; }
}

/// Jobs that send, write or pose. A typed one is shown once more before it goes.
const _acts = {'wifi.send', 'ble.advertise', 'rfid.write', 'usb.test', 'usb.type', 'radio.update'};
const _jobs = {'wifi.survey', 'wifi.capture', 'wifi.devices', 'wifi.monitor', 'wifi.send', 'ble.scan', 'ble.read', 'ble.advertise', 'rfid.scan', 'rfid.read', 'rfid.write', 'sdr.spectrum', 'sdr.capture', 'zigbee.survey', 'zigbee.capture', 'usb.test'};
/// What the app passes on with a job. The board checks the values.
const _args = {
  'bssid', 'channel', 'pan', 'as', 'vid', 'pid', 'product', 'channels', 'dwell_ms', 'kinds', 'address', 'kind', 'count', 'every_ms', 'ssid', 'target', 'frame', 'active', 'addr_type', 'name', 'services', 'data', 'company', 'raw', 'uid', 'keys', 'blocks', 'key', 'key_type', 'trailers',
  'center_hz', 'source', 'rate_hz', 'bins', 'average', 'gain', 'samples',
};
const _words = {'uid', 'key', 'data', 'raw', 'frame', 'bssid', 'address', 'target', 'pan', 'vid', 'pid', 'ssid', 'name', 'product', 'company'};

/// Reads a typed command: wifi.survey channels=[1,6], or a whole {"op":…}. The text is what is wrong with it.
(String, Map<String, Object?>, String?) typed(String line) {
  line = line.trim();
  var op = '';
  final args = <String, Object?>{};
  if (line.startsWith('{')) {
    try { final m = Map<String, Object?>.from(jsonDecode(line) as Map); op = '${m.remove('op') ?? ''}'; m.remove('id'); args.addAll(m); } catch (_) { return ('', const {}, 'That isn’t whole JSON'); }
  } else {
    op = line.split(RegExp(r'\s')).first;
    var rest = line.substring(op.length).trim();
    final one = RegExp(r'^(\w+)=("[^"]*"|\[[^\]]*\]|\S+)\s*');
    while (rest.isNotEmpty) {
      final m = one.firstMatch(rest);
      if (m == null) return (op, args, 'Write values as name=value, such as channel=6');
      final k = m[1]!, v = m[2]!;
      rest = rest.substring(m.end);
      if (v.startsWith('"') || v.startsWith('[') || !_words.contains(k)) { try { args[k] = jsonDecode(v); } on FormatException { args[k] = v; } } else { args[k] = v; }
    }
  }
  if (op.isEmpty) return (op, args, 'Type a command, such as status');
  if (op == 'link.baud' || op.startsWith('lab.')) return (op, args, 'The app does that itself');
  if (!_jobs.contains(op) && !const {'hello', 'ping', 'status', 'job.stop', 'usb.type', 'radio.update', 'display.chip'}.contains(op)) return (op, args, 'The board doesn’t know “$op”');
  final odd = args.keys.where((k) => !_args.contains(k) && !(op == 'display.chip' && k == 'chip')).firstOrNull;
  if (odd != null) return (op, args, 'The app doesn’t know “$odd”');
  if (op == 'display.chip' && args['chip'] is! String) return (op, args, 'Say which one, such as chip=ssd1306');
  return (op, args, null);
}

String _who(Object? kind) => switch (kind) { 'out' => 'Phone', 'in' => 'Board', 'log' => 'Board’s log', 'text' => 'Text', 'noise' => 'Not readable', _ => 'App' };
Color _tint(BuildContext c, Rec r) { final s = '${r['text']}'; return switch (r['kind']) { 'out' => c.t.read, 'log' => s.startsWith('E (') ? c.t.stop : s.startsWith('W (') ? c.t.wait : c.t.ink, 'note' || 'noise' => c.t.dim, _ => c.t.ink }; }
String _stamp(Rec r) { final at = r['at'] as int; return '${hms(at)}.${(at % 1000).toString().padLeft(3, '0')}'; }

class _Said extends StatelessWidget {
  const _Said(this.r, {this.as = 'plain', this.lines = 6, this.onTap});
  final Rec r;
  final String as;
  final int lines;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final t = context.t, raw = r['raw'] as Uint8List?;
    return InkWell(onTap: raw == null ? null : onTap, child: Padding(padding: const EdgeInsets.fromLTRB(16, 5, 16, 5), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('${_stamp(r)}  ${_who(r['kind'])}', style: mono(11.5, c: t.dim)),
      Text(as == 'plain' || raw == null ? '${r['text']}' : '${shown(raw.take(256).toList(), as)}${raw.length > 256 ? ' …' : ''}', maxLines: lines, overflow: TextOverflow.ellipsis, style: mono(13, c: _tint(context, r))),
    ])));
  }
}

/// The last few lines, for pages where something takes a while or goes wrong.
class _Strip extends StatefulWidget {
  const _Strip();
  @override
  State<_Strip> createState() => _StripState();
}

class _StripState extends State<_Strip> {
  @override
  void initState() { super.initState(); Feed.it.watch(_new); }
  @override
  void dispose() { Feed.it.leave(_new); super.dispose(); }
  void _new() { if (mounted) setState(() {}); }
  @override
  Widget build(BuildContext context) {
    final l = Feed.it.rows.where((r) => r['quiet'] != true).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Head('Live serial', link: 'Open', onLink: () => context.go(const SerialPage())),
      if (l.isEmpty) _say(context, 'Nothing has come over the cable yet.', top: 0),
      for (final r in l.skip(max(0, l.length - 6))) _Said(r, lines: 2),
    ]);
  }
}

/// The cable itself: every message and log line as it arrives, whatever state the board is in.
class SerialPage extends StatelessWidget {
  const SerialPage({super.key});
  @override
  Widget build(BuildContext context) => LabGate(title: 'Live serial', why: 'Shows everything that crosses the board’s cable, cards included.', build: (chip) => _Serial(chip));
}

class _Serial extends StatefulWidget {
  const _Serial(this.chip);
  final Widget chip;
  @override
  State<_Serial> createState() => _SerialState();
}

class _SerialState extends State<_Serial> {
  final b = Bench.it, feed = Feed.it, type = TextEditingController(), scroll = ScrollController(), past = <String>[];
  String as = 'plain', show = 'main';
  int back = 0;
  bool low = true, busy = false;

  @override
  void initState() { super.initState(); b.listen(); b.addListener(_new); b.look(); feed.watch(_new); scroll.addListener(_moved); }
  @override
  void dispose() { b.removeListener(_new); feed.leave(_new); if (feed.ear != null) Phone.ask('board.hush').ignore(); type.dispose(); scroll.dispose(); super.dispose(); }
  void _new() { if (mounted) { setState(() {}); if (low) down(); } }
  // Scrolling up stops the page from running along.
  void _moved() { final l = scroll.position.pixels > scroll.position.maxScrollExtent - 60; if (l != low) setState(() => low = l); }
  void down() => WidgetsBinding.instance.addPostFrameCallback((_) { if (scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent); });

  Future<void> _do(Future<void> Function() f) async { if (busy) return; setState(() => busy = true); await attempt(context, f); if (mounted) setState(() => busy = false); await feed.poll(); await b.look(); }

  Future<void> run(String line) async {
    final (op, args, wrong) = typed(line);
    if (wrong != null) return context.say(wrong);
    if (!b.on && !(feed.ear != null && const {'hello', 'ping', 'status'}.contains(op))) return context.say('Connect to the board first');
    if (_acts.contains(op)) {
      final go = await sheet<bool>(context, 'Run $op?', (c) => [
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text(line.trim(), style: mono(13.5, c: c.t.ink))),
        _say(c, op == 'radio.update' ? 'Writes the radio firmware that came with the board’s own. Keep the cable in.' : _yours),
        Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 4), child: Row(children: [Btn('Run it', () => Navigator.pop(c, true), wide: true)])),
      ]);
      if (go != true || !mounted) return;
    }
    type.clear(); past..remove(line)..add(line); back = 0; low = true;
    await _do(() => switch (op) {
      'job.stop' => Phone.ask('board.stop'), 'usb.type' => Phone.ask('board.type'), 'radio.update' => Phone.ask('board.update'), 'display.chip' => Phone.ask('board.chip', args['chip']),
      _ => _jobs.contains(op) ? b.start(op, name: '${args['uid'] ?? args['ssid'] ?? args['bssid'] ?? args['address'] ?? ''}', args: args) : Phone.ask('board.say', op),
    });
  }
  void older() {
    if (past.isEmpty) return;
    back = back % past.length + 1;
    final s = past[past.length - back];
    type.value = TextEditingValue(text: s, selection: TextSelection.collapsed(offset: s.length));
  }

  Future<void> more() => sheet(context, 'Live serial', (c) {
    Future<void> act(Future<void> Function() f, [String? said]) async { Navigator.pop(c); if (await attempt(context, f) && mounted && said != null) context.say(said); }
    return [
      Line(icon: LucideIcons.copy, title: 'Copy all lines', sub: 'Without card keys and contents', onTap: () => act(() async => Clipboard.setData(ClipboardData(text: await Phone.ask<String>('board.log.text') ?? '')), 'Copied')),
      Line(icon: LucideIcons.download, title: 'Save to Downloads', sub: 'Without card keys and contents', onTap: () => act(() => Phone.ask('board.log.save'), 'Saved to Downloads')),
      if (b.on || feed.ear != null) Line(icon: LucideIcons.rotateCcw, title: 'Restart the board', sub: 'Ends the running job', onTap: () => act(() => Phone.ask('board.restart'))),
      if (!b.on || feed.ear != null) for (final (s, w) in const [(921600, 'The Backchatter firmware’s speed'), (115200, 'Start-up text, and most other firmware')]) Line(icon: LucideIcons.ear, title: 'Listen at $s baud', sub: w, onTap: () { Navigator.pop(c); listen(s); }),
      Line(icon: LucideIcons.eraser, title: 'Clear', onTap: () => act(feed.clear)),
    ];
  });
  Future<void> listen(int baud) => _do(() async => b.take({...?await Phone.row('board.listen', baud)}));

  @override
  Widget build(BuildContext context) {
    final t = context.t, at = b.s['at'], on = b.on, ear = feed.ear, here = !const {'none', 'wrong', null}.contains(at);
    final l = feed.rows.where((r) => switch (show) { 'main' => r['quiet'] != true, 'log' => const {'log', 'text', 'noise'}.contains(r['kind']), _ => true }).toList();
    final state = ear != null ? 'Listening at $ear baud' : on ? 'Connected${b.status['baud'] == null ? '' : ', ${b.status['baud']} baud'}' : busy || at == 'opening' ? 'Connecting' : here ? 'Not connected' : 'No board on the cable';
    return Page(
      title: 'Live serial', actions: [widget.chip, Tap(LucideIcons.ellipsisVertical, 'More', more)], scroll: scroll,
      tabs: Container(width: double.infinity, padding: const EdgeInsets.only(bottom: 8), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text(state, style: sans(13.5, c: t.dim))),
        Chips(const {'plain': 'Decoded', ..._forms}, as, (v) { setState(() => as = v); if (low) down(); }), const SizedBox(height: 8),
        Chips(const {'main': 'Messages', 'all': 'With heartbeat', 'log': 'Log text only'}, show, (v) { setState(() => show = v); if (low) down(); }),
      ])),
      pill: low || l.isEmpty ? null : Btn('Newest', () { setState(() => low = true); down(); }, icon: LucideIcons.arrowDown),
      bottom: [Expanded(child: Column(mainAxisSize: MainAxisSize.min, children: on || ear == 921600 ? [
        Chips<String>({if (b.runs) 'job.stop': 'Stop the job', 'status': 'status', 'hello': 'hello', if (on) for (final o in const ['wifi.survey', 'ble.scan', 'rfid.scan', 'rfid.read', 'radio.update']) if (o == 'radio.update' || b.knows(o)) o: o}, '', run, pad: 0), const SizedBox(height: 6),
        Row(spacing: 8, children: [
          Expanded(child: Field(controller: type, hint: 'wifi.survey channels=[1,6]', data: true, onSubmit: run)),
          Tap(LucideIcons.history, 'Earlier command', past.isEmpty ? null : older),
          Btn('Send', () => run(type.text), busy: busy),
        ]),
      ] : [Row(spacing: 8, children: [
        Btn('Connect', here ? () => _do(b.open) : null, wide: true, busy: busy), Btn('Just listen', here && ear == null ? () => listen(115200) : null, kind: Kind.outline, wide: true),
      ])]))],
      children: [
        if (l.isEmpty) Empty(LucideIcons.cable, here ? 'Nothing yet' : 'Plug in the board', here ? 'Lines show up here as they cross the cable. “Just listen” also shows a board without the Backchatter firmware.' : 'Connect its USB-C port to the phone.'),
        for (final r in l) _Said(r, as: as, onTap: () => context.go(_MessagePage(r, as))),
      ],
    );
  }
}
/// One message: its fields, and every byte it is made of.
class _MessagePage extends StatefulWidget {
  const _MessagePage(this.r, this.as);
  final Rec r;
  final String as;
  @override
  State<_MessagePage> createState() => _MessagePageState();
}

class _MessagePageState extends State<_MessagePage> {
  late String as = widget.as == 'plain' ? 'hex' : widget.as;
  @override
  Widget build(BuildContext context) => LabGate(title: 'Message', why: 'Shows what crossed the board’s cable.', build: (chip) {
    final r = widget.r, raw = r['raw'] as Uint8List, whole = const {'in', 'out', 'log'}.contains(r['kind']), f = whole ? fields('${r['text']}') : const <(String, String)>[];
    return Page(title: _who(r['kind']), actions: [chip], children: [
      Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 6), child: Text(_stamp(r), style: mono(13, c: context.t.dim))),
      if (f.isNotEmpty) Facts(f, first: true) else Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 8), child: SelectableText('${r['text']}', style: mono(13.5, c: context.t.ink))),
      const Head('Bytes'),
      Chips(_forms, as, (v) => setState(() => as = v)), const SizedBox(height: 6),
      Bits(whole ? opened(raw) : [Bit(r['kind'] == 'noise' ? 'The first bytes' : 'The line', raw)], as),
      if (whole) const Note('On the cable, each message is packed so that no zero is inside it, and a zero ends it. These are the bytes after unpacking.'),
      if (r['kind'] == 'noise') const Note('A chip that talks at another speed looks like this. Try listening at 115200 baud, then restart the board.'),
      if (r['quiet'] == true && (raw.length > 1 && (raw[1] == 0x10 || raw[1] == 0x11))) const Note('The last one of that second. The others are only counted.'),
    ]);
  });
}
