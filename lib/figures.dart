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
    c.drawRect(Rect.fromLTWH(0, base, s.width, 1), Paint()..color = t.p3);
    if (d.isEmpty) return;
    final top = max(2000, d.map((e) => max(e.$1, e.$2)).reduce(max)).toDouble();
    // Square root, so a quiet second still shows next to a download.
    double f(int v) => v == 0 ? 0 : max(.03, sqrt(v / top));
    final pi = Paint()..color = t.ink, po = Paint()..color = t.faint;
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
  const HoursFigure(this.hours, {super.key, this.width = 66, this.height = 20, this.color});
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
    c.drawRect(Rect.fromLTWH(0, s.height - 1, s.width, 1), Paint()..color = t.line);
    final m = h.fold(0, max);
    if (m == 0) return;
    final w = s.width / h.length, p = Paint()..color = color;
    for (final (i, v) in h.indexed) {
      if (v == 0) continue;
      final y = max(2.0, sqrt(v / m) * s.height);
      c.drawRect(Rect.fromLTWH(i * w, s.height - y, max(1, w - 1), y), p);
    }
  }

  @override
  bool shouldRepaint(_Hours o) => o.h != h || o.t != t || o.color != color;
}

/// A capture drawn on one time line: a lane per app with every connection as a tick, which app was open, when the screen was off, and gaps.
class Lanes extends StatelessWidget {
  const Lanes(this.c, {super.key, required this.now, this.onPick, this.most = 8});
  final Capture c;
  final int now, most;
  final void Function(String pkg, int at)? onPick;

  static const head = 20.0, lane = 27.0, foot = 20.0, left = 42.0;

  @override
  Widget build(BuildContext context) {
    final count = <String, int>{};
    for (final f in c.flows) { count[f.pkg] = (count[f.pkg] ?? 0) + 1; }
    for (final s in c.steps) { if (s.kind == 'open') count.putIfAbsent(s.arg, () => 0); }
    final order = count.keys.toList()..sort((a, b) => count[b]! - count[a]!);
    final pkgs = order.take(most).toList();
    final h = head + max(pkgs.length, 1) * lane + foot;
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
              Positioned.fill(child: CustomPaint(painter: _Lanes(c, pkgs, now, span, context.t))),
              for (final (i, p) in pkgs.indexed) Positioned(left: 16, top: head + i * lane + 4, child: AppIcon(p, size: 19)),
            ]),
          ),
        ),
      );
    });
  }
}

class _Lanes extends CustomPainter {
  _Lanes(this.c, this.pkgs, this.now, this.span, this.t);
  final Capture c;
  final List<String> pkgs;
  final int now, span;
  final Tones t;

  @override
  void paint(Canvas k, Size s) {
    final w = s.width - Lanes.left - 16, end = c.end(now), bottom = s.height - Lanes.foot;
    double x(int at) => Lanes.left + ((at - c.start) / span * w).clamp(0, w);
    final live = x(end);

    int? off;
    final open = <String, int>{};
    void dark(int a, int b) => k.drawRect(Rect.fromLTRB(x(a), Lanes.head, x(b), bottom), Paint()..color = t.p2);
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
    for (var i = 0; i < max(pkgs.length, 1); i++) {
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
      final p = _text(m['label'] as String? ?? 'Mark', sans(11.5, w: 600, c: t.ink), 90);
      final l = (q + 3).clamp(0.0, s.width - p.width - 2);
      if (l > free) { p.paint(k, Offset(l, 1)); free = l + p.width + 4; }
    }
    if (c.live) k.drawLine(Offset(live, Lanes.head - 6), Offset(live, bottom), Paint()..color = t.stop..strokeWidth = 1.5);
    const nice = [5, 10, 20, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 14400, 21600, 43200];
    final every = nice.firstWhere((n) => span / 1000 / n <= 5, orElse: () => 86400) * 1000;
    for (var a = 0; a <= span; a += every) {
      final p = _text(clock(a), mono(11, c: t.dim), 60), q = x(c.start + a);
      if (q + p.width / 2 < s.width - 4) p.paint(k, Offset(max(Lanes.left - 4, q - p.width / 2), bottom + 4));
    }
  }

  TextPainter _text(String s, TextStyle st, double most) => TextPainter(text: TextSpan(text: s, style: st), textDirection: TextDirection.ltr, maxLines: 1, ellipsis: '…')..layout(maxWidth: most);

  @override
  bool shouldRepaint(_Lanes o) => true;
}

class LaneKey extends StatelessWidget {
  const LaneKey({super.key});
  @override
  Widget build(BuildContext context) {
    final t = context.t;
    Widget k(Color c, String s, {bool tick = true}) => Row(mainAxisSize: MainAxisSize.min, children: [Container(width: tick ? 2 : 11, height: 11, color: c), const SizedBox(width: 5), Text(s, style: sans(12, c: t.dim))]);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
      child: Wrap(spacing: 14, runSpacing: 4, children: [k(t.p3, 'Open', tick: false), k(t.ink, 'Connection'), k(t.leak, 'Tracker'), k(t.stop, 'Failed'), k(t.p2, 'Screen off', tick: false)]),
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
