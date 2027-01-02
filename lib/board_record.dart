part of 'board.dart';

/// A saved recording of the air: when and where something was sent. Time runs to the right, frequency upwards.
class RecordingPage extends StatefulWidget {
  const RecordingPage(this.name, {super.key});
  final String name;
  @override
  State<RecordingPage> createState() => _RecordingPageState();
}

class _RecordingPageState extends State<RecordingPage> {
  Rec? about, view;
  ui.Image? image;
  String? why;
  int from = 0, to = 1, turn = 0, pointers = 0;
  double low = 0, high = 1;
  /// The touched place, both from 0 to 1, from the left and from the top.
  Offset? finger;
  /// What was shown when two fingers came down, and where they were.
  ({int from, int to, double low, double high, Offset at})? grip;
  bool asked = false;

  @override
  void dispose() { image?.dispose(); super.dispose(); }

  int get total => about!['total'] as int;
  int get rate => about!['rate'] as int;
  int get center => about!['center'] as int;
  /// Where each snapshot starts, how long it is, and the radio's clock then.
  List<List> get shots => (about!['shots'] as List).cast<List>();
  int shotAt(int sample) { var lo = 0, hi = shots.length - 1; while (lo < hi) { final m = (lo + hi + 1) ~/ 2; if (shots[m][0] as int <= sample) { lo = m; } else { hi = m - 1; } } return lo; }
  String span(num samples) { final us = samples / rate * 1e6; return us >= 10000 ? '${(us / 1000).toStringAsFixed(1)} ms' : us >= 100 ? '${us.round()} µs' : '${us.toStringAsFixed(us >= 10 ? 1 : 2)} µs'; }

  Future<void> load() async {
    final n = ++turn;
    try {
      final m = await Phone.row('board.air', {'name': widget.name, 'about': about == null, if (about != null) ...{'from': from, 'to': to, 'low': low, 'high': high}});
      // A newer picture is on its way.
      if (m == null || !mounted || n != turn) return;
      ui.decodeImageFromPixels(_points(m, context.t), m['cols'] as int, m['tall'] as int, ui.PixelFormat.rgba8888, (i) {
        if (!mounted || n != turn) return i.dispose();
        setState(() { image?.dispose(); image = i; view = m; if (about == null) { about = m; from = 0; to = total; } });
      });
    } on PlatformException catch (e) { if (mounted && n == turn) setState(() => why = e.message ?? 'This recording can’t be read'); }
  }
  static Uint8List _points(Rec m, Tones t) {
    final v = m['values'] as Uint8List, w = m['cols'] as int, h = m['tall'] as int, out = Uint8List(w * h * 4), table = _shades(t);
    for (var x = 0; x < w; x++) { for (var y = 0; y < h; y++) { final k = table[v[x * h + h - 1 - y]], i = (y * w + x) * 4; out[i] = k.$1; out[i + 1] = k.$2; out[i + 2] = k.$3; out[i + 3] = 255; } }
    return out;
  }

  void show(num a, num b, [double? l, double? h]) {
    final wide = (b - a).round().clamp(min(256, total), total).toInt(), f = a.round().clamp(0, total - wide).toInt();
    final tall = ((h ?? high) - (l ?? low)).clamp(.0625, 1.0), g = (l ?? low).clamp(0.0, 1 - tall);
    setState(() { from = f; to = f + wide; low = g; high = g + tall; finger = null; });
    load();
  }
  /// Zooms around the touched place, or the middle.
  void time(double by) { final x = finger?.dx ?? .5, at = from + (to - from) * x, w = (to - from) * by; show(at - w * x, at + w * (1 - x)); }
  void width(double by) { final y = 1 - (finger?.dy ?? .5), at = low + (high - low) * y, w = (high - low) * by; show(from, to, at - w * y, at + w * (1 - y)); }

  String said() {
    final f = finger;
    if (f == null) return 'Touch to read time and frequency. Zoom with two fingers.';
    final m = view!, s = from + ((to - from) * f.dx).floor().clamp(0, to - from - 1), i = shotAt(s), x = (f.dx * (m['cols'] as int)).floor().clamp(0, (m['cols'] as int) - 1), tall = m['tall'] as int, y = ((1 - f.dy) * tall).floor().clamp(0, tall - 1);
    final us = shots[i][2] as int?, zero = shots.first[2] as int?, hz = center + rate * (low + (high - low) * (1 - f.dy) - .5);
    return [mhz((hz / 1e4).round() * 1e4), '${((m['values'] as Uint8List)[x * tall + y] / 2).toStringAsFixed(1)} dB below full', if (shots.length > 1) 'snapshot ${i + 1}', '${span(s - (shots[i][0] as int))} into it', if (i > 0 && us != null && zero != null) '${((us - zero) / 1e6).toStringAsFixed(3)} s after the first'].join(', ');
  }

  Future<void> out(bool share) async { if (await attempt(context, () => Phone.ask('board.sigmf', {'name': widget.name, 'share': share})) && mounted && !share) context.say('Saved to Downloads'); }

  @override
  Widget build(BuildContext context) => LabGate(title: 'Recording', why: 'The board listens to radio, reads cards, sends, and poses as USB devices.', build: (chip) {
    if (!asked) { asked = true; WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) load(); }); }
    final t = context.t, a = about, m = view;
    return Page(title: 'Recording', actions: [chip], children: [
      if (why != null) Note(why!, state: 'wait', icon: LucideIcons.circleAlert)
      else if (a == null || m == null) const Padding(padding: EdgeInsets.all(48), child: Center(child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))))
      else ..._picture(t, a, m),
      const Head('This recording'),
      if (a != null) Facts([
        ('Middle', mhz(center)), ('Width', mhz(rate)), ('Snapshots', '${shots.length}'), ('Listened', span(total)),
        ('Took', shots.length < 2 || shots.last[2] == null || shots.first[2] == null ? null : '${(((shots.last[2] as int) - (shots.first[2] as int)) / 1e6).toStringAsFixed(1)} s'), ('Started', a['at'] == null ? null : when(a['at'] as int)),
      ]),
      Line(icon: LucideIcons.share2, title: 'Share as SigMF', sub: 'With frequency and times. Puts a copy in Downloads first', onTap: () => out(true)),
      Line(icon: LucideIcons.download, title: 'Save as SigMF', sub: 'The open format for recordings. Unpacks like a .tar file', onTap: () => out(false)),
      Line(icon: LucideIcons.fileDigit, title: 'Save the bare samples', sub: '.cs16, for Inspectrum and Universal Radio Hacker', onTap: () async { if (await attempt(context, () => Phone.ask('board.save', widget.name)) && context.mounted) context.say('Saved to Downloads'); }),
      Line(icon: LucideIcons.trash2, title: 'Delete', onTap: () async { if (await sure(context, 'Delete this recording?', 'Copies in Downloads stay.', 'Delete') && context.mounted && await attempt(context, () => Phone.ask('board.delete', widget.name))) { await Bench.it.load(); if (context.mounted) Navigator.pop(context); } }),
    ]);
  });

  List<Widget> _picture(Tones t, Rec a, Rec m) {
    final i = shotAt(from), j = shotAt(to - 1), cuts = [for (var k = i + 1; k <= j; k++) ((shots[k][0] as int) - from) / (to - from)];
    Widget zoom(String name, IconData icon, VoidCallback? f) => Tap(icon, name, f);
    return [
      LayoutBuilder(builder: (_, z) {
        const high = 280.0; final wide = z.maxWidth - 32;
        Offset at(Offset p) => Offset(((p.dx - 16) / wide).clamp(0, 1), (p.dy / high).clamp(0, 1));
        return Listener(
          onPointerDown: (_) => pointers++, onPointerUp: (_) => pointers--, onPointerCancel: (_) => pointers--,
          child: GestureDetector(
            onTapDown: (d) => setState(() => finger = at(d.localPosition)),
            onScaleStart: (d) => grip = d.pointerCount > 1 ? (from: from, to: to, low: low, high: this.high, at: at(d.localFocalPoint)) : null,
            onScaleUpdate: (d) {
              if (d.pointerCount < 2) { if (grip == null) setState(() => finger = at(d.localFocalPoint)); return; }
              final g = grip ??= (from: from, to: to, low: low, high: this.high, at: at(d.localFocalPoint)), p = at(d.localFocalPoint), w = (g.to - g.from) / d.horizontalScale.clamp(.05, 50), h = (g.high - g.low) / d.verticalScale.clamp(.05, 50);
              final s = g.from + (g.to - g.from) * g.at.dx, f = g.low + (g.high - g.low) * (1 - g.at.dy);
              show(s - w * p.dx, s + w * (1 - p.dx), f - h * (1 - p.dy), f + h * p.dy);
            },
            onScaleEnd: (_) => grip = null,
            child: Semantics(label: 'Waterfall, ${span(to - from)} from ${mhz(center + rate * (low - .5))} to ${mhz(center + rate * (this.high - .5))}', child: SizedBox(height: high, width: double.infinity, child: Stack(children: [
              Positioned.fill(left: 16, right: 16, child: RawImage(image: image, fit: BoxFit.fill, filterQuality: FilterQuality.low)),
              Positioned.fill(child: CustomPaint(painter: _Over(cuts, center + rate * (low - .5), center + rate * (this.high - .5), finger, t))),
            ]))),
          ),
        );
      }),
      _draw(64, _Loud((m['wave'] as List).cast<int>(), cuts, finger?.dx, t), 'Signal strength over the same time'),
      Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 4), child: Row(children: [
        Expanded(child: Text(i == j ? span(from - (shots[i][0] as int)) : 'Snapshot ${i + 1}', style: mono(11.5, c: t.dim))),
        Text(i == j ? span(to - (shots[i][0] as int)) : '${j + 1}', style: mono(11.5, c: t.dim)),
      ])),
      Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 4), child: Text(said(), style: sans(13.5, c: finger == null ? t.dim : t.ink))),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Wrap(spacing: 18, crossAxisAlignment: WrapCrossAlignment.center, children: [
        for (final (name, out, near, f) in [('Time', from > 0 || to < total, to - from > 256, time), ('Frequency', low > 0 || high < 1, high - low > .0626, width)]) Row(mainAxisSize: MainAxisSize.min, children: [
          Text(name, style: sans(13.5, c: t.dim)),
          zoom('$name, show more', LucideIcons.zoomOut, out ? () => f(2) : null), zoom('$name, closer', LucideIcons.zoomIn, near ? () => f(.5) : null),
        ]),
      ])),
      if (shots.length > 1) Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: Row(children: [
        Tap(LucideIcons.chevronLeft, 'Snapshot before', i > 0 ? () => one(i - 1) : null),
        Expanded(child: Text(i == j ? 'Snapshot ${i + 1} of ${shots.length}' : '${shots.length} snapshots', textAlign: TextAlign.center, style: sans(14, w: 600, c: t.ink))),
        Tap(LucideIcons.chevronRight, 'Next snapshot', i == j && j < shots.length - 1 || i != j ? () => one(i == j ? i + 1 : i) : null),
      ])),
      if (shots.length > 1) Note('Nobody listened between two snapshots. ${i == j ? '' : 'The lines mark those gaps, drawn without their length. '}${shots.first[2] == null ? 'This recording doesn’t say how long they were.' : 'The times are kept.'}'),
    ];
  }
  void one(int i) => show(shots[i][0] as int, (shots[i][0] as int) + (shots[i][1] as int));
}

/// The gaps, the frequencies and the touched place, over the waterfall.
class _Over extends _Still {
  _Over(this.cuts, this.low, this.high, this.finger, super.t);
  final List<double> cuts;
  final double low, high;
  final Offset? finger;
  @override
  void paint(Canvas c, Size z) {
    final r = Rect.fromLTRB(16, 0, z.width - 16, z.height);
    c.drawRect(r, pen(t.line, 1));
    if (cuts.length < 80) for (final x in cuts) { c.drawLine(Offset(r.left + x * r.width, 0), Offset(r.left + x * r.width, r.bottom), pen(t.wait, 1)); }
    for (final (i, y) in const [4.0, .5, -18.0].indexed) {
      final s = ((high - (high - low) * i / 2) / 1e6).toStringAsFixed(high - low < 2e7 ? 2 : 1), at = Offset(r.left + 5, i == 1 ? r.height / 2 - 7 : i == 0 ? y : r.bottom + y);
      c.drawRect(Rect.fromLTWH(at.dx - 3, at.dy - 1, s.length * 6.6 + 6, 16), fill(t.bg.withValues(alpha: .8))); text(c, s, at, mono(11.5, c: t.ink));
    }
    if (finger case final f?) { final x = r.left + f.dx * r.width, y = f.dy * r.height; c..drawLine(Offset(x, 0), Offset(x, r.bottom), pen(t.read, 1.2))..drawLine(Offset(r.left, y), Offset(r.right, y), pen(t.read, 1.2)); }
  }
}

/// How strong the signal was, next to its own strongest.
class _Loud extends _Still {
  _Loud(this.l, this.cuts, this.finger, super.t);
  final List<int> l;
  final List<double> cuts;
  final double? finger;
  @override
  void paint(Canvas c, Size z) {
    final w = (z.width - 32) / l.length, m = z.height / 2, top = max(1, l.fold(0, max));
    for (var i = 0; i < l.length; i++) { final h = max(.5, l[i] / top * (m - 4)), x = 16 + (i + .5) * w; c.drawLine(Offset(x, m - h), Offset(x, m + h), pen(t.ink, max(1, w * .8))); }
    if (cuts.length < 80) for (final x in cuts) { c.drawLine(Offset(16 + x * (z.width - 32), 0), Offset(16 + x * (z.width - 32), z.height), pen(t.wait, 1)); }
    if (finger != null) { final x = 16 + finger! * (z.width - 32); c.drawLine(Offset(x, 0), Offset(x, z.height), pen(t.read, 1.2)); }
  }
}

/// Stronger is further from the background. Red, green and blue for each step of half a dB.
List<(int, int, int)> _shades(Tones t) {
  int part(double v) => (v * 255).round().clamp(0, 255);
  return [for (var v = 0; v < 256; v++) Color.lerp(t.ink, t.bg, ((v - 30) / 130).clamp(0, 1))!].map((k) => (part(k.r), part(k.g), part(k.b))).toList();
}
