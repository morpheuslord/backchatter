import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show PointMode;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'phone.dart';
import 'previews.dart';
import 'tool_pages.dart';
import 'ui.dart';
import 'words.dart';

const _deg = pi / 180;

/// The point on the ground right under a satellite, in degrees. [az] and [el] are where the phone sees it, [km] is how high it flies.
///
/// The phone, the centre of the earth and the satellite make a triangle with two known sides, and its angle at the phone is 90° + [el].
/// That gives the angle at the centre, which is how far to walk from the phone towards [az].
(double, double) under(double lat, double lon, double az, double el, double km) {
  const r = 6371.0;
  final e = el * _deg, a = az * _deg, la = lat * _deg, far = pi / 2 - e - asin(r * cos(e) / (r + km));
  final s = (sin(la) * cos(far) + cos(la) * sin(far) * cos(a)).clamp(-1.0, 1.0);
  final o = lon + atan2(sin(a) * sin(far) * cos(la), cos(far) - sin(la) * s) / _deg;
  return (asin(s) / _deg, (o + 540) % 360 - 180);
}

/// Where the sun stands straight overhead, in degrees. Good to a few hundredths of one.
(double, double) sunOver(int ms) {
  final n = ms / 86400000 - 10957.5, g = (357.528 + .9856003 * n) * _deg;
  final l = (280.46 + .9856474 * n + 1.915 * sin(g) + .02 * sin(2 * g)) * _deg, tilt = (23.439 - 4e-7 * n) * _deg;
  final turn = 280.46061837 + 360.98564736629 * n;
  return (asin(sin(tilt) * sin(l)) / _deg, (atan2(cos(tilt) * sin(l), cos(l)) / _deg - turn + 180) % 360 - 180);
}

/// Who runs each system, and the letter its satellites carry.
const _systems = {
  'GPS': ('United States', 'G'), 'Galileo': ('European Union', 'E'), 'GLONASS': ('Russia', 'R'), 'BeiDou': ('China', 'C'),
  'QZSS': ('Japan', 'J'), 'NavIC': ('India', 'I'), 'SBAS': ('Helps GPS be more exact in one region', 'S'),
};

/// One satellite. Android lists it once for each band it's heard on, so those are put together here.
class Bird {
  Bird(this.sys, this.id, this.az, this.el, this.db, this.used, this.bands);
  final String sys;
  final int id;
  double az, el, db;
  bool used;
  final Set<bool> bands;

  static List<Bird> all(Object? sats) {
    final l = <String, Bird>{};
    for (final s in recs(sats)) {
      double n(String k) { final v = s[k]; return v is num && v.isFinite ? v.toDouble() : 0; }
      final db = n('db');
      if (db <= 0) continue;
      final b = l.putIfAbsent('${s['sys']} ${s['id']}', () => Bird('${s['sys']}', n('id').toInt(), n('az'), n('el'), db, false, {}));
      if (db > b.db) { b.db = db; b.az = n('az'); b.el = n('el'); }
      b.used |= s['used'] == true;
      b.bands.add(s['l5'] == true);
    }
    return l.values.toList()..sort((a, b) => b.db.compareTo(a.db));
  }

  String get number => '${_systems[sys]?.$2 ?? ''}${two(sys == 'QZSS' && id > 192 ? id - 192 : id)}';
  /// Stays over one part of the world: the turn takes as long as the earth's own.
  bool get daily => switch (sys) { 'QZSS' || 'NavIC' || 'SBAS' => true, 'BeiDou' => id <= 10 || id == 13 || id == 16 || id >= 38 && id <= 40 || id >= 59 && id <= 63, _ => false };
  double get km => daily ? 35786 : switch (sys) { 'Galileo' => 23222, 'GLONASS' => 19130, 'BeiDou' => 21528, _ => 20180 };
  /// Android gives zeros while it doesn't know where a satellite is.
  bool get placed => (az != 0 || el != 0) && el > -5 && _systems.containsKey(sys);
}

const _winds = ['north', 'north-east', 'east', 'south-east', 'south', 'south-west', 'west', 'north-west'];
String point(double lat, double lon) => '${lat.abs().round()}° ${lat < 0 ? 'S' : 'N'}, ${lon.abs().round()}° ${lon < 0 ? 'W' : 'E'}';

void _facts(BuildContext context, Bird b, (double, double)? me) {
  final g = me == null || !b.placed ? null : under(me.$1, me.$2, b.az, b.el, b.km);
  sheet(context, '${b.sys} ${b.number}', (c) => [Facts([
    (b.sys == 'SBAS' ? 'What it does' : 'Run by', _systems[b.sys]?.$1), ('Number', '${b.id}'),
    ('In use', b.used ? 'Yes, for your position' : 'No, only heard'),
    ('Strength', '${b.db.round()} dB, ${b.db >= 38 ? 'strong' : b.db >= 25 ? 'fair' : 'weak'}'),
    ('Bands', [if (b.bands.contains(false)) 'Main, near 1.6 GHz', if (b.bands.contains(true)) 'Second, near 1.2 GHz'].join('\n')),
    ('In your sky', b.placed ? '${b.el.round()}° up in the ${_winds[(b.az / 45).round() % 8]}' : 'Android doesn’t say'),
    ('Flies over', g == null ? null : 'About ${point(g.$1, g.$2)}'),
    ('Orbit', '${b.km ~/ 1000},${'${(b.km % 1000).round()}'.padLeft(3, '0')} km up. ${b.daily ? 'One turn a day, so it stays over the same part of the world.' : 'About two turns a day.'}'),
  ])]);
}

/// Circle, square, triangle, diamond, five and six corners: one shape for each system, filled when it's in use.
void _mark(Canvas c, Offset o, double r, String sys, bool used, Tones t) {
  final n = switch (sys) { 'Galileo' => 4, 'GLONASS' => 3, 'BeiDou' => 4, 'QZSS' => 5, 'NavIC' => 6, _ => 0 }, turn = sys == 'Galileo' ? pi / 4 : 0.0;
  final p = Path();
  if (n == 0) { p.addOval(Rect.fromCircle(center: o, radius: r)); }
  else { p.addPolygon([for (var i = 0; i < n; i++) o + Offset(sin(turn + i * 2 * pi / n), -cos(turn + i * 2 * pi / n)) * r * 1.2], true); }
  c.drawPath(p, Paint()..color = used ? t.ink : t.bg);
  c.drawPath(p, Paint()..color = used ? t.ink : t.dim..style = PaintingStyle.stroke..strokeWidth = 1.5);
}
class _Mark extends CustomPainter {
  const _Mark(this.sys, this.used, this.t);
  final String sys;
  final bool used;
  final Tones t;
  @override
  void paint(Canvas c, Size s) => _mark(c, s.center(Offset.zero), 5.5, sys, used, t);
  @override
  bool shouldRepaint(_Mark o) => o.sys != sys || o.used != used || o.t != t;
}
Widget _shape(BuildContext c, String sys, bool used) => CustomPaint(size: const Size(16, 16), painter: _Mark(sys, used, c.t));

/// The satellites page: [sky] as it was, the globe, and every signal.
class SkyTabs extends StatefulWidget {
  const SkyTabs(this.d, this.live, {super.key, required this.sky});
  final Rec d;
  final bool live;
  final Widget sky;
  @override
  State<SkyTabs> createState() => _SkyTabsState();
}

class _SkyTabsState extends State<SkyTabs> {
  /// Outlives the page, so a run that starts or ends doesn't change the tab.
  static int tab = 0;
  (double, double)? last;

  @override
  void initState() {
    super.initState();
    Phone.row('map.here').then((r) { if (mounted && r?['lat'] is num && r?['lon'] is num) setState(() => last = ((r!['lat'] as num).toDouble(), (r['lon'] as num).toDouble())); }, onError: (_) {});
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.d, l = Bird.all(d['sats']), la = d['lat'], lo = d['lon'], me = la is num && lo is num ? (la.toDouble(), lo.toDouble()) : last;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Tabs(const [('Sky', null), ('Globe', null), ('Signals', null)], tab, (i) => setState(() => tab = i)),
      if (tab == 0) widget.sky else ...[
        if (l.isEmpty) Empty(LucideIcons.satellite, 'No satellites yet', widget.live ? 'The phone is listening. Near a window or outdoors it hears them within seconds.' : 'None was heard in this run. Try again outdoors.')
        else if (tab == 1) ...globe(context, l, me) else ...signals(context, l, me),
      ],
    ]);
  }

  List<Widget> globe(BuildContext context, List<Bird> l, (double, double)? me) {
    final shown = me == null ? const <Bird>[] : l.where((b) => b.placed).toList(), when = widget.live ? null : widget.d['at'] as int?;
    return [
      Globe(shown, me, at: when, pick: (b) => _facts(context, b, me)),
      if (me == null) const Note('Backchatter needs to know where you are to work out what each satellite flies over. Run it once near a window or outdoors.')
      else ...[
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 4), child: Wrap(spacing: 14, runSpacing: 4, children: [
          for (final s in _systems.keys) if (shown.any((b) => b.sys == s)) Row(mainAxisSize: MainAxisSize.min, spacing: 5, children: [_shape(context, s, true), Text(s, style: sans(12.5, c: context.t.dim))]),
        ])),
        Totals([('In use', '${l.where((b) => b.used).length}'), ('Heard', '${l.length}'), ('On the globe', '${shown.length}')]),
        say(context, 'Each one is drawn above the place it flies over. Filled ones, with a line to you, are in use. Tap one to learn about it.', top: 0),
        say(context, 'The darker side has night${when == null ? ' now' : ', as it was at ${hm(when)}'}. Satellites fly much higher than drawn, so that the globe fits beside them.', top: 0),
        if (shown.length < l.length) say(context, 'Android hasn’t said yet where ${many(l.length - shown.length, 'of them is', 'of them are')}.', top: 0),
      ],
    ];
  }

  List<Widget> signals(BuildContext context, List<Bird> l, (double, double)? me) => [
    Fig(140, 'The ${min(12, l.length)} strongest signals', (c, s, t) {
      final top = l.take(12).toList(), b = s.width / max(8, top.length);
      for (final (i, x) in top.indexed) {
        final h = (x.db / 55).clamp(.03, 1) * (s.height - 40), mid = b * (i + .5), r = RRect.fromRectAndRadius(Rect.fromLTWH(mid - b * .34, s.height - 20 - h, b * .68, h), const Radius.circular(2));
        c.drawRRect(r, x.used ? (Paint()..color = t.ink) : (Paint()..color = t.dim..style = PaintingStyle.stroke..strokeWidth = 1.2));
        text(c, '${x.db.round()}', Offset(mid, s.height - 38 - h), sans(11.5, c: t.dim), center: true); text(c, x.number, Offset(mid, s.height - 17), sans(11, c: t.dim), center: true);
      }
    }),
    say(context, 'Strength in dB. Above 38 is strong, below 25 is weak. Filled ones are in use.', top: 0),
    for (final b in l) Line(
      lead: _shape(context, b.sys, b.used), title: '${b.sys} ${b.number}', sub: '${b.used ? 'In use' : 'Only heard'}${b.bands.length > 1 ? ', on two bands' : ''}',
      end: figure(context, '${b.db.round()} dB'), onTap: () => _facts(context, b, me),
    ),
  ];
}

/// Takes every touch for itself, so the page behind doesn't scroll while one turns or pinches what's inside.
class Hand extends StatefulWidget {
  const Hand({super.key, required this.child, required this.move, this.tap, this.twice, this.fling, this.down});
  final Widget child;
  /// How far the fingers went since the last call, how much further apart they are, and where they are.
  final void Function(Offset by, double grow, Offset at) move;
  final void Function(Offset)? tap, twice, fling;
  final VoidCallback? down;
  @override
  State<Hand> createState() => _HandState();
}

class _Eager extends ScaleGestureRecognizer {
  @override
  void addAllowedPointer(PointerDownEvent e) { super.addAllowedPointer(e); resolve(GestureDisposition.accepted); }
}

class _HandState extends State<Hand> {
  double far = 0, was = 1;
  bool many = false;
  Offset at = Offset.zero, before = Offset.zero;
  final held = Stopwatch(), since = Stopwatch();
  @override
  Widget build(BuildContext context) => RawGestureDetector(
    behavior: HitTestBehavior.opaque,
    gestures: {_Eager: GestureRecognizerFactoryWithHandlers<_Eager>(_Eager.new, (g) => g
      ..onStart = (d) { if (!many) { far = 0; held..reset()..start(); widget.down?.call(); } was = 1; at = d.localFocalPoint; if (d.pointerCount > 1) many = true; }
      ..onUpdate = (d) { far += d.focalPointDelta.distance; at = d.localFocalPoint; if (far > 8 || many) widget.move(d.focalPointDelta, d.scale / was, at); was = d.scale; }
      ..onEnd = (d) {
        if (d.pointerCount > 0) { many = true; return; }
        if (many) { many = false; return; }
        if (far > 8) { if (d.velocity.pixelsPerSecond.distance > 80) widget.fling?.call(d.velocity.pixelsPerSecond); return; }
        if (held.elapsedMilliseconds > 500) return;
        if (widget.twice != null && since.isRunning && since.elapsedMilliseconds < 320 && (at - before).distance < 40) { since.stop(); widget.twice!(at); return; }
        since..reset()..start(); before = at; widget.tap?.call(at);
      })},
    child: widget.child,
  );
}

/// The coasts, as points on a ball, each ring with its land on the right-hand side.
List<Float32List> _coasts = const [];
Future<void> loadCoasts() async => _coasts = [for (final r in jsonDecode(await rootBundle.loadString('assets/land.json')) as List) _ball((r as List).cast<num>())];
Float32List _ball(List<num> r) {
  final o = Float32List(r.length ~/ 2 * 3);
  for (var i = 0; i < r.length ~/ 2; i++) { final (x, y, z) = _vec(r[i * 2 + 1] / 10, r[i * 2] / 10); o[i * 3] = x; o[i * 3 + 1] = y; o[i * 3 + 2] = z; }
  return o;
}
(double, double, double) _vec(double lat, double lon) { final a = lat * _deg, o = lon * _deg; return (cos(a) * cos(o), cos(a) * sin(o), sin(a)); }

class Globe extends StatefulWidget {
  const Globe(this.birds, this.me, {super.key, required this.pick, this.at, this.height = 380});
  final List<Bird> birds;
  final (double, double)? me;
  /// When the satellites stood there. Null is now.
  final int? at;
  final double height;
  final ValueChanged<Bird> pick;
  @override
  State<Globe> createState() => _GlobeState();
}

class _GlobeState extends State<Globe> with SingleTickerProviderStateMixin {
  final view = _View();
  late final Ticker tick = createTicker(step);
  Duration was = Duration.zero;
  Offset speed = Offset.zero;
  (double, double)? goal;
  Timer? minute;

  @override
  void initState() {
    super.initState();
    if (widget.me case final m?) { view.lat = m.$1; view.lon = m.$2; }
    if (_coasts.isEmpty) loadCoasts().then((_) { if (mounted) setState(() {}); });
    minute = Timer.periodic(const Duration(minutes: 1), (_) => view.look());
  }
  @override
  void didUpdateWidget(Globe o) { super.didUpdateWidget(o); if (o.me == null && widget.me != null && !view.touched) { view.lat = widget.me!.$1; view.lon = widget.me!.$2; } }
  @override
  void dispose() { minute?.cancel(); tick.dispose(); view.dispose(); super.dispose(); }

  void go() { was = Duration.zero; if (!tick.isActive) tick.start(); }
  void step(Duration now) {
    final dt = was == Duration.zero ? 1 / 60 : min(.05, (now - was).inMicroseconds / 1e6);
    was = now;
    if (goal case final g?) {
      final k = 1 - exp(-7 * dt), dx = (g.$2 - view.lon + 540) % 360 - 180, dy = g.$1 - view.lat;
      view.lon += dx * k; view.lat += dy * k; view.zoom += (1 - view.zoom) * k;
      if (dx.abs() + dy.abs() < .05 && (view.zoom - 1).abs() < .005) { goal = null; tick.stop(); }
    } else {
      turn(speed * dt); speed *= exp(-3.2 * dt);
      if (speed.distance < 6) tick.stop();
    }
    view.look();
  }
  void turn(Offset by) { final k = 1 / (view.radius * _deg); view.lon = (view.lon - by.dx * k + 540) % 360 - 180; view.lat = (view.lat + by.dy * k).clamp(-89.0, 89.0); }

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'A globe with ${many(widget.birds.length, 'satellite')}. The Signals tab lists them.', image: true,
    child: SizedBox(height: widget.height, child: Stack(children: [
      Positioned.fill(child: Hand(
        down: () { view.touched = true; goal = null; tick.stop(); },
        move: (by, grow, _) { view.zoom = (view.zoom * grow).clamp(.8, 7.0); turn(by); view.look(); },
        fling: (v) { speed = v; go(); },
        tap: (p) {
          final hit = [for (final (b, o) in view.spots) if ((o - p).distance < 28) (b, (o - p).distance)]..sort((a, b) => a.$2.compareTo(b.$2));
          if (hit.isNotEmpty) widget.pick(hit.first.$1);
        },
        child: RepaintBoundary(child: ClipRect(child: CustomPaint(painter: _Ball(view, _coasts, widget.birds, widget.me, widget.at, context.t)))),
      )),
      if (widget.me != null) Positioned(right: 10, bottom: 4, child: Tap(LucideIcons.locateFixed, 'Turn to where you are', () { goal = widget.me; speed = Offset.zero; go(); })),
    ])),
  );
}

/// Which way the globe is turned. Drawing listens to this alone, so a turn never rebuilds a widget.
class _View extends ChangeNotifier {
  double lat = 20, lon = 0, zoom = 1, radius = 120;
  bool touched = false;
  /// Where each satellite was drawn last, for taps.
  List<(Bird, Offset)> spots = const [];
  void look() => notifyListeners();
}

class _Ball extends CustomPainter {
  _Ball(this.v, this.land, this.birds, this.me, this.at, this.t) : super(repaint: v);
  final _View v;
  final List<Float32List> land;
  final List<Bird> birds;
  final (double, double)? me;
  final int? at;
  final Tones t;

  @override
  bool shouldRepaint(_Ball o) => true;

  @override
  void paint(Canvas c, Size s) {
    final o = s.center(Offset.zero), r = v.radius = min(s.width, s.height) * .35 * v.zoom, full = Rect.fromCircle(center: o, radius: r);
    final la = v.lat * _deg, lo = v.lon * _deg, ex = -sin(lo), ey = cos(lo), nx = -sin(la) * cos(lo), ny = -sin(la) * sin(lo), nz = cos(la);
    final (fx, fy, fz) = _vec(v.lat, v.lon);
    // To the right, up, and towards the eye.
    (double, double, double) see((double, double, double) p) => (p.$1 * ex + p.$2 * ey, p.$1 * nx + p.$2 * ny + p.$3 * nz, p.$1 * fx + p.$2 * fy + p.$3 * fz);
    Offset put(double x, double y) => o + Offset(x * r, -y * r);

    c.drawCircle(o, r, Paint()..color = t.p1);

    // Land. What lies behind is pushed out to the rim, so each ring stays closed.
    final fill = Path()..fillType = PathFillType.evenOdd, shore = <Offset>[];
    for (final ring in land) {
      final n = ring.length ~/ 3, p = List.filled(n * 3, 0.0);
      var front = false, round = 0;
      for (var i = 0; i < n; i++) {
        final (x, y, z) = see((ring[i * 3], ring[i * 3 + 1], ring[i * 3 + 2]));
        p[i * 3] = x; p[i * 3 + 1] = y; p[i * 3 + 2] = z;
        if (z >= 0) front = true;
      }
      if (!front) continue;
      var ax = p[n * 3 - 3], ay = p[n * 3 - 2], az = p[n * 3 - 1], first = true;
      void to(double x, double y) { final q = put(x, y); first ? fill.moveTo(q.dx, q.dy) : fill.lineTo(q.dx, q.dy); first = false; }
      void rim(double x, double y) { final h = sqrt(x * x + y * y); if (h > 1e-9) to(x / h, y / h); }
      for (var i = 0; i < n; i++) {
        final x = p[i * 3], y = p[i * 3 + 1], z = p[i * 3 + 2];
        if ((ay < 0) != (y < 0) && ax - ay * (x - ax) / (y - ay) < 0) round += y < 0 ? 1 : -1;
        if (z >= 0 && az >= 0) { to(x, y); shore..add(put(ax, ay))..add(put(x, y)); }
        else if ((z >= 0) != (az >= 0)) {
          final k = az / (az - z), mx = ax + (x - ax) * k, my = ay + (y - ay) * k, h = sqrt(mx * mx + my * my), e = put(mx / h, my / h);
          rim(mx, my);
          if (z >= 0) { to(x, y); shore..add(e)..add(put(x, y)); } else { rim(x, y); shore..add(put(ax, ay))..add(e); }
        } else {
          // A long step behind the globe follows the rim instead of cutting across.
          var steps = ((atan2(y, x) - atan2(ay, ax) + 3 * pi) % (2 * pi) - pi) / .1;
          final from = atan2(ay, ax), m = steps.abs().ceil();
          if (m > 1) { steps = steps * .1 / m; for (var j = 1; j < m; j++) { to(cos(from + steps * j), sin(from + steps * j)); } }
          rim(x, y);
        }
        ax = x; ay = y; az = z;
      }
      fill.close();
      // The point behind the middle is land: then everything outside the ring, seen from here, is what was drawn. Turn it over.
      if (round > 0) fill.addOval(full);
    }
    c.drawPath(fill, Paint()..color = t.p3);
    c.drawPoints(PointMode.lines, shore, Paint()..color = t.dim..strokeWidth = .9);

    // Lines of latitude and longitude, every 30 degrees.
    final grid = <Offset>[];
    void along(double Function(int) a, double Function(int) b, int n) {
      (double, double, double)? q;
      for (var i = 0; i <= n; i++) { final p = see(_vec(a(i), b(i))); if (q != null && q.$3 >= 0 && p.$3 >= 0) grid..add(put(q.$1, q.$2))..add(put(p.$1, p.$2)); q = p; }
    }
    for (var a = -60; a <= 60; a += 30) { along((_) => a.toDouble(), (i) => i * 6.0, 60); }
    for (var b = 0; b < 360; b += 30) { along((i) => -90 + i * 6.0, (_) => b.toDouble(), 30); }
    c.drawPoints(PointMode.lines, grid, Paint()..color = t.faint.withValues(alpha: .28)..strokeWidth = .7);

    // Night is the half turned away from the sun: the rim on the dark side, and back along the line between day and night.
    final (sa, sb) = sunOver(at ?? DateTime.now().millisecondsSinceEpoch);
    final (sx, sy, sz) = see(_vec(sa, sb));
    final h = sqrt(sx * sx + sy * sy);
    final night = Path();
    if (h < 1e-4) { if (sz < 0) night.addOval(full); }
    else {
      final ux = -sy / h, uy = sx / h;
      for (var i = 0; i <= 60; i++) { final a = pi * i / 60, q = put(ux * cos(a) - sx / h * sz * sin(a), uy * cos(a) - sy / h * sz * sin(a)); i == 0 ? night.moveTo(q.dx, q.dy) : night.lineTo(q.dx, q.dy); }
      for (var i = 0; i <= 60; i++) { final a = pi * i / 60, q = put(-ux * cos(a) - sx / h * sin(a), -uy * cos(a) - sy / h * sin(a)); night.lineTo(q.dx, q.dy); }
      night.close();
    }
    c.drawPath(night, Paint()..color = Colors.black.withValues(alpha: t.dark ? .5 : .2));
    c.drawCircle(o, r, Paint()..color = t.faint..style = PaintingStyle.stroke);

    final m = me;
    final home = m == null ? null : _vec(m.$1, m.$2), here = home == null ? null : see(home), spots = <(Bird, Offset, bool)>[];
    bool hides((double, double, double) p, double up) => p.$3 < 0 && (p.$1 * p.$1 + p.$2 * p.$2) * up * up < 1;
    if (m != null && home != null) {
      for (final b in birds) {
        final g = under(m.$1, m.$2, b.az, b.el, b.km), to = _vec(g.$1, g.$2), p = see(to), up = b.daily ? 1.4 : 1.24;
        final behind = hides(p, up);
        if (b.used) {
          final way = Path();
          var pen = false;
          for (var i = 0; i <= 24; i++) {
            final k = i / 24, mx = home.$1 + (to.$1 - home.$1) * k, my = home.$2 + (to.$2 - home.$2) * k, mz = home.$3 + (to.$3 - home.$3) * k, l = sqrt(mx * mx + my * my + mz * mz), q = see((mx / l, my / l, mz / l)), a = 1 + (up - 1) * sin(k * pi / 2);
            if (hides(q, a)) { pen = false; continue; }
            final z = put(q.$1 * a, q.$2 * a); pen ? way.lineTo(z.dx, z.dy) : way.moveTo(z.dx, z.dy); pen = true;
          }
          c.drawPath(way, Paint()..color = t.ink.withValues(alpha: .55)..style = PaintingStyle.stroke..strokeWidth = 1.2);
        }
        if (!behind) spots.add((b, put(p.$1 * up, p.$2 * up), p.$3 >= 0));
      }
    }
    if (here != null && here.$3 >= 0) { final q = put(here.$1, here.$2); c.drawCircle(q, 7, Paint()..color = t.bg); c.drawCircle(q, 5, Paint()..color = t.read); }
    spots.sort((a, b) => (a.$1.used ? 1 : 0) - (b.$1.used ? 1 : 0));
    for (final (b, q, _) in spots) { _mark(c, q, 5.5, b.sys, b.used, t); }
    final names = <Rect>[for (final (_, q, _) in spots) Rect.fromCircle(center: q, radius: 7), if (here != null) Rect.fromCircle(center: put(here.$1, here.$2), radius: 8)];
    for (final (b, q, _) in spots.reversed) {
      for (final at in [q + const Offset(9, -8), q + const Offset(-33, -8), q + const Offset(-12, 7), q + const Offset(-12, -24)]) {
        final box = at & const Size(25, 16);
        if (box.left < 2 || box.right > s.width - 2 || names.any(box.overlaps)) continue;
        names.add(box); text(c, b.number, at, sans(12, w: b.used ? 600 : 400, c: b.used ? t.ink : t.dim)); break;
      }
    }
    v.spots = [for (final (b, q, _) in spots) (b, q)];
  }
}
