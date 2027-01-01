import 'dart:async';
import 'dart:math';

import 'phone.dart';
import 'previews.dart';
import 'tool_pages.dart';
import 'tools.dart';
import 'ui.dart';
import 'words.dart';

/// Tools that go on until stopped. The others look once.
const scans = {'wifi', 'ble', 'cell', 'sat', 'sound', 'magnet', 'home'};
int stamp() => DateTime.now().millisecondsSinceEpoch;
String since(int ms) { final s = max(0, stamp() - ms) ~/ 1000; return s < 90 ? '$s s ago' : s < 5400 ? '${(s / 60).round()} min ago' : when(ms); }

/// Keeps rows where they are. New ones join at the end, and a row only climbs over its neighbour when its rank is better
/// or its signal is clearly stronger, so nothing moves away under the finger. While [held], nothing moves at all.
List<String> steady(List<String> was, Map<String, (int, num)> now, {bool held = false, num by = 5}) {
  final l = [for (final k in was) if (now.containsKey(k)) k], old = l.toSet();
  l.addAll([for (final k in now.keys) if (!old.contains(k)) k]..sort((a, b) { final r = now[a]!.$1 - now[b]!.$1; return r != 0 ? r : now[b]!.$2.compareTo(now[a]!.$2); }));
  if (held) return l;
  bool above(String a, String b) { final x = now[a]!, y = now[b]!; return x.$1 != y.$1 ? x.$1 < y.$1 : x.$2 > y.$2 + by; }
  for (var moved = true; moved;) { moved = false; for (var i = 1; i < l.length; i++) { if (above(l[i], l[i - 1])) { final k = l[i]; l[i] = l[i - 1]; l[i - 1] = k; moved = true; } } }
  return l;
}

/// Rebuilds its part of the page every second, for clocks and "last seen".
class Tick extends StatefulWidget {
  const Tick(this.build, {super.key});
  final Widget Function(BuildContext) build;
  @override
  State<Tick> createState() => _TickState();
}

class _TickState extends State<Tick> {
  late final t = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  @override
  void initState() { super.initState(); t; }
  @override
  void dispose() { t.cancel(); super.dispose(); }
  @override
  Widget build(BuildContext context) => widget.build(context);
}

/// How much a running tool has, in two words.
String haul(String id, Rec d) => d['n'] == null && id != 'magnet' && id != 'sound' ? '' : switch (id) {
  'wifi' || 'ble' => '${d['n']} near', 'cell' || 'sat' => '${d['n']} heard', 'home' => many(d['n'] as int, 'device'),
  'magnet' => d['ut'] == null ? '' : '${d['ut']} µT', 'sound' => d['khz'] == null ? '' : '${d['khz']} kHz', _ => '${d['n']}',
};

/// What a running tool is doing this moment.
String doing(String id, Rec d) {
  if (d['away'] == true && id != 'home') return 'Paused, because Backchatter isn’t on the screen';
  if (id == 'wifi' && d['nets'] != null) {
    final n = ((d['next'] as int? ?? 0) - stamp()) / 1000, old = max(0, stamp() - (d['scanned'] as int? ?? 0)) ~/ 1000;
    return d['scanning'] == true ? 'Scanning every channel' : '${(d['scanned'] as int? ?? 0) == 0 ? 'No results yet' : 'Scan ${span(old)} old'}, next ${n < 1 ? 'now' : 'in ${n.ceil()} s'}';
  }
  if (d['now'] is String) return d['now'] as String;
  return switch (id) {
    'ble' => d['devices'] == null ? 'Starting to listen' : 'Listening. ${d['all'] ?? 0} heard so far',
    'cell' => d['shown'] != null && '${d['shown']}'.startsWith('5') ? '5G runs on top of a 4G tower' : 'Listening for changes', 'magnet' => 'Measuring 10 times a second', 'sound' => 'Listening', _ => 'Looking',
  };
}

/// Stays on top of a running scan: how long it runs, what it has and what it does.
class LiveBar extends StatelessWidget {
  const LiveBar(this.id, this.d, {super.key});
  final String id;
  final Rec d;
  @override
  Widget build(BuildContext context) => Tick((context) {
    final t = context.t, gap = id == 'home' ? 0 : d['paused'] as int? ?? 0, part = (d['part'] as num?)?.toDouble();
    return Container(
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.line))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 0), child: Row(children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: d['away'] == true ? t.wait : t.ok, shape: BoxShape.circle)), const SizedBox(width: 9),
          Text(clock(stamp() - (d['from'] as int? ?? stamp())), style: mono(18, w: 600, c: t.ink)), const SizedBox(width: 12),
          Expanded(child: Text(haul(id, d), textAlign: TextAlign.right, maxLines: 1, overflow: TextOverflow.ellipsis, style: mono(15, w: 600, c: t.ink))),
        ])),
        Padding(padding: const EdgeInsets.fromLTRB(16, 1, 16, 7), child: Text('${doing(id, d)}${gap > 2 && d['away'] != true ? ', paused for ${span(gap)}' : ''}', maxLines: 2, overflow: TextOverflow.ellipsis, style: sans(13, c: t.dim))),
        if (part != null) LinearProgressIndicator(value: part, minHeight: 2, color: t.ink, backgroundColor: t.p3),
      ]),
    );
  });
}

/// What the scan listens with, next to the button that starts and stops it.
List<Widget> dock(BuildContext context, Tool tool, String sub, Widget button) => [
  Padding(padding: const EdgeInsets.only(left: 6, right: 2), child: Icon(tool.icon, size: 20)),
  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(const {'wifi': 'Wi-Fi radio', 'ble': 'Bluetooth radio', 'cell': 'Mobile radio', 'sat': 'Satellite receiver', 'sound': 'Microphone', 'magnet': 'Compass', 'home': 'Your Wi-Fi'}[tool.id] ?? tool.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(14, w: 600, c: context.t.ink)),
    Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(12.5, c: context.t.dim)),
  ])),
  button,
];

/// When a scan ends without being stopped, and what going to another app does to it.
String ends(String id) => id == 'home'
  ? 'It goes on until you stop it, for 30 minutes at most. After 3 minutes on another page or in another app it ends by itself.'
  : 'It goes on until you stop it, for 30 minutes at most. Android lets it listen only while Backchatter is on the screen, so it pauses in another app, and ends after 3 minutes there.';

/// Every earlier run of one tool.
class RunsPage extends StatelessWidget {
  const RunsPage(this.tool, {super.key});
  final Tool tool;
  @override
  Widget build(BuildContext context) => FutureBuilder(future: Phone.rows('runs'), builder: (context, s) {
    final l = [for (final r in s.data ?? const <Rec>[]) if (r['tool'] == tool.id) r];
    return Page(title: '${tool.name} history', children: [
      for (final r in l) Line(title: r['result'] as String? ?? '', sub: when(r['at'] as int), subColor: null, lead: Icon(tool.icon, size: 20, color: r['state'] == 'ok' || r['state'] == 'none' ? context.t.ink : context.t.state(r['state'] as String)), onTap: () => context.go(RunPage(tool, run: r['id'] as int))),
      if (l.isEmpty && s.hasData) const Empty(LucideIcons.history, 'No runs yet', 'Every run is kept here for 3 months.'),
    ]);
  });
}

/// A row that isn't heard any more fades, and says since when.
Widget faded(bool gone, Widget child) => gone ? Opacity(opacity: .5, child: child) : child;

/// A bar and a number that keep their width, so that rows stand still while the number changes.
Widget meter(BuildContext c, num level, {Color? color}) => Row(mainAxisSize: MainAxisSize.min, children: [
  SizedBox(width: 44, height: 4, child: ClipRRect(borderRadius: BorderRadius.circular(2), child: LinearProgressIndicator(value: ((level + 95) / 60).clamp(.03, 1).toDouble(), color: color ?? c.t.ink, backgroundColor: c.t.p3, minHeight: 4))),
  SizedBox(width: MediaQuery.textScalerOf(c).scale(38), child: Text('$level', maxLines: 1, softWrap: false, overflow: TextOverflow.visible, textAlign: TextAlign.right, style: mono(14, c: c.t.ink))),
]);
Widget metres(BuildContext c, num m) => SizedBox(width: MediaQuery.textScalerOf(c).scale(54), child: Text('${m < 10 ? m.toStringAsFixed(1) : m.round()} m', maxLines: 1, softWrap: false, overflow: TextOverflow.visible, textAlign: TextAlign.right, style: mono(14, w: 600, c: c.t.ink)));

/// The details of one row. While the scan runs they follow it.
Future<void> liveSheet(BuildContext context, String title, Rec r, {required String tool, required String list, required String key, required bool live, required List<Widget> Function(BuildContext, Rec) build}) => sheet(context, title, (c) => [
  if (!live) ...build(c, r)
  else ListenableBuilder(listenable: Kit.it, builder: (c, _) { r = recs(Kit.it.busy[tool]?[list]).where((x) => x[key] == r[key]).firstOrNull ?? r; return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: build(c, r)); }),
]);

/// One signal while you walk: how it changes, and whether you get closer.
class Follow extends StatefulWidget {
  const Follow(this.level, this.at, this.big, {super.key});
  final num level;
  /// When it was last heard. The same moment again adds nothing.
  final int at;
  final String big;
  @override
  State<Follow> createState() => _FollowState();
}

class _FollowState extends State<Follow> {
  final l = <num>[];
  @override
  void initState() { super.initState(); l.add(widget.level); }
  @override
  void didUpdateWidget(Follow o) { super.didUpdateWidget(o); if (o.at != widget.at) { l.add(widget.level); if (l.length > 120) l.removeAt(0); } }
  @override
  Widget build(BuildContext context) {
    final was = l.length < 8 ? null : l.sublist(max(0, l.length - 16), l.length - 6).reduce((a, b) => a + b) / (l.length - 6 - max(0, l.length - 16)), d = was == null ? 0 : l.last - was;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text(widget.big, style: mono(34, w: 600, c: context.t.ink))),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text(was == null ? 'Walk around to see it change' : d > 3 ? 'You’re getting closer' : d < -3 ? 'You’re getting further away' : 'About the same', style: sans(14.5, c: context.t.dim))),
      Fig(90, 'Strength over the last minute', (c, s, t) => line(c, Offset.zero & s, l.length < 2 ? [l.first, l.first] : l, t)),
    ]);
  }
}

// ---------- figures ----------

Rect _plot(Size s, {double left = 34}) => Rect.fromLTRB(left, 20, s.width, s.height - 22);

/// The networks of one band by channel, with the strength on the left. Copies and the one in use carry their name.
void air(Canvas c, Size s, List<Rec> nets, String band, Tones t) {
  final r = _plot(s);
  double y(num v) => r.top + (-35 - v).clamp(0, 60) / 60 * r.height;
  double x(num ch) => switch (band) {
    '2.4 GHz' => r.left + (ch + 1) * r.width / 15.5,
    '5 GHz' => r.left + (ch < 100 ? .03 + (ch - 36) / 36 * .28 : ch < 148 ? .36 + (ch - 100) / 44 * .32 : .74 + (ch - 149) / 28 * .24) * r.width,
    _ => r.left + (.02 + ch / 233 * .96) * r.width,
  };
  for (final v in const [-40, -60, -80]) { c.drawLine(Offset(r.left, y(v)), Offset(r.right, y(v)), Paint()..color = t.line); text(c, '$v', Offset(r.left - 6, y(v) - 9), sans(12, c: t.faint), right: true); }
  c.drawLine(r.bottomLeft, r.bottomRight, Paint()..color = t.p3);
  final l = nets.where((n) => n['band'] == band).toList();
  int top(Rec n) => n['copy'] != null ? 2 : n['using'] == true ? 1 : 0;
  l.sort((a, b) => top(a) - top(b));
  final w = switch (band) { '2.4 GHz' => r.width / 15.5 * 2.2, '5 GHz' => r.width * .04, _ => r.width * .025 };
  final names = <Rect>[];
  for (final n in l) {
    final o = x(n['channel'] as num), h = y(n['level'] as num), copy = n['copy'] != null, mine = n['using'] == true, a = n['gone'] == true ? .35 : 1.0, k = (copy ? t.stop : mine ? t.ink : t.dim).withValues(alpha: a);
    final p = Path()..moveTo(o - w, r.bottom)..cubicTo(o - w * .72, h, o - w * .7, h, o - w * .45, h)..lineTo(o + w * .45, h)..cubicTo(o + w * .7, h, o + w * .72, h, o + w, r.bottom);
    c.drawPath(p, Paint()..color = k.withValues(alpha: a * (copy || mine ? .25 : .07)));
    c.drawPath(p, Paint()..color = k..style = PaintingStyle.stroke..strokeWidth = copy || mine ? 2.2 : 1.2);
  }
  for (final n in l.reversed.where((n) => top(n) > 0 && '${n['ssid']}'.isNotEmpty)) {
    final q = TextPainter(text: TextSpan(text: '${n['ssid']}', style: sans(13, w: 600, c: n['copy'] != null ? t.stop : t.ink)), textDirection: TextDirection.ltr, maxLines: 1, ellipsis: '…')..layout(maxWidth: 130);
    final at = Offset((x(n['channel'] as num) - q.width / 2).clamp(r.left, max(r.left, r.right - q.width)), y(n['level'] as num) - 20) & q.size;
    if (names.every((o) => !o.overlaps(at))) { names.add(at); q.paint(c, at.topLeft); }
  }
  final mine = l.where((n) => top(n) > 0).map((n) => n['channel']).toSet();
  for (final ch in switch (band) { '2.4 GHz' => [for (var i = 1; i <= 13; i++) i], '5 GHz' => const [36, 52, 64, 100, 116, 132, 149, 165], _ => const [1, 37, 69, 101, 133, 165, 197, 229] }) { final on = mine.contains(ch); text(c, '$ch', Offset(x(ch), r.bottom + 4), sans(12, w: on ? 700 : 400, c: on ? t.ink : t.dim), center: true); }
}

/// Where a device stands on the circles. Only the distance is known; the direction is any, but stays the same.
Offset spot(Rec d, Size s) {
  final h = '${d['key']}'.codeUnits.fold(7, (a, b) => (a * 31 + b) & 0xffffff), a = (h % 3600) / 1800 * pi, r = _reach(s, d['metres'] as num);
  return s.center(Offset.zero) + Offset(cos(a), sin(a)) * r;
}
double _reach(Size s, num m) => 20 + (log(1 + m) / log(31)).clamp(0, 1) * (min(s.width, s.height) / 2 - 36);

void radar(Canvas c, Size s, List<Rec> l, Tones t, {bool live = false}) {
  final o = s.center(Offset.zero), now = stamp();
  for (final m in const [1, 3, 10, 30]) { final r = _reach(s, m); c.drawCircle(o, r, Paint()..color = t.p3..style = PaintingStyle.stroke..strokeWidth = 1.2); }
  int top(Rec d) => d['follows'] == true ? 2 : d['tag'] == true ? 1 : 0;
  for (final d in [...l]..sort((a, b) => top(a) - top(b))) {
    final p = spot(d, s), bad = d['follows'] == true, tag = d['tag'] == true, gone = d['gone'] == true, k = bad ? t.stop : tag ? t.wait : t.p2, a = gone ? .35 : 1.0;
    // Drawn for real packets only: a ring means it was heard this very moment.
    if (live && now - (d['seen'] as int? ?? 0) < 700) c.drawCircle(p, 20, Paint()..color = (bad || tag ? k : t.dim)..style = PaintingStyle.stroke..strokeWidth = 1.2);
    c.drawCircle(p, bad || tag ? 16 : 13, Paint()..color = k.withValues(alpha: a));
    icon(c, deviceIcon(d['kind'] as String), p, bad || tag ? 18 : 15, (bad || tag ? t.bg : t.ink).withValues(alpha: a));
    if (bad || tag) text(c, '${d['name'] ?? d['kind']}', p + const Offset(0, 18), sans(12.5, w: 600, c: bad ? t.stop : t.ink), center: true, most: 130);
  }
  for (final m in const [1, 3, 10, 30]) { final y = o.dy - _reach(s, m), q = TextPainter(text: TextSpan(text: '$m m', style: sans(12, c: t.dim)), textDirection: TextDirection.ltr)..layout(); c.drawRect(Offset(o.dx - q.width / 2 - 3, y - 8) & Size(q.width + 6, 16), Paint()..color = t.bg); q.paint(c, Offset(o.dx - q.width / 2, y - q.height / 2)); }
  c.drawCircle(o, 6, Paint()..color = t.ink);
}

/// Strength of each tower over time. The one in use is the thick line.
void strengths(Canvas c, Size s, Rec lines, String? own, Tones t) {
  final r = Rect.fromLTRB(0, 8, s.width - 34, s.height - 20), all = [for (final l in lines.values) for (final p in l as List) p as List];
  final end = all.isEmpty ? 1 : max(1, all.map((p) => p[0] as num).reduce(max));
  double y(num v) => r.top + (-60 - v).clamp(0, 65) / 65 * r.height;
  for (final v in const [-70, -90, -110]) { c.drawLine(Offset(r.left, y(v)), Offset(r.right, y(v)), Paint()..color = t.line); text(c, '$v', Offset(s.width, y(v) - 9), sans(12, c: t.faint), right: true); }
  for (final e in [...lines.entries]..sort((a, b) => a.key == own ? 1 : b.key == own ? -1 : 0)) {
    final p = Path(), mine = e.key == own; num? was; Offset? at;
    for (final v in e.value as List) { final q = at = Offset(r.left + (v[0] as num) / end * r.width, y(v[1] as num)); was == null || (v[0] as num) - was > max(20, end / 30) ? p.moveTo(q.dx, q.dy) : p.lineTo(q.dx, q.dy); was = v[0] as num; }
    c.drawPath(p, Paint()..color = mine ? t.ink : t.faint..style = PaintingStyle.stroke..strokeWidth = mine ? 2.2 : 1);
    if (mine && at != null) c.drawCircle(at, 4, Paint()..color = t.ink);
  }
  text(c, 'Start', Offset(0, r.bottom + 4), sans(12, c: t.dim)); text(c, clock(end.toInt() * 1000), Offset(r.right, r.bottom + 4), mono(12, c: t.dim), right: true);
}

/// Which technology the phone used when. 2G and no service are red.
void steps(Canvas c, Size s, List<List> l, int end, Tones t) {
  const names = ['2G', '3G', '4G', '5G'];
  double y(Object? g) { final i = names.indexOf('$g'); return s.height - 10 - max(0, i) * (s.height - 20) / 3; }
  for (final n in names) { text(c, n, Offset(0, y(n) - 9), sans(12.5, c: t.dim)); c.drawLine(Offset(28, y(n)), Offset(s.width, y(n)), Paint()..color = t.line); }
  double x(num v) => 28 + (v / max(1, end)).clamp(0, 1) * (s.width - 28);
  for (final (i, p) in l.indexed) {
    final bad = p[1] == null || p[1] == '2G', a = x(p[0] as num), b = i + 1 < l.length ? x(l[i + 1][0] as num) : s.width, k = Paint()..color = bad ? t.stop : t.ink..strokeWidth = bad ? 4 : 2.4;
    if (i > 0) c.drawLine(Offset(a, y(l[i - 1][1])), Offset(a, y(p[1])), Paint()..color = bad ? t.stop : t.ink..strokeWidth = 1.6);
    c.drawLine(Offset(a, y(p[1])), Offset(b, y(p[1])), k);
  }
}

/// Loudness by pitch. The thin line above the bars keeps the loudest moment of each.
void tones(Canvas c, Size s, List<num> bars, List<num> peak, double? khz, Tones t) {
  if (bars.isEmpty) return;
  final base = s.height - 22, top = [...bars, ...peak].reduce(max), low = (peak.isEmpty ? bars : peak).reduce(min) - 12, hi = max(top, low + 40), w = s.width / bars.length;
  double x(num k) => k / 24 * s.width;
  double y(num v) => base - ((v - low) / (hi - low)).clamp(.01, 1) * (base - 30);
  c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(x(17.5), 0, s.width, base), const Radius.circular(6)), Paint()..color = t.p1);
  text(c, 'You can’t hear this', Offset(s.width - 8, 4), sans(12.5, c: t.dim), right: true);
  for (final (i, b) in bars.indexed) { final hot = khz != null && ((i + .5) / bars.length * 24 - khz).abs() < .3; c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(i * w, y(b), (i + 1) * w - min(1.4, w * .3), base), const Radius.circular(1)), Paint()..color = hot ? t.leak : t.ink); }
  if (peak.length == bars.length) { final p = Path(); for (final (i, b) in peak.indexed) { i == 0 ? p.moveTo(w / 2, y(b)) : p.lineTo((i + .5) * w, y(b)); } c.drawPath(p, Paint()..color = t.faint..style = PaintingStyle.stroke..strokeWidth = 1.1); }
  for (final k in const [0, 5, 10, 15, 20]) { text(c, k == 20 ? '20 kHz' : '$k', Offset(x(k), base + 4), sans(12.5, c: t.dim), center: k > 0); }
}
