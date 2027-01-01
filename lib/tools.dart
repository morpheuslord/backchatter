import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';

import 'figures.dart';
import 'phone.dart';
import 'previews.dart';
import 'settings.dart';
import 'tool_pages.dart';
import 'ui.dart';
import 'words.dart';

/// run: looks once. live: stays on until switched off. open: has a page of its own.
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
    Tool('rfid', LucideIcons.radio, 'RFID and radio', 'Every band, and what this phone hears on it', mode: Mode.open),
    Tool('wifi', LucideIcons.wifi, 'Wi-Fi', 'Which networks are near, and which ones copy another’s name', time: '10 s'),
    Tool('ble', LucideIcons.bluetooth, 'Bluetooth', 'Which devices are near, and whether a tag follows you', time: '12 s'),
    Tool('cell', LucideIcons.radioTower, 'Cell towers', 'Which tower you use, and whether it behaves oddly', mode: Mode.live, time: '5 s'),
    Tool('sat', LucideIcons.satellite, 'Satellites', 'What the phone hears, and whether your position is faked', time: '1 min, best outdoors'),
    Tool('sound', LucideIcons.ear, 'Sound beacons', 'Sounds above your hearing that shops and ads use to spot phones', time: '15 s'),
    Tool('magnet', LucideIcons.magnet, 'Magnets', 'Finds magnets and wiring behind a wall or under a table', time: 'until you stop'),
  ]),
  ('Your networks', [
    Tool('home', LucideIcons.houseWifi, 'Home network', 'What is on your Wi-Fi, and which doors are open', time: '1 min'),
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
    Phone.it.said.stream.listen((m) { if (m['new'] == 'run' && busy.containsKey(m['tool'])) { busy[m['tool'] as String] = {...busy[m['tool']]!, ...m}; notifyListeners(); } });
  }
  static final it = Kit._();
  Map<String, Rec> last = {};
  final busy = <String, Rec>{};
  List<Rec> findings = [];
  Set<String> guards = {};
  int get open => findings.where((f) => f['settled'] == null).length;

  Future<void> load() async {
    last = {for (final r in await Phone.rows('last')) r['tool'] as String: {...r, 'data': jsonDecode(r['data'] as String? ?? '{}')}};
    findings = await Phone.rows('findings');
    guards = {...?(await Phone.ask<List>('guards'))?.cast<String>()};
    notifyListeners();
  }

  Rec data(String id) => Rec.from(last[id]?['data'] as Map? ?? const {});

  Future<Rec?> run(BuildContext context, String id, {Rec args = const {}}) async {
    if (busy.containsKey(id)) { await Phone.ask('stop', id); return null; }
    if (await Phone.ask<bool>('allow', id) != true) {
      if (context.mounted) ScaffoldMessenger.of(context)..hideCurrentSnackBar()..showSnackBar(SnackBar(content: const Text('It needs the permission Android asked for'), action: SnackBarAction(label: 'Settings', onPressed: () => Phone.ask('settings', 'app:app.backchatter'))));
      return null;
    }
    busy[id] = {};
    notifyListeners();
    try {
      final r = await Phone.row('tool', {'tool': id, 'args': args});
      await load();
      return r == null ? null : {...r, 'data': jsonDecode(r['data'] as String)};
    } on PlatformException catch (e) {
      if (context.mounted) context.say(e.code == 'cant' ? e.message! : 'It didn’t work: ${e.message ?? 'no reason given'}');
      return null;
    } finally { busy.remove(id); notifyListeners(); }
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
  void initState() { super.initState(); Kit.it.load(); _runs(); Phone.it.about('runs').addListener(_runs); }
  @override
  void dispose() { Phone.it.about('runs').removeListener(_runs); super.dispose(); }
  Future<void> _runs() async { final r = await Phone.rows('runs'); if (mounted) setState(() => runs = r); }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Kit.it, builder: (context, _) {
    final k = Kit.it;
    return Page(
      title: 'Tools', root: true, refresh: k.load, actions: [Tap(LucideIcons.settings, 'Settings', () => context.go(const SettingsPage()))],
      tabs: Tabs([('Tools', null), ('Findings', k.open == 0 ? null : k.open), ('History', null)], tab, (i) => setState(() => tab = i)),
      children: switch (tab) { 0 => tools(k), 1 => findings(k), _ => history() },
    );
  });

  List<Widget> tools(Kit k) {
    bool hit(Tool t) => find.isEmpty || '${t.name} ${t.tells} ${k.last[t.id]?['result'] ?? ''}'.toLowerCase().contains(find);
    return [
      Padding(padding: const EdgeInsets.fromLTRB(12, 10, 12, 2), child: Field(hint: 'Find a tool or a result', icon: LucideIcons.search, onChanged: (v) => setState(() => find = v.trim().toLowerCase()))),
      if (find.isEmpty) ...[const Head('Sweeps', top: 14), const Sweeps()],
      for (final (name, l) in [...groups, ('Lab', lab)]) if (l.any(hit)) ...[
        Head(name, note: name == 'Lab' ? 'Not yet tried on real hardware' : null, top: 20),
        Grid(l.where(hit).toList()),
      ],
    ];
  }

  List<Widget> findings(Kit k) {
    final l = k.findings.where((f) => show == 'open' ? f['settled'] == null : f['settled'] == show).toList();
    return [
      const SizedBox(height: 8),
      Chips(const {'open': 'Open', 'ok': 'Accepted', 'done': 'Fixed'}, show, (v) => setState(() => show = v)),
      const SizedBox(height: 6),
      for (final f in l) Line(icon: toolOf(f['tool'] as String).icon, title: f['title'] as String, lines: 2, sub: '${toolOf(f['tool'] as String).name}, ${ago(f['last'] as int).toLowerCase()}', subColor: context.t.state(f['state'] as String), onTap: () => finding(context, f)),
      if (l.isEmpty) Empty(LucideIcons.circleCheck, show == 'open' ? 'Nothing open' : 'Nothing here', show == 'open' ? 'When a tool finds something, it waits here until you settle it.' : 'Findings you settle move here.'),
    ];
  }

  List<Widget> history() {
    String? d;
    return [
      for (final r in runs) ...[
        if (day(r['at'] as int) != d) Head(d = day(r['at'] as int), top: 14),
        Line(lead: Text(clock2(r['at'] as int), softWrap: false, overflow: TextOverflow.visible, style: mono(11.5, c: context.t.dim)), title: toolOf(r['tool'] as String).name, sub: r['result'] as String?, subColor: context.t.state(r['state'] as String), onTap: () => openTool(context, toolOf(r['tool'] as String), run: r['id'] as int)),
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
    child: Column(spacing: 10, children: [
      for (var i = 0; i < tools.length; i += 2) IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 10, children: [Expanded(child: Tile(tools[i])), Expanded(child: i + 1 < tools.length ? Tile(tools[i + 1]) : const SizedBox())])),
    ]),
  );
}

/// A tool with its latest result drawn on it. The corner runs it, or keeps it on.
class Tile extends StatelessWidget {
  const Tile(this.tool, {super.key});
  final Tool tool;
  @override
  Widget build(BuildContext context) {
    final t = context.t, k = Kit.it, r = k.last[tool.id], busy = k.busy[tool.id], on = k.guards.contains(tool.id);
    final words = busy != null ? 'Running' : r?['result'] as String? ?? (tool.mode == Mode.live ? (on ? 'On' : 'Off') : tool.lab ? labWord(tool.id) : tool.mode == Mode.open ? '' : 'Not run yet');
    return Semantics(
      button: true, label: '${tool.name}. $words',
      child: Material(
        color: Colors.transparent, clipBehavior: Clip.antiAlias, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: BorderSide(color: t.line)),
        child: InkWell(
          onTap: () => openTool(context, tool),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Container(height: 96, color: t.p1, child: Stack(children: [
              Positioned.fill(child: r == null && tool.mode != Mode.open && !tool.lab ? Center(child: Icon(tool.icon, size: 30, color: t.faint)) : CustomPaint(painter: Preview(tool.id, k.data(tool.id), t, on))),
              if (busy != null) Positioned(left: 0, right: 0, bottom: 0, child: LinearProgressIndicator(value: (busy['part'] as num?)?.toDouble(), minHeight: 3, color: t.ink, backgroundColor: t.p3)),
            ])),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 2, 2, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(height: 42, child: Row(children: [
                  Expanded(child: Text(tool.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(14.5, w: 600, c: t.ink))),
                  if (tool.mode == Mode.run) Tap(busy == null ? LucideIcons.play : LucideIcons.square, busy == null ? 'Run ${tool.name}' : 'Stop ${tool.name}', () => k.run(context, tool.id), size: 19)
                  else if (tool.mode == Mode.live) Tap(LucideIcons.power, on ? 'Turn ${tool.name} off' : 'Turn ${tool.name} on', () => k.guard(context, tool.id, !on), size: 19, color: on ? t.ok : t.dim),
                ])),
                Padding(padding: const EdgeInsets.only(right: 10), child: Text(words.isEmpty ? tool.tells : words, maxLines: 2, overflow: TextOverflow.ellipsis, style: sans(12.5, c: r == null || busy != null ? t.dim : t.state(r['state'] as String)))),
                if (r != null && busy == null) Text(ago(r['at'] as int), style: sans(12, c: t.dim)),
              ]),
            ),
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

class _SweepPageState extends State<SweepPage> {
  final done = <String, Rec?>{};
  String? now;
  Future<void> go() async {
    setState(done.clear);
    for (final t in widget.tools) {
      if (!mounted) return;
      setState(() => now = t);
      final r = await Kit.it.run(context, t);
      if (mounted) setState(() => done[t] = r);
    }
    if (mounted) setState(() => now = null);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Kit.it, builder: (context, _) => Page(
    title: widget.name, bottom: [Btn(done.isEmpty ? 'Start' : 'Run again', go, icon: LucideIcons.play, wide: true, busy: now != null)],
    children: [
      Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text(widget.why, style: sans(14, c: context.t.dim))),
      for (final t in widget.tools) Line(
        icon: toolOf(t).icon, title: toolOf(t).name, onTap: () => openTool(context, toolOf(t)),
        sub: now == t ? 'Running' : done.containsKey(t) ? (done[t]?['result'] as String?) ?? 'Skipped' : toolOf(t).tells, subColor: done[t] == null ? null : context.t.state(done[t]!['state'] as String),
        end: now == t ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, value: (Kit.it.busy[t]?['part'] as num?)?.toDouble())) : null,
      ),
    ],
  ));
}

// ---------- one tool ----------

void openTool(BuildContext context, Tool t, {int? run}) => context.go(pageOf(t) ?? RunPage(t, run: run));

/// A tool that looks once: its picture, what it found, and the button that runs it.
class RunPage extends StatefulWidget {
  const RunPage(this.tool, {super.key, this.run});
  final Tool tool;
  final int? run;
  @override
  State<RunPage> createState() => _RunPageState();
}

class _RunPageState extends State<RunPage> {
  Rec? old;
  @override
  void initState() {
    super.initState();
    if (widget.run != null) { Phone.row('ran', widget.run).then((r) { if (mounted && r != null) setState(() => old = {...r, 'data': jsonDecode(r['data'] as String? ?? '{}')}); }); } else { Kit.it.load(); }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Kit.it, builder: (context, _) {
    final k = Kit.it, tool = widget.tool, t = context.t, r = old ?? k.last[tool.id], busy = k.busy[tool.id], on = k.guards.contains(tool.id);
    final data = Rec.from(r?['data'] as Map? ?? const {});
    return Page(
      title: tool.name,
      bottom: [
        Btn(busy == null ? (tool.time.isEmpty ? 'Run' : 'Run, ${tool.time}') : 'Stop', () async { setState(() => old = null); await k.run(context, tool.id); }, icon: busy == null ? LucideIcons.play : LucideIcons.square, kind: busy == null ? Kind.solid : Kind.stop, wide: true),
      ],
      children: [
        if (busy != null) LinearProgressIndicator(value: (busy['part'] as num?)?.toDouble(), minHeight: 3, color: t.ink, backgroundColor: t.p3),
        if (tool.mode == Mode.live) Line(title: 'Keep watching', sub: on ? 'Looks every minute and warns you' : 'Looks every minute, also while you use other apps', end: Toggle(on, (v) => k.guard(context, tool.id, v), name: 'Keep watching')),
        if (r == null && busy == null) Empty(tool.icon, tool.name, '${tool.tells}.')
        else ...[
          if (r != null && busy == null) Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(r['result'] as String, style: sans(21, w: 600, c: r['state'] == 'none' || r['state'] == 'ok' ? t.ink : t.state(r['state'] as String))), Text(ago(r['at'] as int), style: sans(13, c: t.dim))]),
          ),
          if (busy != null) Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 8), child: Text([(busy['now'] ?? 'Looking') as String, if (busy['n'] != null) '${busy['n']} found'].join(', '), style: sans(15, c: t.dim))),
          ...bodyOf(context, tool.id, busy == null ? data : {...busy, 'live': true}),
          for (final f in k.findings) if (busy == null && f['tool'] == tool.id && f['settled'] == null) Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Box(fill: true, onTap: () => finding(context, f), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(LucideIcons.circleAlert, size: 18, color: t.state(f['state'] as String)), const SizedBox(width: 10),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(f['title'] as String, style: sans(14.5, w: 600, c: t.ink)), const SizedBox(height: 2), Text(f['advice'] as String, style: sans(13.5, c: t.ink))])),
            ])),
          ),
        ],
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
