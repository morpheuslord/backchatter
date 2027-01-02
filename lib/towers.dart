import 'dart:math';

import 'package:flutter/services.dart';

import 'live.dart' hide metres;
import 'phone.dart';
import 'previews.dart' show recs;
import 'street.dart';
import 'tool_pages.dart';
import 'tools.dart';
import 'ui.dart';
import 'words.dart';

String towerKey(Rec t) => '${t['mcc']}-${t['mnc']}-${t['area']}-${t['cell']}';
/// A neighbour often gives no number, only the channel it's on and a short code that many towers share.
String towerName(Rec r) => r['cell'] != null ? '${r['gen']} ${r['cell']}' : r['code'] != null ? 'Unnamed ${r['gen']}, code ${r['code']}' : '${r['gen']} tower';
/// The key a tower is kept under. Results from before neighbours were kept don't carry it.
String keptKey(Rec r) => r['key'] != null ? '${r['key']}' : r['cell'] != null ? towerKey(r) : '${r['gen']} ${r['channel']} ${r['code']}';
String? bandName(Rec r) => r['band'] == null ? null : '${r['gen'] == '5G' ? 'n' : 'B'}${r['band']}';
/// The cells of one 4G mast share all of their number but the last eight bits. The other kinds don't say.
String? _site(Rec r) => r['gen'] == '4G' && r['cell'] is int ? '${r['mcc']}-${r['mnc']}-${(r['cell'] as int) >> 8}' : null;

/// One tower as the map and the lists show it.
class Mast {
  const Mast(this.key, this.r, {this.now = false, this.place, this.ours = false, this.ring, this.away});
  final String key;
  /// What is kept about it, with what it says now on top.
  final Rec r;
  /// [now] in the last look. [ours] when [place] is our own guess and not the open map's.
  final bool now, ours;
  final Near? place;
  /// Where it was heard and how far off it was, while it has no place.
  final Ring? ring;
  /// Roughly how far it is from the phone, to sort by. Null when nothing tells.
  final double? away;
  bool get own => now && r['own'] == true;
  bool get near => r['cell'] == null;
  String get name => towerName(r);
}

/// Every tower there is, kept or heard just now, the nearest first. [scan] is where the phone heard [now], and [here] where it is.
List<Mast> masts(Ground g, {List<Rec> now = const [], Near? scan, Near? here}) {
  final live = {for (final r in now) keptKey(r): r};
  Mast one(String k) {
    final n = live[k], r = {...?g.seen[k], ...?n}, place = g.masts[k] ?? g.guesses[k];
    final off = n == null ? null : towerOff(n['gen'] as String?, level: (n['level'] as num?)?.toInt(), ta: ((n['ta'] ?? n['nta']) as num?)?.toInt(), band: n['band'] as num?);
    final Ring? ring = place != null ? null : off != null && scan != null ? (lat: scan.lat, lon: scan.lon, off: off) : g.rings[k];
    final double? away = place != null && here != null ? metres(here.lat, here.lon, place.lat, place.lon) : ring != null && here != null ? sqrt(pow(metres(here.lat, here.lon, ring.lat, ring.lon), 2) + pow(ring.off.mid, 2)) : off?.mid;
    return Mast(k, r, now: n != null, place: place, ours: g.masts[k] == null, ring: ring, away: away);
  }
  return [for (final k in {...live.keys, ...g.seen.keys}) one(k)]..sort((a, b) {
    final d = (a.away ?? double.infinity).compareTo(b.away ?? double.infinity);
    return d != 0 ? d : (b.r['last'] as int? ?? 0).compareTo(a.r['last'] as int? ?? 0);
  });
}

/// The ones to look at first: the tower in use and the nearest three heard now.
Set<String> loudest(List<Mast> l) => {for (final m in l) if (m.own) m.key, ...[for (final m in l) if (m.now && (m.place ?? m.ring) != null) m.key].take(3)};

/// What the map has to show whole when it opens: the phone, the loudest, and what earlier ones stand as near. Or the picked one.
List<Near> framing(List<Mast> l, {Near? here, String? picked}) {
  Near? round(Mast m) => m.place != null ? (lat: m.place!.lat, lon: m.place!.lon, off: min(m.place!.off, 3000)) : m.ring == null ? null : (lat: m.ring!.lat, lon: m.ring!.lon, off: m.ring!.off.mid * 1.06);
  final you = here == null ? null : (lat: here.lat, lon: here.lon, off: 60.0);
  if (l.where((m) => m.key == picked).firstOrNull case final m?) {
    final at = round(m);
    if (at == null) return [?you];
    return [at, if (you != null && metres(you.lat, you.lon, at.lat, at.lon) < 30000) you];
  }
  final loud = loudest(l), front = [for (final m in l) if (loud.contains(m.key)) ?round(m)];
  // Earlier ones come along where they don't push the view much wider than the ones heard now need it.
  double reach(Near p) => here == null ? 0 : metres(here.lat, here.lon, p.lat, p.lon) + p.off;
  final wide = front.isEmpty ? 5000 : max(1500, front.map(reach).reduce(max) * 1.2);
  final out = [...front, if (here != null) for (final m in l) if (!loud.contains(m.key)) if (round(m) case final p? when reach(p) < wide) p];
  if (out.isNotEmpty) return [?you, ...out];
  // Nothing near: the last few towers, wherever that was.
  final late = [for (final m in l) if (round(m) != null) m]..sort((a, b) => (b.r['last'] as int? ?? 0).compareTo(a.r['last'] as int? ?? 0));
  return late.isEmpty ? [?you] : [for (final m in late.take(6)) round(m)!];
}

/// The tower the owner picked, on the map and from its record alike.
final picked = ValueNotifier<String?>(null);

/// One line about where a tower is, and how that is known.
String whereWords(Mast m, {bool live = true, Near? here}) {
  final when = m.now ? (live ? 'Heard now' : 'In the last look') : m.r['last'] is int ? 'Last heard ${uncap(ago(m.r['last'] as int))}' : 'Heard earlier';
  final o = m.ring?.off, far = o == null ? null : o.measured ? '${offWords(o)}, direction not known' : 'roughly ${offWords(o).substring(8).split(',').first}, direction not known';
  final where = m.place != null ? [if (m.away != null) '${offSize(m.away!)} away', m.ours ? 'our guess' : 'from BeaconDB', 'within ${offSize(m.place!.off)}'].join(', ')
    : far == null ? 'distance not known'
    : m.now || here == null || metres(here.lat, here.lon, m.ring!.lat, m.ring!.lon) < 50 ? far : 'heard ${offSize(metres(here.lat, here.lon, m.ring!.lat, m.ring!.lon))} from here, and $far';
  return '$when. ${where[0].toUpperCase()}${where.substring(1)}';
}
String offSize(double m) => tilde(m).substring(1);

Widget _askLine(BuildContext c, VoidCallback again) => Line(title: 'Ask BeaconDB where towers stand', lines: 5, sub: 'An open map made by volunteers. It gets the numbers of the 2G, 3G and 4G towers you hear, and nothing else from Backchatter. Its server also sees your internet address, and keeps that for 28 days.', end: Toggle(Phone.it.prefs['mapCells'] == 'on', (v) { again(); mapSwitch('mapCells', v); }, name: 'Ask BeaconDB where towers stand'));

// ---------- the map ----------

/// The map of every tower heard, now and before, with a list of them by distance. Loads nothing from the network before the owner allows it.
class TowerMap extends StatefulWidget {
  const TowerMap({super.key, this.now = const [], this.scan, this.at, this.live = false, this.full = false});
  /// What the last look found, where that was, and when. No [at] means this moment.
  final List<Rec> now;
  final Near? scan;
  final int? at;
  final bool live, full;
  @override
  State<TowerMap> createState() => _TowerMapState();
}

class _TowerMapState extends State<TowerMap> {
  static bool onlyNow = false;
  Ground? g;
  Near? last;
  String? trouble;
  bool asking = false, more = false;
  DateTime read = DateTime.now();
  final _map = GlobalKey();

  @override
  void initState() {
    super.initState();
    load(); Phone.it.about('runs').addListener(load); Phone.it.addListener(ask); picked.addListener(pick);
    Phone.row('map.here').then((r) { if (mounted) setState(() => last = Ground.near(r == null ? null : {...r, 'radius': r['accuracy']})); }, onError: (_) {});
  }
  @override
  void dispose() { Phone.it.about('runs').removeListener(load); Phone.it.removeListener(ask); picked.removeListener(pick); super.dispose(); }
  /// While a scan goes on, new places join the map every 15 seconds.
  @override
  void didUpdateWidget(TowerMap o) { super.didUpdateWidget(o); if (widget.live && DateTime.now().difference(read).inSeconds >= 15) load(); }
  Future<void> load() async { read = DateTime.now(); final l = await Ground.load('cell'); if (mounted) { setState(() => g = l); ask(); } }

  void pick() {
    if (!mounted) return;
    setState(() {});
    if (picked.value == null || widget.full) return;
    WidgetsBinding.instance.addPostFrameCallback((_) { if (_map.currentContext case final c? when c.mounted) Scrollable.ensureVisible(c, duration: const Duration(milliseconds: 200), alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart); });
  }

  bool _askable(Mast m) => !m.near && m.r['gen'] != '5G' && g!.seen.containsKey(m.key) && !g!.masts.containsKey(m.key);

  /// Looks up the towers heard right now, one after another. The earlier ones wait until the owner asks for them with [all].
  Future<void> ask({bool all = false}) async {
    if (mounted) setState(() {});
    if (asking || trouble != null || g == null || Phone.it.prefs['mapCells'] != 'on') return;
    asking = true;
    try {
      for (final m in masts(g!, now: _now, here: widget.scan)) {
        if (!mounted || Phone.it.prefs['mapCells'] != 'on') return;
        if (!(all || m.now) || !_askable(m)) continue;
        final at = Ground.near(await Phone.row('map.mast', m.key));
        if (mounted) setState(() => g!.masts[m.key] = at);
      }
    } on PlatformException catch (e) { trouble = e.message; } finally { asking = false; if (mounted) setState(() {}); }
  }
  void again() { trouble = null; ask(); }

  /// A result counts as this moment for 5 minutes. After that the phone may be somewhere else.
  bool get fresh => widget.live || widget.at == null || stamp() - widget.at! < 300000;
  List<Rec> get _now => [for (final r in widget.now) if (r['gone'] != true) r];

  void several(List<String> keys, List<Mast> all) {
    final l = [for (final k in {...keys}) ...all.where((m) => m.key == k)];
    if (l.length == 1) { picked.value = l.first.key; return; }
    sheet(context, '${l.length} towers here', (c) => [for (final m in l) _row(c, m, all, () { Navigator.pop(c); picked.value = m.key; })]);
  }

  Widget _row(BuildContext c, Mast m, List<Mast> all, VoidCallback onTap) => ColoredBox(color: m.key == picked.value ? c.t.p2 : Colors.transparent, child: Line(
    lead: Icon(m.place != null ? LucideIcons.radioTower : m.ring != null ? LucideIcons.circleDashed : LucideIcons.circleQuestionMark, size: 20, color: m.r['odd'] == true ? c.t.stop : m.now ? c.t.ink : c.t.faint),
    title: m.name, lines: 6, onTap: onTap,
    sub: [if (m.own) 'In use' else if (m.near) 'Channel ${m.r['channel'] ?? 'not given'}, gives no number', whereWords(m, live: fresh, here: _here)].join('. '),
    end: m.away == null ? null : figure(c, tilde(m.away!)),
  ));

  Near? get _here => fresh && widget.scan != null ? widget.scan : last ?? widget.scan;

  @override
  Widget build(BuildContext context) {
    final t = context.t, g = this.g, here = _here;
    if (g == null) return SizedBox(height: widget.full ? null : 400, child: Center(child: CircularProgressIndicator(strokeWidth: 2, color: t.faint)));
    final all = masts(g, now: _now, scan: widget.scan, here: here), nows = all.where((m) => m.now).length, filter = onlyNow && nows > 0;
    final sel = all.where((m) => m.key == picked.value).firstOrNull, shown = [for (final m in all) if (!filter || m.now || m == sel) m], loud = loudest(shown);
    final alarms = {for (final f in Kit.it.findings) if (f['settled'] == null) '${f['key']}'};
    bool odd(Mast m) => m.r['odd'] == true || alarms.contains('cell:${m.key}');
    bool hot(Mast m) => sel == null ? m.own : m == sel;

    final spots = [for (final m in shown) if (m.place case final at?) Spot(m.key, m.name, at, LucideIcons.radioTower, ours: m.ours, strong: hot(m), odd: odd(m), faint: !m.now, round: m == sel || sel == null && loud.contains(m.key))];
    // The cells of one mast share a ring: the closest limit counts for all of them.
    final groups = <String, List<Mast>>{};
    for (final m in shown) { if (m.ring case final o?) (groups[m == sel ? m.key : '${_site(m.r) ?? m.key} ${o.lat.toStringAsFixed(4)} ${o.lon.toStringAsFixed(4)}'] ??= []).add(m); }
    final rings = [for (final l in groups.values) () {
      final m = l.reduce((a, b) => b.ring!.off.hi < a.ring!.off.hi ? b : a), name = l.where((m) => m.own).firstOrNull ?? m, o = m.ring!, front = l.any((m) => m == sel) || sel == null && l.any((m) => loud.contains(m.key));
      return Reach(m.key, '${name.name}${l.length > 1 ? ' +${l.length - 1}' : ''} ${tilde(o.off.mid)}', o.off.mid, at: (lat: o.lat, lon: o.lon, off: 0), off: l.any((m) => m == sel) ? o.off : null, ids: [for (final m in l) m.key], hot: l.any(hot), odd: front && l.any(odd), quiet: !front);
    }()]..sort((a, b) => a.quiet == b.quiet ? 0 : a.quiet ? 1 : -1);
    const most = 18;
    // With several at one spot the strongest counts.
    final best = <(int, int), Heard>{};
    for (final m in sel == null ? shown : [sel]) { for (final h in g.heard[m.key] ?? const <Heard>[]) { if (h.level > -140) { final c = ((h.lat * 3000).round(), (h.lon * 3000).round()); if (h.level > (best[c]?.level ?? -999)) best[c] = h; } } }
    final own = all.where((m) => m.own).firstOrNull, none = all.every((m) => m.place == null), on = Phone.it.prefs['mapCells'] == 'on', waiting = on ? all.where((m) => !m.now && _askable(m)).length : 0;

    final map = StreetMap(
      key: _map, spots: spots, tracks: best.values.toList(), rings: rings.take(most).toList(), here: here, name: 'cell${sel?.key ?? ''}', height: widget.full ? null : 400, group: true,
      frame: framing(shown, here: here, picked: sel?.key), focus: '${sel?.key} $filter', shape: '${here != null} ${loud.length}', link: own != null && own.place != null ? own.key : null,
      label: 'Map with ${many(spots.length, 'tower')}, ${many(min(rings.length, most), 'rough distance ring')} and ${many(best.length, 'spot')} where you heard them',
      menu: () => mapMenu(context, more: (c) => _askLine(c, again)), pick: (s) => picked.value = s.id, many: (l) => several([for (final s in l) s.id], all), ring: (l) => several(l, all),
      head: own == null ? null : Semantics(label: 'In use: ${own.name}', excludeSemantics: true, child: Row(mainAxisSize: MainAxisSize.min, spacing: 4, children: [
        for (final (i, s) in ['${own.r['gen']}', if (own.r['cell'] != null) '${own.r['cell']}'].indexed) Container(padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3), decoration: BoxDecoration(color: i == 0 ? t.ink : t.bg, borderRadius: BorderRadius.circular(5)), child: Text(s, style: sans(12.5, w: 600, c: i == 0 ? t.bg : t.ink))),
      ])),
      grow: widget.full ? null : () => context.go(WideMap('Towers on the map', TowerMap(now: widget.now, scan: widget.scan, at: widget.at ?? (widget.live ? stamp() : null), full: true))),
    );
    final list = more ? shown : shown.take(sel == null ? 12 : 6).toList();
    final below = [
      if (nows > 0) Padding(padding: const EdgeInsets.only(top: 8), child: Chips({false: 'All  ${all.length}', true: '${fresh ? 'Heard now' : 'Last look'}  $nows'}, filter, (v) => setState(() { onlyNow = v; picked.value = null; }))),
      if (sel != null) ...[
        _row(context, sel, all, () => showTower(context, sel.r, onMap: false)),
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: Row(spacing: 8, children: [Btn('Its record', () => showTower(context, sel.r, onMap: false), kind: Kind.outline, wide: true), Btn('Show all', () => picked.value = null, kind: Kind.outline, wide: true)])),
      ],
      ?streetsNote(),
      Marks([
        if (own != null && own.place != null) ('full', 'Tower in use'),
        if (spots.any((s) => s.ours)) ('round', 'Tower, our guess'), if (spots.any((s) => !s.ours)) ('square', 'Tower, from BeaconDB'),
        if (rings.isNotEmpty) ('dashed', 'Rough distance, direction not known'),
        if (spots.length > 1) ('group', 'Several towers'), if (spots.any((s) => s.faint)) ('faint', 'Heard earlier'), if (spots.any((s) => s.odd) || rings.any((x) => x.odd)) ('odd', 'Looks odd'),
        if (here != null) ('you', 'You'),
      ]),
      if (best.isNotEmpty) ...[
        say(context, 'Small dots are spots where you heard ${sel == null ? 'a tower' : 'this tower'}, not towers:', top: 8),
        const Marks([('ok', 'Strong there'), ('wait', 'Fair'), ('stop', 'Weak')], top: 0),
      ],
      if (here == null && rings.isEmpty && spots.isEmpty) const Note('Turn on Location and allow it, so the map can show how far each tower is.', state: 'wait'),
      if (trouble != null) Note('$trouble. The other towers haven’t been looked up.', state: 'wait', action: 'Try again', onAction: again),
      // When nothing is placed, offer the open-map lookup here too, not only in the layers menu. It stays off until turned on.
      if (!on && none) Note('No tower has a place yet, so each is a ring. BeaconDB, an open map made by volunteers, may know where the 2G, 3G and 4G towers near you stand. It stays off until you turn it on.', icon: LucideIcons.radioTower, action: 'Ask BeaconDB', onAction: () => mapSwitch('mapCells', true)),
      if (shown.isNotEmpty) ...[
        Head('By distance', top: 12, link: shown.length <= 12 ? null : more ? 'Show fewer' : 'Show all ${shown.length}', onLink: () => setState(() => more = !more)),
        for (final m in list) _row(context, m, all, () => picked.value = m == sel ? null : m.key),
      ],
      if (waiting > 0) Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 0), child: Row(children: [Btn('Ask BeaconDB about $waiting earlier ${waiting == 1 ? 'tower' : 'towers'}', () { trouble = null; ask(all: true); }, kind: Kind.outline, wide: true, busy: asking)])),
      say(context, 'A phone hears how strong a tower is, not where it stands. So a tower is a dashed ring until it has a place: it stands somewhere near that line, often nearer or further. Backchatter guesses a place once you heard it in 4 spots spread over 300 m. Keep watching while you’re out and the map fills.${rings.length > most ? ' The map draws $most rings at once. Tap a row to see any other.' : ''}', top: 10),
      if (on || !none) _askLine(context, again),
    ];
    if (widget.full) return Column(children: [Expanded(child: map), ConstrainedBox(constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .42), child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [...below, const SizedBox(height: 8)])))]);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [map, ...below]);
  }
}

// ---------- one tower ----------

/// What is known about a tower: what it says now, what was kept, and where it may stand.
void showTower(BuildContext context, Rec r, {bool onMap = true}) => sheet(context, towerName(r), (c) => [
  for (final s in (r['signs'] as List? ?? const [])) sign(c, r['odd'] == true ? 'stop' : 'wait', '$s'),
  _Record(r, onMap),
]);

class _Record extends StatefulWidget {
  const _Record(this.r, this.onMap);
  final Rec r;
  final bool onMap;
  @override
  State<_Record> createState() => _RecordState();
}

class _RecordState extends State<_Record> {
  Ground? g;
  String? trouble;
  bool busy = false;
  late final k = keptKey(widget.r);
  @override
  void initState() { super.initState(); Ground.load('cell').then((v) { if (mounted) setState(() => g = v); }, onError: (_) {}); }
  Future<void> ask() async {
    setState(() { busy = true; trouble = null; });
    try { final m = Ground.near(await Phone.row('map.mast', k)); g!.masts[k] = m; Phone.it.about('runs').value++; } on PlatformException catch (e) { trouble = e.message; }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    // Only what was just heard says whether it's in use. What was kept never does.
    final g = this.g, now = widget.r['own'] != null, kept = g?.seen[k], r = {...?kept, ...widget.r}, ring = g?.rings[k];
    String? power(Object? v) => v is! num ? null : v <= -140 ? 'Not given' : '$v dBm, ${force(v.toInt()).$2.toLowerCase()}';
    final off = now ? towerOff(r['gen'] as String?, level: (widget.r['level'] as num?)?.toInt(), ta: ((widget.r['ta'] ?? widget.r['nta']) as num?)?.toInt(), band: r['band'] as num?) : null;
    final ours = g?.guesses[k], open = g?.masts[k], n = g?.heard[k]?.length ?? 0, named = r['cell'] != null, can = named && const {'2G', '3G', '4G'}.contains(r['gen']);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (!named) say(context, 'A neighbour. It gives only its channel and a code, which other towers share, until the phone uses it.', top: 0),
      Facts([
        ('Operator', r['operator'] as String?), ('In use', now ? widget.r['own'] == true ? 'Yes${widget.r['sim'] == null ? '' : ', by SIM ${widget.r['sim']}'}' : 'No, only heard' : null), ('Strength', now ? power(widget.r['level']) : null),
        ('Best strength', power(g == null ? r['best'] : bestOf(g, k))), ('Last strength', now ? null : power(r['level'] ?? g?.heard[k]?.first.level)),
        ('Distance', off != null ? offWords(off) : ring == null ? null : '${offWords(ring.off)}, from where you heard it'),
        ('First heard', r['first'] is int ? when(r['first'] as int) : null), ('Last heard', now || r['last'] is! int ? null : when(r['last'] as int)), ('Times heard', r['n'] == null ? null : '${r['n']}'), ('Spots', n == 0 ? null : '$n'),
        ('Band', bandName(r)), ('Area code', r['area'] == null ? null : '${r['area']}'), ('Cell number', named ? '${r['cell']}' : 'Not given'),
        ('Network', r['mcc'] == null ? null : '${r['mcc']} ${r['mnc'] ?? ''}'), ('Radio channel', r['channel'] == null ? null : '${r['channel']}'), ('Radio code', r['code'] == null ? null : '${r['code']}'),
      ]),
      if (g == null) const SizedBox(height: 40) else ...[
        if (named) ...[
          const Head('Where it stands', top: 10),
          if (ours != null) openLine(context, 'Our guess from $n spots', ours, towerName(r)),
          if (open != null) openLine(context, 'BeaconDB', open, towerName(r)),
          if (ours == null && open == null) say(context, 'Not known yet. A guess needs 4 spots, spread over 300 m, where you heard it.${g.masts.containsKey(k) ? ' BeaconDB doesn’t know it either.' : ''}', top: 0)
          else say(context, 'Your maps app lets you look around there, with street pictures where it has them.'),
        ],
        if (trouble != null) say(context, '$trouble.', state: 'stop'),
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: Row(spacing: 8, children: [
          if (widget.onMap && (ours ?? open ?? ring) != null) Btn('Show on the map', () { Navigator.pop(context); picked..value = null..value = k; }, icon: LucideIcons.map, kind: Kind.outline, wide: true),
          if (!g.masts.containsKey(k) && can && Phone.it.prefs['mapCells'] == 'on') Btn('Ask BeaconDB', ask, kind: Kind.outline, wide: true, busy: busy),
        ])),
      ],
    ]);
  }
}

// ---------- history ----------

/// The strongest it was ever heard, also by versions that kept the strength only beside the places.
int? bestOf(Ground g, String k) {
  final l = [if (g.seen[k]?['best'] case final num b) b.toInt(), for (final h in g.heard[k] ?? const <Heard>[]) if (h.level > -140) h.level];
  return l.isEmpty ? null : l.reduce(max);
}

/// The towers kept, in the order the owner wants, with only those that match every word of [find].
List<Rec> history(Ground g, {String find = '', String by = 'last'}) {
  final words = find.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
  String text(Rec r) => [towerName(r), r['operator'], bandName(r), 'band ${r['band']}', 'area ${r['area']}', 'channel ${r['channel']}', 'code ${r['code']}', r['cell'] == null ? 'neighbour' : 'tower', '${r['mcc']} ${r['mnc']}'].join(' ').toLowerCase();
  num rank(Rec r) => switch (by) { 'best' => bestOf(g, '${r['key']}') ?? -999, 'n' => r['n'] as int? ?? 0, 'first' => r['first'] as int? ?? 0, _ => r['last'] as int? ?? 0 };
  return [for (final r in g.seen.values) if (words.every(text(r).contains)) r]..sort((a, b) { final d = rank(b).compareTo(rank(a)); return d != 0 ? d : (b['last'] as int? ?? 0).compareTo(a['last'] as int? ?? 0); });
}

/// Every tower met in the last three months.
class TowerHistory extends StatefulWidget {
  const TowerHistory(this.g, {super.key});
  final Ground g;
  @override
  State<TowerHistory> createState() => _TowerHistoryState();
}

class _TowerHistoryState extends State<TowerHistory> {
  final find = TextEditingController();
  static String by = 'last';
  int most = 100;
  @override
  void dispose() { find.dispose(); super.dispose(); }

  Widget _row(BuildContext c, Rec r) {
    final g = widget.g, k = '${r['key']}', best = bestOf(g, k), last = r['level'] as num? ?? g.heard[k]?.first.level, placed = g.masts[k] != null || g.guesses.containsKey(k);
    return Line(
      lead: Icon(r['cell'] == null ? LucideIcons.radio : LucideIcons.radioTower, size: 20, color: c.t.ink), title: towerName(r), lines: 6, onTap: () => showTower(c, r),
      sub: [
        [if ('${r['operator'] ?? ''}'.isNotEmpty) '${r['operator']}', if (r['band'] != null) 'band ${bandName(r)}', if (r['cell'] == null) 'channel ${r['channel'] ?? 'not given'}', many(r['n'] as int? ?? 1, 'time')].join(', '),
        [if (r['first'] is int) 'First ${uncap(day(r['first'] as int))}', if (r['last'] is int) 'last ${uncap(ago(r['last'] as int))}', if (last != null && last > -140 && last != best) 'last at $last dBm', if (placed) 'has a place'].join(', '),
      ].map((s) => '${s[0].toUpperCase()}${s.substring(1)}').join('. '),
      end: best == null ? null : Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [figure(c, '$best dBm'), Text('best', style: sans(12, c: c.t.dim))]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final all = widget.g.seen.length, l = history(widget.g, find: find.text, by: by), named = [for (final r in l) if (r['cell'] != null) r], near = [for (final r in l) if (r['cell'] == null) r];
    if (all == 0) return const Empty(LucideIcons.radioTower, 'No towers yet', 'Press Start. Each tower the phone hears is kept here for 3 months, with when and where you heard it.');
    List<Widget> part(String title, List<Rec> l, String words) => l.isEmpty ? const [] : [
      Head(title, top: 14, note: '${l.length}'), if (words.isNotEmpty) say(context, words, top: 0),
      for (final r in l.take(most)) _row(context, r),
      if (l.length > most) Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 0), child: Row(children: [Btn('Show ${min(200, l.length - most)} more', () => setState(() => most += 200), kind: Kind.outline, wide: true)])),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (all > 5) Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 0), child: Field(controller: find, hint: 'Operator, number, band', icon: LucideIcons.search, onChanged: (_) => setState(() => most = 100))),
      if (all > 1) Padding(padding: const EdgeInsets.only(top: 8), child: Chips(const {'last': 'Latest', 'best': 'Strongest', 'n': 'Most heard', 'first': 'Newest'}, by, (v) => setState(() => by = v))),
      if (l.isEmpty) const Empty(LucideIcons.search, 'Nothing found', 'Try fewer words.'),
      ...part('Towers', named, ''),
      ...part('Neighbours', near, 'They gave only a channel and a code, so they can’t be told apart for sure. Far apart, the same code counts as another one.'),
      say(context, 'Kept on this phone for 3 months after you last heard them.', top: 12),
    ]);
  }
}

/// The towers page: [now] as it was, the map, and every tower met before.
class CellTabs extends StatefulWidget {
  const CellTabs(this.d, this.live, {super.key, required this.now});
  final Rec d;
  final bool live;
  final List<Widget> now;
  @override
  State<CellTabs> createState() => _CellTabsState();
}

class _CellTabsState extends State<CellTabs> {
  /// Outlives the page, so a run that starts or ends doesn't change the tab.
  static int tab = 0;
  Ground? g;
  String? trouble;
  DateTime read = DateTime.now();
  Future<void> load() async {
    read = DateTime.now();
    try { final l = await Ground.load('cell'); if (mounted) setState(() { g = l; trouble = null; }); } catch (_) { if (mounted) setState(() => trouble = 'The history can’t be read'); }
  }
  void pick() { if (mounted && picked.value != null && tab != 1) setState(() => tab = 1); }
  @override
  void initState() { super.initState(); picked.value = null; load(); Phone.it.about('runs').addListener(load); picked.addListener(pick); }
  @override
  void dispose() { Phone.it.about('runs').removeListener(load); picked.removeListener(pick); super.dispose(); }
  /// Towers are kept the moment they're heard, so a running scan shows up in the history too.
  @override
  void didUpdateWidget(CellTabs o) { super.didUpdateWidget(o); if (widget.live && tab == 2 && DateTime.now().difference(read).inSeconds >= 10) load(); }

  @override
  Widget build(BuildContext context) {
    // A run that has only begun says nothing yet, so the last one stays on the map.
    final begun = widget.d['towers'] == null, d = begun ? Kit.it.data('cell') : widget.d, n = g?.seen.length ?? 0;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Tabs([const ('Now', null), const ('Map', null), ('History', n == 0 ? null : n)], tab, (i) { if (i == 2) load(); setState(() => tab = i); }),
      if (tab == 0) ...widget.now
      else if (tab == 1) TowerMap(now: recs(d['towers']), scan: Ground.near({...d, 'radius': 0}), at: (begun ? Kit.it.last['cell'] : widget.d)?['at'] as int?, live: widget.live && !begun)
      else if (g case final g?) TowerHistory(g)
      else if (trouble != null) Note('$trouble.', state: 'stop', action: 'Try again', onAction: load)
      else const SizedBox(height: 200),
    ]);
  }
}
