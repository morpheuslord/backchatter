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
/// A rough distance, never a false exact one: to the nearest 5 m close up, coarser far off.
String roughly(double m) => m < 20 ? 'under 20 m' : m < 300 ? 'about ${(m / 5).round() * 5} m' : m < 950 ? 'about ${(m / 50).round() * 50} m' : m < 9500 ? 'about ${(m / 1000).toStringAsFixed(1)} km' : 'about ${(m / 1000).round()} km';

// ---------- rough distance from a radio ----------

/// The middle frequency of a Wi-Fi channel in MHz, from its band and number. A rough value is enough here.
double freqMhz(String? band, int? channel) {
  final ch = channel ?? 0;
  final f = band == '6 GHz' ? 5950 + 5 * ch
    : band == '5 GHz' ? 5000 + 5 * ch
    : band == '2.4 GHz' ? (ch == 14 ? 2484 : 2407 + 5 * ch)
    : ch >= 32 ? 5000 + 5 * ch : ch >= 1 ? (ch == 14 ? 2484 : 2407 + 5 * ch) : 2442;
  return f.toDouble().clamp(2400, 7125);
}

/// A rough distance in metres to a Wi-Fi access point from its strength and channel, by log-distance path loss.
/// [level] is dBm, [at1m] the strength a 2.4 GHz radio gives at one metre, [n] how fast it fades. Higher bands
/// fade faster, so the same strength means a shorter distance. Noisy by nature: good to a factor of about two.
double rssiMetres(int level, {String? band, int? channel, double n = 3, double at1m = -40}) {
  final f = freqMhz(band, channel);
  final a = at1m - 20 * (log(f / 2442) / ln10);
  return pow(10, (a - level) / (10 * n)).toDouble().clamp(0.5, 5000);
}

/// The one-metre reference for a Bluetooth device on 2.4 GHz: the same figure Wi-Fi uses, shifted by the advertised
/// transmit power when the advertisement carries one. A device that shouts from farther still reads as close, so a
/// stronger transmitter means a longer guessed distance for the same strength. Bounded, because the field is hostile.
double bleAt1m(num? tx) => -40 + (tx == null ? 0 : tx.toDouble().clamp(-60.0, 20.0));

/// A rough distance in metres to the serving tower from its timing advance, the round-trip delay the tower measures.
/// One 4G step is about 78 m, one 2G step about 554 m. Null for a tower that gives none, or a kind without it.
double? taMetres(int? ta, String? gen) => ta == null || ta < 0 ? null : switch (gen) { '4G' => ta * 78.125, '2G' => ta * 553.5, _ => null };

/// A spot where a transmitter was heard, and how far off it probably stood from there.
typedef Range = ({double lat, double lon, double dist, int level});

/// Where a transmitter probably stands, worked out from several spots and the rough distance guessed at each.
/// Weighted least squares: the strong, near spots count most. Null while there are fewer than [need] spots far
/// enough apart, or while they lie so nearly in a line that the fix could fall on either side of the walk.
Near? walk(Iterable<Range> all, {double grid = 25, int need = 3, double floor = 25}) {
  // Spots within [grid] metres count as one, keeping the nearest reading, so standing still doesn't outvote a walk.
  final cells = <(int, int), Range>{};
  for (final h in all) {
    if (h.level <= -140 || h.level >= 0) continue;
    final c = ((h.lat * 111320 / grid).floor(), (h.lon * 111320 * cos(h.lat * pi / 180) / grid).floor());
    if (h.dist < (cells[c]?.dist ?? 1e9)) cells[c] = h;
  }
  final l = cells.values.toList();
  if (l.length < need) return null;
  final lat0 = l.map((h) => h.lat).reduce((a, b) => a + b) / l.length, lon0 = l.map((h) => h.lon).reduce((a, b) => a + b) / l.length;
  final mx = 111320 * cos(lat0 * pi / 180);
  final pts = [for (final h in l) (x: (h.lon - lon0) * mx, y: (h.lat - lat0) * 111320, d: h.dist, w: pow(10, h.level / 20).toDouble())];
  // Too little ground covered is really one spot seen twice, not a walk.
  final xs = pts.map((p) => p.x), ys = pts.map((p) => p.y);
  if (xs.reduce(max) - xs.reduce(min) < grid && ys.reduce(max) - ys.reduce(min) < grid) return null;
  final r = pts.reduce((a, b) => a.d < b.d ? a : b); // nearest spot as the anchor
  var saa = 0.0, sab = 0.0, sbb = 0.0, sac = 0.0, sbc = 0.0;
  for (final p in pts) {
    if (identical(p, r)) continue;
    final a = 2 * (p.x - r.x), b = 2 * (p.y - r.y), c = (p.x * p.x + p.y * p.y - p.d * p.d) - (r.x * r.x + r.y * r.y - r.d * r.d), w = p.w;
    saa += w * a * a; sab += w * a * b; sbb += w * b * b; sac += w * a * c; sbc += w * b * c;
  }
  final det = saa * sbb - sab * sab;
  // A near-zero determinant means the spots line up: the distances don't say which side of the walk it's on.
  if (det.abs() < (saa + sbb) * (saa + sbb) * 1e-3) return null;
  final x = (sac * sbb - sbc * sab) / det, y = (saa * sbc - sab * sac) / det;
  final lat = lat0 + y / 111320, lon = lon0 + x / mx;
  // How far off the fix may be: how badly the guessed distances disagree with it, never less than [floor].
  var sw = 0.0, se = 0.0;
  for (final p in pts) { final miss = sqrt((p.x - x) * (p.x - x) + (p.y - y) * (p.y - y)) - p.d; se += p.w * miss * miss; sw += p.w; }
  final off = max(floor, 1.5 * sqrt(se / sw));
  // A fix that lands far outside the spots is not to be trusted.
  if (off > 2000) return null;
  return (lat: lat, lon: lon, off: off);
}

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
    // A tower is placed from the middle of where it was heard. A network needs readings from several spots,
    // because one spot only tells its distance, not which way it lies. Heard from one place it stays a ring (below).
    g.guesses = {for (final e in g.heard.entries) e.key: ?(kind == 'cell' ? guess(e.value) : walk(g._ranges(e.key, e.value)))};
    return g;
  }

  /// Turns each heard spot of a network or device into a spot with its rough distance. Wi-Fi goes by band and channel;
  /// Bluetooth is a 2.4 GHz signal, so it uses the same log-distance model with the advertised transmit power when given.
  Iterable<Range> _ranges(String key, List<Heard> heard) {
    final s = seen[key];
    if (kind == 'ble') { final a = bleAt1m(s?['tx'] as num?); return [for (final h in heard) (lat: h.lat, lon: h.lon, dist: rssiMetres(h.level, at1m: a), level: h.level)]; }
    final band = s?['band'] as String?, ch = (s?['channel'] as num?)?.toInt();
    return [for (final h in heard) (lat: h.lat, lon: h.lon, dist: rssiMetres(h.level, band: band, channel: ch), level: h.level)];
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

/// A transmitter heard from a single spot: its distance is a rough guess, its direction unknown, so it's drawn as a
/// ring around the phone rather than placed at a made-up point. [measured] ones come from Wi-Fi RTT, not the strength.
typedef Reach = ({String id, String name, double metres, bool measured, bool hot, bool odd});

/// A street map to drag, pinch and tap, with [spots] and the places in [tracks] on it. Without [height] it fills what it's given.
class StreetMap extends StatefulWidget {
  const StreetMap({super.key, this.spots = const [], this.tracks = const [], this.rings = const [], this.here, this.pick, this.many, this.menu, this.grow, this.height, this.name = 'map', this.label = 'Street map'});
  final List<Spot> spots;
  final List<Heard> tracks;
  /// Transmitters heard from one spot, drawn as rings at their rough distance around [here].
  final List<Reach> rings;
  final Near? here;
  final ValueChanged<Spot>? pick;
  /// Called instead of [pick] when several transmitters sit at one point, so each stays reachable.
  final ValueChanged<List<Spot>>? many;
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
          if (hit.isEmpty) return;
          // Transmitters that land on one point stay separate: when the tap catches more than one, the owner chooses.
          final near = hit.where((h) => (cam.drawn.firstWhere((d) => d.$1 == hit.first.$1).$2 - cam.drawn.firstWhere((d) => d.$1 == h.$1).$2).distance < 8).map((h) => h.$1).toList();
          if (near.length > 1 && widget.many != null) { widget.many!(near); } else { widget.pick?.call(hit.first.$1); }
        },
        child: RepaintBoundary(child: ClipRect(child: CustomPaint(painter: _Ground(cam, widget.spots, widget.tracks, widget.rings, widget.here, t, on)))),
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
  _Ground(this.cam, this.spots, this.tracks, this.rings, this.here, this.t, this.on) : super(repaint: Listenable.merge([cam, _Sheets.it]));
  final _Camera cam;
  final List<Spot> spots;
  final List<Heard> tracks;
  final List<Reach> rings;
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
      // Each network heard from this one spot lies somewhere on its own ring. The distance is rough, the direction unknown.
      final reached = <(Reach, double)>[];
      for (final x in rings) {
        final rr = wide(h.lat, x.metres);
        if (rr < 10 || rr > 4000 || !view.inflate(rr).contains(p)) continue;
        final k = x.odd ? t.stop : x.hot ? t.ink : t.dim, ring = Paint()..color = k..style = PaintingStyle.stroke..strokeWidth = x.measured ? 1.7 : 1.2;
        // A solid ring for a measured distance, a dashed one for a guess.
        if (x.measured) { c.drawCircle(p, rr, ring); } else { final m = (2 * pi * rr / 9).round().clamp(8, 400); for (var i = 0; i < m; i++) { c.drawArc(Rect.fromCircle(center: p, radius: rr), i * 2 * pi / m, pi / m, false, ring); } }
        reached.add((x, rr));
      }
      names.add(Rect.fromCircle(center: p, radius: 9)); c.drawCircle(p, 9, edge); c.drawCircle(p, 6.5, Paint()..color = t.read);
      // A name at the top of each ring, where the rings stack apart by their size.
      for (final (x, rr) in reached) {
        final q = TextPainter(text: TextSpan(text: x.name, style: sans(11.5, w: x.hot || x.odd ? 600 : 500, c: x.odd ? t.stop : t.ink)), textDirection: TextDirection.ltr, maxLines: 1, ellipsis: '…')..layout(maxWidth: 120);
        final at = Rect.fromCenter(center: p - Offset(0, rr), width: q.width + 8, height: q.height + 1);
        if (!view.contains(at.center) || names.any(at.overlaps)) continue;
        names.add(at); c.drawRRect(RRect.fromRectAndRadius(at, const Radius.circular(3)), Paint()..color = t.bg.withValues(alpha: .88)); q.paint(c, at.topLeft + const Offset(4, .5));
      }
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
  bool asking = false, walking = false;
  bool get cell => widget.kind == 'cell';
  bool get ble => widget.kind == 'ble';
  IconData get _icon => cell ? LucideIcons.radioTower : ble ? LucideIcons.bluetooth : LucideIcons.wifi;
  String key(Rec r) => cell ? towerKey(r) : ble ? '${r['key']}' : '${r['bssid']}';
  bool _shows(String k) => only == null || only == k;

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
    final t = context.t, g = this.g, here = widget.here ?? this.here, heard = {for (final r in widget.now) if (!cell || r['cell'] != null) key(r): r};
    if (g == null) return SizedBox(height: widget.full ? null : 420, child: Center(child: CircularProgressIndicator(strokeWidth: 2, color: t.faint)));
    final alarms = {for (final f in Kit.it.findings) if (f['settled'] == null) '${f['key']}'};
    bool odd(Rec r, String k) => r['odd'] == true || r['copy'] != null || alarms.contains('${widget.kind}:$k');
    Spot spot(String k, Near at, {required bool ours}) {
      final r = heard[k] ?? g.seen[k] ?? const {};
      return Spot(k, _name(r), at, _icon, ours: ours, strong: only == k || (cell ? r['own'] == true : ble ? r['follows'] == true || r['tag'] == true : r['using'] == true), odd: odd(r, k));
    }
    final spots = [
      for (final e in g.guesses.entries) if (_shows(e.key)) spot(e.key, e.value, ours: true),
      for (final e in g.masts.entries) if (e.value != null && _shows(e.key)) spot(e.key, e.value!, ours: false),
    ];
    // Transmitters heard right now whose place isn't known, to draw as rings around the phone.
    final rings = <Reach>[];
    // Wi-Fi or Bluetooth heard from where you stand, sorted by how far off it probably is.
    final reach = <({Rec r, String key, double dist, bool measured})>[];
    if (!cell) {
      for (final r in widget.now) {
        final rtt = ble ? null : (r['rtt'] as num?)?.toDouble();
        final lvl = ((r['level'] as num?) ?? -100).toInt().clamp(-140, -1);
        final dist = rtt ?? (ble ? rssiMetres(lvl, at1m: bleAt1m(g.seen[key(r)]?['tx'] as num?)) : rssiMetres(lvl, band: r['band'] as String?, channel: (r['channel'] as num?)?.toInt()));
        reach.add((r: r, key: key(r), dist: dist, measured: rtt != null));
      }
      reach.sort((a, b) => a.dist.compareTo(b.dist));
      for (final x in reach) {
        if (!_shows(x.key) || g.guesses.containsKey(x.key)) continue; // a placed network or device is a marker, not a ring
        rings.add((id: x.key, name: _name(x.r), metres: x.dist, measured: x.measured, hot: (ble ? x.r['follows'] == true || x.r['tag'] == true : x.r['using'] == true) || only == x.key, odd: odd(x.r, x.key)));
      }
    } else {
      // The serving tower's timing advance is a measured distance from the phone, drawn as a ring around it.
      final own = widget.now.where((r) => r['own'] == true && r['ta'] != null).firstOrNull;
      final d = own == null ? null : taMetres(((own['ta'] as num)).toInt(), own['gen'] as String?);
      if (own != null && d != null && d > 0 && _shows(key(own))) rings.add((id: key(own), name: towerName(own), metres: d, measured: true, hot: true, odd: odd(own, key(own))));
    }
    // With several at one place the strongest counts.
    final best = <(int, int), Heard>{};
    if (cell || only != null) { for (final e in g.heard.entries) { if (_shows(e.key)) { for (final h in e.value) { if (h.level > -140) { final c = ((h.lat * 3000).round(), (h.lon * 3000).round()); if (h.level > (best[c]?.level ?? -999)) best[c] = h; } } } } }
    final map = StreetMap(
      spots: spots, tracks: best.values.toList(), rings: rings, here: here, name: '${widget.kind}${widget.only ?? ''}', height: widget.full ? null : 420, menu: menu,
      label: 'Map with ${many(spots.length, cell ? 'tower' : ble ? 'device' : 'network')}, ${many(rings.length, 'distance ring')} and ${many(best.length, 'place')} where they were heard',
      pick: (s) => show(g, s.id), many: (l) => choose(g, l),
      grow: widget.full ? null : () => context.go(MapPage(widget.kind, now: widget.now, here: here, only: only)),
    );
    final notes = [
      if (Phone.it.prefs['mapTiles'] == null) Note('The streets come from OpenStreetMap, piece by piece. Its server sees your internet address and roughly which area you look at. Nothing is loaded until you allow it.', icon: LucideIcons.map, action: 'Load the streets', onAction: () => mapSwitch('mapTiles', true)),
      if (only != null) Line(icon: _icon, title: 'Only ${_name(heard[only] ?? g.seen[only] ?? const {})}', sub: '${many(best.length, 'place')} where you heard it', end: widget.only != null ? null : Btn('Show all', () => setState(() => only = null), kind: Kind.outline)),
      _legend(context, spots, rings, best.isNotEmpty),
      if (trouble != null) Note('$trouble. The other towers haven’t been looked up.', state: 'wait', action: 'Try again', onAction: () { trouble = null; ask(); }),
    ];
    final tail = cell ? _cellTail(context, g, here) : ble ? _bleTail(context, g, here, reach) : _wifiTail(context, g, here, reach);
    if (widget.full) return Column(children: [Expanded(child: map), ConstrainedBox(constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .42), child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [...notes, ...tail, const SizedBox(height: 8)])))]);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [map, ...notes, ...tail]);
  }

  /// Distinct spots the phone has scanned from, so the owner can see a walk taking shape.
  int _spotsGathered(Ground g) => {for (final l in g.heard.values) for (final h in l) ((h.lat * 111320 / 25).floor(), (h.lon * 111320 * cos(h.lat * pi / 180) / 25).floor())}.length;

  List<Widget> _cellTail(BuildContext context, Ground g, Near? here) {
    final nonePlaced = g.guesses.isEmpty && g.masts.values.every((m) => m == null);
    return [
      say(context, g.guesses.isEmpty ? 'No tower has a place yet. A phone can’t ask a tower where it stands, so Backchatter guesses from where you heard it: at least 4 places, spread over 300 m. Keep watching while you’re out and the map fills.'
        : '${g.guesses.length} of ${g.seen.length} towers have a place from your own walks. A guess needs 4 places spread over 300 m. The circle shows how far off it may be.'),
      if (widget.now.any((r) => r['own'] == true && r['ta'] != null)) say(context, 'The solid ring is how far the tower in use reported itself, from its timing advance. It’s a measured distance, but the direction isn’t known.', top: 0),
      // When nothing is placed, offer the open-map lookup here too, not only in the layers menu. It stays off until turned on.
      if (nonePlaced && Phone.it.prefs['mapCells'] != 'on') Note('No tower has a place yet. BeaconDB, an open map made by volunteers, may know where the 2G, 3G and 4G towers near you stand. It stays off until you turn it on.', icon: LucideIcons.radioTower, action: 'Ask BeaconDB', onAction: () => mapSwitch('mapCells', true))
      else _askLine(context),
    ];
  }

  List<Widget> _wifiTail(BuildContext context, Ground g, Near? here, List<({Rec r, String key, double dist, bool measured})> reach) {
    final l = [for (final x in reach) if (_shows(x.key)) x], placed = g.guesses.length, total = max(g.seen.length, placed);
    return [
      if (here == null) const Note('Turn on Location and allow it, so the map can show how far each network is.', state: 'wait'),
      Line(
        icon: LucideIcons.footprints, lines: 4, onTap: () => setState(() => walking = !walking),
        title: 'Walk around to place them', end: Icon(walking ? LucideIcons.chevronUp : LucideIcons.chevronDown, size: 18, color: context.t.faint),
        sub: '${many(_spotsGathered(g), 'spot')} so far, $placed of $total networks placed. From one spot only the distance is known, so walk a little and the rest settle onto the map.',
      ),
      if (walking) ...[
        for (final x in l) if (!g.guesses.containsKey(x.key)) Line(
          icon: LucideIcons.circleDashed, title: _name(x.r), lines: 2,
          sub: () { final n = _distinct(g.heard[x.key]); return n < 2 ? 'Heard from 1 spot. Walk on to place it.' : 'Heard from ${many(n, 'spot')}, needs 3 apart.'; }(),
          end: figure(context, roughly(x.dist).replaceFirst('about ', '~')),
        ),
        if (l.every((x) => g.guesses.containsKey(x.key))) say(context, 'Every network heard now has a place. Keep walking to place the ones heard earlier.', top: 0),
      ],
      if (l.isNotEmpty) ...[
        const Head('By distance', top: 12),
        for (final x in l) Line(
          lead: Icon(g.guesses.containsKey(x.key) ? LucideIcons.mapPin : LucideIcons.circleDashed, size: 20, color: x.r['copy'] != null ? context.t.stop : context.t.ink),
          title: _name(x.r), lines: 2, onTap: () => show(g, x.key),
          sub: '${roughly(x.dist)}${x.measured ? ', measured' : ' away, guessed'}${g.guesses.containsKey(x.key) ? ', placed on the map' : ''}',
          end: figure(context, '${x.r['level']} dBm'),
        ),
        say(context, 'Distances are rough, guessed from the strength unless marked measured. From one spot the direction isn’t known, so each network is a ring, not a point.'),
      ] else if (g.guesses.isEmpty) say(context, 'Networks appear here once you scan with Location on.'),
    ];
  }

  List<Widget> _bleTail(BuildContext context, Ground g, Near? here, List<({Rec r, String key, double dist, bool measured})> reach) {
    final l = [for (final x in reach) if (_shows(x.key)) x], placed = g.guesses.length, total = max(g.seen.length, placed);
    return [
      if (here == null) const Note('Turn on Location and allow it, so the map can show how far each device is.', state: 'wait'),
      Line(
        icon: LucideIcons.footprints, lines: 4, onTap: () => setState(() => walking = !walking),
        title: 'Walk around to place them', end: Icon(walking ? LucideIcons.chevronUp : LucideIcons.chevronDown, size: 18, color: context.t.faint),
        sub: '${many(_spotsGathered(g), 'spot')} so far, $placed of $total devices placed. From one spot only the distance is known, so walk a little and the rest settle onto the map.',
      ),
      if (walking) ...[
        for (final x in l) if (!g.guesses.containsKey(x.key)) Line(
          icon: LucideIcons.circleDashed, title: _name(x.r), lines: 2,
          sub: () { final n = _distinct(g.heard[x.key]); return n < 2 ? 'Heard from 1 spot. Walk on to place it.' : 'Heard from ${many(n, 'spot')}, needs 3 apart.'; }(),
          end: figure(context, roughly(x.dist).replaceFirst('about ', '~')),
        ),
        if (l.every((x) => g.guesses.containsKey(x.key))) say(context, 'Every device heard now has a place. Keep walking to place the ones heard earlier.', top: 0),
      ],
      if (l.isNotEmpty) ...[
        const Head('By distance', top: 12),
        for (final x in l) Line(
          lead: Icon(g.guesses.containsKey(x.key) ? LucideIcons.mapPin : LucideIcons.circleDashed, size: 20, color: context.t.ink),
          title: _name(x.r), lines: 2, onTap: () => show(g, x.key),
          sub: '${roughly(x.dist)} away, guessed${g.guesses.containsKey(x.key) ? ', placed on the map' : ''}',
          end: figure(context, '${x.r['level']} dBm'),
        ),
        say(context, 'Distances are rough, guessed from the strength. Bluetooth tags can’t be measured, so from one spot the direction isn’t known and each device is a ring, not a point.'),
      ] else if (g.guesses.isEmpty) say(context, 'Devices appear here once you scan with Location on.'),
    ];
  }

  int _distinct(List<Heard>? l) => l == null ? 0 : {for (final h in l) ((h.lat * 111320 / 25).floor(), (h.lon * 111320 * cos(h.lat * pi / 180) / 25).floor())}.length;

  /// When a tap catches several transmitters at one point, the owner picks which to open.
  void choose(Ground g, List<Spot> l) => sheet(context, 'Several here', (c) => [
    for (final s in l) Line(icon: _icon, title: s.name, sub: s.id, lines: 2, onTap: () { Navigator.pop(c); show(g, s.id); }),
  ]);

  String _name(Rec r) => cell ? towerName(r) : ble ? ('${r['name'] ?? ''}'.trim().isEmpty ? '${r['kind'] ?? 'Bluetooth device'}' : '${r['name']}') : '${r['ssid'] ?? ''}'.isEmpty ? 'Hidden network' : '${r['ssid']}';

  void show(Ground g, String k) {
    setState(() => only = k);
    final r = {...?g.seen[k], ...?widget.now.where((r) => key(r) == k).firstOrNull};
    if (cell) { showTower(context, r); return; }
    if (ble) {
      final at = g.guesses[k], lvl = (r['level'] as num?)?.toInt();
      final dist = lvl == null ? null : rssiMetres(lvl.clamp(-140, -1), at1m: bleAt1m(r['tx'] as num?));
      sheet(context, _name(r), (c) => [
        Facts([('Kind', r['kind'] as String?), ('Distance', dist == null ? null : '${roughly(dist)} away, guessed from strength'), ('Strength', lvl == null ? null : '$lvl dBm'), ('Address', k), ('First seen', r['first'] is int ? when(r['first'] as int) : null), ('Times seen', r['n'] == null ? null : '${r['n']}')]),
        if (at != null) _openLine(c, 'Our guess', at, _name(r)) else if (dist != null) say(c, 'Heard from where you stand. The distance is rough; the direction isn’t known from one spot. Walk around and Backchatter can place it on the map.'),
      ]);
      return;
    }
    final at = g.guesses[k], rtt = (r['rtt'] as num?)?.toDouble(), lvl = (r['level'] as num?)?.toInt();
    final dist = rtt ?? (lvl == null ? null : rssiMetres(lvl.clamp(-140, -1), band: r['band'] as String?, channel: (r['channel'] as num?)?.toInt()));
    sheet(context, _name(r), (c) => [
      Facts([('Protection', r['security'] as String?), ('Channel', r['channel'] == null ? null : '${r['channel']}'), ('Distance', dist == null ? null : '${roughly(dist)}${rtt != null ? ', measured' : ' away, guessed from strength'}'), ('Address', k), ('First seen', r['first'] is int ? when(r['first'] as int) : null), ('Times seen', r['n'] == null ? null : '${r['n']}')]),
      if (at != null) _openLine(c, 'Our guess', at, _name(r)) else if (dist != null) say(c, 'Heard from where you stand. The distance is rough; the direction isn’t known from one spot. Walk around and Backchatter can place it on the map.'),
    ]);
  }

  Widget _legend(BuildContext context, List<Spot> l, List<Reach> rings, bool track) {
    final t = context.t;
    Widget k(Widget mark, String s) => Row(mainAxisSize: MainAxisSize.min, spacing: 6, children: [mark, Flexible(child: Text(s, style: sans(12.5, c: t.dim)))]);
    Widget dot(String state, double d) => Container(width: d, height: d, decoration: BoxDecoration(color: t.state(state), shape: BoxShape.circle));
    Widget ring(bool round) => Container(width: 13, height: 13, decoration: BoxDecoration(border: Border.all(color: t.ink, width: 1.4), borderRadius: BorderRadius.circular(round ? 7 : 2)));
    Widget circ(bool solid) => SizedBox(width: 14, height: 14, child: CustomPaint(painter: _RingMark(t, solid)));
    return Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 2), child: Wrap(spacing: 16, runSpacing: 5, children: [
      if (track) ...[k(dot('ok', 11), 'Strong here'), k(dot('wait', 9), 'Fair'), k(dot('stop', 7), 'Weak')],
      if (l.any((s) => s.ours)) k(ring(true), cell ? 'Tower, our guess' : ble ? 'Device, our guess' : 'Network'),
      if (l.any((s) => !s.ours)) k(ring(false), 'Tower, from BeaconDB'),
      if (rings.any((x) => !x.measured)) k(circ(false), 'Distance only'),
      if (rings.any((x) => x.measured)) k(circ(true), cell ? 'Measured, timing advance' : 'Measured, Wi-Fi RTT'),
      if (l.any((s) => s.strong && only == null)) k(Container(width: 13, height: 13, decoration: BoxDecoration(color: t.ink, shape: BoxShape.circle)), ble ? 'Tag' : 'In use'),
      if (l.any((s) => s.odd)) k(Icon(LucideIcons.circleAlert, size: 14, color: t.stop), 'Looks odd'),
      if (widget.here != null || here != null) k(dot('read', 11), 'You'),
    ]));
  }
}

/// The little ring mark in the legend: dashed for a guessed distance, solid for a measured one.
class _RingMark extends CustomPainter {
  _RingMark(this.t, this.solid);
  final Tones t;
  final bool solid;
  @override
  void paint(Canvas c, Size s) {
    final o = s.center(Offset.zero), r = s.width / 2 - 1, p = Paint()..color = t.ink..style = PaintingStyle.stroke..strokeWidth = solid ? 1.7 : 1.3;
    if (solid) { c.drawCircle(o, r, p); } else { const m = 8; for (var i = 0; i < m; i++) { c.drawArc(Rect.fromCircle(center: o, radius: r), i * 2 * pi / m, pi / m, false, p); } }
  }
  @override
  bool shouldRepaint(_RingMark o) => false;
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
    SizedBox(height: 52, child: Row(children: [Tap(LucideIcons.arrowLeft, 'Back', () => Navigator.maybePop(context)), const SizedBox(width: 2), Expanded(child: Semantics(header: true, child: Text(kind == 'cell' ? 'Towers on the map' : kind == 'ble' ? 'Devices on the map' : 'Networks on the map', maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(18.5, w: 600, c: context.t.ink))))])),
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
  final level = r['level'] as num?, td = taMetres((r['ta'] as num?)?.toInt(), r['gen'] as String?);
  sheet(context, towerName(r), (c) => [
    for (final s in (r['signs'] as List? ?? const [])) sign(c, r['odd'] == true ? 'stop' : 'wait', '$s'),
    Facts([
      ('Operator', r['operator'] as String?), ('In use', r['own'] == null ? null : r['own'] == true ? 'Yes' : 'No, only heard'), ('Strength', level == null ? null : level <= -140 ? 'Not given' : '$level dBm, ${force(level.toInt()).$2.toLowerCase()}'),
      ('Distance', td == null ? null : '${roughly(td)}, measured by timing advance'),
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
