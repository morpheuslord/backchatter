import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';

import 'board.dart';
import 'nfc.dart';
import 'phone.dart';
import 'previews.dart';
import 'recorder.dart';
import 'tools.dart';
import 'ui.dart';
import 'words.dart';

/// One stretch of the radio spectrum. [id] names the tool that hears it; without [phone] it takes an extra device.
class Band {
  const Band(this.id, this.name, this.at, this.from, this.to, {this.phone = true, this.needs = '', this.about = ''});
  final String id, name, at, needs, about;
  /// In MHz.
  final double from, to;
  final bool phone;
}

const _sdr = 'Backchatter 1.0.0 recognises an RTL-SDR, HackRF or Airspy on the USB-C port, but can’t use one yet.';
const bands = [
  Band('typed', 'RFID door cards', '125 and 134 kHz', .125, .134, phone: false, needs: 'a USB reader'),
  Band('nfc', 'NFC and HF RFID', '13.56 MHz', 13.3, 13.9),
  Band('vicinity', 'Vicinity tags', '13.56 MHz, ISO 15693', 13.3, 13.9),
  Band('sdr', 'Remotes and sensors', '433 MHz', 431, 436, phone: false, needs: 'a radio receiver', about: 'Gate remotes, weather stations and tyre sensors talk here. The phone has no receiver for it. That takes a software radio, such as an RTL-SDR stick.'),
  Band('cell', 'Cell towers', '600 MHz to 3.8 GHz', 600, 3800),
  Band('uhf', 'UHF RFID', '860 to 960 MHz', 860, 960, phone: false, needs: 'a UHF reader', about: 'Shop labels, parking stickers and toll tags answer here, from metres away. The phone has no reader for it. A UHF reader on the USB-C port that types numbers like a keyboard works with Backchatter.'),
  Band('sdr', 'Meters and LoRa', '868 and 915 MHz', 863, 928, phone: false, needs: 'a radio receiver', about: 'Smart meters, alarm sensors and long range networks talk here. The phone has no receiver for it. That takes a software radio, such as an RTL-SDR stick.'),
  Band('sat', 'Satellites', '1.2 and 1.6 GHz', 1164, 1610),
  Band('ble', 'Bluetooth', '2.4 GHz', 2402, 2480),
  Band('2.4 GHz', 'Wi-Fi', '2.4 GHz', 2402, 2484),
  Band('aux', 'Zigbee and Thread', '2.4 GHz', 2405, 2480, phone: false, needs: 'the aux board'),
  Band('5 GHz', 'Wi-Fi', '5 GHz', 5150, 5895),
  Band('6 GHz', 'Wi-Fi', '6 GHz', 5925, 7125),
];

/// Where a frequency sits between 100 kHz and 10 GHz, from 0 to 1. Each step of ten takes the same room.
double place(double mhz) => (log(mhz) / ln10 + 1) / 5;

/// Every radio band that matters here: what this phone hears by itself, and what needs something plugged in.
class BandsPage extends StatefulWidget {
  const BandsPage({super.key});
  @override
  State<BandsPage> createState() => _BandsPageState();
}

class _BandsPageState extends State<BandsPage> {
  Rec d = const {};
  @override
  void initState() { super.initState(); load(); Kit.it.load(); for (final w in ['runs', 'recs', 'usb']) { Phone.it.about(w).addListener(load); } }
  @override
  void dispose() { for (final w in ['runs', 'recs', 'usb']) { Phone.it.about(w).removeListener(load); } super.dispose(); }
  Future<void> load() async { final r = await Phone.row('nfc.bands'); if (mounted) setState(() => d = r ?? const {}); }

  /// What was heard there last, and when.
  (String, int?) last(Band b) {
    final k = Kit.it;
    if (b.id == 'sdr' || b.id == 'uhf') return ('Needs ${b.needs}', null);
    if (b.id.endsWith('GHz')) {
      final r = k.last['wifi'], n = recs(k.data('wifi')['nets']).where((n) => n['band'] == b.id);
      return r == null ? ('Not looked yet', null) : (n.isEmpty ? 'No network' : many(n.length, 'network'), r['at'] as int);
    }
    final r = switch (b.id) { 'nfc' || 'vicinity' || 'typed' => d[b.id] as Map?, _ => k.last[b.id] };
    if (r != null) return ('${r['result']}', r['at'] as int?);
    return (b.phone ? (b.id == 'nfc' || b.id == 'vicinity' ? 'Nothing read yet' : 'Not looked yet') : 'Needs ${b.needs}', null);
  }

  void open(Band b) {
    switch (b.id) {
      case 'nfc' || 'vicinity': context.go(const NfcPage());
      case 'typed': context.go(const UsbReaderPage());
      case 'aux': context.go(const BoardPage());
      case 'cell' || 'sat' || 'ble': openTool(context, toolOf(b.id));
      case 'sdr' || 'uhf':
        final there = recs(d['plugged']).where((p) => p['kind'] == 'sdr').firstOrNull;
        sheet(context, '${b.name}, ${b.at}', (c) => [
          Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text(b.about, style: sans(14.5, c: c.t.ink))),
          if (b.id == 'sdr') Note(there == null ? _sdr : '${there['name']} is plugged in. Backchatter 1.0.0 can’t use it yet.', state: there == null ? null : 'wait')
          else Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 0), child: Row(children: [Btn('Open USB reader', () { Navigator.pop(c); context.go(const UsbReaderPage()); }, icon: LucideIcons.keyboard, wide: true)])),
        ]);
      default: openTool(context, toolOf('wifi'));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Kit.it, builder: (context, _) {
    final t = context.t;
    Widget key(bool full, String w) => Row(mainAxisSize: MainAxisSize.min, children: [Container(width: 14, height: 10, decoration: BoxDecoration(color: full ? t.ink : null, border: Border.all(color: full ? t.ink : t.faint, width: 1.4), borderRadius: BorderRadius.circular(2))), const SizedBox(width: 7), Flexible(child: Text(w, style: sans(13, c: t.dim)))]);
    final plugged = recs(d['plugged']);
    return Page(title: 'RFID and radio', actions: [Tap(LucideIcons.keyboard, 'USB reader', () => context.go(const UsbReaderPage()))], children: [
      Padding(padding: const EdgeInsets.fromLTRB(16, 6, 16, 12), child: Wrap(spacing: 18, runSpacing: 4, children: [key(true, 'This phone hears it'), key(false, 'Needs an extra device')])),
      ExcludeSemantics(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: SizedBox(height: 6 + MediaQuery.textScalerOf(context).scale(16), width: double.infinity, child: CustomPaint(painter: _Marks(t, MediaQuery.textScalerOf(context).scale(11.5)))))),
      for (final b in bands) () {
        final (w, at) = last(b);
        return Semantics(button: true, child: InkWell(onTap: () => open(b), child: Container(
          padding: const EdgeInsets.fromLTRB(16, 9, 16, 10), decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.line, width: .8))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text.rich(TextSpan(text: b.name, style: sans(14.5, w: 600, c: t.ink), children: [TextSpan(text: '  ${b.at}', style: mono(13, c: t.dim))])),
                Text(at == null ? w : '$w, ${ago(at).toLowerCase()}', maxLines: 2, overflow: TextOverflow.ellipsis, style: sans(13, c: at == null ? t.dim : t.ink)),
              ])),
              const SizedBox(width: 8), Icon(b.phone ? LucideIcons.chevronRight : LucideIcons.usb, size: 17, color: t.faint),
            ]),
            const SizedBox(height: 7),
            ExcludeSemantics(child: SizedBox(height: 10, width: double.infinity, child: CustomPaint(painter: _Track(t, b)))),
          ]),
        )));
      }(),
      const Head('On the USB-C port'),
      for (final p in plugged) Line(icon: p['kind'] == 'sdr' ? LucideIcons.radio : p['kind'] == 'ccid' ? LucideIcons.creditCard : LucideIcons.keyboard, title: p['name'] as String, lines: 2,
        sub: switch (p['kind']) { 'sdr' => 'A software radio. Backchatter 1.0.0 can’t use it yet', 'ccid' => 'A smart card reader. Hold cards to the phone itself instead', _ => 'Types like a keyboard. Open it to read cards with it' }, onTap: p['kind'] == 'keys' ? () => context.go(const UsbReaderPage()) : null),
      if (plugged.isEmpty) Line(icon: LucideIcons.keyboard, title: 'No reader is plugged in', lines: 2, sub: 'A cheap USB reader that types card numbers works. Plug it in and open this', onTap: () => context.go(const UsbReaderPage())),
      const Note('The phone only listens. To read a tag it does send the small field that wakes the tag up.'),
    ]);
  });
}

/// The scale above the rows. Every step is ten times the one before.
class _Marks extends CustomPainter {
  _Marks(this.t, this.big);
  final Tones t;
  final double big;
  @override
  bool shouldRepaint(_Marks o) => o.t != t || o.big != big;
  @override
  void paint(Canvas c, Size z) {
    const words = ['100k', '1M', '10M', '100M', '1G', '10G'];
    for (final (i, w) in words.indexed) { text(c, w, Offset(z.width * i / 5, 0), mono(big, c: t.dim), center: i > 0 && i < 5, right: i == 5); }
  }
}

/// Where one band sits on that scale.
class _Track extends CustomPainter {
  _Track(this.t, this.b);
  final Tones t;
  final Band b;
  @override
  bool shouldRepaint(_Track o) => o.t != t;
  @override
  void paint(Canvas c, Size z) {
    final line = Paint()..color = t.p3..strokeWidth = 1, y = z.height / 2, x = place(b.from) * z.width;
    c.drawLine(Offset(0, y), Offset(z.width, y), line);
    for (var i = 0; i <= 5; i++) { final at = (z.width * i / 5).clamp(.5, z.width - .5); c.drawLine(Offset(at, 0), Offset(at, z.height), line); }
    final r = RRect.fromRectAndRadius(Rect.fromLTRB(x, 0, max(x + 7, place(b.to) * z.width), z.height), const Radius.circular(2));
    c.drawRRect(r, Paint()..color = b.phone ? t.ink : t.bg);
    if (!b.phone) c.drawRRect(r.deflate(.7), Paint()..color = t.dim..style = PaintingStyle.stroke..strokeWidth = 1.4);
  }
}

/// Catches what a cheap USB reader types. Most 125 kHz readers, and many others, act as a keyboard.
class UsbReaderPage extends StatefulWidget {
  const UsbReaderPage({super.key});
  @override
  State<UsbReaderPage> createState() => _UsbReaderPageState();
}

class _UsbReaderPageState extends State<UsbReaderPage> {
  String typed = '';
  int last = 0;
  Rec? got;
  List<Rec> plugged = const [];
  String? why;
  Timer? look;

  @override
  void initState() { super.initState(); HardwareKeyboard.instance.addHandler(key); see(); look = Timer.periodic(const Duration(seconds: 2), (_) => see()); }
  @override
  void dispose() { HardwareKeyboard.instance.removeHandler(key); look?.cancel(); super.dispose(); }
  Future<void> see() async { final r = await Phone.row('nfc.bands'); if (mounted) setState(() => plugged = recs(r?['plugged'])); }

  bool key(KeyEvent e) {
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.goBack || k == LogicalKeyboardKey.escape) return false;
    if (e is! KeyDownEvent) return true;
    final now = e.timeStamp.inMilliseconds;
    // A reader types all of a number at once. A pause starts a new one.
    if (now - last > 1500) typed = '';
    last = now;
    if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter || k == LogicalKeyboardKey.tab) { final s = typed; setState(() => typed = ''); if (s.isNotEmpty) keep(s); return true; }
    final c = e.character ?? '';
    // Volume and the like still do their own job.
    if (c.length != 1 || c.codeUnitAt(0) < 32) return false;
    setState(() { if (typed.length < 64) typed += c; });
    return true;
  }

  Future<void> keep(String s) async {
    try { final r = await Phone.row('nfc.typed', {'text': s}); if (mounted) setState(() { got = r; why = null; }); }
    on PlatformException catch (e) { if (mounted) setState(() => why = e.code == 'cant' ? e.message : 'It didn’t work: ${e.message ?? 'no reason given'}'); }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t, keys = plugged.where((p) => p['kind'] == 'keys').toList(), got = this.got;
    return Page(title: 'USB reader', actions: [Tap(LucideIcons.history, 'Recorded numbers', () => context.go(const NfcPage(tab: 1)))], children: [
      if (why != null) Note(why!, state: 'wait', icon: LucideIcons.triangleAlert),
      if (got == null) Padding(padding: const EdgeInsets.fromLTRB(24, 30, 24, 20), child: Semantics(liveRegion: true, child: Column(children: [
        Icon(keys.isEmpty ? LucideIcons.usb : LucideIcons.keyboard, size: 40, color: keys.isEmpty ? t.dim : t.ink), const SizedBox(height: 14),
        Text(keys.isEmpty ? 'Plug in a card reader' : 'Hold a card to the reader', textAlign: TextAlign.center, style: sans(21, w: 600, c: t.ink)), const SizedBox(height: 6),
        Text(keys.isEmpty ? 'Use the USB-C port, with an adapter if the plug doesn’t fit. Android may need a moment.' : '${keys.first['name']} is plugged in.', textAlign: TextAlign.center, style: sans(14.5, c: t.dim)),
      ])))
      else ...[
        ...typedCard(context, got, got['at'] as int, got['item'] as int),
        Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 0), child: Text(got['n'] == 1 ? 'Recorded. Hold the next card to the reader.' : 'Seen ${got['n']} times today. Hold the next card to the reader.', style: sans(13.5, c: t.dim))),
      ],
      if (typed.isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 6), child: Text(typed, textAlign: TextAlign.center, style: mono(20, w: 600, c: t.ink))),
      const Head('Which readers work'),
      const Line(icon: LucideIcons.check, title: 'Readers that act as a keyboard', lines: 2, sub: 'They type a number and Enter, into any text field. Most cheap 125 kHz EM4100 readers do, and many for 13.56 MHz and UHF'),
      const Line(icon: LucideIcons.x, title: 'Readers that need a driver', lines: 2, sub: 'Smart card readers and software radios. Not in 1.0.0'),
      const Note('While this page is open it takes everything a plugged-in keyboard types and keeps it as a number. Don’t type a password here.'),
      const Note('This hasn’t been tried with a real reader yet.'),
    ]);
  }
}
