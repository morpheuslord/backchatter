import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';

import 'figures.dart';
import 'live.dart';
import 'phone.dart';
import 'previews.dart';
import 'settings.dart';
import 'tool_pages.dart';
import 'ui.dart';
import 'words.dart';

/// run: looks once, or scans until stopped. live: can also keep watching until switched off. open: has a page of its own.
enum Mode { run, live, open }

class Tool {
  const Tool(this.id, this.icon, this.name, this.tells, {this.mode = Mode.run, this.time = '', this.lab = false});
  final String id, name, tells, time;
  final IconData icon;
  final Mode mode;
  final bool lab;
}

const groups = <(String, List<Tool>)>[
  ('Around you', [
    Tool('nfc', LucideIcons.nfc, 'NFC tags and cards', 'Hold one to the phone to read and keep it', mode: Mode.open),
    Tool('rfid', LucideIcons.radio, 'RFID and radio', 'Read 13.56 MHz tags and cards, and what each band needs', mode: Mode.open),
    Tool('wifi', LucideIcons.wifi, 'Wi-Fi', 'Which networks are near, and which ones copy another’s name'),
    Tool('ble', LucideIcons.bluetooth, 'Bluetooth', 'Which devices are near, and whether a tag follows you'),
    Tool('cell', LucideIcons.radioTower, 'Cell towers', 'Which tower you use, and whether it behaves oddly', mode: Mode.live),
    Tool('sat', LucideIcons.satellite, 'Satellites', 'What the phone hears, and whether your position is faked'),
    Tool('sound', LucideIcons.ear, 'Sound beacons', 'Sounds above your hearing that shops and ads use to spot phones'),
    Tool('magnet', LucideIcons.magnet, 'Magnets', 'Finds magnets and wiring behind a wall or under a table'),
  ]),
  ('Your networks', [
    Tool('home', LucideIcons.houseWifi, 'Home network', 'What is on your Wi-Fi, and which doors are open'),
    Tool('honey', LucideIcons.doorOpen, 'Honeypot', 'Pretends to be a router and a camera, so a scanner shows itself', mode: Mode.live),
    Tool('link', LucideIcons.link, 'Links and QR', 'Where a link ends up, before you open it', mode: Mode.open),
    Tool('console', LucideIcons.squareTerminal, 'Console', 'Type a question instead of tapping for it', mode: Mode.open),
  ]),
  ('This phone', [
    Tool('posture', LucideIcons.listChecks, 'Phone checkup', '11 settings that decide how open this phone is', time: '3 s'),
    Tool('integrity', LucideIcons.cpu, 'Device proof', 'A signed answer from the chip that the system is untouched', time: '5 s'),
    Tool('calls', LucideIcons.phoneForwarded, 'Calls and SIM', 'Asks your operator whether your calls go to someone else', time: '30 s'),
    Tool('notif', LucideIcons.bellRing, 'Notifications', 'Who interrupts you, and when', mode: Mode.open),
    Tool('files', LucideIcons.bird, 'Planted files', 'Files that tell you when something opens them', mode: Mode.open),
  ]),
  ('An app', [
    Tool('accept', LucideIcons.lockOpen, 'Readable apps', 'Which apps would let Backchatter read their traffic, and which need a test copy'),
    Tool('inspect', LucideIcons.packageOpen, 'Package', 'Trackers, permissions, signer and open doors inside an app', mode: Mode.open),
    Tool('quarantine', LucideIcons.box, 'Quarantine', 'A separate space for an app you don’t trust', mode: Mode.open),
  ]),
];
final every = [for (final (_, l) in groups) ...l, ...lab];
Tool toolOf(String id) => every.firstWhere((t) => t.id == id, orElse: () => Tool(id, LucideIcons.wrench, id, ''));

/// Runs tools and remembers what each found last, for every screen that shows it.
class Kit extends ChangeNotifier {
  Kit._() {
    Phone.it.about('runs').addListener(load);
    Phone.it.said.stream.listen((m) { if (m['new'] == 'run' && busy.containsKey(m['tool'])) { beat++; busy[m['tool'] as String] = {...busy[m['tool']]!, ...m}; notifyListeners(); } });
  }
  static final it = Kit._();
  Map<String, Rec> last = {};
  /// Counts what running tools said, so a screen knows a repeated number from an old one.
  int beat = 0;
  final busy = <String, Rec>{};
  List<Rec> findings = [];
  Set<String> guards = {};

  /// What tiles of tools with a page of their own draw, read only while the grid is open.
  final side = <String, Rec>{};
  Rec _notices = const {};
  DateTime? _asked;
  Future<void> pictures() async {
    final l = await Future.wait([Phone.rows('visits', 'honey'), Phone.rows('planted'), Phone.rows('visits', 'files'), Phone.rows('nfc.list')]);
    final read = await Phone.row('nfc.latest').catchError((_) => null);
    // Android takes its time over a week of events, so they are read at most every 5 minutes.
    if (_asked == null || DateTime.now().difference(_asked!).inMinutes >= 5) { _asked = DateTime.now(); _notices = await Phone.row('notices') ?? const {}; }
    final n = _notices;
    final now = DateTime.now(), from = DateTime(now.year, now.month, now.day).millisecondsSinceEpoch, times = [for (final x in n['times'] as List? ?? const []) if ((x as int) >= from) x];
    side
      ..['honey'] = {'visits': l[0], 'n': l[0].where((v) => (v['at'] as int) > now.millisecondsSinceEpoch - 86400000).length}
      ..['files'] = {'files': l[1], 'visits': l[2], 'n': l[1].length}
      ..['notif'] = {'times': times, 'n': times.length, 'on': n['on']};
    if (l[3].isNotEmpty) side['nfc'] = {'n': l[3].length};
    // The RFID tile draws its real latest 13.56 MHz read, and counts the shared library.
    side['rfid'] = {'n': l[3].length, if (read?['mark'] != null) 'mark': read!['mark'], if (read?['map'] != null) 'map': read!['map']};
    notifyListeners();
  }

  int get open => findings.where((f) => f['settled'] == null).length;

  Future<void> load() async {
    last = {for (final r in await Phone.rows('last')) r['tool'] as String: {...r, 'data': jsonDecode(r['data'] as String? ?? '{}')}};
    findings = await Phone.rows('findings');
    guards = {...?(await Phone.ask<List>('guards'))?.cast<String>()};
    notifyListeners();
  }

  Rec data(String id) => Rec.from(last[id]?['data'] as Map? ?? const {});

  Future<void> stop(String id) => Phone.ask('stop', id);

  /// A scan whose page is closed goes on for 3 minutes, in case the owner only looks something up.
  final _left = <String, Timer>{};
  final _open = <String, int>{};
  void _stay(String id) => _left.remove(id)?.cancel();
  void enter(String id) { _open[id] = (_open[id] ?? 0) + 1; _stay(id); }
  void leave(String id) { if ((_open[id] = (_open[id] ?? 1) - 1) < 1 && busy.containsKey(id)) _left[id] = Timer(const Duration(minutes: 3), () => Phone.ask('stop', '$id left')); }

  final _asking = <String>{};
  Future<Rec?> run(BuildContext context, String id, {Rec args = const {}}) async {
    if (busy.containsKey(id)) { await stop(id); return null; }
    if (!_asking.add(id)) return null;
    try { return await _run(context, id, args); } finally { _asking.remove(id); }
  }

  Future<Rec?> _run(BuildContext context, String id, Rec args) async {
    if (await Phone.ask<bool>('allow', id) != true) {
      if (context.mounted) ScaffoldMessenger.of(context)..hideCurrentSnackBar()..showSnackBar(SnackBar(content: const Text('It needs the permission Android asked for'), action: SnackBarAction(label: 'Settings', onPressed: () => Phone.ask('settings', 'app:app.backchatter'))));
      return null;
    }
    busy[id] = {'from': stamp(), 'for': ?args['for']};
    notifyListeners();
    try {
      final r = await Phone.row('tool', {'tool': id, 'args': args});
      await load();
      return r == null ? null : {...r, 'data': jsonDecode(r['data'] as String)};
    } on PlatformException catch (e) {
      if (context.mounted) context.say(e.code == 'cant' ? e.message! : 'It didn’t work: ${e.message ?? 'no reason given'}');
      return null;
    } finally { busy.remove(id); _stay(id); notifyListeners(); }
  }

  Future<void> guard(BuildContext context, String id, bool on) async {
    if (on && await Phone.ask<bool>('allow', id) != true) return;
    await Phone.ask('guard', {'tool': id, 'on': on});
    await load();
  }
}

String ago(int ms) {
  final d = DateTime.now().millisecondsSinceEpoch - ms;
  return d < 60000 ? 'Just now' : d < 3600000 ? '${d ~/ 60000} min ago' : d < 20 * 3600000 ? clock2(ms) : day(ms);
}
String clock2(int ms) { final d = DateTime.fromMillisecondsSinceEpoch(ms); return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}'; }

class ToolsPage extends StatefulWidget {
  const ToolsPage({super.key});
  @override
  State<ToolsPage> createState() => _ToolsPageState();
}

class _ToolsPageState extends State<ToolsPage> {
  int tab = 0;
  String find = '', show = 'open';
  List<Rec> runs = const [];
  @override
  void initState() { super.initState(); Kit.it.load(); Kit.it.pictures(); _runs(); Phone.it.about('runs').addListener(_runs); }
  @override
  void dispose() { Phone.it.about('runs').removeListener(_runs); super.dispose(); }
  Future<void> _runs() async { Kit.it.pictures(); final r = await Phone.rows('runs'); if (mounted) setState(() => runs = r); }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Kit.it, builder: (context, _) {
    final k = Kit.it;
    return Page(
      title: 'Tools', root: true, refresh: () async { await k.load(); await k.pictures(); }, actions: [Tap(LucideIcons.settings, 'Settings', () => context.go(const SettingsPage()))],
      tabs: Tabs([('Tools', null), ('Findings', k.open == 0 ? null : k.open), ('History', null)], tab, (i) => setState(() => tab = i)),
      children: switch (tab) { 0 => tools(k), 1 => findings(k), _ => history() },
    );
  });

  List<Widget> tools(Kit k) {
    bool hit(Tool t) => find.isEmpty || '${t.name} ${t.tells} ${k.last[t.id]?['result'] ?? ''}'.toLowerCase().contains(find);
    return [
      Padding(padding: const EdgeInsets.fromLTRB(12, 10, 12, 2), child: Field(hint: 'Find a tool or a result', icon: LucideIcons.search, onChanged: (v) => setState(() => find = v.trim().toLowerCase()))),
      if (find.isEmpty && (k.guards.isNotEmpty || k.busy.isNotEmpty)) running(k),
      if (find.isEmpty) ...[const Head('Sweeps', top: 12), const Sweeps()],
      for (final (name, l) in [...groups, ('Lab', lab)]) if (l.any(hit)) ...[
        Head(name, note: name == 'Lab' ? 'Not yet tried on real hardware' : null, top: 20),
        Grid(l.where(hit).toList()),
      ],
    ];
  }

  Widget running(Kit k) {
    final t = context.t, l = {...k.busy.keys, ...k.guards}.map(toolOf).toList();
    return SingleChildScrollView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), child: Row(children: [
      Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: Text('${l.length} running', style: sans(13, c: t.dim))),
      for (final x in l) InkWell(onTap: () => openTool(context, x), child: Container(height: 44, padding: const EdgeInsets.symmetric(horizontal: 8), child: Row(children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: t.ok, shape: BoxShape.circle)), const SizedBox(width: 6), Text(x.name, style: sans(13, w: 600, c: t.ink)),
        if (k.busy[x.id]?['part'] case final num p) Text('  ${(p * 100).round()}%', style: mono(13, c: t.dim)),
      ]))),
    ]));
  }

  List<Widget> findings(Kit k) {
    final l = k.findings.where((f) => show == 'open' ? f['settled'] == null : f['settled'] == show).toList();
    return [
      const SizedBox(height: 8),
      Chips(const {'open': 'Open', 'ok': 'Accepted', 'done': 'Fixed'}, show, (v) => setState(() => show = v)),
      const SizedBox(height: 6),
      for (final f in l) Line(lead: Icon(toolOf(f['tool'] as String).icon, size: 20, color: context.t.state(f['state'] as String)), title: f['title'] as String, lines: 2, sub: '${toolOf(f['tool'] as String).name}. Since ${day(f['first'] as int) == 'Today' ? hm(f['first'] as int) : uncap(day(f['first'] as int))}', onTap: () => finding(context, f)),
      if (l.isEmpty) Empty(LucideIcons.circleCheck, show == 'open' ? 'Nothing open' : 'Nothing here', show == 'open' ? 'When a tool finds something, it waits here until you settle it.' : 'Findings you settle move here.'),
    ];
  }

  List<Widget> history() {
    final t = context.t, before = <String, Object?>{}, same = <Object?>{};
    for (final r in runs.reversed) { if (before[r['tool']] == r['result']) same.add(r['id']); before[r['tool'] as String] = r['result']; }
    String? d;
    return [
      for (final r in runs) ...[
        if (day(r['at'] as int) != d) Head(d = day(r['at'] as int), top: 14),
        InkWell(
          onTap: () => openTool(context, toolOf(r['tool'] as String), run: r['id'] as int),
          child: Container(
            constraints: const BoxConstraints(minHeight: 52), padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7), decoration: BoxDecoration(border: Border(top: BorderSide(color: t.line, width: .8))),
            child: Row(children: [
              ConstrainedBox(constraints: const BoxConstraints(minWidth: 50), child: Text(clock2(r['at'] as int), style: mono(13, c: t.dim))), const SizedBox(width: 4),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(toolOf(r['tool'] as String).name, style: sans(14.5, w: 500, c: t.ink)), Text('${r['result']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: sans(12.5, c: t.state(r['state'] as String)))])),
              if (same.contains(r['id'])) Padding(padding: const EdgeInsets.only(left: 8), child: Text('Same', style: mono(13, c: t.dim))),
            ]),
          ),
        ),
      ],
      if (runs.isEmpty) const Empty(LucideIcons.history, 'No runs yet', 'Every run is kept here for 3 months.'),
    ];
  }
}

Future<void> finding(BuildContext context, Rec f) => sheet(context, f['title'] as String, (c) {
  Future<void> settle(String? as) async { Navigator.pop(c); await Phone.ask('settle', {'key': f['key'], 'as': as}); await Kit.it.load(); }
  return [
    Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text(f['detail'] as String, style: sans(14.5, c: c.t.ink))),
    Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 8), child: Text(f['advice'] as String, style: sans(14.5, c: c.t.ink))),
    Facts([('First seen', when(f['first'] as int)), ('Last seen', when(f['last'] as int))]),
    Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 0), child: Row(children: [Btn('Open ${toolOf(f['tool'] as String).name}', () { Navigator.pop(c); openTool(context, toolOf(f['tool'] as String)); }, wide: true)])),
    Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: Row(spacing: 8, children: f['settled'] != null ? [Btn('Open again', () => settle(null), kind: Kind.outline, wide: true)] : [Btn('Accept', () => settle('ok'), kind: Kind.outline, wide: true), Btn('Mark as fixed', () => settle('done'), kind: Kind.outline, wide: true)])),
  ];
});

class Grid extends StatelessWidget {
  const Grid(this.tools, {super.key});
  final List<Tool> tools;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 10, children: [
      // Large text on a narrow screen needs the whole width for a name.
      if (MediaQuery.sizeOf(context).width / MediaQuery.textScalerOf(context).scale(1) < 270) for (final x in tools) Tile(x)
      else for (var i = 0; i < tools.length; i += 2) IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 10, children: [Expanded(child: Tile(tools[i])), Expanded(child: i + 1 < tools.length ? Tile(tools[i + 1]) : const SizedBox())])),
    ]),
  );
}

/// A tool with its latest result drawn on it. The corner runs it, or keeps it on.
class Tile extends StatelessWidget {
  const Tile(this.tool, {super.key});
  final Tool tool;

  /// What tools with a page of their own say when they have nothing to report.
  String _idle(Kit k) {
    final s = k.side[tool.id] ?? const {}, n = (s['n'] as int?) ?? 0;
    return switch (tool.id) {
      'nfc' => n == 0 ? 'Hold one to the phone' : '$n kept', 'notif' => s['on'] == false ? 'Needs usage access' : '$n today', 'files' => n == 0 ? 'None planted' : '$n planted',
      'honey' => n > 0 ? many(n, 'visit') : k.guards.contains('honey') ? 'On, no visits' : 'Off', 'link' => 'Paste or scan one', 'console' => 'Ask with a command', 'inspect' => 'Pick an app', 'quarantine' => 'For apps you don’t trust',
      _ => tool.mode == Mode.live ? (k.guards.contains(tool.id) ? 'On' : 'Off') : tool.mode == Mode.run ? 'Not run yet' : tool.tells,
    };
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t, k = Kit.it, r = k.last[tool.id], busy = k.busy[tool.id], on = k.guards.contains(tool.id);
    final words = busy != null ? [if (haul(tool.id, busy) case final n when n.isNotEmpty) n else 'Running', if (scans.contains(tool.id)) 'tap to watch'].join(', ') : r?['result'] as String? ?? _idle(k), bad = r == null && tool.id == 'honey' && (k.side['honey']?['n'] as int? ?? 0) > 0;
    final time = r == null || busy != null ? null : on ? 'Now' : day(r['at'] as int) == 'Today' ? hm(r['at'] as int) : day(r['at'] as int);
    final corner = tool.mode == Mode.run ? Tap(busy == null ? LucideIcons.play : LucideIcons.square, busy == null ? 'Run ${tool.name}' : 'Stop ${tool.name}', () => busy == null && scans.contains(tool.id) ? context.go(RunPage(tool, start: true)) : k.run(context, tool.id), size: 19)
        : tool.mode == Mode.live ? Tap(LucideIcons.power, on ? 'Turn ${tool.name} off' : 'Turn ${tool.name} on', () => k.guard(context, tool.id, !on), size: 19, color: on ? t.ok : t.dim) : null;
    return Semantics(
      button: true, label: '${tool.name}. $words',
      child: Material(
        color: Colors.transparent, clipBehavior: Clip.antiAlias, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: BorderSide(color: t.p3)),
        child: InkWell(
          onTap: () => openTool(context, tool),
          child: Stack(children: [
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Container(height: 96, decoration: BoxDecoration(color: t.p1, border: Border(bottom: BorderSide(color: t.p3))), child: Stack(children: [
                Positioned.fill(child: RepaintBoundary(child: CustomPaint(painter: Preview(tool.id, busy != null && busy.keys.any(const {'nets', 'devices', 'towers', 'sats', 'bars', 'values', 'checks'}.contains) ? busy : r == null ? k.side[tool.id] ?? const {} : {...k.data(tool.id), 'state': r['state']}, t, on)))),
                if (busy != null) Positioned(left: 0, right: 0, bottom: 0, child: LinearProgressIndicator(value: (busy['part'] as num?)?.toDouble(), minHeight: 3, color: t.ink, backgroundColor: t.p3)),
              ])),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Padding(padding: EdgeInsets.only(right: corner == null ? 0 : 28), child: Text(tool.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(14, w: 600, c: t.ink))),
                  const SizedBox(height: 3),
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(child: Text(words, maxLines: 2, overflow: TextOverflow.ellipsis, style: sans(12.5, c: bad ? t.stop : r == null || busy != null ? t.dim : t.state(r['state'] as String)))),
                    if (time != null) Padding(padding: const EdgeInsets.only(left: 6), child: Text(time, style: sans(12.5, c: t.dim))),
                  ]),
                ]),
              ),
            ]),
            if (corner != null) Positioned(right: 0, top: 93, child: corner),
          ]),
        ),
      ),
    );
  }
}

// ---------- sweeps ----------

const sweeps = [
  ('New room', 'Hotel, rental or meeting room', ['wifi', 'ble', 'sound', 'cell']),
  ('Before joining a Wi-Fi', 'Copies and odd towers', ['wifi', 'cell']),
  ('Someone had my phone', 'Border, repair shop or a lost hour', ['posture', 'integrity', 'calls']),
  ('Travel day', 'Tags, towers and position', ['ble', 'cell', 'sat']),
];

class Sweeps extends StatelessWidget {
  const Sweeps({super.key});
  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Row(spacing: 10, children: [
      for (final (name, why, l) in sweeps) SizedBox(width: 168, child: Box(onTap: () => context.go(SweepPage(name, why, l)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(14, w: 600, c: context.t.ink)), Text('${l.length} checks', style: sans(12.5, c: context.t.dim)), const SizedBox(height: 8),
        Row(spacing: 12, children: [for (final i in l) Icon(toolOf(i).icon, size: 17)]),
      ]))),
    ]),
  );
}

class SweepPage extends StatefulWidget {
  const SweepPage(this.name, this.why, this.tools, {super.key});
  final String name, why;
  final List<String> tools;
  @override
  State<SweepPage> createState() => _SweepPageState();
}

/// How long a sweep gives each scan. On its own page a scan goes on until stopped.
const _short = {'wifi': 12, 'ble': 15, 'sound': 15, 'cell': 10, 'sat': 45, 'home': 60};

class _SweepPageState extends State<SweepPage> {
  final done = <String, Rec?>{};
  String? now;
  bool ended = false;
  Future<void> go() async {
    setState(() { done.clear(); ended = false; });
    for (final t in widget.tools) {
      if (!mounted || ended) break;
      setState(() => now = t);
      // One that's still going from its own page ends first, and keeps what it has.
      if (Kit.it.busy.containsKey(t)) { await Kit.it.stop(t); for (var i = 0; i < 40 && Kit.it.busy.containsKey(t); i++) { await Future<void>.delayed(const Duration(milliseconds: 100)); } }
      if (!mounted) return;
      final r = await Kit.it.run(context, t, args: {'for': ?_short[t]});
      if (mounted) setState(() => done[t] = r);
    }
    if (mounted) setState(() => now = null);
  }
  @override
  void dispose() { ended = true; if (now != null) Kit.it.stop(now!); super.dispose(); }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Kit.it, builder: (context, _) => Page(
    title: widget.name, bottom: [now == null ? Btn(done.isEmpty ? 'Start' : 'Run again', go, icon: LucideIcons.play, wide: true) : Btn('Stop', () { ended = true; Kit.it.stop(now!); }, icon: LucideIcons.square, kind: Kind.stop, wide: true)],
    children: [
      Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('${widget.why}. Each scan gets a few seconds here. Open a tool to let it go on.', style: sans(14, c: context.t.dim))),
      for (final t in widget.tools) _row(context, t),
    ],
  ));

  Widget _row(BuildContext context, String t) {
    final d = Kit.it.busy[t], n = d == null ? '' : haul(t, d), part = (d?['part'] as num?)?.toDouble() ?? (_short[t] == null || d == null ? null : ((stamp() - (d['from'] as int)) / 1000 / _short[t]!).clamp(0, 1).toDouble());
    return Line(
      icon: toolOf(t).icon, title: toolOf(t).name, onTap: () => openTool(context, toolOf(t)),
      sub: now == t ? [if (n.isNotEmpty) n, if (d != null) doing(t, d) else 'Starting'].join('. ') : done.containsKey(t) ? (done[t]?['result'] as String?) ?? 'Skipped' : toolOf(t).tells, subColor: done[t] == null || now == t ? null : context.t.state(done[t]!['state'] as String),
      end: now == t ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, value: part)) : null,
    );
  }
}

// ---------- one tool ----------

void openTool(BuildContext context, Tool t, {int? run}) => context.go(pageOf(t) ?? RunPage(t, run: run));

/// A tool that looks once, or a scan that goes on until stopped: its picture, what it has found, and the button that runs it.
class RunPage extends StatefulWidget {
  const RunPage(this.tool, {super.key, this.run, this.start = false});
  final Tool tool;
  final int? run;
  /// Opened with the play button, so it starts by itself.
  final bool start;
  @override
  State<RunPage> createState() => _RunPageState();
}

class _RunPageState extends State<RunPage> {
  Rec? old;
  @override
  void initState() {
    super.initState();
    Kit.it.enter(widget.tool.id);
    if (widget.run != null) { Phone.row('ran', widget.run).then((r) { if (mounted && r != null) setState(() => old = {...r, 'data': jsonDecode(r['data'] as String? ?? '{}')}); }); } else { Kit.it.load(); }
    if (widget.start) WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted && !Kit.it.busy.containsKey(widget.tool.id)) Kit.it.run(context, widget.tool.id); });
  }
  @override
  void dispose() { Kit.it.leave(widget.tool.id); super.dispose(); }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Kit.it, builder: (context, _) {
    final k = Kit.it, tool = widget.tool, t = context.t, r = old ?? k.last[tool.id], busy = k.busy[tool.id], on = k.guards.contains(tool.id), scan = scans.contains(tool.id);
    final data = {...Rec.from(r?['data'] as Map? ?? const {}), 'at': r?['at']}, secs = data['secs'] as int? ?? 0, paused = tool.id == 'home' ? 0 : data['paused'] as int? ?? 0;
    final go = Btn(busy != null ? 'Stop' : scan ? 'Start' : tool.time.isEmpty ? 'Run' : 'Run, ${tool.time}', () async { setState(() => old = null); await k.run(context, tool.id); }, icon: busy == null ? LucideIcons.play : LucideIcons.square, kind: busy == null ? Kind.solid : Kind.stop, wide: !scan);
    return Page(
      title: tool.name, actions: [Tap(LucideIcons.history, 'Earlier runs', () => context.go(RunsPage(tool)))],
      tabs: busy == null ? null : LiveBar(tool.id, busy),
      bottom: scan ? dock(context, tool, busy != null ? 'Scanning' : r == null ? 'Not used yet' : ago(r['at'] as int), go) : [go],
      children: [
        // Each keeps its place while a scan starts and ends, so that the parts below don't lose their tab.
        tool.mode == Mode.live ? Line(title: 'Keep watching', sub: on ? 'Looks every minute and warns you' : 'Looks every minute, also while you use other apps', end: Toggle(on, (v) => k.guard(context, tool.id, v), name: 'Keep watching')) : const SizedBox(),
        r == null || busy != null ? const SizedBox() : Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(r['result'] as String, style: sans(21, w: 600, c: r['state'] == 'none' || r['state'] == 'ok' ? t.ink : t.state(r['state'] as String))),
            Text([ago(r['at'] as int), if (secs > 0) 'scanned for ${clock(secs * 1000)}', if (paused > 2) 'paused for ${span(paused)}'].join(', '), style: sans(13, c: t.dim)),
            if (data['why'] != null) Text('${data['why']}.', style: sans(13, c: t.dim)),
          ]),
        ),
        if (r == null && busy == null) Empty(tool.icon, tool.name, '${tool.tells}.'),
        ...bodyOf(context, tool.id, busy == null ? data : {...busy, 'live': true}),
        for (final f in k.findings) if (f['tool'] == tool.id && f['settled'] == null) Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Box(fill: true, onTap: () => finding(context, f), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(LucideIcons.circleAlert, size: 18, color: t.state(f['state'] as String)), const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(f['title'] as String, style: sans(14.5, w: 600, c: t.ink)), const SizedBox(height: 2), Text(f['advice'] as String, style: sans(13.5, c: t.ink))])),
          ])),
        ),
        if (scan && (busy != null || r == null)) say(context, ends(tool.id), top: 14),
      ],
    );
  });
}

double dbm(num level) => ((level + 100) / 60).clamp(0.02, 1).toDouble();
Widget strength(BuildContext c, num level) => Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, spacing: 2, children: [
  for (var i = 0; i < 4; i++) Container(width: 4, height: 5.0 + i * 4, color: dbm(level) * 4 > i + .3 ? c.t.ink : c.t.p3),
]);
int most(Iterable<num> l) => l.isEmpty ? 1 : max(1, l.reduce(max).ceil());
Widget appIcon(String pkg) => AppIcon(pkg);
