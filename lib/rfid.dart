import 'dart:async';

import 'package:flutter/services.dart';

import 'bands.dart';
import 'board.dart';
import 'captures.dart';
import 'nfc.dart';
import 'phone.dart';
import 'previews.dart';
import 'recorder.dart';
import 'tools.dart';
import 'ui.dart';
import 'words.dart';

/// The real RFID and radio tool. The phone reads 13.56 MHz (NFC and HF RFID) itself; everything
/// else is heard through its own tool, a USB reader or the aux board. Reads and recordings are the
/// NFC ones, so the tag library and recordings are shared, not copied.
class RfidPage extends StatefulWidget {
  const RfidPage({super.key});
  @override
  State<RfidPage> createState() => _RfidPageState();
}

class _RfidPageState extends State<RfidPage> with WidgetsBindingObserver {
  int tab = 0;
  Rec? status, got, rec;
  Rec bands = const {};
  List<Rec>? recordings;
  bool on = false, found = false;
  String? why;
  Timer? look;
  late final StreamSubscription _sub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sub = Phone.it.said.stream.listen(heard);
    Kit.it.load();
    for (final w in ['runs', 'recs', 'usb']) { Phone.it.about(w).addListener(load); }
    load(); start();
  }
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sub.cancel(); look?.cancel();
    for (final w in ['runs', 'recs', 'usb']) { Phone.it.about(w).removeListener(load); }
    Phone.ask('nfc.stop').ignore();
    super.dispose();
  }

  bool get here => ModalRoute.of(context)?.isCurrent ?? true;
  /// The reader listens while the Scan tab is up, or while a recording is waiting for cards.
  bool get want => tab == 0 || rec != null;

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) { if (s == AppLifecycleState.resumed && mounted && here && want) start(); }

  Future<void> load() async {
    final b = await Phone.row('nfc.bands');
    final l = await Phone.rows('nfc.recs');
    // The list rows carry a count in 'items'; the running recording is loaded in full, so 'items' is its list.
    final run = l.where((r) => r['ended'] == 0).firstOrNull, now = run == null ? null : await Phone.row('nfc.rec', {'id': run['id']});
    if (!mounted) return;
    setState(() { bands = b ?? const {}; recordings = l; rec = now; });
    Kit.it.load();
  }

  /// Turns the phone's reader on for 13.56 MHz tags and cards. Only listens; it sends nothing that changes a tag.
  Future<void> start() async {
    if (!want) return;
    try {
      final s = await Phone.row('nfc.status');
      if (!mounted) return;
      setState(() => status = s);
      look?.cancel();
      if (s?['has'] == true && s?['on'] != true) { on = false; look = Timer(const Duration(seconds: 2), () { if (mounted && here && want) start(); }); return; }
      if (s?['has'] != true) return;
      await Phone.ask('nfc.read');
      if (mounted) setState(() { on = true; found = false; });
    } on PlatformException catch (e) { if (mounted) setState(() { on = false; why = e.message; }); }
  }
  Future<void> stop() async { if (mounted) setState(() { on = false; found = false; }); await Phone.ask('nfc.stop'); }

  /// Goes to another page. A tag held to the phone there isn't for this one.
  Future<void> away(Future<void> Function() to) async { final was = on; await stop(); await to(); await load(); if (mounted && was && want) await start(); }

  void heard(Rec m) {
    if (!mounted || !here || m['new'] != 'nfc' || m['step'] == 'paused') return;
    setState(() {
      found = m['step'] == 'found';
      why = switch (m['step']) { 'lost' => 'The tag moved away too soon. Hold it still for a second.', 'failed' => m['why'] as String?, _ => null };
      if (m['step'] == 'read') { got = m; if (m['item'] == null) { HapticFeedback.mediumImpact(); tab = 0; } }
    });
  }

  Future<void> record() async {
    final n = DateTime.now().millisecondsSinceEpoch;
    try { await Phone.ask<int>('nfc.record', {'name': 'Recording, ${day(n, now: n - 3 * 86400000)}, ${hm(n)}'}); }
    on PlatformException catch (e) { if (mounted) context.say(e.code == 'cant' ? e.message! : 'It didn’t work'); return; }
    await load(); await start();
  }
  Future<void> end() async { final id = rec?['id'] as int?; await Phone.ask('nfc.end'); await load(); if (mounted && id != null) await away(() => context.go(TagRecordPage(id))); }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Kit.it, builder: (context, _) {
    final ready = status?['on'] == true;
    return Page(
      title: 'RFID and radio',
      actions: [
        Tap(LucideIcons.library, 'Tag library', () => away(() => context.go(const TagsPage()))),
        Tap(LucideIcons.history, 'Reads and writes', () => away(() => context.go(const TagHistoryPage()))),
      ],
      tabs: Tabs([('Scan', null), ('Record', rec == null ? null : (rec!['items'] as List).length), ('Library', null)], tab, (i) { setState(() => tab = i); i == 0 || rec != null ? start() : stop(); }),
      bottom: switch (tab) {
        1 when ready => [rec == null ? Btn('Start recording', record, icon: LucideIcons.circleDot, wide: true) : Btn('Stop recording', end, icon: LucideIcons.square, kind: Kind.stop, wide: true)],
        _ => null,
      },
      children: switch (tab) { 0 => scan(), 1 => recording(), _ => library() },
    );
  });

  // ---------- scan ----------

  List<Widget> scan() {
    final t = context.t, s = status, ready = s?['on'] == true, got = this.got;
    return [
      const Head('13.56 MHz, this phone', top: 12, note: 'NFC and HF RFID'),
      if (s == null && why == null) const SizedBox(height: 120)
      else if (s != null && s['has'] != true) const Note('This phone has no NFC, so it can’t read 13.56 MHz tags and cards itself. The bands below still work through their own tools.', state: 'wait', icon: LucideIcons.nfc)
      else if (s != null && !ready) Note('Turn NFC on in Android’s settings to read at 13.56 MHz. This page notices by itself.', state: 'wait', icon: LucideIcons.nfc, action: 'Open settings', onAction: () => Phone.ask('settings', 'android.settings.NFC_SETTINGS'))
      else if (got == null) ...[
        if (why != null) Note(why!, state: 'wait', icon: LucideIcons.triangleAlert),
        Padding(padding: const EdgeInsets.fromLTRB(24, 18, 24, 8), child: Column(children: [
          Icon(LucideIcons.nfc, size: 44, color: on ? t.ink : t.faint), const SizedBox(height: 12),
          Text(found ? 'Reading. Keep it still' : on ? 'Hold a tag or card to the back of the phone' : 'Reading is off', textAlign: TextAlign.center, style: sans(17, w: 600, c: t.ink)), const SizedBox(height: 4),
          Text(on ? 'Door fobs, key cards, travel cards and tags at this frequency. Only the reading, nothing is sent that changes a tag.' : 'Press Read to listen at 13.56 MHz.', textAlign: TextAlign.center, style: sans(14, c: t.dim)),
        ])),
        if (found) const Padding(padding: EdgeInsets.fromLTRB(16, 4, 16, 0), child: LinearProgressIndicator(minHeight: 3)),
        Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 4), child: Row(children: [on ? Btn('Stop', stop, icon: LucideIcons.square, kind: Kind.outline, wide: true) : Btn('Read', start, icon: LucideIcons.play, wide: true)])),
      ] else ...[
        ...tagRead(context, Rec.from(got['data'] as Map), got['run'] as int?, got['at'] as int, key: ValueKey(got['run']), go: away),
        Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 8), child: Text(on ? 'Hold another tag or card to the phone to read it.' : 'Press Read for another one.', style: sans(13.5, c: t.dim))),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Row(children: [on ? Btn('Stop', stop, icon: LucideIcons.square, kind: Kind.outline) : Btn('Read again', start, icon: LucideIcons.play)])),
      ],
      const Head('This phone hears it too'),
      for (final (id, name, at) in const [('wifi', 'Wi-Fi', '2.4, 5 and 6 GHz'), ('ble', 'Bluetooth', '2.4 GHz'), ('cell', 'Cell towers', '600 MHz to 3.8 GHz'), ('sat', 'Satellites', '1.2 and 1.6 GHz')]) _heard(id, name, at),
      const Head('Needs a reader or the board'),
      _needs(LucideIcons.keyboard, 'Door cards', '125 and 134 kHz', typedLast(), 'A cheap USB reader that types a card’s number works. Plug it in and open it.', () => away(() => context.go(const UsbReaderPage()))),
      _needs(LucideIcons.nfc, 'RFID cards, block by block', '13.56 MHz', plugged('board') ? 'Aux board is plugged in' : null, 'With an RC522 reader on the aux board: reads every block of MIFARE and NTAG cards with the keys you know, keeps a copy and writes it back.', () => away(() => context.go(const CardsPage()))),
      _needs(LucideIcons.audioWaveform, 'Spectrum', '2.4 GHz', plugged('board') ? 'Aux board is plugged in' : null, 'The aux board shows what is on the air, live, and records it.', () => away(() => context.go(const SpectrumPage()))),
      _needs(LucideIcons.hexagon, 'Zigbee and Thread', '2.4 GHz', plugged('board') ? 'Aux board is plugged in' : null, 'The aux board listens here. It lists networks and keeps a capture you can open in Wireshark.', () => away(() => context.go(const BoardPage()))),
      _needs(LucideIcons.radio, 'UHF RFID', '860 to 960 MHz', null, 'Shop labels, parking stickers and toll tags answer from metres away. The phone has no reader for it, and Backchatter has no UHF reader driver yet.', null),
      _needs(LucideIcons.radioReceiver, 'Remotes, meters and sensors', '433 to 915 MHz', plugged('sdr') ? 'A software radio is plugged in' : null, 'Gate remotes, weather stations, smart meters and long range networks talk here. That takes a software radio, such as an RTL-SDR stick. Backchatter recognises one but can’t use it yet.', null),
      const Note('The phone only listens. To read a 13.56 MHz tag it does send the small field that wakes the tag up.'),
      const Head('Writing and sending'),
      Line(icon: LucideIcons.nfc, title: '13.56 MHz tags and cards', lines: 2, sub: 'Write a saved tag to a blank one, or show it from this phone, on the Library tab. Only what’s yours or yours to test.', onTap: () => setState(() => tab = 2)),
      _needs(LucideIcons.keyboard, 'Door cards', '125 and 134 kHz', plugged('keys') ? 'A USB reader is plugged in' : null, 'Writing or copying one needs a USB reader that also writes. The phone can’t write these.', () => away(() => context.go(const UsbReaderPage()))),
      Line(icon: LucideIcons.radio, title: 'UHF RFID  ·  860 to 960 MHz', lines: 2, sub: 'Writing needs a UHF reader and writer. The phone can’t, and Backchatter has no UHF driver yet.'),
      Line(icon: LucideIcons.radioReceiver, title: 'Remotes, meters and sensors  ·  433 to 915 MHz', lines: 2, sub: 'A software radio only listens here. Backchatter sends nothing on these bands.'),
      const Note('Bank cards are shown by kind only. Backchatter never changes one or stands in for one.', icon: LucideIcons.shieldCheck),
      Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 0), child: Row(children: [Btn('See the whole spectrum', () => away(() => context.go(const BandsPage())), icon: LucideIcons.chartNoAxesColumn, kind: Kind.outline)])),
      const Note('Reading at 13.56 MHz hasn’t been tried with a real phone and tag yet. Check a tag that matters with a second phone.'),
    ];
  }

  /// A band this phone hears through its own tool: its latest real result, or that it hasn't looked yet.
  Widget _heard(String id, String name, String at) {
    final r = id == 'wifi' ? Kit.it.last['wifi'] : Kit.it.last[id];
    final result = r?['result'] as String?, when = r?['at'] as int?;
    return Line(
      icon: toolOf(id).icon, title: name, lines: 2,
      sub: result == null ? 'Not looked yet, at $at' : '$result, ${ago(when!).toLowerCase()}',
      subColor: result == null ? null : context.t.ink,
      onTap: () => away(() async => openTool(context, toolOf(id))),
    );
  }

  /// A band that needs a reader or the board. [state] is a real fact when there is one, never invented.
  Widget _needs(IconData icon, String name, String at, String? state, String about, Future<void> Function()? onTap) => Line(
    icon: icon, title: '$name  ·  $at', lines: 2,
    sub: state ?? about, subColor: state == null ? null : context.t.ok, subIcon: state == null ? null : LucideIcons.check,
    end: onTap == null ? Icon(LucideIcons.usb, size: 17, color: context.t.faint) : null, onTap: onTap,
  );

  String? typedLast() {
    final typed = bands['typed'] as Map?;
    if (typed != null) return 'Last read ${(typed['result'])}, ${ago(typed['at'] as int).toLowerCase()}';
    return plugged('keys') ? 'A USB reader is plugged in' : null;
  }
  bool plugged(String kind) => recs(bands['plugged']).any((p) => p['kind'] == kind);

  // ---------- record ----------

  List<Widget> recording() {
    final t = context.t, s = status, ready = s?['on'] == true, r = rec;
    if (s != null && !ready) {
      return [Note('Recording reads tags and cards at 13.56 MHz, which needs NFC. Turn it on in Android’s settings.', state: 'wait', icon: LucideIcons.nfc, action: 'Open settings', onAction: () => Phone.ask('settings', 'android.settings.NFC_SETTINGS')), ...kept()];
    }
    if (r == null) {
      return [
        Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 4), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Record tags and cards', style: sans(21, w: 600, c: t.ink)), const SizedBox(height: 4),
          Text('Press Start, then hold fobs, key cards and travel cards to the back of the phone. Each one gets a row with its time, chip, ID, size and everything it shows without a key.', style: sans(14.5, c: t.ink)),
        ])),
        const Note('Of bank cards only the kind and brand are kept, of passports only the kind. Backchatter doesn’t read their numbers or names.', icon: LucideIcons.shieldCheck),
        const Note('A capture of a Zigbee, Thread or Wi-Fi network is a separate file on the board, under the aux board tool.'),
        ...kept(),
      ];
    }
    final l = items(r);
    return [
      Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 8), child: Row(children: [
        Icon(LucideIcons.circleDot, size: 20, color: t.stop), const SizedBox(width: 10),
        Expanded(child: Text(on ? 'Recording' : 'Recording waits', style: sans(21, w: 600, c: t.ink))),
        Ticking(builder: (_, now) => Text(clock(now - (r['start'] as int)), style: mono(16, c: t.ink))),
      ])),
      if (found) const Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 4), child: LinearProgressIndicator(minHeight: 3)),
      if (l.isEmpty) Padding(padding: const EdgeInsets.fromLTRB(24, 10, 24, 8), child: Column(children: [
        Icon(LucideIcons.nfc, size: 40, color: on ? t.ink : t.faint), const SizedBox(height: 12),
        Text('Hold a tag or card to the back of the phone', textAlign: TextAlign.center, style: sans(16, w: 600, c: t.ink)), const SizedBox(height: 4),
        Text('You hear a short sound when it’s kept.', textAlign: TextAlign.center, style: sans(14, c: t.dim)),
      ])),
      for (final i in l) RecordedLine(i, key: ValueKey(i['id']), () => away(() => context.go(RecordedPage(i['id'] as int)))),
      const Note('Stay on this page. Android stops handing over tags when you leave it, and the recording goes on when you’re back.'),
    ];
  }

  List<Widget> kept() => [
    for (final (i, r) in (recordings ?? const <Rec>[]).where((r) => r['ended'] != 0).indexed) ...[
      if (i == 0) const Head('Recordings', note: 'Kept for 3 months'),
      Line(icon: switch (r['name']) { 'USB reader' => LucideIcons.keyboard, 'Readers that asked this phone' => LucideIcons.smartphoneNfc, _ => LucideIcons.nfc }, title: r['name'] as String, sub: '${when(r['start'] as int)}, ${many(r['items'] as int, 'item')}', onTap: () => away(() => context.go(TagRecordPage(r['id'] as int)))),
    ],
  ];

  // ---------- library ----------

  List<Widget> library() {
    final saved = Kit.it.side['rfid']?['n'] as int? ?? 0, done = (recordings ?? const <Rec>[]).where((r) => r['ended'] != 0).toList();
    return [
      Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 4), child: Text('Tags and cards you saved after reading, and the tags you made. Shared with the NFC tool.', style: sans(14, c: context.t.dim))),
      Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 4), child: Row(spacing: 8, children: [
        Btn(saved == 0 ? 'Tag library' : 'Tag library, $saved', () => away(() => context.go(const TagsPage())), icon: LucideIcons.library, kind: Kind.outline),
        Btn('Make a tag', () => away(() => context.go(const MakeTagPage())), icon: LucideIcons.plus, kind: Kind.outline),
      ])),
      const Head('Recordings', note: 'Kept for 3 months', top: 14),
      for (final r in done)
        Line(icon: switch (r['name']) { 'USB reader' => LucideIcons.keyboard, 'Readers that asked this phone' => LucideIcons.smartphoneNfc, _ => LucideIcons.nfc }, title: r['name'] as String, sub: '${when(r['start'] as int)}, ${many(r['items'] as int, 'item')}', onTap: () => away(() => context.go(TagRecordPage(r['id'] as int)))),
      if (done.isEmpty && saved == 0)
        const Empty(LucideIcons.library, 'Nothing saved yet', 'Read a tag or card, then save it to keep it here. Recordings you make are kept here too.')
      else if (done.isEmpty)
        const Note('No recordings yet. Start one on the Record tab to keep every tag you hold to the phone.'),
    ];
  }
}
