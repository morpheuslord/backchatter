import 'dart:math';

import 'phone.dart';
import 'ui.dart';
import 'words.dart';

/// The last minute: received above the line, sent below it.
class MinuteFigure extends StatelessWidget {
  const MinuteFigure(this.data, {super.key, this.height = 70});
  final List<(int, int)> data;
  final double height;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Network activity in the last minute',
    child: SizedBox(height: height, width: double.infinity, child: CustomPaint(painter: _Minute(data, context.t))),
  );
}

class _Minute extends CustomPainter {
  _Minute(this.d, this.t);
  final List<(int, int)> d;
  final Tones t;

  @override
  void paint(Canvas c, Size s) {
    final w = s.width / 60, base = s.height * .68;
    final pi = Paint()..color = t.ink, po = Paint()..color = t.faint;
    // A silent second is a dot on the line, so the figure keeps moving.
    for (var i = 0; i < 60; i++) { c.drawRect(Rect.fromLTWH(i * w, base - 1, w - 1, 1), i < 60 - d.length ? (Paint()..color = t.p3) : pi); }
    if (d.isEmpty) return;
    final top = max(2000, d.map((e) => max(e.$1, e.$2)).reduce(max)).toDouble();
    // Square root, so a quiet second still shows next to a download.
    double f(int v) => v == 0 ? 0 : max(.03, sqrt(v / top));
    for (final (i, (down, up)) in d.indexed) {
      final x = s.width - (d.length - i) * w;
      if (down > 0) { final h = f(down) * (base - 1); c.drawRect(Rect.fromLTWH(x, base - h, w - 1, h), pi); }
      if (up > 0) c.drawRect(Rect.fromLTWH(x, base + 1, w - 1, f(up) * (s.height - base - 1)), po);
    }
  }

  @override
  bool shouldRepaint(_Minute o) => o.d != d || o.t != t;
}

/// 24 thin bars, one per hour.
class HoursFigure extends StatelessWidget {
  const HoursFigure(this.hours, {super.key, this.width = 72, this.height = 22, this.color});
  final List<int> hours;
  final double width, height;
  final Color? color;

  @override
  Widget build(BuildContext context) => SizedBox(width: width, height: height, child: CustomPaint(painter: _Hours(hours, context.t, color ?? context.t.ink)));
}

class _Hours extends CustomPainter {
  _Hours(this.h, this.t, this.color);
  final List<int> h;
  final Tones t;
  final Color color;

  @override
  void paint(Canvas c, Size s) {
    final m = h.fold(0, max), w = s.width / h.length, p = Paint()..color = color, none = Paint()..color = t.p3;
    for (final (i, v) in h.indexed) {
      if (v == 0) { c.drawRect(Rect.fromLTWH(i * w, s.height - 1, max(1, w - 1), 1), none); continue; }
      final y = max(3.0, sqrt(v / max(m, 4)) * (s.height - 1));
      c.drawRect(Rect.fromLTWH(i * w, s.height - y, max(1, w - 1), y), p);
    }
  }

  @override
  bool shouldRepaint(_Hours o) => o.h != h || o.t != t || o.color != color;
}

/// The last 24 hours of one app, with the time under it and the busiest hour's count.
class DayFigure extends StatelessWidget {
  const DayFigure(this.hours, {super.key});
  final List<int> hours;
  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Contacts in the last 24 hours, at most ${hours.fold(0, max)} in one hour',
    child: SizedBox(height: 92, width: double.infinity, child: CustomPaint(painter: _Day(hours, context.t))),
  );
}

class _Day extends CustomPainter {
  _Day(this.h, this.t);
  final List<int> h;
  final Tones t;

  @override
  void paint(Canvas c, Size s) {
    final w = (s.width - 32) / 24, base = s.height - 20, m = h.fold(0, max), now = DateTime.now().hour;
    c.drawRect(Rect.fromLTWH(16, base, s.width - 32, 1), Paint()..color = t.p3);
    for (final (i, v) in h.indexed) {
      final y = v == 0 ? 0.0 : max(2.0, v / max(4, m) * (base - 18));
      c.drawRect(Rect.fromLTWH(16 + i * w + w / 2 - 2.5, base - y, 5, y), Paint()..color = t.ink);
      // The last bar is the hour that is running now.
      final hour = (now - 23 + i) % 24;
      if (hour % 6 == 0) _word(hour.toString().padLeft(2, '0'), mono(12.5, c: t.dim), 30).paint(c, Offset(min(16 + i * w, s.width - 32), base + 3));
    }
    if (m > 0) { final p = _word('$m', mono(12.5, c: t.dim), 60); p.paint(c, Offset(s.width - 16 - p.width, -1)); }
  }

  @override
  bool shouldRepaint(_Day o) => o.h != h || o.t != t;
}

/// Entries over time, newest on the right. Dragging across it keeps only that stretch.
class TimeFigure extends StatefulWidget {
  const TimeFigure(this.items, {super.key, this.range, this.onRange});

  /// When, and what it was: nothing, leak or stop.
  final List<(int, String?)> items;
  final (int, int)? range;
  final ValueChanged<(int, int)?>? onRange;
  @override
  State<TimeFigure> createState() => _TimeFigureState();
}

class _TimeFigureState extends State<TimeFigure> {
  double? a, b;
  @override
  Widget build(BuildContext context) {
    final l = widget.items;
    if (l.length < 2) return const SizedBox();
    var from = l.first.$1, to = from;
    for (final (at, _) in l) { from = min(from, at); to = max(to, at); }
    if (to - from < 1000) return const SizedBox();
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth - 28;
      int when(double x) => from + (((x - 14) / w).clamp(0, 1) * (to - from)).round();
      final r = a != null ? (when(min(a!, b!)), when(max(a!, b!))) : widget.range;
      return Semantics(
        label: '${many(l.length, 'entry', 'entries')} between ${hms(from)} and ${hms(to)}',
        child: GestureDetector(
          onHorizontalDragStart: widget.onRange == null ? null : (d) => setState(() => a = b = d.localPosition.dx),
          onHorizontalDragUpdate: widget.onRange == null ? null : (d) => setState(() => b = d.localPosition.dx),
          onHorizontalDragEnd: widget.onRange == null ? null : (_) { widget.onRange!((a! - b!).abs() > 6 ? r : null); setState(() => a = b = null); },
          onTap: widget.range == null ? null : () => widget.onRange?.call(null),
          child: SizedBox(height: 50, width: double.infinity, child: CustomPaint(painter: _Time(l, from, to, r, context.t))),
        ),
      );
    });
  }
}

class _Time extends CustomPainter {
  _Time(this.l, this.from, this.to, this.range, this.t);
  final List<(int, String?)> l;
  final int from, to;
  final (int, int)? range;
  final Tones t;

  @override
  void paint(Canvas c, Size s) {
    const n = 80;
    final w = (s.width - 28) / n, base = s.height - 17, bins = List.generate(n, (_) => [0, 0, 0]);
    for (final (at, k) in l) { bins[((at - from) / (to - from) * (n - 1)).floor()][k == 'stop' ? 2 : k == 'leak' ? 1 : 0]++; }
    final top = bins.fold(4, (m, b) => max(m, b[0] + b[1] + b[2]));
    for (final (i, b) in bins.indexed) {
      var y = base;
      for (final (j, k) in [t.dim, t.leak, t.stop].indexed) {
        final h = b[j] / top * (base - 2);
        if (h > 0) c.drawRect(Rect.fromLTWH(14 + i * w, y - h, w - 1, h), Paint()..color = k);
        y -= h;
      }
    }
    c.drawRect(Rect.fromLTWH(14, base, s.width - 28, 1), Paint()..color = t.p3);
    final a = _word(hms(from), mono(12, c: t.dim), 90), b = _word(hms(to), mono(12, c: t.dim), 90);
    a.paint(c, Offset(14, base + 2)); b.paint(c, Offset(s.width - 14 - b.width, base + 2));
    if (range case (final p, final q)) {
      double x(int at) => 14 + ((at - from) / (to - from)).clamp(0, 1) * (s.width - 28);
      c.drawRect(Rect.fromLTRB(x(p), 0, max(x(q), x(p) + 2), base), Paint()..color = t.ink.withValues(alpha: .16));
      for (final e in [p, q]) { c.drawRect(Rect.fromLTWH(x(e) - .75, 0, 1.5, base), Paint()..color = t.ink); }
    }
  }

  @override
  bool shouldRepaint(_Time o) => o.l != l || o.range != range || o.t != t;
}

/// Apps on the left, servers on the right. A ribbon is as thick as the traffic between them.
class Ribbons extends StatelessWidget {
  const Ribbons(this.rows, {super.key, required this.leak, required this.onApp, required this.onServer});
  final List<(String pkg, String host, int bytes)> rows;
  final bool Function(String host) leak;
  final void Function(String) onApp, onServer;

  @override
  Widget build(BuildContext context) {
    final l = rows.take(18).toList(), left = {for (final r in l) r.$1}.toList(), right = {for (final r in l) r.$2}.toList();
    final h = max(300.0, max(left.length, right.length) * 36.0), most = l.fold(1, (m, r) => max(m, r.$3));
    double thick(int b) => max(2, sqrt(b / most) * 24);
    Map<String, (double, double)> place(List<String> keys, String Function((String, String, int)) of) {
      final size = [for (final k in keys) l.where((r) => of(r) == k).fold(0.0, (a, r) => a + thick(r.$3))], gap = max(4.0, (h - 24 - size.fold(0.0, (a, b) => a + max(b, 15))) / keys.length);
      var y = 12.0;
      return {for (final (i, k) in keys.indexed) k: () { final p = (y, size[i]); y += max(size[i], 15) + gap; return p; }()};
    }
    final a = place(left, (r) => r.$1), b = place(right, (r) => r.$2);
    final tall = max(h, max(a.values.fold(0.0, (m, v) => max(m, v.$1 + v.$2)), b.values.fold(0.0, (m, v) => max(m, v.$1 + v.$2))) + 20);
    return LayoutBuilder(builder: (context, box) => GestureDetector(
      onTapUp: (d) {
        final side = d.localPosition.dx < 110 ? a : d.localPosition.dx > box.maxWidth - 150 ? b : null;
        for (final e in side?.entries ?? const <MapEntry<String, (double, double)>>[]) { if (d.localPosition.dy > e.value.$1 - 10 && d.localPosition.dy < e.value.$1 + e.value.$2 + 12) return (side == a ? onApp : onServer)(e.key); }
      },
      child: Semantics(label: '${many(left.length, 'app')} and ${many(right.length, 'server')}, joined by how much they exchange', child: SizedBox(height: tall, width: double.infinity, child: CustomPaint(painter: _Ribbons(l, a, b, thick, leak, context.t)))),
    ));
  }
}

class _Ribbons extends CustomPainter {
  _Ribbons(this.l, this.a, this.b, this.thick, this.leak, this.t);
  final List<(String, String, int)> l;
  final Map<String, (double, double)> a, b;
  final double Function(int) thick;
  final bool Function(String) leak;
  final Tones t;

  @override
  void paint(Canvas c, Size s) {
    final x1 = 110.0, x2 = s.width - 146, m = (x1 + x2) / 2, ya = {for (final e in a.entries) e.key: e.value.$1}, yb = {for (final e in b.entries) e.key: e.value.$1};
    for (final (p, h, v) in l) {
      final q = thick(v), y = ya[p]!, z = yb[h]!, k = leak(h);
      c.drawPath(Path()..moveTo(x1, y)..cubicTo(m, y, m, z, x2, z)..lineTo(x2, z + q)..cubicTo(m, z + q, m, y + q, x1, y + q)..close(), Paint()..color = (k ? t.leak : t.ink).withValues(alpha: k ? .5 : .24));
      ya[p] = y + q; yb[h] = z + q;
    }
    for (final e in a.entries) { final (y, h) = e.value; c.drawRect(Rect.fromLTWH(x1 - 3, y, 3, h), Paint()..color = t.ink); final p = _word(Phone.it.name(e.key), sans(13, w: 500, c: t.ink), 96); p.paint(c, Offset(x1 - 9 - p.width, y + h / 2 - p.height / 2)); }
    for (final e in b.entries) { final (y, h) = e.value; final k = leak(e.key) ? t.leak : t.ink; c.drawRect(Rect.fromLTWH(x2, y, 3, h), Paint()..color = k); final p = _word(e.key, sans(12.5, w: 500, c: k), 128); p.paint(c, Offset(x2 + 8, y + h / 2 - p.height / 2)); }
  }

  @override
  bool shouldRepaint(_Ribbons o) => o.l != l || o.t != t;
}

TextPainter _word(String s, TextStyle st, double most) => TextPainter(text: TextSpan(text: s, style: st), textDirection: TextDirection.ltr, maxLines: 1, ellipsis: '…')..layout(maxWidth: most);

/// A capture drawn on one time line: a lane per app with every connection as a tick, which app was open, when the screen was off, and gaps.
class Lanes extends StatelessWidget {
  const Lanes(this.c, {super.key, required this.now, this.onPick, this.most = 8, this.least = 1, this.at});
  final Capture c;
  final int now, most, least;

  /// A moment to point at.
  final int? at;
  final void Function(String pkg, int at)? onPick;

  static const head = 28.0, lane = 30.0, foot = 22.0, left = 42.0;

  @override
  Widget build(BuildContext context) {
    final count = <String, int>{};
    for (final f in c.flows) { count[f.pkg] = (count[f.pkg] ?? 0) + 1; }
    for (final s in c.steps) { if (s.kind == 'open') count.putIfAbsent(s.arg, () => 0); }
    final order = count.keys.toList()..sort((a, b) => count[b]! - count[a]!);
    final pkgs = order.take(most).toList();
    final rows = max(pkgs.length, least), h = head + rows * lane + foot;
    return LayoutBuilder(builder: (context, box) {
      final width = box.maxWidth - left - 16;
      final span = max(c.end(now) - c.start, c.live ? 30000 : 1000);
      return GestureDetector(
        onTapUp: onPick == null || pkgs.isEmpty ? null : (d) {
          final i = ((d.localPosition.dy - head) / lane).floor();
          if (i < 0 || i >= pkgs.length) return;
          onPick!(pkgs[i], c.start + ((d.localPosition.dx - left) / width * span).round().clamp(0, span));
        },
        child: Semantics(
          label: '${many(c.flows.length, 'connection')} from ${many(count.length, 'app')} on a time line',
          child: SizedBox(
            height: h,
            child: Stack(children: [
              Positioned.fill(child: CustomPaint(painter: _Lanes(c, pkgs, rows, now, span, at, context.t))),
              for (final (i, p) in pkgs.indexed) Positioned(left: 16, top: head + i * lane + 5, child: AppIcon(p, size: 20)),
            ]),
          ),
        ),
      );
    });
  }
}

class _Lanes extends CustomPainter {
  _Lanes(this.c, this.pkgs, this.rows, this.now, this.span, this.at, this.t);
  final Capture c;
  final List<String> pkgs;
  final int rows, now, span;
  final int? at;
  final Tones t;

  @override
  void paint(Canvas k, Size s) {
    final w = s.width - Lanes.left - 16, end = c.end(now), bottom = s.height - Lanes.foot;
    double x(int at) => Lanes.left + ((at - c.start) / span * w).clamp(0, w);
    final live = x(end);

    int? off;
    final open = <String, int>{};
    void dark(int a, int b) {
      k.drawRect(Rect.fromLTRB(x(a), Lanes.head, x(b), bottom), Paint()..color = t.p2);
      if (x(b) - x(a) > 24) { final p = _word(String.fromCharCode(LucideIcons.lock.codePoint), TextStyle(fontFamily: LucideIcons.lock.fontFamily, package: LucideIcons.lock.fontPackage, fontSize: 14, color: t.dim, height: 1), 20); p.paint(k, Offset((x(a) + x(b)) / 2 - 7, 9)); }
    }
    final shown = <(String, int, int)>[];
    for (final u in c.usage) {
      final at = u['at'] as int, p = u['pkg'] as String? ?? '';
      switch (u['what']) {
        case 'off': off ??= at;
        case 'on': if (off != null) { dark(off, at); off = null; }
        case 'open': open[p] = at;
        case 'close': final a = open.remove(p); shown.add((p, a ?? c.start, at));
      }
    }
    if (off != null) dark(off, end);
    open.forEach((p, a) => shown.add((p, a, end)));
    for (final (p, a, b) in shown) {
      final i = pkgs.indexOf(p);
      if (i < 0) continue;
      k.drawRect(Rect.fromLTRB(x(a), Lanes.head + i * Lanes.lane + 5, max(x(b), x(a) + 1), Lanes.head + (i + 1) * Lanes.lane - 5), Paint()..color = t.p3);
    }
    for (var i = 0; i < rows; i++) {
      final y = Lanes.head + (i + .5) * Lanes.lane;
      k.drawLine(Offset(Lanes.left, y), Offset(s.width - 16, y), Paint()..color = t.line);
    }
    final plain = Paint()..color = t.ink, leak = Paint()..color = t.leak, bad = Paint()..color = t.stop;
    for (final f in c.flows) {
      final i = pkgs.indexOf(f.pkg);
      if (i < 0) continue;
      k.drawRect(Rect.fromLTWH(x(f.at) - .8, Lanes.head + i * Lanes.lane + 6, 1.6, Lanes.lane - 12), f.failed ? bad : f.track != null ? leak : plain);
    }
    for (final g in c.gaps) {
      final r = Rect.fromLTRB(x(g['at'] as int), Lanes.head, max(x(g['until'] as int), x(g['at'] as int) + 2), bottom);
      k.save();
      k.clipRect(r);
      k.drawRect(r, Paint()..color = t.bg.withValues(alpha: .7));
      for (var q = r.left - r.height; q < r.right; q += 6) { k.drawLine(Offset(q, r.bottom), Offset(q + r.height, r.top), Paint()..color = t.faint); }
      k.restore();
    }
    var free = -1.0;
    for (final m in c.marks) {
      final q = x(m['at'] as int);
      k.drawLine(Offset(q, Lanes.head - 4), Offset(q, bottom), Paint()..color = t.ink);
      final p = _word(m['label'] as String? ?? 'Mark', sans(11.5, w: 600, c: t.ink), 90);
      final l = (q + 3).clamp(0.0, s.width - p.width - 2);
      if (l > free) { p.paint(k, Offset(l, 7)); free = l + p.width + 4; }
    }
    if (at case final q?) {
      final p = Paint()..color = t.read;
      k.drawLine(Offset(x(q), Lanes.head - 2), Offset(x(q), bottom), p..strokeWidth = 1.6);
      k.drawPath(Path()..moveTo(x(q) - 5, Lanes.head - 8)..lineTo(x(q) + 5, Lanes.head - 8)..lineTo(x(q), Lanes.head - 1)..close(), p);
    }
    if (c.live) k.drawLine(Offset(live, Lanes.head - 6), Offset(live, bottom), Paint()..color = t.stop..strokeWidth = 1.5);
    const nice = [5, 10, 20, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 14400, 21600, 43200];
    final every = nice.firstWhere((n) => span / 1000 / n <= 5, orElse: () => 86400) * 1000;
    for (var a = 0; a <= span; a += every) {
      final p = _word(clock(a), mono(11, c: t.dim), 60), q = x(c.start + a);
      if (q + p.width / 2 < s.width - 4) p.paint(k, Offset(max(Lanes.left - 4, q - p.width / 2), bottom + 4));
    }
  }

  @override
  bool shouldRepaint(_Lanes o) => true;
}

class LaneKey extends StatelessWidget {
  const LaneKey(this.c, {super.key});
  final Capture c;
  @override
  Widget build(BuildContext context) {
    final t = context.t;
    Widget k(Color c, String s, {bool tick = true}) => Row(mainAxisSize: MainAxisSize.min, children: [Container(width: tick ? 2 : 11, height: 11, color: c), const SizedBox(width: 5), Text(s, style: sans(12, c: t.dim))]);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
      child: Wrap(spacing: 14, runSpacing: 4, children: [k(t.p3, 'Open', tick: false), k(t.ink, 'Connection'), k(t.leak, 'Tracker'), if (c.flows.any((f) => f.failed)) k(t.stop, 'No answer'), if (c.gaps.isNotEmpty) k(t.faint, 'Gap', tick: false)]),
    );
  }
}

/// The app's own icon, in its own colours.
class AppIcon extends StatelessWidget {
  const AppIcon(this.pkg, {super.key, this.size = 24});
  final String pkg;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size, height: size,
    child: pkg.isEmpty || pkg == 'android'
        ? Icon(pkg.isEmpty ? LucideIcons.circleQuestionMark : LucideIcons.smartphone, size: size * .85, color: context.t.dim)
        : FutureBuilder(
            future: Phone.icon(pkg),
            builder: (c, s) => s.data == null ? Icon(LucideIcons.package, size: size * .85, color: context.t.faint) : Image.memory(s.data!, width: size, height: size, gaplessPlayback: true, excludeFromSemantics: true),
          ),
  );
}
