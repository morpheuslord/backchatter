import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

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
    final (text, color, icon) = switch (f) {
      _ when f.state == 'http3' => ('HTTP/3 blocked so the app uses a readable connection', null, LucideIcons.arrowDown),
      _ when f.blocked => ('Blocked by your rule', t.stop, LucideIcons.ban),
      _ when f.failed => ('No answer', t.stop, LucideIcons.x),
      _ when f.state == 'reading' => ('Reading its contents', t.read, LucideIcons.lockOpen),
      _ when f.state == 'refused' => ('Refused your certificate, passed through unread', t.wait, LucideIcons.lock),
      _ when f.state == 'through' => ('Passed through unread', null, LucideIcons.lock),
      _ when f.track != null => ('${f.track}, tracker', t.leak, LucideIcons.eye),
      _ when f.plain => (f.kind, t.wait, LucideIcons.lockOpen),
      _ => (f.kind, null, null),
    };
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
  const FlowsPage({super.key, required this.title, this.pkg, this.host, this.from, this.to, this.bench});
  final Bench? bench;
  final String title;
  final String? pkg, host;
  final int? from, to;
  @override
  State<FlowsPage> createState() => _FlowsPageState();
}

class _FlowsPageState extends State<FlowsPage> {
  List<Conn> flows = [];
  String find = '', show = 'all';
  bool more = true, busy = false, paused = false;
  Timer? timer;
  int known = 1 << 62, waiting = 0;
  final scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    load();
    timer = Timer.periodic(const Duration(seconds: 2), (_) { if (Phone.it.on && !paused && TickerMode.valuesOf(context).enabled && widget.to == null) load(); });
    scroll.addListener(() { if (waiting > 0 && scroll.offset < 30) load(); if (more && !busy && scroll.position.pixels > scroll.position.maxScrollExtent - 600) load(older: true); });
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
      // Whoever reads further down keeps their place.
      if (!older && flows.isNotEmpty && scroll.hasClients && scroll.offset > 30) { final n = l.where((f) => f.id > flows.first.id).length; if (n != waiting) setState(() => waiting = n); return; }
      setState(() { if (!older) { known = flows.firstOrNull?.id ?? 1 << 62; waiting = 0; } flows = older ? [...flows, ...l] : l; more = l.length == 150; });
    } finally { busy = false; if (mounted && q != find) load(); }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t, b = widget.bench;
    final list = flows.where((f) => switch (show) { 'leak' => f.track != null, 'plain' => f.plain, 'open' => f.open, 'bad' => f.failed, 'cut' => f.blocked, _ => true }).toList();
    return Page(
      title: widget.title, root: b?.root ?? false, head: b?.head, tabs: b?.tabs, scroll: scroll, refresh: load, data: widget.host != null, lead: b != null || widget.pkg == null ? null : AppIcon(widget.pkg!, size: 22),
      pill: waiting == 0 ? null : NewPill(waiting, scroll),
      actions: b?.actions ?? [if (Phone.it.on && widget.to == null) Tap(paused ? LucideIcons.play : LucideIcons.pause, paused ? 'Continue' : 'Hold the list still', () => setState(() => paused = !paused))],
      children: [
        // A live list must show its true state, so a quiet or stopped capture can’t look live.
        if (widget.to == null) CaptureBar(flows.firstOrNull?.at),
        Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 8), child: Field(hint: widget.pkg == null ? 'Server, address or app' : 'Server or address', icon: LucideIcons.search, onChanged: (v) { find = v.trim(); flows = []; load(); })),
        TimeFigure([for (final f in flows) (f.at, (f.failed || f.blocked) && f.state != 'http3' ? 'stop' : f.track != null ? 'leak' : null)]),
        Chips(const {'all': 'All', 'leak': 'Trackers', 'plain': 'Not encrypted', 'open': 'Open now', 'bad': 'No answer', 'cut': 'Blocked'}, show, (v) => setState(() => show = v), pad: 12),
        const SizedBox(height: 6),
        for (final f in list) Fresh(key: ValueKey(f.id), on: f.id > known, child: FlowLine(f, app: widget.pkg == null)),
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
    if (f.state == 'http3') const Note('This app’s HTTP/3 was blocked so it falls back to a connection that can be read. You set no rule for this.', state: 'wait', icon: LucideIcons.arrowDown),
    if (f.state != 'http3' && f.blocked) const Note('Your rule for this app stopped it.', state: 'stop', icon: LucideIcons.ban),
    if (f.failed) const Note('The server refused the connection or never answered.', state: 'stop'),
    if (f.plain) const Note('Anyone on the network path can read this connection.', state: 'wait', icon: LucideIcons.lockOpen),
    if (f.state == 'reading') const Note('Backchatter read this connection’s contents while decrypting this app.', state: 'read', icon: LucideIcons.lockOpen),
    if (f.state == 'refused') const Note('The app refused your certificate, so this connection passed through unread. Its contents stay encrypted.', state: 'wait', icon: LucideIcons.lock),
    if (f.state == 'through') const Note('This connection passed through unread while decrypting this app. Its contents are encrypted.', icon: LucideIcons.lock),
    if (!f.plain && !f.failed && !f.blocked && f.state == null) const Note('The contents are encrypted. Only the app and the server can read them.', icon: LucideIcons.lock),
    if (f.host == null) const Note('This connection gave no server name, so only the address is known.'),
    ConnPackets(f),
  ]);
}

/// The raw packets of one connection, hex and text, live while traffic runs. They stream to your server as they’re
/// caught and stay on the phone only until sent, so the view is honest about how far back it can still show.
class ConnPackets extends StatefulWidget {
  const ConnPackets(this.f, {super.key});
  final Conn f;
  @override
  State<ConnPackets> createState() => _ConnPacketsState();
}

class _ConnPacketsState extends State<ConnPackets> {
  List<Rec> packets = const [];
  int? from;
  int waiting = 0, window = 0;
  bool takes = true, on = false, loaded = false;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    load();
    timer = Timer.periodic(const Duration(milliseconds: 1500), (_) { if (Phone.it.on && TickerMode.valuesOf(context).enabled) load(); });
  }

  @override
  void dispose() { timer?.cancel(); super.dispose(); }

  Future<void> load() async {
    final r = await Phone.row('flowPackets', {'flow': widget.f.id, 'limit': 200});
    if (!mounted || r == null) return;
    setState(() {
      packets = [for (final p in r['packets'] as List? ?? const []) Rec.from(p as Map)];
      from = r['from'] as int?;
      waiting = r['waiting'] as int? ?? 0;
      window = r['window'] as int? ?? 0;
      takes = r['takes'] == true;
      on = r['on'] == true;
      loaded = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!loaded) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Head('Packets', note: packets.isEmpty ? null : from == null ? null : 'Back to ${hms(from! ~/ 1000)}'),
      if (!takes)
        const Note('Your server doesn’t take whole packets yet, so none are captured. Packets are captured once your server accepts them.', icon: LucideIcons.package)
      else if (packets.isEmpty)
        Empty(LucideIcons.package, 'No packets to show', on
            ? 'Whole packets stream to your server as they’re caught and stay here only until sent. They appear here while this connection is active.'
            : 'Turn on watching to capture packets. They stay on the phone only until your server has them.')
      else ...[
        Note('Each packet goes to your server as it’s caught and is kept here only about ${window > 0 ? _span(window) : 'a short while'}, or until sent.${waiting > 0 ? ' ${many(waiting, 'packet waits', 'packets wait')} to send.' : ''}'),
        for (final p in packets) _PacketTile(p, key: ValueKey(p['us'])),
        const SizedBox(height: 8),
      ],
    ]);
  }
}

String _span(int ms) => ms >= 60000 ? many(ms ~/ 60000, 'minute') : '${(ms / 1000).round()} seconds';

class _PacketTile extends StatefulWidget {
  const _PacketTile(this.p, {super.key});
  final Rec p;
  @override
  State<_PacketTile> createState() => _PacketTileState();
}

class _PacketTileState extends State<_PacketTile> {
  bool open = false;
  @override
  Widget build(BuildContext context) {
    final t = context.t, p = widget.p;
    final us = p['us'] as int, len = p['len'] as int, kept = p['kept'] as int? ?? len, sent = p['sent'] == true;
    final bytes = p['bytes'] as Uint8List? ?? Uint8List(0);
    final ms = us ~/ 1000;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      InkWell(
        onTap: () => setState(() => open = !open),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.line, width: .8))),
          child: Row(children: [
            Icon(sent ? LucideIcons.arrowUp : LucideIcons.arrowDown, size: 16, color: t.dim),
            const SizedBox(width: 8),
            Text(sent ? 'Out' : 'In', style: sans(13.5, w: 600, c: t.ink)),
            const SizedBox(width: 10),
            Expanded(child: Text('${hms(ms)}.${(ms % 1000).toString().padLeft(3, '0')}', style: mono(13, c: t.dim))),
            Text(size(len), style: mono(13, c: t.ink)),
          ]),
        ),
      ),
      if (open) Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (kept < len) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text('${size(kept)} of ${size(len)} kept', style: sans(12.5, c: t.wait))),
          SelectableText(hex(bytes, most: 2048), style: mono(12.5, c: t.ink)),
        ]),
      ),
    ]);
  }
}

/// How many entries wait above the place being read.
class NewPill extends StatelessWidget {
  const NewPill(this.n, this.scroll, {super.key});
  final int n;
  final ScrollController scroll;
  @override
  Widget build(BuildContext context) => Semantics(button: true, child: Material(
    color: context.t.ink, shape: const StadiumBorder(),
    child: InkWell(customBorder: const StadiumBorder(), onTap: () => scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: Curves.easeOut), child: Container(constraints: const BoxConstraints(minHeight: 44), padding: const EdgeInsets.symmetric(horizontal: 16), child: Center(widthFactor: 1, child: Text('$n new', style: sans(13, w: 600, c: context.t.bg))))),
  ));
}

/// Everything that moves right now: how fast, and who talks to whom over the last day.
class LivePage extends StatefulWidget {
  const LivePage({super.key});
  @override
  State<LivePage> createState() => _LivePageState();
}

class _LivePageState extends State<LivePage> {
  int tab = 0;
  List<Rec>? l;
  List<Conn> log = const [];
  Timer? timer;
  @override
  void initState() { super.initState(); load(); timer = Timer.periodic(const Duration(seconds: 3), (_) { if (Phone.it.on && TickerMode.valuesOf(context).enabled) load(); }); }
  @override
  void dispose() { timer?.cancel(); super.dispose(); }
  Future<void> load() async {
    if (tab == 3) { final v = [for (final r in await Phone.rows('flows', {'limit': 60})) Conn(r)]; if (mounted) setState(() => log = v); return; }
    final v = await Phone.rows('talks', 86400000);
    if (mounted) setState(() => l = [for (final r in v) if (r['pkg'] != self) r]);
  }

  Widget bar(String title, String sub, int bytes, int most, {Widget? lead, bool leak = false, required VoidCallback onTap}) {
    final t = context.t;
    return InkWell(onTap: onTap, child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8), decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.line, width: .8))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [if (lead != null) Padding(padding: const EdgeInsets.only(right: 9), child: lead), Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(14.5, w: 500, c: leak ? t.leak : t.ink))), const SizedBox(width: 8), Text(size(bytes), style: mono(13.5, c: t.ink))]),
        const SizedBox(height: 5),
        TweenAnimationBuilder(tween: Tween(end: (bytes / most).clamp(.01, 1).toDouble()), duration: const Duration(milliseconds: 300), builder: (_, v, _) => FractionallySizedBox(widthFactor: v, child: Container(height: 3, color: leak ? t.leak : t.ink))),
        const SizedBox(height: 4),
        Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(12.5, c: t.dim)),
      ]),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final l = this.l ?? const <Rec>[], by = <String, (int, Set<String>)>{};
    final app = tab == 0;
    for (final r in l) { final k = r[app ? 'pkg' : 'host'] as String? ?? '', o = by[k] ?? (0, <String>{}); by[k] = (o.$1 + (r['bytes'] as int? ?? 0), o.$2..add(r[app ? 'host' : 'pkg'] as String? ?? '')); }
    final rows = by.entries.toList()..sort((a, b) => b.value.$1 - a.value.$1);
    final most = rows.isEmpty ? 1 : max(1, rows.first.value.$1);
    return Page(title: 'Network activity', refresh: load, children: [
      ValueListenableBuilder(valueListenable: Phone.it.minute, builder: (_, m, _) => Column(children: [Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 4), child: Align(alignment: Alignment.centerLeft, child: Speed(m, big: true))), MinuteFigure(m, height: 120)])),
      if (!Phone.it.on) Note('Watching is off. This is what was seen before.', action: 'Turn on', onAction: () => watch(context)),
      const SizedBox(height: 8),
      Tabs(const [('Apps', null), ('Servers', null), ('Who talks to whom', null), ('Log', null)], tab, (i) { setState(() => tab = i); load(); }),
      if (this.l != null && l.isEmpty && tab < 3 || tab == 3 && log.isEmpty) const Empty(LucideIcons.activity, 'Nothing in the last day', 'Apps and servers appear here the moment they talk.')
      else if (tab == 3) for (final f in log) FlowLine(f)
      else if (tab == 2) Padding(padding: const EdgeInsets.only(top: 8), child: Ribbons([for (final r in l) (r['pkg'] as String, r['host'] as String? ?? '', r['bytes'] as int? ?? 0)], leak: (h) => tracker(h) != null, onApp: (p) => context.go(AppPage(p)), onServer: (h) => context.go(ServerPage(h))))
      else for (final e in rows.take(100)) app
          ? bar(Phone.it.name(e.key), many(e.value.$2.length, 'server'), e.value.$1, most, lead: AppIcon(e.key, size: 20), onTap: () => context.go(AppPage(e.key)))
          : bar(e.key, e.value.$2.map(Phone.it.name).join(', '), e.value.$1, most, leak: tracker(e.key) != null, onTap: () => context.go(ServerPage(e.key))),
      if (tab < 3 && l.isNotEmpty) const Note('From the last 24 hours.'),
    ]);
  }
}

/// One server, and every app that talks to it.
class ServerPage extends StatefulWidget {
  const ServerPage(this.host, {super.key});
  final String host;
  @override
  State<ServerPage> createState() => _ServerPageState();
}

class _ServerPageState extends State<ServerPage> {
  List<Rec> l = const [], points = const [];
  List<Conn> flows = const [];
  @override
  void initState() { super.initState(); load(); }
  Future<void> load() async {
    final r = await Future.wait([Phone.rows('server', widget.host), Phone.rows('endpoints'), Phone.rows('flows', {'host': widget.host, 'limit': 5})]);
    if (mounted) setState(() { l = r[0]; points = [for (final e in r[1]) if (e['host'] == widget.host) e]; flows = [for (final f in r[2]) Conn(f)]; });
  }
  @override
  Widget build(BuildContext context) {
    final k = tracker(widget.host), t = context.t;
    int sum(String f) => l.fold(0, (a, r) => a + (r[f] as int? ?? 0));
    void all() => context.go(FlowsPage(title: widget.host, host: widget.host));
    return Page(
      title: widget.host, data: true, refresh: load, bottom: [Btn('Show traffic', all, icon: LucideIcons.arrowRightLeft, kind: Kind.outline, wide: true)],
      children: [
        if (k != null) Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 10), child: Row(children: [Icon(LucideIcons.eye, size: 17, color: t.leak), const SizedBox(width: 9), Expanded(child: Text('$k uses this server for ads or analytics', style: sans(14, w: 600, c: t.leak)))])),
        Totals([('Contacts', '${sum('n')}'), ('Sent', size(sum('up'))), ('Received', size(sum('down')))]),
        const Head('Server'),
        Facts([('Belongs to', k), ('Address', {for (final f in flows) f.ip}.join(', ')), ('Port', {for (final f in flows) '${f.port}'}.join(', ')), if (l.isNotEmpty) ('First seen', when(l.map((r) => r['first'] as int).reduce(min))), if (l.isNotEmpty) ('Last seen', when(l.map((r) => r['last'] as int).reduce(max)))], color: {if (k != null) 'Belongs to': t.leak}),
        const Head('Apps that contact it'),
        for (final r in l) Line(lead: AppIcon(r['pkg'] as String), title: Phone.it.name(r['pkg'] as String), sub: '${many(r['n'] as int, 'time')}, first ${when(r['first'] as int)}', onTap: () => context.go(AppPage(r['pkg'] as String))),
        if (points.isNotEmpty) ...[const Head('Endpoints'), for (final e in points.take(8)) EndpointLine(e)],
        if (flows.isNotEmpty) ...[Head('Latest traffic', link: 'All', onLink: all), for (final f in flows) FlowLine(f)],
      ],
    );
  }
}
