import 'dart:math';

import 'bands.dart';
import 'phone.dart';
import 'ui.dart';

List<Rec> recs(Object? l) => [for (final r in l as List? ?? const []) Rec.from(r as Map)];

/// Tile pictures. Each draws that tool's own latest result, so the tile and the page always agree.
class Preview extends CustomPainter {
  Preview(this.id, this.d, this.t, this.on);
  final String id;
  final Rec d;
  final Tones t;
  final bool on;

  @override
  bool shouldRepaint(Preview o) => o.d != d || o.t != t || o.on != on;

  @override
  void paint(Canvas c, Size z) {
    final w = z.width, h = z.height;
    switch (id) {
      case 'wifi': channels(c, Rect.fromLTWH(10, 8, w - 20, h - 12), recs(d['nets']), t, small: true);
      case 'ble': near(c, Rect.fromLTWH(10, 6, w - 20, h - 10), recs(d['devices']), t);
      case 'cell': towers(c, Rect.fromLTWH(12, 10, w - 24, h - 16), recs(d['towers']), t);
      case 'sat':
        final l = recs(d['sats']).where((s) => (s['db'] as num) > 0).toList(), r = h / 2 - 8;
        sky(c, Offset(r + 14, h / 2), r, l, t);
        text(c, '${l.where((s) => s['used'] == true).length}', Offset(r * 2 + 28, h / 2 - 24), sans(27, w: 700, c: t.ink));
        text(c, 'in use', Offset(r * 2 + 28, h / 2 + 8), sans(12.5, c: t.dim));
      case 'sound': spectrum(c, Rect.fromLTWH(10, 8, w - 20, h - 12), [...?(d['bars'] as List?)?.cast<num>()], (d['khz'] as num?)?.toDouble(), t, small: true);
      case 'magnet': line(c, Rect.fromLTWH(10, 12, w - 20, h - 24), [...?(d['values'] as List?)?.cast<num>()], t);
      case 'home':
        final l = recs(d['devices']);
        final n = l.length.clamp(1, 12), cols = n <= 4 ? n : (n / 2).ceil(), rows = n <= 4 ? 1 : 2;
        for (var i = 0; i < n && i < l.length; i++) {
          final p = Offset(w / cols * (i % cols + .5), h / rows * (i ~/ cols + .5)), odd = l[i]['new'] == true;
          if (odd) c.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: p, width: 34, height: 34), const Radius.circular(6)), Paint()..color = t.wait);
          icon(c, deviceIcon(l[i]['kind'] as String), p, 20, odd ? t.bg : t.ink);
        }
      case 'posture':
        final l = recs(d['checks']);
        if (l.isEmpty) return;
        final cols = (l.length / 2).ceil(), cw = (w - 20) / cols, s = min(cw, (h - 16) / 2) - 5;
        for (final (i, r) in l.indexed) {
          final p = Offset(10 + cw * (i % cols + .5), 8 + (h - 16) / 2 * (i ~/ cols + .5)), st = r['state'] as String, bad = st == 'stop' || st == 'wait';
          final b = RRect.fromRectAndRadius(Rect.fromCenter(center: p, width: s, height: s), const Radius.circular(3));
          c.drawRRect(b, bad ? (Paint()..color = t.state(st)) : (Paint()..color = t.p3..style = PaintingStyle.stroke..strokeWidth = 1.3));
          icon(c, st == 'stop' ? LucideIcons.x : st == 'ok' ? LucideIcons.check : LucideIcons.circleQuestionMark, p, 13, bad ? t.bg : st == 'ok' ? t.ok : t.dim);
        }
      case 'integrity':
        final l = recs(d['steps']);
        proof(c, Rect.fromLTWH(26, 0, w - 52, h), l, t);
      case 'calls':
        final a = recs(d['answers']);
        if (a.isEmpty) return;
        final to = a.map((r) => r['to']).whereType<String>().firstOrNull, y = h / 2 - 9;
        icon(c, LucideIcons.smartphone, Offset(30, y), 24, t.ink); text(c, 'You', Offset(30, y + 20), sans(12.5, c: t.dim), center: true);
        dashes(c, Offset(50, y), Offset(w - 52, y), to == null ? t.p3 : t.stop);
        icon(c, to == null ? LucideIcons.check : LucideIcons.userRoundX, Offset(w - 30, y), 24, to == null ? t.ok : t.stop);
        text(c, to ?? 'Nobody else', Offset(w - 8, y + 20), sans(12.5, w: 500, c: to == null ? t.dim : t.stop), right: true);
      case 'honey': icon(c, LucideIcons.doorOpen, Offset(w / 2, h / 2), 34, on ? t.ink : t.faint);
      case 'link': for (final (i, s) in ['https://', 'Short link', 'Real page'].indexed) { final y = 22.0 + i * 25; c.drawCircle(Offset(20, y), 4, Paint()..color = i == 2 ? t.ok : t.dim); if (i < 2) c.drawLine(Offset(20, y + 6), Offset(20, y + 19), Paint()..color = t.p3..strokeWidth = 1.5); text(c, s, Offset(34, y - 9), sans(13, w: i == 2 ? 600 : 400, c: i == 2 ? t.ink : t.dim)); }
      case 'console': for (final (i, s) in ['> busy', '> who example.com', '> decode'].indexed) { text(c, s, Offset(12, 14.0 + i * 22), mono(13, w: i == 0 ? 600 : 400, c: i == 0 ? t.ink : t.dim)); }
      case 'notif': icon(c, LucideIcons.bellRing, Offset(w / 2, h / 2), 32, t.ink);
      case 'files': for (var i = 0; i < 3; i++) { final x = w / 3 * (i + .5); c.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(x, h / 2), width: 36, height: 46), const Radius.circular(5)), Paint()..color = t.dim..style = PaintingStyle.stroke..strokeWidth = 1.4); icon(c, [LucideIcons.keyRound, LucideIcons.wallet, LucideIcons.idCard][i], Offset(x, h / 2), 19, t.ink); }
      case 'inspect':
        final n = recs(d['notes']);
        for (var i = 0; i < 7; i++) { final s = i < n.length ? n[i]['state'] as String : null, y = 10.0 + i * 11.5; c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(26, y, (w - 50) * const [.8, .6, .7, .9, .5, .65, .4][i], 6), const Radius.circular(1)), Paint()..color = s == null ? t.p3 : t.state(s)); if (s != null) c.drawCircle(Offset(14, y + 3), 3, Paint()..color = t.state(s)); }
      case 'quarantine': dashBox(c, Rect.fromCenter(center: Offset(w / 2, h / 2), width: 64, height: 64), t.faint); icon(c, LucideIcons.box, Offset(w / 2, h / 2), 26, t.dim);
      case 'nfc':
        final m = d['mark'] as String? ?? '';
        if (m.isEmpty) { icon(c, LucideIcons.nfc, Offset(w / 2, h / 2), 32, t.ink); return; }
        final cw = (w - 20) / 16, rh = (h - 16) / 6;
        for (var i = 0; i < min(96, m.length); i++) { c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(10 + i % 16 * cw + 1, 8 + i ~/ 16 * rh + 1, cw - 2, rh - 2), const Radius.circular(1.5)), Paint()..color = switch (m[i]) { '2' => t.ink, '0' || '1' || '3' => t.faint, _ => t.p3 }); }
      case 'rfid':
        // The bands on one scale: filled ones this phone hears, the others need a device.
        double x(double mhz) => 12 + place(mhz) * (w - 24);
        final base = h - 24;
        c.drawLine(Offset(12, base), Offset(w - 12, base), Paint()..color = t.p3);
        for (final b in bands) { final tall = b.phone ? 44.0 : 24.0, r = Rect.fromLTRB(x(b.from), base - (b.id == 'cell' ? 12 : tall), max(x(b.from) + 3, x(b.to)), base); if (b.id == 'cell') { c.drawRect(r, Paint()..color = t.dim); } else if (b.phone) { c.drawRect(r, Paint()..color = t.ink); } else { c.drawRect(r, Paint()..color = t.bg); c.drawRect(r, Paint()..color = t.faint..style = PaintingStyle.stroke..strokeWidth = 1.2); } }
        text(c, '100 kHz', Offset(12, base + 4), mono(11, c: t.dim)); text(c, '10 GHz', Offset(w - 12, base + 4), mono(11, c: t.dim), right: true);
      case 'aux': board(c, Rect.fromCenter(center: Offset(w / 2, h / 2), width: 124, height: 62), t, on);
      case 'usb': icon(c, LucideIcons.usb, Offset(w / 2, h / 2), 34, t.ink);
      case 'shell': for (final (i, s) in [r'$ ls', 'notes.txt', r'$ '].indexed) { text(c, s, Offset(12, 14.0 + i * 22), mono(13, w: i == 1 ? 400 : 600, c: i == 1 ? t.dim : t.ink)); } c.drawRect(Rect.fromLTWH(28, 61, 7, 14), Paint()..color = t.ink);
      case 'pcap': for (var y = 0; y < 8; y++) { for (var x = 0; x < 24; x++) { c.drawRect(Rect.fromLTWH(10 + x * (w - 20) / 24, 8 + y * (h - 16) / 8, (w - 20) / 24 - 1.5, (h - 16) / 8 - 1.5), Paint()..color = (x * 7 + y * 13) % 11 < 3 ? t.ink : t.p3); } }
    }
  }
}

IconData deviceIcon(String k) => switch (k) {
  'Router' => LucideIcons.router, 'Camera' => LucideIcons.cctv, 'Apple device' || 'This phone' || 'Phone' => LucideIcons.smartphone, 'TV or speaker' || 'Apple TV or speaker' => LucideIcons.tv, 'Printer' => LucideIcons.printer,
  'Computer' => LucideIcons.laptop, 'Smart home device' => LucideIcons.lightbulb, 'AirPods' || 'Headphones' || 'Audio device' => LucideIcons.headphones, 'Watch or wearable' || 'Heart rate sensor' => LucideIcons.watch,
  'Keyboard, mouse or remote' => LucideIcons.keyboard, 'iBeacon' || 'Shop beacon' => LucideIcons.store, _ => k.contains('ag') && k.contains('ag') && (k.endsWith('tag') || k.endsWith('Tag')) ? LucideIcons.tag : LucideIcons.cpu,
};

TextPainter _tp(String s, TextStyle y, double most) => TextPainter(text: TextSpan(text: s, style: y), textDirection: TextDirection.ltr, maxLines: 1, ellipsis: '…')..layout(maxWidth: most);
void text(Canvas c, String s, Offset p, TextStyle y, {bool center = false, bool right = false, double most = 400}) { final q = _tp(s, y, most); q.paint(c, Offset(p.dx - (center ? q.width / 2 : right ? q.width : 0), p.dy)); }
void icon(Canvas c, IconData i, Offset p, double s, Color k) { final q = _tp(String.fromCharCode(i.codePoint), TextStyle(fontFamily: i.fontFamily, package: i.fontPackage, fontSize: s, color: k, height: 1), 100); q.paint(c, p - Offset(q.width / 2, q.height / 2)); }
void dashes(Canvas c, Offset a, Offset b, Color k) { final d = (b - a), n = d.distance ~/ 9; for (var i = 0; i < n; i++) { c.drawLine(a + d * (i / n), a + d * ((i + .55) / n), Paint()..color = k..strokeWidth = 2); } }
void dashBox(Canvas c, Rect r, Color k) { dashes(c, r.topLeft, r.topRight, k); dashes(c, r.topRight, r.bottomRight, k); dashes(c, r.bottomRight, r.bottomLeft, k); dashes(c, r.bottomLeft, r.topLeft, k); }

/// One hump per network on its channel; the height is the signal strength.
void channels(Canvas c, Rect r, List<Rec> nets, Tones t, {bool small = false, bool five = false}) {
  final l = nets.where((n) => (n['band'] == '2.4 GHz') != five && n['band'] != '6 GHz').toList()..sort((a, b) => (a['copy'] == null ? 0 : 1) - (b['copy'] == null ? 0 : 1));
  final base = r.bottom - 17;
  double x(num ch) => five ? r.left + (ch < 100 ? (ch - 32) / 36 * .3 : ch < 148 ? .33 + (ch - 98) / 50 * .36 : .72 + (ch - 148) / 20 * .28) * r.width : r.left + ch / 14.5 * r.width;
  c.drawLine(Offset(r.left, base), Offset(r.right, base), Paint()..color = t.p3);
  for (final n in l) {
    final at = x(n['channel'] as num), w = five ? r.width * .035 : r.width / 14.5 * 2.1, h = ((n['level'] as num) + 100).clamp(4, 65) / 65 * (base - r.top), bad = n['copy'] != null, k = bad ? t.stop : n['using'] == true ? t.ink : t.dim;
    final p = Path()..moveTo(at - w, base)..cubicTo(at - w * .7, base - h, at - w * .7, base - h, at - w * .35, base - h)..lineTo(at + w * .35, base - h)..cubicTo(at + w * .7, base - h, at + w * .7, base - h, at + w, base);
    c.drawPath(p, Paint()..color = k.withValues(alpha: bad ? .28 : .1));
    c.drawPath(p, Paint()..color = k..style = PaintingStyle.stroke..strokeWidth = bad || n['using'] == true ? 2 : 1.1);
  }
  for (final ch in five ? const [36, 52, 100, 124, 149, 165] : const [1, 6, 11]) { text(c, '$ch', Offset(x(ch), base + 2), sans(12, c: t.dim), center: true); }
}

/// You on the left; each device as far away as its signal suggests.
void near(Canvas c, Rect r, List<Rec> l, Tones t) {
  final y = r.bottom - 18, left = r.left + 12;
  double x(num m) => left + 14 + (log(1 + m) / log(31)).clamp(0, 1) * (r.width - 38);
  c.drawLine(Offset(left, y), Offset(r.right, y), Paint()..color = t.p3..strokeWidth = 1.5);
  c.drawCircle(Offset(left, y), 5, Paint()..color = t.ink);
  for (final m in const [1, 3, 10, 30]) { c.drawLine(Offset(x(m), y - 3), Offset(x(m), y + 3), Paint()..color = t.dim); text(c, '$m m', Offset(x(m), y + 4), sans(11.5, c: t.dim), center: true); }
  final s = [...l]..sort((a, b) => a['follows'] == true ? 1 : b['follows'] == true ? -1 : a['tag'] == true ? 1 : -1);
  for (final (i, d) in s.reversed.take(9).toList().reversed.indexed) {
    final p = Offset(x(d['metres'] as num), y - 16 - (i * 19) % (r.height - 40)), bad = d['follows'] == true, tag = d['tag'] == true;
    c.drawLine(Offset(p.dx, y), p, Paint()..color = bad ? t.stop : t.p3);
    if (bad || tag) c.drawCircle(p, 11, Paint()..color = bad ? t.stop : t.wait);
    icon(c, deviceIcon(d['kind'] as String), p, 15, bad || tag ? t.bg : t.ink);
  }
}

/// Towers by strength: the longer the bar, the stronger. The filled one is in use.
void towers(Canvas c, Rect r, List<Rec> l, Tones t) {
  final n = min(l.length, 5);
  for (var i = 0; i < n; i++) {
    final d = l[i], y = r.top + r.height / max(n, 3) * (i + .5), own = d['own'] == true, k = d['odd'] == true ? t.stop : own ? t.ink : t.dim, w = (((d['level'] as num) + 130) / 80).clamp(.06, 1) * (r.width - 34);
    text(c, d['gen'] as String, Offset(r.left, y - 8), sans(12, w: own ? 700 : 400, c: k));
    final b = RRect.fromRectAndRadius(Rect.fromLTWH(r.left + 28, y - 4, w, 8), const Radius.circular(1.5));
    c.drawRRect(b, own ? (Paint()..color = k) : (Paint()..color = k..style = PaintingStyle.stroke..strokeWidth = 1.2));
  }
}

const _marks = {'GPS': 0, 'Galileo': 1, 'GLONASS': 2, 'BeiDou': 3};

/// The sky above you: the centre is overhead, the edge is the horizon, north is up.
void sky(Canvas c, Offset o, double r, List<Rec> l, Tones t, {bool names = false}) {
  final p = Paint()..color = t.p3..style = PaintingStyle.stroke..strokeWidth = 1.3;
  c.drawCircle(o, r, p); c.drawCircle(o, r * 2 / 3, p..strokeWidth = .8); c.drawCircle(o, r / 3, p);
  c.drawLine(o - Offset(r, 0), o + Offset(r, 0), p); c.drawLine(o - Offset(0, r), o + Offset(0, r), p);
  for (final s in l) {
    final d = r * (1 - (s['el'] as num).clamp(0, 90) / 90), a = (s['az'] as num) * pi / 180, q = o + Offset(sin(a) * d, -cos(a) * d), used = s['used'] == true, z = names ? 5.0 : 3.1, y = used ? (Paint()..color = t.ink) : (Paint()..color = t.dim..style = PaintingStyle.stroke..strokeWidth = 1.3);
    switch (_marks[s['sys']] ?? 0) {
      case 1: c.drawRect(Rect.fromCenter(center: q, width: z * 1.8, height: z * 1.8), y);
      case 2: c.drawPath(Path()..moveTo(q.dx, q.dy - z * 1.2)..lineTo(q.dx + z * 1.1, q.dy + z * .8)..lineTo(q.dx - z * 1.1, q.dy + z * .8)..close(), y);
      case 3: c.drawPath(Path()..moveTo(q.dx, q.dy - z * 1.3)..lineTo(q.dx + z * 1.3, q.dy)..lineTo(q.dx, q.dy + z * 1.3)..lineTo(q.dx - z * 1.3, q.dy)..close(), y);
      default: c.drawCircle(q, z, y);
    }
  }
  if (names) { for (final (s, d) in const [('N', Offset(0, -1)), ('E', Offset(1, 0)), ('S', Offset(0, 1)), ('W', Offset(-1, 0))]) { text(c, s, o + d * (r + 11) - const Offset(0, 9), sans(12.5, w: 600, c: t.dim), center: true); } }
}

/// Loudness from 0 to 24 kHz. People hear up to about 17.
void spectrum(Canvas c, Rect r, List<num> bars, double? khz, Tones t, {bool small = false}) {
  if (bars.isEmpty) return;
  final base = r.bottom - 17, lo = bars.reduce(min).toDouble(), hi = max(bars.reduce(max).toDouble(), lo + 30), w = r.width / bars.length;
  c.drawRect(Rect.fromLTRB(r.left + r.width * 17 / 24, r.top, r.right, base), Paint()..color = t.p2);
  for (final (i, b) in bars.indexed) { final f = i / bars.length * 24, k = khz != null && (f - khz).abs() < .4 ? t.leak : t.dim; final h = max(1.5, (b - lo) / (hi - lo) * (base - r.top)); c.drawRect(Rect.fromLTWH(r.left + i * w, base - h, max(1, w - (small ? .6 : 1.2)), h), Paint()..color = k); }
  c.drawLine(Offset(r.left, base), Offset(r.right, base), Paint()..color = t.p3);
  text(c, '0', Offset(r.left, base + 2), sans(12, c: t.dim));
  text(c, khz == null ? '24 kHz' : '$khz kHz', Offset(r.right, base + 2), sans(12, w: khz == null ? 400 : 600, c: khz == null ? t.dim : t.leak), right: true);
}

void line(Canvas c, Rect r, List<num> v, Tones t) {
  if (v.length < 2) return;
  final lo = v.reduce(min).toDouble(), hi = max(v.reduce(max).toDouble(), lo + 20), p = Path();
  for (final (i, x) in v.indexed) { final q = Offset(r.left + r.width * i / (v.length - 1), r.bottom - (x - lo) / (hi - lo) * r.height); i == 0 ? p.moveTo(q.dx, q.dy) : p.lineTo(q.dx, q.dy); }
  c.drawPath(p, Paint()..color = t.ink..style = PaintingStyle.stroke..strokeWidth = 1.8);
  c.drawLine(r.bottomLeft, r.bottomRight, Paint()..color = t.p3);
}

/// The four links of the proof, from the key to the last update.
void proof(Canvas c, Rect r, List<Rec> l, Tones t) {
  const pics = [LucideIcons.keyRound, LucideIcons.lock, LucideIcons.smartphone, LucideIcons.download];
  final y = r.center.dy - 9;
  for (final (i, s) in l.indexed) {
    final x = r.left + i * r.width / 3, k = t.state(s['state'] as String);
    if (i > 0) c.drawLine(Offset(x - r.width / 3 + 16, y), Offset(x - 16, y), Paint()..color = k..strokeWidth = 2);
    c.drawCircle(Offset(x, y), 15, Paint()..color = k..style = PaintingStyle.stroke..strokeWidth = 1.8);
    icon(c, pics[i], Offset(x, y), 15, t.ink);
    text(c, s['name'] as String, Offset(x, y + 20), sans(12, w: 500, c: s['state'] == 'ok' ? t.dim : k), center: true);
  }
}

void board(Canvas c, Rect r, Tones t, bool live, {String? job}) {
  final k = live ? t.ink : t.faint, s = r.width / 124, p = Paint()..color = k..style = PaintingStyle.stroke..strokeWidth = 1.5;
  void chip(double x, double y, double w, double h, String n, [Color? q]) { final b = Rect.fromLTWH(r.left + x * s, r.top + y * s, w * s, h * s); c.drawRRect(RRect.fromRectAndRadius(b, const Radius.circular(3)), Paint()..color = q ?? k..style = PaintingStyle.stroke..strokeWidth = 1.5); text(c, n, Offset(b.center.dx, b.center.dy - 8 * s), sans(11.5 * s, w: 700, c: q ?? k), center: true); }
  c.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(5)), p);
  for (var i = 0; i < 13; i++) { c.drawRect(Rect.fromLTWH(r.left + (10 + i * 6) * s, r.top + 5 * s, 2.6 * s, 2.6 * s), Paint()..color = k); c.drawRect(Rect.fromLTWH(r.left + (10 + i * 6) * s, r.bottom - 7.6 * s, 2.6 * s, 2.6 * s), Paint()..color = k); }
  chip(44, 18, 27, 27, 'P4'); chip(13, 21, 22, 20, 'C6', job != null && !job.startsWith('usb') ? t.read : null); chip(92, 15, 38, 30, 'LAN'); chip(78, 47, 16, 18, '', job != null && job.startsWith('usb') ? t.read : null);
}
