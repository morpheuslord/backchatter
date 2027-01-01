import 'dart:math';

import 'bands.dart';
import 'phone.dart';
import 'ui.dart';
import 'words.dart';

List<Rec> recs(Object? l) => [for (final r in l as List? ?? const []) Rec.from(r as Map)];

/// Tile pictures. Each draws that tool's own latest result, so the tile and the page always agree.
/// Before the first run it draws the same figure with nothing in it: the scale, the sky, the empty boxes.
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
    final w = z.width, h = z.height, none = d.isEmpty, thin = Paint()..color = t.p3..style = PaintingStyle.stroke..strokeWidth = 1.3;
    void cell(double x, double y, double a, double b, [double r = 3]) => c.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(x, y), width: a, height: b), Radius.circular(r)), thin);
    switch (id) {
      case 'wifi': channels(c, Rect.fromLTWH(10, 8, w - 20, h - 12), recs(d['nets']), t, small: true);
      case 'ble': near(c, Rect.fromLTWH(10, 6, w - 20, h - 10), recs(d['devices']), t);
      case 'cell': if (none) { for (var i = 0; i < 3; i++) { final y = 10 + (h - 16) / 3 * (i + .5); cell((40 + w - 12) / 2, y, w - 52, 8, 1.5); c.drawCircle(Offset(20, y), 3, thin); } } else { towers(c, Rect.fromLTWH(12, 10, w - 24, h - 16), recs(d['towers']), t); }
      case 'sat':
        final l = recs(d['sats']).where((s) => (s['db'] as num) > 0).toList(), r = h / 2 - 8;
        if (none) return sky(c, Offset(w / 2, h / 2), r, const [], t);
        sky(c, Offset(r + 14, h / 2), r, l, t);
        text(c, '${l.where((s) => s['used'] == true).length}', Offset(r * 2 + 28, h / 2 - 24), sans(27, w: 700, c: t.ink));
        text(c, 'in use', Offset(r * 2 + 28, h / 2 + 8), sans(12.5, c: t.dim));
      case 'sound': spectrum(c, Rect.fromLTWH(10, 8, w - 20, h - 12), [...?(d['bars'] as List?)?.cast<num>()], (d['khz'] as num?)?.toDouble(), t, small: true);
      case 'magnet': if (none) { c.drawLine(Offset(10, h - 12), Offset(w - 10, h - 12), thin); dashes(c, Offset(10, h / 2), Offset(w - 10, h / 2), t.p3); } else { line(c, Rect.fromLTWH(10, 12, w - 20, h - 24), [...?(d['values'] as List?)?.cast<num>()], t); }
      case 'home':
        if (none) { for (var i = 0; i < 8; i++) { cell(w / 4 * (i % 4 + .5), h / 2 * (i ~/ 4 + .5), 24, 24, 5); } return; }
        final l = recs(d['devices']);
        final n = l.length.clamp(1, 12), cols = n <= 4 ? n : (n / 2).ceil(), rows = n <= 4 ? 1 : 2;
        for (var i = 0; i < n && i < l.length; i++) {
          final p = Offset(w / cols * (i % cols + .5), h / rows * (i ~/ cols + .5)), odd = l[i]['new'] == true;
          if (odd) c.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: p, width: 34, height: 34), const Radius.circular(6)), Paint()..color = t.wait);
          icon(c, deviceIcon(l[i]['kind'] as String), p, 20, odd ? t.bg : t.ink);
        }
      case 'posture':
        final l = recs(d['checks']);
        if (l.isEmpty) { for (var i = 0; i < 11; i++) { cell(10 + (w - 20) / 6 * (i % 6 + .5), 8 + (h - 16) / 2 * (i ~/ 6 + .5), 20, 20); } return; }
        final cols = (l.length / 2).ceil(), cw = (w - 20) / cols, s = min(cw, (h - 16) / 2) - 5;
        for (final (i, r) in l.indexed) {
          final p = Offset(10 + cw * (i % cols + .5), 8 + (h - 16) / 2 * (i ~/ cols + .5)), st = r['state'] as String, bad = st == 'stop' || st == 'wait';
          final b = RRect.fromRectAndRadius(Rect.fromCenter(center: p, width: s, height: s), const Radius.circular(3));
          c.drawRRect(b, bad ? (Paint()..color = t.state(st)) : (Paint()..color = t.p3..style = PaintingStyle.stroke..strokeWidth = 1.3));
          icon(c, st == 'stop' ? LucideIcons.x : st == 'ok' ? LucideIcons.check : LucideIcons.circleQuestionMark, p, 13, bad ? t.bg : st == 'ok' ? t.ok : t.dim);
        }
      case 'integrity':
        final l = none ? const <Rec>[{'name': 'Key', 'state': 'none'}, {'name': 'Start', 'state': 'none'}, {'name': 'System', 'state': 'none'}, {'name': 'Update', 'state': 'none'}] : recs(d['steps']);
        proof(c, Rect.fromLTWH(26, 0, w - 52, h), l, t);
      case 'calls':
        final a = recs(d['answers']);
        if (a.isEmpty) { final y = h / 2 - 9; icon(c, LucideIcons.smartphone, Offset(30, y), 22, t.dim); text(c, 'You', Offset(30, y + 20), sans(12.5, c: t.dim), center: true); dashes(c, Offset(50, y), Offset(w - 52, y), t.p3); cell(w - 30, y, 28, 28, 6); return; }
        final to = a.map((r) => r['to']).whereType<String>().firstOrNull, y = h / 2 - 9;
        icon(c, LucideIcons.smartphone, Offset(30, y), 24, t.ink); text(c, 'You', Offset(30, y + 20), sans(12.5, c: t.dim), center: true);
        dashes(c, Offset(50, y), Offset(w - 52, y), to == null ? t.p3 : t.stop);
        icon(c, to == null ? LucideIcons.check : LucideIcons.userRoundX, Offset(w - 30, y), 24, to == null ? t.ok : t.stop);
        text(c, to ?? 'Nobody else', Offset(w - 8, y + 20), sans(12.5, w: 500, c: to == null ? t.dim : t.stop), right: true);
      case 'honey': // Who knocked in the last day, and when.
        final now = DateTime.now().millisecondsSinceEpoch, y = h - 22, l = [for (final v in recs(d['visits'])) if ((v['at'] as int) > now - 86400000) v['at'] as int];
        double x(int at) => 14 + (1 - (now - at) / 86400000) * (w - 28);
        c.drawLine(Offset(10, y), Offset(w - 10, y), thin);
        for (var i = 1; i < 4; i++) { final at = now - i * 21600000; c.drawLine(Offset(x(at), y - 3), Offset(x(at), y + 3), Paint()..color = t.dim); text(c, hm(at), Offset(x(at), y + 3), sans(11.5, c: t.dim), center: true); }
        for (final (i, at) in l.take(40).indexed) { final top = y - const [20, 34, 27, 38, 23, 31][i % 6]; c.drawLine(Offset(x(at), y), Offset(x(at), top), Paint()..color = t.stop..strokeWidth = 1.8); c.drawCircle(Offset(x(at), top), 4.5, Paint()..color = t.stop); }
        if (on || l.isNotEmpty) text(c, '${l.length}', Offset(w - 10, 4), sans(23, w: 700, c: l.isEmpty ? t.dim : t.ink), right: true);
      case 'link':
        final to = d['host'] as String?, state = d['state'] as String? ?? '';
        cell(w / 2, h / 2 - 8, w - 24, 34, 6);
        if (to == null) { text(c, 'https://', Offset(24, h / 2 - 17), mono(13.5, c: t.faint)); return; }
        final q = _tp(to, sans(17, w: 600, c: state == 'ok' ? t.ink : t.state(state)), w - 40); q.paint(c, Offset((w - q.width) / 2, h / 2 - 8 - q.height / 2));
        text(c, many(recs(d['hops']).length, 'step'), Offset(w / 2, h / 2 + 15), sans(12.5, c: t.dim), center: true);
      case 'console':
        text(c, '> busy', const Offset(12, 8), mono(12.5, w: 600, c: t.ink));
        final l = Phone.it.apps.where((a) => a.n > 0 && a.pkg != self).toList()..sort((a, b) => b.n - a.n);
        for (final (i, a) in l.take(3).indexed) { final y = 28.0 + i * 20; text(c, a.label, Offset(12, y), mono(12.5, c: t.dim), most: 74); c.drawRect(Rect.fromLTWH(92, y + 4, max(2, (w - 104) * a.n / l.first.n), 9), Paint()..color = a.trackers.isEmpty ? t.ink : t.leak); }
        if (l.isEmpty) c.drawRect(Rect.fromLTWH(12, 32, 7, 13), Paint()..color = t.dim);
      case 'notif': // Today by the hour. Orange is before 7 in the morning.
        final now = DateTime.now(), v = List.filled(24, 0), base = h - 18, b = (w - 20) / 24;
        for (final x in d['times'] as List? ?? const []) { final q = at(x as int); if (q.day == now.day && q.month == now.month) v[q.hour]++; }
        final top = v.fold(4, max), night = v.take(7).fold(0, (a, b) => a + b);
        for (final (i, n) in v.indexed) { c.drawRect(Rect.fromLTWH(10 + i * b, base - max(1, n / top * (base - 10)), b - 1.6, max(1, n / top * (base - 10))), Paint()..color = n == 0 ? t.p3 : i < 7 ? t.leak : t.dim); }
        text(c, night == 0 ? '0' : '$night at night', Offset(10, base + 2), sans(12, w: night == 0 ? 400 : 600, c: night == 0 ? t.dim : t.leak)); text(c, '24', Offset(w - 10, base + 2), sans(12, c: t.dim), right: true);
      case 'files':
        final l = recs(d['files']), seen = recs(d['visits']), n = max(3, min(4, l.length));
        for (var i = 0; i < n; i++) {
          final x = w / n * (i + .5), y = h / 2 - 9, f = i < l.length ? '${l[i]['name']}' : null, v = f == null ? null : seen.where((v) => '${v['what']}'.contains(f) || '${v['who']}'.contains(f)).firstOrNull;
          if (f == null) { cell(x, y, 34, 40, 5); continue; }
          c.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(x, y), width: 34, height: 40), const Radius.circular(5)), v != null ? (Paint()..color = t.stop) : (Paint()..color = t.dim..style = PaintingStyle.stroke..strokeWidth = 1.4));
          icon(c, f.contains('wallet') ? LucideIcons.wallet : f.contains('pass') ? LucideIcons.keyRound : LucideIcons.fileText, Offset(x, y), 18, v != null ? t.bg : t.ink);
          text(c, v == null ? 'Shut' : hm(v['at'] as int), Offset(x, y + 23), sans(12, w: v == null ? 500 : 600, c: v == null ? t.dim : t.stop), center: true);
        }
      case 'inspect':
        final n = recs(d['notes']);
        for (var i = 0; i < 7; i++) { final s = i < n.length ? n[i]['state'] as String : null, y = 10.0 + i * 11.5; c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(26, y, (w - 50) * const [.8, .6, .7, .9, .5, .65, .4][i], 6), const Radius.circular(1)), Paint()..color = s == null ? t.p3 : t.state(s)); if (s != null) c.drawCircle(Offset(14, y + 3), 3, Paint()..color = t.state(s)); }
      case 'quarantine': dashBox(c, Rect.fromCenter(center: Offset(w / 2, h / 2), width: 64, height: 64), t.faint); icon(c, LucideIcons.box, Offset(w / 2, h / 2), 26, t.dim);
      case 'accept': // One bar per bucket: take the certificate now, would with a copy, or won't.
        final cc = Rec.from(d['counts'] as Map? ?? const {}), vals = [cc['yes'] as int? ?? 0, cc['copy'] as int? ?? 0, cc['no'] as int? ?? 0], cols = [t.read, t.wait, t.stop];
        final top = max(1, vals.reduce(max)), rh = (h - 16) / 3;
        for (var i = 0; i < 3; i++) {
          final y = 8 + rh * (i + .5);
          if (none) { cell(w / 2, y, w - 20, rh - 9, 2); continue; }
          c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(10, y - 5, max(3, vals[i] / top * (w - 52)), 10), const Radius.circular(2)), Paint()..color = cols[i]);
          text(c, '${vals[i]}', Offset(w - 10, y - 9), sans(14, w: 700, c: t.ink), right: true);
        }
      case 'nfc':
        final m = d['mark'] as String? ?? '';
        if (m.isEmpty && !none) { icon(c, LucideIcons.nfc, Offset(w / 2, h / 2), 32, t.ink); return; }
        final cw = (w - 20) / 16, rh = (h - 16) / 6;
        if (none) { for (var i = 0; i < 96; i++) { c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(10 + i % 16 * cw + 1, 8 + i ~/ 16 * rh + 1, cw - 2, rh - 2), const Radius.circular(1.5)), Paint()..color = t.p2); } return; }
        for (var i = 0; i < min(96, m.length); i++) { c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(10 + i % 16 * cw + 1, 8 + i ~/ 16 * rh + 1, cw - 2, rh - 2), const Radius.circular(1.5)), Paint()..color = switch (m[i]) { '2' => t.ink, '0' || '1' || '3' => t.faint, _ => t.p3 }); }
      case 'rfid':
        // The latest real 13.56 MHz read, as its bytes. Before any read, the bands on one scale.
        final m = d['mark'] as String? ?? '', map = d['map'] as String? ?? '';
        if (m.isNotEmpty && map.isNotEmpty) {
          final cw = (w - 20) / 16, rh = (h - 16) / 6;
          for (var i = 0; i < min(96, m.length); i++) { c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(10 + i % 16 * cw + 1, 8 + i ~/ 16 * rh + 1, cw - 2, rh - 2), const Radius.circular(1.5)), Paint()..color = switch (m[i]) { '2' => t.ink, '0' || '1' || '3' => t.faint, _ => t.p3 }); }
          return;
        }
        // The bands on one scale: filled ones this phone hears, the others need a device.
        double x(double mhz) => 12 + place(mhz) * (w - 24);
        final base = h - 24;
        c.drawLine(Offset(12, base), Offset(w - 12, base), Paint()..color = t.p3);
        for (final b in bands) { final tall = b.phone ? 44.0 : 24.0, r = Rect.fromLTRB(x(b.from), base - (b.id == 'cell' ? 12 : tall), max(x(b.from) + 3, x(b.to)), base); if (b.id == 'cell') { c.drawRect(r, Paint()..color = t.dim); } else if (b.phone) { c.drawRect(r, Paint()..color = t.ink); } else { c.drawRect(r, Paint()..color = t.bg); c.drawRect(r, Paint()..color = t.faint..style = PaintingStyle.stroke..strokeWidth = 1.2); } }
        text(c, '100 kHz', Offset(12, base + 4), mono(11, c: t.dim)); text(c, '10 GHz', Offset(w - 12, base + 4), mono(11, c: t.dim), right: true);
      case 'aux': board(c, Rect.fromCenter(center: Offset(w / 2, h / 2), width: 124, height: 62), t, on);
      case 'usb':
        final x = w / 2 - 44, y = h / 2, p = Paint()..color = t.faint..style = PaintingStyle.stroke..strokeWidth = 1.5;
        c.drawRect(Rect.fromLTWH(x, y - 10, 20, 20), p); c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x + 20, y - 16, 38, 32), const Radius.circular(5)), p);
        c.drawLine(Offset(x + 58, y), Offset(x + 88, y), p);
      case 'shell': text(c, r'$', const Offset(12, 12), mono(13, w: 600, c: t.ink)); c.drawRect(const Rect.fromLTWH(26, 15, 7, 14), Paint()..color = t.ink);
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
  if (bars.isEmpty) { final y = r.bottom - 17; c.drawRect(Rect.fromLTRB(r.left + r.width * 17 / 24, r.top, r.right, y), Paint()..color = t.p2); c.drawLine(Offset(r.left, y), Offset(r.right, y), Paint()..color = t.p3); text(c, '0', Offset(r.left, y + 2), sans(12, c: t.dim)); text(c, '24 kHz', Offset(r.right, y + 2), sans(12, c: t.dim), right: true); return; }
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
