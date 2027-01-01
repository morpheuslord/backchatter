import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import 'globe.dart';
import 'phone.dart';
import 'previews.dart';
import 'tool_pages.dart';
import 'tools.dart';
import 'ui.dart';
import 'words.dart';

// ---------- the ground ----------

/// Degrees to a square map of the world, 0 to 1 from west to east and from north to south, as all street maps on the web are cut.
(double, double) flat(double lat, double lon) {
  final s = sin(lat.clamp(-85.05, 85.05) * pi / 180);
  return ((lon + 180) / 360, .5 - log((1 + s) / (1 - s)) / (4 * pi));
}
(double, double) unflat(double x, double y) => (atan(_sinh(pi * (1 - 2 * y))) * 180 / pi, x * 360 - 180);
double _sinh(double v) => (exp(v) - exp(-v)) / 2;

double metres(double la, double lo, double lb, double ob) {
  const k = pi / 180;
  final a = pow(sin((lb - la) * k / 2), 2) + cos(la * k) * cos(lb * k) * pow(sin((ob - lo) * k / 2), 2);
  return 12742000 * asin(sqrt(min(1, a)));
}
String far(double m) => m < 950 ? '${(m / 50).ceil() * 50} m' : m < 9500 ? '${(m / 1000).toStringAsFixed(1)} km' : '${(m / 1000).round()} km';

/// A place where something was heard, and how strong it was in dBm.
typedef Heard = ({double lat, double lon, int level});
/// A point that is right to within [off] metres.
typedef Near = ({double lat, double lon, double off});

/// Where a transmitter probably stands: the middle of the places it was heard at, with more say for the strong ones.
/// Null while there are fewer than [need] places, or while they lie within [wide] metres.
/// Places within [grid] metres count as one, so a phone that lies at home for a week doesn't pull the tower there.
Near? guess(Iterable<Heard> all, {double grid = 60, int need = 4, double wide = 300, double floor = 200}) {
  final cells = <(int, int), List<Heard>>{};
  for (final h in all) {
    if (h.level <= -140 || h.level >= 0) continue;
    (cells[((h.lat * 111320 / grid).floor(), (h.lon * 111320 * cos(h.lat * pi / 180) / grid).floor())] ??= []).add(h);
  }
  final l = [for (final c in cells.values) c.reduce((a, b) => b.level > a.level ? b : a)];
  if (l.isEmpty || l.length < need) return null;
  final best = l.reduce((a, b) => b.level > a.level ? b : a);
  if (need > 1 && l.map((h) => metres(best.lat, best.lon, h.lat, h.lon)).reduce(max) < wide) return null;
  var w = 0.0, la = 0.0, lo = 0.0;
  for (final h in l) { final k = pow(10, h.level / 20).toDouble(); w += k; la += h.lat * k; lo += ((h.lon - best.lon + 540) % 360 - 180) * k; }
  la /= w; lo = (best.lon + lo / w + 540) % 360 - 180;
  var sum = 0.0;
  for (final h in l) { sum += pow(metres(la, lo, h.lat, h.lon), 2) * pow(10, h.level / 20); }
  return (lat: la, lon: lo, off: [floor, sqrt(sum / w), metres(la, lo, best.lat, best.lon)].reduce(max));
}

/// Everything kept about one kind, 'cell' or 'wifi': what was seen, where it was heard, and what the open map answered.
class Ground {
  Ground._(this.kind);
  final String kind;
  final seen = <String, Rec>{};
  final heard = <String, List<Heard>>{};
  /// Null for a tower the open map doesn't know.
  final masts = <String, Near?>{};
  late final Map<String, Near> guesses;

  static Future<Ground> load(String kind) async {
    final g = Ground._(kind), all = await Future.wait([Phone.rows('seen', kind), Phone.rows('map.places', kind), if (kind == 'cell') Phone.rows('seen', 'mast')]);
    for (final r in all[0]) { g.seen['${r['key']}'] = {...Rec.from(jsonDecode(r['data'] as String? ?? '{}') as Map), 'key': r['key'], 'first': r['first'], 'last': r['last'], 'n': r['n']}; }
    for (final r in all[1]) { if (r['lat'] is num && r['lon'] is num) (g.heard['${r['key']}'] ??= []).add((lat: (r['lat'] as num).toDouble(), lon: (r['lon'] as num).toDouble(), level: (r['level'] as num? ?? -140).toInt())); }
    if (kind == 'cell') { for (final r in all[2]) { g.masts['${r['key']}'] = near({...r, 'radius': (jsonDecode(r['data'] as String? ?? '{}') as Map)['radius']}); } }
    // Wi-Fi reaches some 50 metres, so one place already says enough. A tower reaches kilometres.
    g.guesses = {for (final e in g.heard.entries) e.key: ?(kind == 'cell' ? guess(e.value) : guess(e.value, grid: 20, need: 1, floor: 60))};
    return g;
  }
  static Near? near(Rec? r) => r?['lat'] is num && r?['lon'] is num ? (lat: (r!['lat'] as num).toDouble(), lon: (r['lon'] as num).toDouble(), off: (r['radius'] as num? ?? 1000).toDouble()) : null;
}

String towerKey(Rec t) => '${t['mcc']}-${t['mnc']}-${t['area']}-${t['cell']}';
String towerName(Rec r) => r['cell'] == null ? '${r['gen']} tower' : '${r['gen']} ${r['cell']}';

// ---------- pieces of map ----------

typedef _At = (int z, int x, int y);

/// Fetches the pieces in view, three at a time and nothing ahead of need. The phone side keeps them on disk.
class _Sheets extends ChangeNotifier {
  static final it = _Sheets();
  final have = <_At, ui.Image>{}, later = <_At, DateTime>{}, going = <_At>{};
  List<_At> wanted = const [];
  String? trouble;
  Timer? soon;

  ui.Image? operator [](_At a) { final i = have.remove(a); if (i != null) have[a] = i; return i; }

  /// Waits a moment, so that levels passed while zooming are never asked for.
  void want(List<_At> l) { wanted = l; if (l.any(_due)) soon ??= Timer(const Duration(milliseconds: 150), () { soon = null; next(); }); }
  bool _due(_At a) => !have.containsKey(a) && !going.contains(a) && !(later[a]?.isAfter(DateTime.now()) ?? false);

  void next() {
    for (final a in wanted) { if (going.length >= 3) return; if (_due(a)) _get(a); }
  }
  Future<void> _get(_At a) async {
    going.add(a);
    try {
      final b = await Phone.ask<Uint8List>('map.tile', {'z': a.$1, 'x': a.$2, 'y': a.$3});
      if (b == null) throw PlatformException(code: 'cant');
      final c = await ui.instantiateImageCodec(b), f = await c.getNextFrame();
      c.dispose();
      have[a] = f.image; later.remove(a); trouble = null;
      while (have.length > 180) { have.remove(have.keys.first)!.dispose(); }
    } on Exception catch (e) {
      later[a] = DateTime.now().add(const Duration(seconds: 30));
      trouble = e is PlatformException && e.code == 'cant' && e.message != null ? e.message : 'A piece of the map didn’t load';
    } finally { going.remove(a); }
    notifyListeners();
    next();
  }
  void again() { later.clear(); trouble = null; notifyListeners(); next(); }
  void drop() { for (final i in have.values) { i.dispose(); } have.clear(); later.clear(); notifyListeners(); }
}

// ---------- the map ----------

/// Something that stands somewhere. [ours] is our own guess, otherwise another source said it.
class Spot {
  const Spot(this.id, this.name, this.at, this.icon, {this.ours = true, this.strong = false, this.odd = false});
  final String id, name;
  final Near at;
  final IconData icon;
  /// [strong] ones stand out, the rest stay quiet.
  final bool ours, strong, odd;
}

/// A street map to drag, pinch and tap, with [spots] and the places in [tracks] on it. Without [height] it fills what it's given.
class StreetMap extends StatefulWidget {
  const StreetMap({super.key, this.spots = const [], this.tracks = const [], this.here, this.pick, this.menu, this.grow, this.height, this.name = 'map', this.label = 'Street map'});
  final List<Spot> spots;
  final List<Heard> tracks;
  final Near? here;
  final ValueChanged<Spot>? pick;
  final VoidCallback? menu, grow;
  final double? height;
  /// Maps with the same name open where the last one was left.
  final String name, label;
  static bool get streets => Phone.it.prefs['mapTiles'] == 'on';
  @override
  State<StreetMap> createState() => _StreetMapState();
}

class _Camera extends ChangeNotifier {
  double x = .5, y = .5, zoom = 2;
  List<(Spot, Offset)> drawn = const [];
  double get world => 256 * pow(2, zoom).toDouble();
  void set(double a, double b, double z) { zoom = z.clamp(1, 19); x = a % 1; y = b.clamp(0, 1); notifyListeners(); }
}

class _StreetMapState extends State<StreetMap> with SingleTickerProviderStateMixin {
  static final left = <String, (double, double, double)>{};
  final cam = _Camera();
  late final move = AnimationController(vsync: this)..addListener(glide);
  (double, double, double) from = (0, 0, 0), to = (0, 0, 0);
  /// [set] once everything was brought into view, [mine] once the owner moved it. Only then it's remembered.
  bool set = false, mine = false;
  Size size = const Size(360, 400);

  @override
  void initState() {
    super.initState();
    if (left[widget.name] case final l?) { cam.set(l.$1, l.$2, l.$3); set = true; }
    cam.addListener(() { if (mine) left[widget.name] = (cam.x, cam.y, cam.zoom); });
  }
  @override
  void dispose() { move.dispose(); cam.dispose(); super.dispose(); }

  /// Shows everything there is, once it's there.
  void fit() {
    final l = [for (final s in widget.spots) (s.at.lat, s.at.lon), for (final h in widget.tracks) (h.lat, h.lon), if (widget.here case final h?) (h.lat, h.lon)];
    if (l.isEmpty) return;
    final p = [for (final (a, b) in l) flat(a, b)], xs = p.map((e) => e.$1), ys = p.map((e) => e.$2);
    final a = xs.reduce(min), b = xs.reduce(max), c = ys.reduce(min), d = ys.reduce(max);
    final z = [if (b > a) log((size.width - 90) / 256 / (b - a)) / ln2, if (d > c) log((size.height - 110) / 256 / (d - c)) / ln2, 15.0].reduce(min);
    set = true;
    cam.set((a + b) / 2, (c + d) / 2, max(2, z));
  }

  void go(double x, double y, double z, {int ms = 260}) { mine = true; from = (cam.x, cam.y, cam.zoom); to = (x, y, z.clamp(1, 19)); move..stop()..value = 0..animateTo(1, duration: Duration(milliseconds: ms), curve: Curves.decelerate); }
  void glide() { final k = move.value; cam.set(from.$1 + (to.$1 - from.$1) * k, from.$2 + (to.$2 - from.$2) * k, from.$3 + (to.$3 - from.$3) * k); }
  /// Keeps the place under the finger where it is.
  (double, double) around(Offset at, double z) {
    final d = at - size.center(Offset.zero), w = 256 * pow(2, z.clamp(1, 19));
    return (cam.x + d.dx / cam.world - d.dx / w, cam.y + d.dy / cam.world - d.dy / w);
  }
  void zoom(double by, [Offset? at]) { final (x, y) = around(at ?? size.center(Offset.zero), cam.zoom + by); go(x, y, cam.zoom + by); }

  @override
  Widget build(BuildContext context) => SizedBox(height: widget.height, child: LayoutBuilder(builder: (context, box) {
    final t = context.t, on = StreetMap.streets;
    size = box.biggest;
    if (!set) fit();
    return Semantics(label: widget.label, container: true, child: Stack(children: [
      Positioned.fill(child: Hand(
        down: move.stop,
        move: (by, grow, at) {
          mine = true;
          final z = (cam.zoom + log(grow) / ln2).clamp(1.0, 19.0), w = 256 * pow(2, z);
          final (x, y) = around(at, z);
          cam.set(x - by.dx / w, y - by.dy / w, z);
        },
        fling: (v) { final d = v * .16; go(cam.x - d.dx / cam.world, cam.y - d.dy / cam.world, cam.zoom, ms: 600); },
        twice: (at) => zoom(1, at),
        tap: (p) {
          final hit = [for (final (s, o) in cam.drawn) if ((o - p).distance < 26) (s, (o - p).distance)]..sort((a, b) => a.$2.compareTo(b.$2));
          if (hit.isNotEmpty) widget.pick?.call(hit.first.$1);
        },
        child: RepaintBoundary(child: ClipRect(child: CustomPaint(painter: _Ground(cam, widget.spots, widget.tracks, widget.here, t, on)))),
      )),
      Positioned(right: 10, top: 10, child: Column(spacing: 8, children: [
        if (widget.menu != null) _Knob(LucideIcons.layers, 'Map settings', widget.menu!),
        if (widget.grow != null) _Knob(LucideIcons.maximize2, 'Full screen', widget.grow!),
      ])),
      Positioned(right: 10, bottom: 30, child: Column(spacing: 8, children: [
        if (widget.here case final h?) _Knob(LucideIcons.locateFixed, 'Where you are', () { final (x, y) = flat(h.lat, h.lon); go(x, y, max(cam.zoom, 14)); }),
        _Knob(LucideIcons.plus, 'Closer', () => zoom(1)), _Knob(LucideIcons.minus, 'Further away', () => zoom(-1)),
      ])),
      if (on) Positioned(right: 0, bottom: 0, child: Semantics(button: true, child: GestureDetector(
        onTap: () => Phone.ask('map.credit').catchError((_) => null),
        child: Container(color: t.bg.withValues(alpha: .85), padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4), child: Text('© OpenStreetMap contributors', style: sans(11.5, c: t.ink))),
      ))),
      if (on) Positioned(left: 10, top: 10, right: 64, child: Align(alignment: Alignment.topLeft, child: ListenableBuilder(listenable: _Sheets.it, builder: (_, _) => _Sheets.it.trouble == null ? const SizedBox() : Material(
        color: t.bg, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: BorderSide(color: t.line)),
        child: InkWell(onTap: _Sheets.it.again, child: Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 8), child: Text.rich(TextSpan(text: '${_Sheets.it.trouble}. ', children: [TextSpan(text: 'Try again', style: sans(13, w: 600, c: t.read))]), style: sans(13, c: t.ink)))),
      )))),
    ]));
  }));
}

class _Knob extends StatelessWidget {
  const _Knob(this.icon, this.name, this.onTap);
  final IconData icon;
  final String name;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(color: context.t.bg, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: BorderSide(color: context.t.line)), clipBehavior: Clip.antiAlias, child: Tap(icon, name, onTap, size: 19));
}

/// How strong a signal is, as a word and its colour.
(String, String) force(int level, {bool wifi = false}) => level > (wifi ? -60 : -90) ? ('ok', 'Strong') : level > (wifi ? -75 : -105) ? ('wait', 'Fair') : ('stop', 'Weak');

/// Almost without colour, so that what's drawn on top stands out. For dark, light and dark change places.
const _day = ColorFilter.matrix([.48, .47, .05, 0, 0, .14, .81, .05, 0, 0, .14, .47, .39, 0, 0, 0, 0, 0, 1, 0]);
const _night = ColorFilter.matrix([-.2, -.67, -.07, 0, 246, -.2, -.67, -.07, 0, 246, -.2, -.67, -.07, 0, 246, 0, 0, 0, 1, 0]);

class _Ground extends CustomPainter {
  _Ground(this.cam, this.spots, this.tracks, this.here, this.t, this.on) : super(repaint: Listenable.merge([cam, _Sheets.it]));
  final _Camera cam;
  final List<Spot> spots;
  final List<Heard> tracks;
  final Near? here;
  final Tones t;
  final bool on;
  @override
  bool shouldRepaint(_Ground o) => true;

  @override
  void paint(Canvas c, Size s) {
    final w = cam.world, ox = cam.x * w - s.width / 2, oy = cam.y * w - s.height / 2, view = Offset.zero & s;
    c.drawRect(view, Paint()..color = t.p1);
    // Leans to the finer level, because a phone has more than one dot for each of the map's.
    final z = (cam.zoom + .35).round().clamp(1, 19), n = 1 << z, side = w / n;
    final want = <(_At, double)>[], ink = Paint()..colorFilter = (t.dark ? _night : _day)..filterQuality = FilterQuality.medium, grid = Paint()..color = t.line;
    for (var y = max(0, (oy / side).floor()); y < n && y * side < oy + s.height; y++) {
      for (var x = (ox / side).floor(); x * side < ox + s.width; x++) {
        final r = Rect.fromLTRB((x * side - ox).roundToDouble(), (y * side - oy).roundToDouble(), ((x + 1) * side - ox).roundToDouble(), ((y + 1) * side - oy).roundToDouble());
        if (!on) { c.drawLine(r.topLeft, r.topRight, grid); c.drawLine(r.topLeft, r.bottomLeft, grid); continue; }
        final a = (z, x % n, y);
        want.add((a, (r.center - view.center).distance));
        // While a piece is on its way, the coarser one below it stands in.
        for (var up = 0; up < 6 && z - up > 0; up++) {
          final i = _Sheets.it[(z - up, a.$2 >> up, a.$3 >> up)];
          if (i == null) continue;
          final k = i.width / (1 << up), m = (1 << up) - 1;
          c.drawImageRect(i, Rect.fromLTWH((a.$2 & m) * k, (a.$3 & m) * k, k, k), r, ink);
          break;
        }
      }
    }
    if (on) { want.sort((a, b) => a.$2.compareTo(b.$2)); _Sheets.it.want([for (final (a, _) in want) a]); }

    Offset put(double lat, double lon) { final (x, y) = flat(lat, lon); var q = x * w - ox; if (q < -w / 2) q += w; if (q > w / 2 + s.width) q -= w; return Offset(q, y * w - oy); }
    double wide(double lat, double m) => m / (40075017 * cos(lat * pi / 180)) * w;

    final show = [for (final x in spots) (x, put(x.at.lat, x.at.lon))]..sort((a, b) => _rank(a.$1) - _rank(b.$1));
    final inside = show.where((e) => view.inflate(20).contains(e.$2)).length, loud = show.any((e) => e.$1.strong || e.$1.odd);
    for (final (x, p) in show) {
      final r = wide(x.at.lat, x.at.off), k = x.odd ? t.stop : x.strong ? t.ink : t.dim;
      if (r < 16 || r > 3000 || !view.inflate(r).contains(p) || loud && !x.strong && !x.odd || inside > 30 && !x.strong && !x.odd) continue;
      c.drawCircle(p, r, Paint()..color = k.withValues(alpha: .09));
      final line = Paint()..color = k..style = PaintingStyle.stroke..strokeWidth = 1.3;
      // A dashed line for our own guess.
      if (!x.ours) { c.drawCircle(p, r, line); } else { final m = (2 * pi * r / 10).round(); for (var i = 0; i < m; i++) { c.drawArc(Rect.fromCircle(center: p, radius: r), i * 2 * pi / m, pi * 1.1 / m, false, line); } }
    }
    final edge = Paint()..color = t.bg;
    for (final h in tracks) {
      final p = put(h.lat, h.lon);
      if (!view.inflate(8).contains(p)) continue;
      final k = force(h.level).$1, r = k == 'ok' ? 5.5 : k == 'wait' ? 4.5 : 3.5;
      c.drawCircle(p, r + 1.5, edge); c.drawCircle(p, r, Paint()..color = t.state(k));
    }

    final drawn = <(Spot, Offset)>[], names = <Rect>[];
    for (final (x, p) in show) {
      if (!view.inflate(20).contains(p)) continue;
      drawn.add((x, p));
      final hot = x.strong || x.odd;
      if (inside > 30 && !hot) { c.drawCircle(p, 6, edge); c.drawCircle(p, 4.5, Paint()..color = t.dim); continue; }
      final r = hot ? 14.0 : 12.0, b = RRect.fromRectAndRadius(Rect.fromCircle(center: p, radius: r), Radius.circular(x.ours ? r : 4)), k = x.odd ? t.stop : t.ink;
      c.drawRRect(b.inflate(1.5), edge); c.drawRRect(b, Paint()..color = hot ? k : t.bg);
      if (!hot) c.drawRRect(b, Paint()..color = t.dim..style = PaintingStyle.stroke..strokeWidth = 1.2);
      icon(c, x.odd ? LucideIcons.circleAlert : x.icon, p, hot ? 16 : 13, hot ? t.bg : t.dim);
    }
    cam.drawn = drawn;

    if (here case final h?) {
      final p = put(h.lat, h.lon), r = wide(h.lat, h.off);
      if (r > 12 && r < 2000) c.drawCircle(p, r, Paint()..color = t.read.withValues(alpha: .12));
      names.add(Rect.fromCircle(center: p, radius: 9)); c.drawCircle(p, 9, edge); c.drawCircle(p, 6.5, Paint()..color = t.read);
    }
    for (final (x, p) in drawn.reversed) {
      if (inside > 12 && !x.strong && !x.odd) continue;
      final q = TextPainter(text: TextSpan(text: x.name, style: sans(12, w: x.strong || x.odd ? 600 : 500, c: x.odd ? t.stop : t.ink)), textDirection: TextDirection.ltr, maxLines: 1, ellipsis: '…')..layout(maxWidth: 130);
      final r = Rect.fromCenter(center: p + const Offset(0, 25), width: q.width + 8, height: q.height + 1);
      if (names.any(r.overlaps)) continue;
      names.add(r); c.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(3)), Paint()..color = t.bg.withValues(alpha: .88)); q.paint(c, r.topLeft + const Offset(4, .5));
    }

    // A round length that fits in 90 dots.
    final per = 40075017 * cos(unflat(cam.x, cam.y).$1 * pi / 180) / w, top = pow(10, (log(per * 90) / ln10).floor()).toDouble(), len = [5, 2, 1].firstWhere((k) => k * top <= per * 90) * top, px = len / per;
    final bar = Offset(12, s.height - 10), words = len < 1000 ? '${len.round()} m' : '${(len / 1000).round()} km';
    c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(6, s.height - 28, 18 + max(px, 44), s.height - 5), const Radius.circular(3)), Paint()..color = t.bg.withValues(alpha: .85));
    final ruler = Paint()..color = t.ink..strokeWidth = 1.6;
    c.drawLine(bar, bar + Offset(px, 0), ruler); c.drawLine(bar, bar - const Offset(0, 4), ruler); c.drawLine(bar + Offset(px, 0), bar + Offset(px, -4), ruler);
    text(c, words, bar + const Offset(3, -17), sans(11.5, c: t.ink));
  }
  static int _rank(Spot s) => s.odd ? 2 : s.strong ? 1 : 0;
}

// ---------- what was heard, on the map ----------

/// The map for one kind, 'cell' or 'wifi', with what was kept and what [now] hears. Loads nothing from the network before the owner allows it.
class PlacesMap extends StatefulWidget {
  const PlacesMap(this.kind, {super.key, this.now = const [], this.here, this.full = false, this.only});
  final String kind;
  /// What the last look found: towers, or networks.
  final List<Rec> now;
  final Near? here;
  final bool full;
  /// Shows one tower or network alone.
  final String? only;
  @override
  State<PlacesMap> createState() => _PlacesMapState();
}

class _PlacesMapState extends State<PlacesMap> {
  Ground? g;
  Near? here;
  String? only, trouble;
  bool asking = false;
  bool get cell => widget.kind == 'cell';
  String key(Rec r) => cell ? towerKey(r) : '${r['bssid']}';

  @override
  void initState() {
    super.initState();
    only = widget.only;
    load(); Phone.it.about('runs').addListener(load); Phone.it.addListener(ask);
    Phone.row('map.here').then((r) { if (mounted) setState(() => here = Ground.near(r == null ? null : {...r, 'radius': r['accuracy']})); }, onError: (_) {});
  }
  @override
  void dispose() { Phone.it.about('runs').removeListener(load); Phone.it.removeListener(ask); super.dispose(); }
  /// While a scan goes on, new places join the map every 15 seconds.
  @override
  void didUpdateWidget(PlacesMap o) { super.didUpdateWidget(o); if (!identical(o.now, widget.now) && DateTime.now().difference(read).inSeconds >= 15) load(); }
  DateTime read = DateTime.now();
  Future<void> load() async { read = DateTime.now(); final l = await Ground.load(widget.kind); if (mounted) { setState(() => g = l); ask(); } }

  /// Looks up the towers heard right now, one after another. The others wait until the owner taps them.
  Future<void> ask() async {
    if (mounted) setState(() {});
    if (!cell || asking || trouble != null || g == null || Phone.it.prefs['mapCells'] != 'on') return;
    asking = true;
    try {
      for (final r in widget.now) {
        final k = key(r);
        if (!mounted || Phone.it.prefs['mapCells'] != 'on') return;
        if (r['cell'] == null || r['gen'] == '5G' || g!.masts.containsKey(k) || !g!.seen.containsKey(k)) continue;
        final m = Ground.near(await Phone.row('map.mast', k));
        if (mounted) setState(() => g!.masts[k] = m);
      }
    } on PlatformException catch (e) { trouble = e.message; if (mounted) setState(() {}); } finally { asking = false; }
  }

  void menu() => sheet(context, 'Map', (c) => [ListenableBuilder(listenable: Phone.it, builder: (c, _) => Column(children: [
    Line(title: 'Streets from OpenStreetMap', lines: 4, sub: 'Loads only what you look at. Its server sees your internet address and roughly which area that is.', end: Toggle(StreetMap.streets, (v) => mapSwitch('mapTiles', v), name: 'Streets from OpenStreetMap')),
    if (cell) _askLine(c),
    FutureBuilder(future: Phone.ask<int>('map.size'), builder: (c, s) => Line(title: 'Saved pieces of map', sub: 'Kept on this phone for 30 days at most${s.data == null ? '' : ', ${size(s.data!)} now'}', lines: 2, end: Btn('Delete', () async { await Phone.ask('map.clear'); _Sheets.it.drop(); if (c.mounted) Navigator.pop(c); if (mounted) context.say('Saved pieces deleted'); }, kind: Kind.outline))),
    Line(title: '© OpenStreetMap contributors', sub: 'Who makes the map, and its licence', onTap: () => Phone.ask('map.credit').catchError((_) => null)),
  ]))]);
  Widget _askLine(BuildContext c) => Line(title: 'Ask BeaconDB where towers stand', lines: 5, sub: 'An open map made by volunteers. It gets the numbers of the 2G, 3G and 4G towers you hear, and nothing else from Backchatter. Its server also sees your internet address, and keeps that for 28 days.', end: Toggle(Phone.it.prefs['mapCells'] == 'on', (v) { trouble = null; mapSwitch('mapCells', v); }, name: 'Ask BeaconDB where towers stand'));

  @override
  Widget build(BuildContext context) {
    final t = context.t, g = this.g, heard = {for (final r in widget.now) if (!cell || r['cell'] != null) key(r): r};
    if (g == null) return SizedBox(height: widget.full ? null : 420, child: Center(child: CircularProgressIndicator(strokeWidth: 2, color: t.faint)));
    final alarms = {for (final f in Kit.it.findings) if (f['settled'] == null) '${f['key']}'};
    bool shows(String k) => only == null || only == k;
    Spot spot(String k, Near at, {required bool ours}) {
      final r = heard[k] ?? g.seen[k] ?? const {};
      return Spot(k, _name(r), at, cell ? LucideIcons.radioTower : LucideIcons.wifi, ours: ours, strong: only == k || (cell ? r['own'] == true : r['using'] == true), odd: r['odd'] == true || r['copy'] != null || alarms.contains('${widget.kind}:$k'));
    }
    final spots = [
      for (final e in g.guesses.entries) if (shows(e.key)) spot(e.key, e.value, ours: true),
      for (final e in g.masts.entries) if (e.value != null && shows(e.key)) spot(e.key, e.value!, ours: false),
    ];
    // With several at one place the strongest counts.
    final best = <(int, int), Heard>{};
    if (cell || only != null) { for (final e in g.heard.entries) { if (shows(e.key)) { for (final h in e.value) { if (h.level > -140) { final c = ((h.lat * 3000).round(), (h.lon * 3000).round()); if (h.level > (best[c]?.level ?? -999)) best[c] = h; } } } } }
    final map = StreetMap(
      spots: spots, tracks: best.values.toList(), here: widget.here ?? here, name: '${widget.kind}${widget.only ?? ''}', height: widget.full ? null : 420, menu: menu,
      label: 'Map with ${many(spots.length, cell ? 'tower' : 'network')} and ${many(best.length, 'place')} where they were heard', pick: (s) => show(g, s.id),
      grow: widget.full ? null : () => context.go(MapPage(widget.kind, now: widget.now, here: widget.here ?? here, only: only)),
    );
    final notes = [
      if (Phone.it.prefs['mapTiles'] == null) Note('The streets come from OpenStreetMap, piece by piece. Its server sees your internet address and roughly which area you look at. Nothing is loaded until you allow it.', icon: LucideIcons.map, action: 'Load the streets', onAction: () => mapSwitch('mapTiles', true)),
      if (only != null) Line(icon: cell ? LucideIcons.radioTower : LucideIcons.wifi, title: 'Only ${_name(heard[only] ?? g.seen[only] ?? const {})}', sub: '${many(best.length, 'place')} where you heard it', end: widget.only != null ? null : Btn('Show all', () => setState(() => only = null), kind: Kind.outline)),
      _legend(context, spots, best.isNotEmpty),
      if (trouble != null) Note('$trouble. The other towers haven’t been looked up.', state: 'wait', action: 'Try again', onAction: () { trouble = null; ask(); }),
    ];
    if (widget.full) return Column(children: [Expanded(child: map), ConstrainedBox(constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .35), child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [...notes, const SizedBox(height: 8)])))]);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      map, ...notes,
      if (cell) ...[
        say(context, g.guesses.isEmpty ? 'No tower has a place yet. A phone can’t ask a tower where it stands, so Backchatter guesses from where you heard it: at least 4 places, spread over 300 m. Keep watching while you’re out and the map fills.'
          : '${g.guesses.length} of ${g.seen.length} towers have a place from your own walks. A guess needs 4 places spread over 300 m. The circle shows how far off it may be.'),
        _askLine(context),
      ] else say(context, g.guesses.isEmpty ? 'Networks appear here once you scan with Location on.' : 'Each network is drawn near where you heard it loudest.'),
    ]);
  }

  String _name(Rec r) => cell ? towerName(r) : '${r['ssid'] ?? ''}'.isEmpty ? 'Hidden network' : '${r['ssid']}';

  void show(Ground g, String k) {
    setState(() => only = k);
    final r = {...?g.seen[k], ...?widget.now.where((r) => key(r) == k).firstOrNull};
    if (cell) { showTower(context, r); return; }
    final at = g.guesses[k];
    sheet(context, _name(r), (c) => [
      Facts([('Protection', r['security'] as String?), ('Channel', r['channel'] == null ? null : '${r['channel']}'), ('Address', k), ('First seen', r['first'] is int ? when(r['first'] as int) : null), ('Times seen', r['n'] == null ? null : '${r['n']}')]),
      if (at != null) _openLine(c, 'Our guess', at, _name(r)),
    ]);
  }

  Widget _legend(BuildContext context, List<Spot> l, bool track) {
    final t = context.t;
    Widget k(Widget mark, String s) => Row(mainAxisSize: MainAxisSize.min, spacing: 6, children: [mark, Flexible(child: Text(s, style: sans(12.5, c: t.dim)))]);
    Widget dot(String state, double d) => Container(width: d, height: d, decoration: BoxDecoration(color: t.state(state), shape: BoxShape.circle));
    Widget ring(bool round) => Container(width: 13, height: 13, decoration: BoxDecoration(border: Border.all(color: t.ink, width: 1.4), borderRadius: BorderRadius.circular(round ? 7 : 2)));
    return Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 2), child: Wrap(spacing: 16, runSpacing: 5, children: [
      if (track) ...[k(dot('ok', 11), 'Strong here'), k(dot('wait', 9), 'Fair'), k(dot('stop', 7), 'Weak')],
      if (l.any((s) => s.ours)) k(ring(true), cell ? 'Tower, our guess' : 'Network'),
      if (l.any((s) => !s.ours)) k(ring(false), 'Tower, from BeaconDB'),
      if (l.any((s) => s.strong && only == null)) k(Container(width: 13, height: 13, decoration: BoxDecoration(color: t.ink, shape: BoxShape.circle)), 'In use'),
      if (l.any((s) => s.odd)) k(Icon(LucideIcons.circleAlert, size: 14, color: t.stop), 'Looks odd'),
      if (widget.here != null || here != null) k(dot('read', 11), 'You'),
    ]));
  }
}

/// Writes the switch on the phone side first, which checks it before anything goes out.
Future<void> mapSwitch(String key, bool on) async {
  await Phone.ask('pref', {'key': key, 'value': on ? 'on' : 'off'});
  Phone.it.set(key, on ? 'on' : 'off');
  if (key == 'mapTiles' && on) _Sheets.it.again();
}

class MapPage extends StatelessWidget {
  const MapPage(this.kind, {super.key, this.now = const [], this.here, this.only});
  final String kind;
  final List<Rec> now;
  final Near? here;
  final String? only;
  @override
  Widget build(BuildContext context) => Scaffold(body: SafeArea(child: Column(children: [
    SizedBox(height: 52, child: Row(children: [Tap(LucideIcons.arrowLeft, 'Back', () => Navigator.maybePop(context)), const SizedBox(width: 2), Expanded(child: Semantics(header: true, child: Text(kind == 'cell' ? 'Towers on the map' : 'Networks on the map', maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(18.5, w: 600, c: context.t.ink))))])),
    Expanded(child: PlacesMap(kind, now: now, here: here, full: true, only: only)),
  ])));
}

// ---------- one tower ----------

Widget _openLine(BuildContext c, String who, Near at, String name) => Line(
  title: who, sub: 'Within about ${far(at.off)}', lines: 2,
  end: Btn('Open in Maps', () async { try { await Phone.ask('map.open', {'lat': at.lat, 'lon': at.lon, 'name': name}); } on PlatformException catch (e) { if (c.mounted) c.say(e.message ?? 'No app opens maps'); } }, kind: Kind.outline),
);

/// What is known about a tower, and where it may stand.
void showTower(BuildContext context, Rec r) {
  final level = r['level'] as num?;
  sheet(context, towerName(r), (c) => [
    for (final s in (r['signs'] as List? ?? const [])) sign(c, r['odd'] == true ? 'stop' : 'wait', '$s'),
    Facts([
      ('Operator', r['operator'] as String?), ('In use', r['own'] == null ? null : r['own'] == true ? 'Yes' : 'No, only heard'), ('Strength', level == null ? null : level <= -140 ? 'Not given' : '$level dBm, ${force(level.toInt()).$2.toLowerCase()}'),
      ('Band', r['band'] == null ? null : '${r['gen'] == '5G' ? 'n' : 'B'}${r['band']}'), ('Area code', r['area'] == null ? null : '${r['area']}'), ('Cell number', r['cell'] == null ? 'Not given' : '${r['cell']}'),
      ('Network', r['mcc'] == null ? null : '${r['mcc']} ${r['mnc'] ?? ''}'), ('Radio channel', r['channel'] == null ? null : '${r['channel']}'), ('Radio code', r['code'] == null ? null : '${r['code']}'),
    ]),
    if (r['cell'] == null) say(c, 'Neighbours often don’t say who they are until the phone uses them.') else _Where(r),
  ]);
}

class _Where extends StatefulWidget {
  const _Where(this.r);
  final Rec r;
  @override
  State<_Where> createState() => _WhereState();
}

class _WhereState extends State<_Where> {
  Ground? g;
  String? trouble;
  bool busy = false;
  late final k = towerKey(widget.r);
  @override
  void initState() { super.initState(); Ground.load('cell').then((v) { if (mounted) setState(() => g = v); }, onError: (_) {}); }
  Future<void> ask() async {
    setState(() { busy = true; trouble = null; });
    try { final m = Ground.near(await Phone.row('map.mast', k)); g!.masts[k] = m; Phone.it.about('runs').value++; } on PlatformException catch (e) { trouble = e.message; }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final g = this.g;
    if (g == null) return const SizedBox(height: 40);
    final was = g.seen[k], ours = g.guesses[k], open = g.masts[k], name = towerName(widget.r), n = g.heard[k]?.length ?? 0, can = const {'2G', '3G', '4G'}.contains(widget.r['gen']);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (was != null) Facts([('First seen', when(was['first'] as int)), ('Times seen', '${was['n']}'), ('Places', '$n')]),
      const Head('Where it stands', top: 10),
      if (ours != null) _openLine(context, 'Our guess from $n places', ours, name),
      if (open != null) _openLine(context, 'BeaconDB', open, name),
      if (ours == null && open == null) say(context, 'Not known yet. A guess needs 4 places, spread over 300 m, where you heard it.${g.masts.containsKey(k) ? ' BeaconDB doesn’t know it either.' : ''}', top: 0),
      if (ours != null || open != null) say(context, 'Your maps app lets you look around there, with street pictures where it has them.'),
      if (trouble != null) say(context, '$trouble.', state: 'stop'),
      if (!g.masts.containsKey(k) && can && Phone.it.prefs['mapCells'] == 'on') Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: Row(children: [Btn('Ask BeaconDB', ask, kind: Kind.outline, wide: true, busy: busy)])),
    ]);
  }
}

String _since(int ms) { final d = day(ms); return d == 'Today' || d == 'Yesterday' ? d.toLowerCase() : d; }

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
  late Future<Ground> all = Ground.load('cell');
  void fresh() { if (mounted) setState(() => all = Ground.load('cell')); }
  @override
  void initState() { super.initState(); Phone.it.about('runs').addListener(fresh); }
  @override
  void dispose() { Phone.it.about('runs').removeListener(fresh); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    // A run that has only begun says nothing yet, so the last one stays on the map.
    final d = widget.d['towers'] == null ? Kit.it.data('cell') : widget.d;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Tabs(const [('Now', null), ('Map', null), ('History', null)], tab, (i) => setState(() => tab = i)),
      if (tab == 0) ...widget.now else if (tab == 1) PlacesMap('cell', now: recs(d['towers']), here: Ground.near({...d, 'radius': 0}))
      else FutureBuilder(future: all, builder: (context, s) {
        final g = s.data, l = [...?g?.seen.values]..sort((a, b) => (b['last'] as int).compareTo(a['last'] as int));
        if (g == null) return const SizedBox(height: 200);
        if (l.isEmpty) return const Empty(LucideIcons.radioTower, 'No towers yet', 'Each tower the phone hears is kept here for 3 months, with when and where you met it.');
        return Column(children: [
          const SizedBox(height: 4),
          for (final r in l.take(200)) Line(
            icon: LucideIcons.radioTower, title: towerName(r), onTap: () => showTower(context, r),
            sub: [if ('${r['operator'] ?? ''}'.isNotEmpty) '${r['operator']}', '${many(r['n'] as int, 'time')} since ${_since(r['first'] as int)}', 'last ${ago(r['last'] as int).toLowerCase()}'].join(', '), lines: 2,
            end: g.guesses.containsKey('${r['key']}') || g.masts['${r['key']}'] != null ? Icon(LucideIcons.mapPin, size: 17, color: context.t.dim, semanticLabel: 'On the map') : null,
          ),
          if (l.length > 200) say(context, 'The 200 latest of ${l.length}.'),
        ]);
      }),
    ]);
  }
}
