import 'dart:math';
import 'dart:typed_data';

import 'ui.dart';

/// Draws small things from above at an angle, as flat line drawings. Plain boxes only.
class Iso {
  Iso(this.c, this.t, Size z, List<(double, double, double)> fit, {double pad = 8}) {
    final p = [for (final (x, y, h) in fit) _flat(x, y, h)];
    final l = p.map((o) => o.dx).reduce(min), r = p.map((o) => o.dx).reduce(max), u = p.map((o) => o.dy).reduce(min), d = p.map((o) => o.dy).reduce(max);
    _k = min((z.width - pad * 2) / (r - l), (z.height - pad * 2) / (d - u));
    _o = Offset(z.width / 2 - (l + r) / 2 * _k, z.height / 2 - (u + d) / 2 * _k);
  }
  final Canvas c;
  final Tones t;
  late final double _k;
  late final Offset _o;

  static Offset _flat(double x, double y, double h) => Offset((x - y) * .7071, (x + y) * .35355 - h * .86603);
  Offset at(double x, double y, double h) => _flat(x, y, h) * _k + _o;

  static List<(double, double)> _ring(double x, double y, double w, double d, double r) => r <= 0
      ? [(x + w, y), (x + w, y + d), (x, y + d), (x, y)]
      : [for (final (cx, cy, a) in [(x + w - r, y + r, -90), (x + w - r, y + d - r, 0), (x + r, y + d - r, 90), (x + r, y + r, 180)]) for (var i = 0; i <= 6; i++) (cx + r * cos((a + i * 15) * pi / 180), cy + r * sin((a + i * 15) * pi / 180))];

  static Path _path(List<Offset> p) => Path()..addPolygon(p, true);
  Paint _pen(Color k, double w) => Paint()..color = k..style = PaintingStyle.stroke..strokeWidth = w..strokeJoin = StrokeJoin.round..strokeCap = StrokeCap.round;

  /// A box with rounded corners. [edge] and [wide] light it up.
  void box(double x, double y, double w, double d, double h, double tall, {double r = .8, Color? edge, double wide = 1}) => _solid(_ring(x, y, w, d, r), h, tall, edge ?? t.ink, edge == null ? .9 : max(1.8, wide));
  void tube(double x, double y, double r, double h, double tall) => _solid([for (var i = 0; i < 24; i++) (x + r * cos(i * pi / 12), y + r * sin(i * pi / 12))], h, tall, t.ink, .9);

  void _solid(List<(double, double)> ring, double h, double tall, Color edge, double wide) {
    final top = [for (final (x, y) in ring) at(x, y, h + tall)], low = [for (final (x, y) in ring) at(x, y, h)], hull = _path(_hull([...top, ...low]));
    c.drawPath(hull, Paint()..color = t.p2);
    for (var i = 0; i < ring.length; i++) {
      final j = (i + 1) % ring.length, nx = ring[j].$2 - ring[i].$2, ny = ring[i].$1 - ring[j].$1;
      // Sides that face right are a little darker than those that face left.
      if (nx + ny > 0 && nx > ny) c.drawPath(_path([top[i], top[j], low[j], low[i]]), Paint()..color = t.p3);
    }
    c.drawPath(_path(top), Paint()..color = t.dark ? t.p1 : t.bg);
    c.drawPath(_path(top), _pen(t.faint.withValues(alpha: .6), .7));
    c.drawPath(hull, _pen(edge, wide));
  }

  static List<Offset> _hull(List<Offset> l) {
    final s = [...l]..sort((a, b) => a.dx != b.dx ? a.dx.compareTo(b.dx) : a.dy.compareTo(b.dy));
    double turn(Offset o, Offset a, Offset b) => (a.dx - o.dx) * (b.dy - o.dy) - (a.dy - o.dy) * (b.dx - o.dx);
    List<Offset> half(Iterable<Offset> p) { final h = <Offset>[]; for (final q in p) { while (h.length > 1 && turn(h[h.length - 2], h.last, q) <= 0) { h.removeLast(); } h.add(q); } return h..removeLast(); }
    return [...half(s), ...half(s.reversed)];
  }

  void line(List<(double, double, double)> p, {Color? k, double w = .9}) => c.drawPath(Path()..addPolygon([for (final (x, y, h) in p) at(x, y, h)], false), _pen(k ?? t.ink, w));
  void circle(double x, double y, double r, double h, {Color? k}) => c.drawPath(_path([for (var i = 0; i < 28; i++) at(x + r * cos(i * pi / 14), y + r * sin(i * pi / 14), h)]), _pen(k ?? t.ink, .9));

  /// Words lying flat on a surface.
  void word(String s, double x, double y, double h, double size, {Color? k}) {
    final p = TextPainter(text: TextSpan(text: s, style: mono(20, w: 600, c: k ?? t.ink)), textDirection: TextDirection.ltr)..layout();
    final f = size / 20, o = at(x, y, h), a = at(x + 1, y, h) - o, b = at(x, y + 1, h) - o;
    c..save()..transform(Float64List.fromList([a.dx * f, a.dy * f, 0, 0, b.dx * f, b.dy * f, 0, 0, 0, 0, 1, 0, o.dx, o.dy, 0, 1]));
    p.paint(c, Offset(-p.width / 2, -p.height / 2));
    c.restore();
  }
}

/// The ESP32-P4 Nano. [on] are parts at work (radio, pins), [lit] parts that pass the work on.
class BoardPainter extends CustomPainter {
  BoardPainter(this.t, {this.on = const {}, this.lit = const {}, this.plugged = true});
  final Tones t;
  final Set<String> on, lit;
  final bool plugged;
  static const _fit = [(0.0, 0.0, -6.0), (60.0, 0.0, 0.0), (0.0, 60.0, 0.0), (60.0, 60.0, -6.0), (0.0, 0.0, 18.0), (72.0, 30.0, 0.0)];

  /// Where the radio, the main chip and the port are, for what moves on top.
  static (Offset, Offset, Offset) spots(Canvas c, Tones t, Size z) { final i = Iso(c, t, z, _fit); return (i.at(11.5, 10, 5.8), i.at(30.5, 30.5, 5.8), i.at(62, 31, 3.8)); }

  @override
  bool shouldRepaint(BoardPainter o) => o.t != t || o.plugged != plugged || o.on.join() != on.join() || o.lit.join() != lit.join();

  @override
  void paint(Canvas c, Size z) {
    const h = 1.8;
    final i = Iso(c, t, z, _fit);
    Color? of(String p) => on.contains(p) ? t.read : lit.contains(p) ? t.ink : null;
    i.box(0, 0, 60, 60, 0, h, r: 3);
    for (final (x, y) in const [(3.5, 3.5), (56.5, 3.5), (3.5, 56.5), (56.5, 56.5)]) { i.circle(x, y, 1.7, h); i.circle(x, y, 2.5, h, k: t.faint); }
    for (var n = 0; n < 7; n++) {
      i.line([(38, 24 + n * 1.3, h), (44, 24 + n * 1.3, h), (46 + n * .6, 26 + n * 1.3, h)], k: t.p3);
      i.line([(22, 23 + n * 1.5, h), (17 - n * .5, 23 + n * 1.5, h), (15 - n * .5, 21 + n * 1.5, h)], k: t.p3);
      i.line([(24 + n * 1.6, 38, h), (24 + n * 1.6, 42 + n * .5, h)], k: t.p3);
    }
    void pins(double x, double y, int n, double dx, double dy, double px, double py) { for (var r = 0; r < 2; r++) { for (var k = 0; k < n; k++) { final a = x + k * dx + r * px, b = y + k * dy + r * py; i.line([(a, b, h + 2.4), (a, b, h + 7)]); } } }
    // Back to front, so that what is nearer covers what is behind it.
    i.box(5, 8, 13, 18, h, .9, r: .6, edge: of('c6')); i.box(5.8, 13, 11.4, 12.2, h + .9, 2.2, r: .5, edge: of('c6'));
    i.line([for (var n = 0; n < 6; n++) ...[(6.4 + n * 1.9, n.isOdd ? 11.9 : 9, h + .95), (6.4 + n * 1.9 + 1.9, n.isOdd ? 11.9 : 9, h + .95)]], k: of('c6'));
    i.word('C6', 11.5, 19.2, h + 3.1, 5, k: of('c6'));
    i.box(1.6, 30, 5.4, 25, h, 2.4, r: .3, edge: of('pins')); pins(3, 31.5, 9, 0, 2.55, 2.55, 0);
    i.box(22, 8, 9, 9, h, 3.2, r: .6); i.circle(26.5, 12.5, 3, h + 3.2, k: t.faint); i.box(34, 8, 4.5, 6, h, 1.2, r: .3);
    i.box(42, 3, 15, 19, h, 12.5, r: .6);
    i.line([for (final (x, z) in const [(44.5, 3.4), (54.5, 3.4), (54.5, 10.0), (51.6, 10.0), (51.6, 11.8), (47.4, 11.8), (47.4, 10.0), (44.5, 10.0), (44.5, 3.4)]) (x, 22, z)]);
    for (var n = 0; n < 8; n++) { i.line([(45.6 + n * 1.1, 22, 3.4), (45.6 + n * 1.1, 22, 5.6)], k: t.faint); }
    i.box(23, 23, 15, 15, h, 2, edge: of('p4')); i.word('P4', 30.5, 30.5, h + 2, 6, k: of('p4'));
    i.box(12, 53, 28, 5.2, h, 2.4, r: .3, edge: of('pins')); pins(13.4, 54.4, 10, 2.6, 0, 0, 2.6);
    i.box(50, 26.5, 12, 9, h, 3.4, edge: of('usb'));
    i.line([for (final (y, z) in const [(28.0, 3.0), (27.6, 3.6), (28.0, 4.3), (34.0, 4.3), (34.4, 3.6), (34.0, 3.0), (28.0, 3.0)]) (62, y, z)]);
    i.box(48, 40, 11, 12, h, 1.5, r: .5); i.box(55, 41.5, 8, 9, h + .4, .7, r: .6);
    for (final y in const [48.0, 54.0]) { i.box(43, y, 3.4, 3.4, h, 1, r: .4); i.tube(44.7, y + 1.7, .9, h + 1, .7); }
    final away = plugged ? 0.0 : 16.0;
    i.box(64 + away, 27.4, 9, 7.2, 2.3, 2.4, r: 1.6, edge: of('usb')); i.line([(73 + away, 31, 3.4), (96 + away, 31, 3.4)], w: 1.2);
  }
}

/// A plugged-in device, opened up: one block for each thing it says it does.
class DevicePainter extends CustomPainter {
  DevicePainter(this.t, this.blocks);
  final Tones t;
  /// A short word, and whether it's the odd one.
  final List<(String, String?)> blocks;
  @override
  bool shouldRepaint(DevicePainter o) => o.t != t || o.blocks.join() != blocks.join();

  @override
  void paint(Canvas c, Size z) {
    final n = blocks.length.clamp(1, 4), w = 24.0 * n + 14;
    final i = Iso(c, t, z, [(-24, 8, 0), (-24, 28, 0), (w, 0, 0), (0, 36, 0), (w, 36, 0), (0, 0, 16)]);
    i.box(-24, 8, 26, 20, 1.5, 7, r: 1);
    for (final y in const [11.0, 21.0]) { i.box(-19, y, 5, 4, 8.5, .1, r: .4); }
    i.box(0, 0, w, 36, 0, 6, r: 6);
    for (final (k, (s, state)) in blocks.take(4).indexed) { final e = state == null ? null : t.state(state); i.box(10.0 + k * 24, 8, 20, 20, 6, 4, edge: e); i.word(s, 20.0 + k * 24, 18, 10, s.length > 4 ? 5 : 7, k: e); }
  }
}
