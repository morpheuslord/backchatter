import 'dart:async';

import 'apps.dart';
import 'figures.dart';
import 'home.dart';
import 'intercept.dart';
import 'phone.dart';
import 'trackers.dart' as known;
import 'ui.dart';
import 'words.dart';

String? tracker(String? h) => known.tracker(h);

class FlowLine extends StatelessWidget {
  const FlowLine(this.f, {super.key, this.app = true});
  final Conn f;
  final bool app;
  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final (text, color, icon) = f.blocked ? ('Blocked by your rule', t.stop, LucideIcons.ban) : f.failed ? ('No answer', t.stop, LucideIcons.x) : f.track != null ? ('${f.track}, tracker', t.leak, LucideIcons.eye) : f.plain ? (f.kind, t.wait, LucideIcons.lockOpen) : (f.kind, null, null);
    return Line(
      key: ValueKey(f.id), lead: app ? AppIcon(f.pkg, size: 22) : null, title: f.server, data: true, sub: app ? '${Phone.it.name(f.pkg)}  ·  $text' : text, subColor: color, subIcon: icon,
      onTap: () => context.go(FlowPage(f)),
      end: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
        Text(hms(f.at), style: mono(12.5, c: t.dim)),
        Row(mainAxisSize: MainAxisSize.min, children: [
          if (f.open) Container(width: 6, height: 6, margin: const EdgeInsets.only(right: 5), decoration: BoxDecoration(color: t.ok, shape: BoxShape.circle)),
          Text(size(f.up + f.down), style: mono(12.5, c: t.ink)),
        ]),
      ]),
    );
  }
}

class TrafficPage extends StatelessWidget {
  const TrafficPage({super.key});
  @override
  Widget build(BuildContext context) => const Workbench();
}

/// Every connection, newest first, live while the page is open.
class FlowsPage extends StatefulWidget {
  const FlowsPage({super.key, required this.title, this.pkg, this.host, this.from, this.to, this.root = false, this.tabs});
  final Widget? tabs;
  final String title;
  final String? pkg, host;
  final int? from, to;
  final bool root;
  @override
  State<FlowsPage> createState() => _FlowsPageState();
}

class _FlowsPageState extends State<FlowsPage> {
  List<Conn> flows = [];
  String find = '', show = 'all';
  bool more = true, busy = false, paused = false;
  Timer? timer;
  final scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    load();
    timer = Timer.periodic(const Duration(seconds: 2), (_) { if (Phone.it.on && !paused && (!scroll.hasClients || scroll.offset < 40) && TickerMode.valuesOf(context).enabled && widget.to == null) load(); });
    scroll.addListener(() { if (more && !busy && scroll.position.pixels > scroll.position.maxScrollExtent - 600) load(older: true); });
  }

  @override
  void dispose() { timer?.cancel(); scroll.dispose(); super.dispose(); }

  Future<void> load({bool older = false}) async {
    if (busy) return;
    busy = true;
    final q = find;
    try {
      final l = [for (final r in await Phone.rows('flows', {
        'pkg': ?widget.pkg, 'host': ?widget.host, 'from': ?widget.from, 'to': ?widget.to, if (q.isNotEmpty) 'find': q,
        if (older && flows.isNotEmpty) 'before': flows.last.id, 'limit': 150,
      })) Conn(r)];
      if (!mounted || q != find) return;
      setState(() { flows = older ? [...flows, ...l] : l; more = l.length == 150; });
    } finally { busy = false; if (mounted && q != find) load(); }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final list = flows.where((f) => switch (show) { 'leak' => f.track != null, 'plain' => f.plain, 'open' => f.open, 'bad' => f.failed, 'cut' => f.blocked, _ => true }).toList();
    return Page(
      title: widget.title, root: widget.root, scroll: scroll, refresh: load, tabs: widget.tabs,
      actions: [if (Phone.it.on && widget.to == null) Tap(paused ? LucideIcons.play : LucideIcons.pause, paused ? 'Continue' : 'Hold the list still', () => setState(() => paused = !paused))],
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(12, 4, 12, 4), child: Field(hint: widget.pkg == null ? 'Server, address or app' : 'Server or address', icon: LucideIcons.search, onChanged: (v) { find = v.trim(); load(); })),
        Chips(const {'all': 'All', 'leak': 'Trackers', 'plain': 'Not encrypted', 'open': 'Open now', 'bad': 'No answer', 'cut': 'Blocked'}, show, (v) => setState(() => show = v), pad: 12),
        const SizedBox(height: 6),
        if (widget.root && !Phone.it.on) Note('Watching is off. This is what was seen before.', action: 'Turn on', onAction: () => watch(context)),
        for (final f in list) FlowLine(f, app: widget.pkg == null),
        if (list.isEmpty && !busy) Empty(LucideIcons.arrowRightLeft, 'No connections', find.isNotEmpty || show != 'all' ? 'Nothing fits this filter.' : Phone.it.on ? 'Connections appear the moment an app makes one.' : 'Turn on watching to see them.'),
        if (list.isNotEmpty && !more) Padding(padding: const EdgeInsets.all(16), child: Text('Connections clear after 7 days.', style: sans(12.5, c: t.faint))),
      ],
    );
  }
}

class FlowPage extends StatelessWidget {
  const FlowPage(this.f, {super.key});
  final Conn f;
  @override
  Widget build(BuildContext context) => Page(title: 'Connection', children: [
    Line(lead: AppIcon(f.pkg), title: Phone.it.name(f.pkg), sub: f.pkg, onTap: () => context.go(AppPage(f.pkg))),
    Line(icon: f.track == null ? LucideIcons.server : LucideIcons.eye, title: f.server, data: true, sub: f.track == null ? 'Server' : 'Tracker by ${f.track}', subColor: f.track == null ? null : context.t.leak, onTap: () => context.go(ServerPage(f.server))),
    Totals([('Sent', size(f.up)), ('Received', size(f.down)), ('Lasted', f.open ? 'Still open' : clock(f.ended - f.at))]),
    Facts([('Started', '${day(f.at)}, ${hms(f.at)}'), ('Address', f.ip), ('Port', '${f.port}'), ('Protocol', f.udp ? 'UDP' : 'TCP'), ('Looks like', f.kind)]),
    if (f.blocked) const Note('Your rule for this app stopped it.', state: 'stop', icon: LucideIcons.ban),
    if (f.failed) const Note('The server refused the connection or never answered.', state: 'stop'),
    if (f.plain) const Note('Anyone on the network path can read this connection.', state: 'wait', icon: LucideIcons.lockOpen),
    if (!f.plain && !f.failed && !f.blocked) const Note('The contents are encrypted. Only the app and the server can read them.', icon: LucideIcons.lock),
    if (f.host == null) const Note('This connection gave no server name, so only the address is known.'),
  ]);
}

/// One server, and every app that talks to it.
class ServerPage extends StatefulWidget {
  const ServerPage(this.host, {super.key});
  final String host;
  @override
  State<ServerPage> createState() => _ServerPageState();
}

class _ServerPageState extends State<ServerPage> {
  List<Rec> l = const [];
  @override
  void initState() { super.initState(); Phone.rows('server', widget.host).then((v) { if (mounted) setState(() => l = v); }); }
  @override
  Widget build(BuildContext context) {
    final k = tracker(widget.host);
    int sum(String f) => l.fold(0, (a, r) => a + (r[f] as int));
    return Page(
      title: 'Server', bottom: [Btn('Connections', () => context.go(FlowsPage(title: widget.host, host: widget.host)), icon: LucideIcons.arrowRightLeft, wide: true)],
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 4), child: SelectableText(widget.host, style: mono(18, w: 600, c: context.t.ink))),
        if (k != null) Note('$k uses this server for ads or analytics.', state: 'leak', icon: LucideIcons.eye),
        Totals([('Contacts', '${sum('n')}'), ('Sent', size(sum('up'))), ('Received', size(sum('down')))]),
        const Head('Apps that use it', top: 12),
        for (final r in l) Line(lead: AppIcon(r['pkg'] as String), title: Phone.it.name(r['pkg'] as String), sub: '${many(r['n'] as int, 'time')}, first ${when(r['first'] as int)}', onTap: () => context.go(AppPage(r['pkg'] as String))),
      ],
    );
  }
}
