import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';

import 'captures.dart';
import 'phone.dart';
import 'previews.dart';
import 'recorder.dart';
import 'ui.dart';
import 'words.dart';

/// What a tag can say: icon, name, and the fields as key, label and hint. The phone side builds the bytes.
const tagKinds = <String, (IconData, String, List<(String, String, String)>)>{
  'link': (LucideIcons.link, 'Web link', [('u', 'Address', 'https://')]),
  'text': (LucideIcons.textAlignStart, 'Text', [('t', 'Text', 'Anything you like')]),
  'wifi': (LucideIcons.wifi, 'Wi-Fi login', [('s', 'Network', 'Its exact name'), ('p', 'Password', 'Empty for an open network')]),
  'card': (LucideIcons.contact, 'Contact', [('n', 'Name', ''), ('p', 'Phone', 'Optional'), ('m', 'E-mail', 'Optional')]),
  'tel': (LucideIcons.phone, 'Phone number', [('p', 'Number', '+91')]),
  'mail': (LucideIcons.mail, 'E-mail', [('m', 'Address', 'name@example.com'), ('s', 'Subject', 'Optional')]),
  'app': (LucideIcons.appWindow, 'Open an app', [('a', 'Package name', 'com.example.app')]),
};
IconData _icon(Object? kind, [int size = 1]) => tagKinds[kind]?.$1 ?? (size == 0 ? LucideIcons.keyRound : LucideIcons.nfc);

/// Asks the phone side, and shows the reason when it can't. Null then.
Future<T?> _try<T>(BuildContext context, Future<T?> Function() ask) async {
  try { return await ask(); } on PlatformException catch (e) { if (context.mounted) context.say(e.code == 'cant' ? e.message! : 'It didn’t work: ${e.message ?? 'no reason given'}'); return null; }
}

/// Before writing or standing in for a tag, the owner confirms it’s theirs or theirs to test.
Future<bool> _mine(BuildContext context, String title, String text) async =>
    await sheet<bool>(context, title, (c) => [
      Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 4), child: Text(text, style: sans(14, c: c.t.dim))),
      Padding(padding: const EdgeInsets.fromLTRB(16, 18, 16, 4), child: Row(spacing: 8, children: [
        Btn('Cancel', () => Navigator.pop(c, false), kind: Kind.outline, wide: true),
        Btn('It’s mine to test', () => Navigator.pop(c, true), wide: true),
      ])),
    ]) ??
    false;

/// Opens the Lab with a fingerprint, or says why not.
Future<bool> _lab(BuildContext context) async {
  final left = await _try(context, () => Phone.ask<int>('lab', 'open')) ?? 0;
  if (left == 0 && context.mounted) context.say('Writing and showing tags need the Lab. It opens with your fingerprint.');
  return left > 0;
}

/// How long the Lab stays open. A tap closes it.
class LabTime extends StatefulWidget {
  const LabTime({super.key});
  @override
  State<LabTime> createState() => _LabTimeState();
}

class _LabTimeState extends State<LabTime> {
  int until = 0;
  late final Timer timer;
  @override
  void initState() { super.initState(); look(); timer = Timer.periodic(const Duration(seconds: 5), (_) => look()); }
  @override
  void dispose() { timer.cancel(); super.dispose(); }
  Future<void> look() async { final ms = await Phone.ask<int>('lab').catchError((_) => 0) ?? 0; if (mounted) setState(() => until = ms == 0 ? 0 : DateTime.now().millisecondsSinceEpoch + ms); }

  @override
  Widget build(BuildContext context) => until == 0 ? const SizedBox() : Semantics(
    button: true, label: 'Lab open. Close it',
    child: InkWell(
      borderRadius: BorderRadius.circular(8), onTap: () async { await Phone.ask('lab', 'close'); await look(); if (context.mounted) context.say('Lab closed'); },
      child: Container(constraints: const BoxConstraints(minHeight: 44), padding: const EdgeInsets.symmetric(horizontal: 10), child: Row(mainAxisSize: MainAxisSize.min, children: [
        const Icon(LucideIcons.lockOpen, size: 16), const SizedBox(width: 6), Ticking(builder: (_, now) => Text(clock(until - now), style: mono(14, c: context.t.ink))),
      ])),
    ),
  );
}

/// Hears about tags held to the phone, and starts again when the owner comes back to the app.
mixin _Hears<T extends StatefulWidget> on State<T>, WidgetsBindingObserver {
  late final StreamSubscription _sub;
  @override
  void initState() { super.initState(); WidgetsBinding.instance.addObserver(this); _sub = Phone.it.said.stream.listen((m) { if (mounted && m['new'] == 'nfc' && m['step'] != 'paused') heard(m); }); }
  @override
  void dispose() { WidgetsBinding.instance.removeObserver(this); _sub.cancel(); super.dispose(); }
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) { if (s == AppLifecycleState.resumed && mounted) again(); }
  void heard(Rec m);
  void again();
}

// ---------- reading ----------

class NfcPage extends StatefulWidget {
  const NfcPage({super.key, this.tab = 0, this.came});
  final int tab;
  /// A tag that Android handed over while the app was closed: its place in the history, or why it couldn't be read.
  final Object? came;
  @override
  State<NfcPage> createState() => _NfcPageState();
}

class _NfcPageState extends State<NfcPage> with WidgetsBindingObserver, _Hears {
  late int tab = widget.tab;
  Rec? status, got, rec;
  List<Rec>? recs;
  bool on = false, found = false, closed = false;
  String? why;
  Timer? look;

  @override
  void initState() {
    super.initState();
    Phone.it.about('recs').addListener(load);
    start(); load();
    Phone.ask<bool>('nfc.closed').then((v) { if (mounted) setState(() => closed = v == true); }).ignore();
    final c = widget.came;
    if (c is String) why = c;
    if (c is int) Phone.row('nfc.ran', c).then((r) { if (mounted && r != null && got == null) setState(() => got = {'run': r['id'], 'at': r['at'], 'data': jsonDecode(r['data'] as String)}); }).ignore();
  }
  @override
  void dispose() { look?.cancel(); Phone.it.about('recs').removeListener(load); Phone.ask('nfc.stop').ignore(); super.dispose(); }
  bool get here => ModalRoute.of(context)?.isCurrent ?? true;
  @override
  void again() { if (here && (on || status?['on'] != true)) start(); }

  Future<void> load() async {
    final l = await Phone.rows('nfc.recs'), run = l.where((r) => r['ended'] == 0).firstOrNull, now = run == null ? null : await Phone.row('nfc.rec', {'id': run['id']});
    if (mounted) setState(() { recs = l; rec = now; });
  }

  /// Only listens. The phone sends nothing that changes a tag.
  Future<void> start() async {
    try {
      final s = await Phone.row('nfc.status');
      if (!mounted) return;
      setState(() => status = s);
      look?.cancel();
      // NFC can be switched on from the quick settings, which tells us nothing.
      if (s?['has'] == true && s?['on'] != true) { on = false; look = Timer(const Duration(seconds: 2), () { if (mounted && here) start(); }); return; }
      if (s?['has'] != true) return;
      await Phone.ask('nfc.read');
      if (mounted) setState(() { on = true; found = false; });
    } on PlatformException catch (e) { if (mounted) setState(() { on = false; why = e.message; }); }
  }
  Future<void> stop() async { setState(() { on = false; found = false; }); await Phone.ask('nfc.stop'); }

  /// Goes to another page. A tag held to the phone there isn't for this one.
  Future<void> away(Future<void> Function() to) async { final was = on; await stop(); await to(); if (mounted && was) await start(); }

  Future<void> record() async {
    final n = DateTime.now().millisecondsSinceEpoch;
    if (await _try(context, () => Phone.ask<int>('nfc.record', {'name': 'Recording, ${day(n, now: n - 3 * 86400000)}, ${hm(n)}'})) == null) return;
    await load(); await start();
  }
  Future<void> end() async { final id = rec?['id'] as int?; await Phone.ask('nfc.end'); await load(); await start(); if (mounted && id != null) await away(() => context.go(TagRecordPage(id))); }

  @override
  void heard(Rec m) {
    if (!here) return;
    setState(() {
      found = m['step'] == 'found';
      why = switch (m['step']) { 'lost' => 'The tag moved away too soon. Hold it still for a second.', 'failed' => m['why'] as String?, _ => null };
      // A recording gives its own signal, from the phone side.
      if (m['step'] == 'read') { got = m; if (m['item'] == null) { HapticFeedback.mediumImpact(); tab = 0; } }
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = status, ready = s?['on'] == true;
    return Page(
      title: 'NFC',
      actions: [Tap(LucideIcons.library, 'Tag library', () => away(() => context.go(const TagsPage()))), Tap(LucideIcons.history, 'Reads and writes', () => away(() => context.go(const TagHistoryPage())))],
      tabs: Tabs([('Read', null), ('Record', rec == null ? null : (rec!['items'] as List).length), ('Make', null)], tab, (i) { setState(() => tab = i); if (i == 1 && rec != null && !on) start(); }),
      bottom: tab == 2 || !ready ? null : tab == 1
          ? [rec == null ? Btn('Start recording', record, icon: LucideIcons.circleDot, wide: true) : Btn('Stop recording', end, icon: LucideIcons.square, kind: Kind.stop, wide: true)]
          : [on ? Btn('Stop reading', stop, icon: LucideIcons.square, kind: Kind.outline, wide: true) : Btn('Read', start, icon: LucideIcons.play, wide: true)],
      children: [
        if (tab == 2) ...make()
        else if (s == null && why == null) const SizedBox(height: 200)
        else if (s != null && s['has'] != true) const Empty(LucideIcons.nfc, 'This phone has no NFC', 'Reading and writing need it. Your tag library still works, and so does making tags on it.')
        else if (s != null && !ready) Empty(LucideIcons.nfc, 'NFC is off', 'Turn it on in Android’s settings. This page notices by itself.', action: 'Open settings', onAction: () => Phone.ask('settings', 'android.settings.NFC_SETTINGS'))
        else ...[
          if (why != null) Note(why!, state: 'wait', icon: LucideIcons.triangleAlert),
          if (found) Padding(padding: const EdgeInsets.only(top: 6), child: LinearProgressIndicator(minHeight: 3, color: context.t.ink, backgroundColor: context.t.p3)),
          ...tab == 0 ? read() : recording(),
        ],
        if (tab == 1 && !ready) ...kept(),
      ],
    );
  }

  Widget hold(String title, String sub) => Padding(padding: const EdgeInsets.fromLTRB(24, 0, 24, 16), child: Column(children: [
    ExcludeSemantics(child: SizedBox(height: 210, width: double.infinity, child: CustomPaint(painter: _Held(context.t, on)))),
    Semantics(liveRegion: true, child: Column(children: [
      Text(title, textAlign: TextAlign.center, style: sans(21, w: 600, c: context.t.ink)), const SizedBox(height: 6),
      Text(sub, textAlign: TextAlign.center, style: sans(14.5, c: context.t.dim)),
    ])),
  ]));

  List<Widget> read() {
    final t = context.t, got = this.got;
    return [
      if (got == null) ...[
        hold(found ? 'Reading. Keep it still' : on ? 'Hold a tag or card to the back of the phone' : 'Reading is off', on ? 'Reading is on. Keep it still for a second.' : 'Press Read, then hold a tag or card to the back of the phone.'),
        Line(icon: LucideIcons.circleDot, title: 'Record tags and cards', sub: 'Keeps every one you hold here, until you stop', onTap: () => setState(() => tab = 1)),
        Line(icon: LucideIcons.library, title: 'Tag library', sub: 'Tags you saved or made', onTap: () => away(() => context.go(const TagsPage()))),
        Line(title: 'Read tags while Backchatter is closed', lines: 2, sub: closed ? 'On. Other apps may no longer get tags, or Android asks which app you want' : 'Off. Tags go to your other apps, as usual', icon: LucideIcons.doorClosed,
          end: Toggle(closed, (v) async { final now = await _try(context, () => Phone.ask<bool>('nfc.closed', {'on': v})); if (mounted && now != null) setState(() => closed = now); }, name: 'Read tags while Backchatter is closed')),
        const Note('NFC hasn’t been tried with a real phone and tag yet. Check a tag that matters with a second phone.'),
      ] else ...[
        ...tagRead(context, Rec.from(got['data'] as Map), got['run'] as int, got['at'] as int, key: ValueKey(got['run']), go: away),
        Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 8), child: Text(on ? 'Hold another tag or card to the phone to read it.' : 'Press Read for another one.', style: sans(13.5, c: t.dim))),
      ],
    ];
  }

  List<Widget> recording() {
    final t = context.t, r = rec;
    if (r == null) {
      return [
        Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 4), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Record tags and cards', style: sans(21, w: 600, c: t.ink)), const SizedBox(height: 4),
          Text('Press Start, then hold tags, key cards and travel cards to the back of the phone. Each one gets a row with its time, chip, ID, size and everything it shows without a key.', style: sans(14.5, c: t.ink)),
        ])),
        const Note('Of bank cards only the kind and brand are kept, of passports only the kind. Backchatter doesn’t read their numbers or names.', icon: LucideIcons.shieldCheck),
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
      if (l.isEmpty) hold(found ? 'Reading. Keep it still' : 'Hold a tag or card to the back of the phone', 'You hear a short sound when it’s kept.'),
      for (final i in l) RecordedLine(i, key: ValueKey(i['id']), () => away(() => context.go(RecordedPage(i['id'] as int)))),
      const Note('Stay on this page. Android stops handing over tags when you leave it, and the recording goes on when you’re back.'),
    ];
  }

  List<Widget> kept() => [
    for (final (i, r) in (recs ?? const <Rec>[]).where((r) => r['ended'] != 0).indexed) ...[
      if (i == 0) const Head('Recordings', note: 'Kept for 3 months'),
      Line(icon: switch (r['name']) { 'USB reader' => LucideIcons.keyboard, 'Readers that asked this phone' => LucideIcons.smartphoneNfc, _ => LucideIcons.nfc }, title: r['name'] as String, sub: '${when(r['start'] as int)}, ${many(r['items'] as int, 'item')}', onTap: () => away(() => context.go(TagRecordPage(r['id'] as int)))),
    ],
  ];

  List<Widget> make() => [
    const Head('What should the tag do?', top: 12),
    for (final e in tagKinds.entries) Line(icon: e.value.$1, title: e.value.$2, sub: _does[e.key], onTap: () => away(() => context.go(MakeTagPage(kind: e.key)))),
    const Head('Without a real tag'),
    Line(icon: LucideIcons.smartphoneNfc, title: 'Show a tag from this phone', sub: 'Another phone reads it, and you see what it asked for', lines: 2, onTap: () => away(() => context.go(const TagsPage(show: true)))),
    Line(icon: LucideIcons.library, title: 'Tag library', sub: 'Tags you saved or made', onTap: () => away(() => context.go(const TagsPage()))),
  ];
}

const _does = {'link': 'Opens a page', 'text': 'Shows a note', 'wifi': 'Joins your network', 'card': 'Offers your details', 'tel': 'Starts a call', 'mail': 'Starts an e-mail', 'app': 'Starts one app'};

/// A phone just above a tag, which is how to hold them.
class _Held extends CustomPainter {
  _Held(this.t, this.on);
  final Tones t;
  final bool on;
  @override
  bool shouldRepaint(_Held o) => o.t != t || o.on != on;

  @override
  void paint(Canvas c, Size z) {
    final k = min(z.width / 190, z.height / 128), mid = Offset(z.width / 2, z.height / 2 + 26 * k);
    Offset at(double x, double y, double h) => mid + Offset((x - y) * .866, (x + y) * .5 - h) * k;
    Path shape(double w, double d, double r, double h) {
      final p = Path();
      for (final (i, (x, y)) in [(w / 2 - r, d / 2 - r), (r - w / 2, d / 2 - r), (r - w / 2, r - d / 2), (w / 2 - r, r - d / 2)].indexed) {
        for (var s = 0; s <= 8; s++) { final a = (i + s / 8) * pi / 2, o = at(x + cos(a) * r, y + sin(a) * r, h); i == 0 && s == 0 ? p.moveTo(o.dx, o.dy) : p.lineTo(o.dx, o.dy); }
      }
      return p..close();
    }
    Paint line(Color x, double w) => Paint()..color = x..style = PaintingStyle.stroke..strokeWidth = w..strokeJoin = StrokeJoin.round;
    void slab(double w, double d, double r, double h, double thick) {
      for (var i = 0.0; i <= thick; i += .5) { c.drawPath(shape(w, d, r, h + i), line(i == 0 ? t.ink : t.p3, i == 0 ? 2.6 : 1.4)); c.drawPath(shape(w, d, r, h + i), Paint()..color = i == 0 ? t.ink : t.p3); }
      c.drawPath(shape(w, d, r, h + thick), Paint()..color = t.bg);
      c.drawPath(shape(w, d, r, h + thick), line(t.ink, 1.5));
    }
    slab(54, 54, 8, 0, 1.5);
    for (var i = 0; i < 4; i++) { c.drawPath(shape(44 - i * 5, 44 - i * 5, 5, 1.5), line(t.dim, 1)); }
    c.drawPath(shape(8, 8, 1, 1.5), Paint()..color = t.ink);
    for (var i = 1; i < 6; i++) { c.drawPath(shape(36.0 + i * 2, 30.0 + i * 2, 10, 2 + i * 6.5), line(on ? t.read.withValues(alpha: .9 - i * .12) : t.p3, 1.2)); }
    slab(98, 46, 8, 42, 4);
    c.drawPath(shape(91, 39, 5, 46), line(t.p3, 1.2));
  }
}

/// Everything that was read from a tag, for the page that reads and for its history.
/// [item] is its row in a recording, if it comes from there.
List<Widget> tagRead(BuildContext context, Rec d, int? run, int at, {Key? key, int? item, required Future<void> Function(Future<void> Function()) go}) {
  final t = context.t, pairs = [for (final k in ['says', 'facts']) for (final p in d[k] as List? ?? const []) ('${(p as List)[0]}', '${p[1]}')], apps = recs(d['apps']), signs = recs(d['signs']), wrote = d['wrote'] == true, records = recs(d['records']), steps = recs(d['steps']), used = d['used'] as int? ?? 0, about = d['about'] as String?;
  return [
    Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 6), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(wrote ? 'Written' : '${d['kind']}', style: sans(21, w: 600, c: t.ink)),
      Text([d['chip'], when(at)].nonNulls.join(', '), style: sans(13, c: t.dim)),
      if (about != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(about, style: sans(14.5, c: t.ink))),
    ])),
    for (final s in signs) Note('${s['text']}.', state: s['state'] as String, icon: LucideIcons.triangleAlert),
    if (d['changed'] == true) const Note('What it holds changed during this recording. This is the last reading.', state: 'wait', icon: LucideIcons.triangleAlert),
    if (d['random'] == true) const Note('It makes up a new ID for every reading, so this one won’t come back.'),
    if (d['blank'] == true && !wrote) Padding(padding: const EdgeInsets.fromLTRB(16, 6, 16, 6), child: Text('This tag is empty. You can write to it.', style: sans(14.5, c: t.ink))),
    for (final (i, r) in records.indexed) RecordView(r, key: ValueKey((key, i))),
    if (d['map'] is String && (d['map'] as String).isNotEmpty) HexMap(d['map'] as String, d['mark'] as String, key: ValueKey((key, 'map')), secret: _secret(records)),
    if (d['private'] != true) ...[
      if (apps.isNotEmpty) Head('Applications it lists', note: '${apps.length}'),
      for (final a in apps) Line(icon: LucideIcons.box, title: a['name'] as String? ?? 'Unnamed', sub: a['id'] as String),
      Head(d['kind'] == 'Tag' || wrote ? 'The tag itself' : 'The card itself'),
      Facts([
        ('Name', d['name'] as String?), ('Type', d['type'] as String?), ('Chip', d['chip'] as String?), ('Room', d['size'] == null ? null : '${d['size']} bytes'), ('Used', d['size'] == null && !wrote ? null : '$used bytes'),
        ('Can be changed', d['locked'] == null ? null : d['locked'] == true ? 'No, it’s locked' : 'Yes'), ('ID', d['uid'] as String?), ('ATQA', d['atqa'] as String?), ('SAK', d['sak'] as String?), ('Historical bytes', d['hist'] as String?), ('Held for', d['dwell'] == null ? null : '${d['dwell']} ms'), ...pairs, ('Radio', (d['techs'] as List?)?.join(', ')),
      ]),
      if (steps.isNotEmpty) ...[
        Head('What it sent', note: '${steps.length}'),
        for (final s in steps) Line(
          icon: s['ok'] == true ? LucideIcons.check : LucideIcons.triangleAlert, title: '${s['name']}', lines: 3, data: true,
          subColor: s['ok'] == true ? null : t.stop,
          sub: [if (s['sent'] != null) 'sent ${s['sent']}', if (s['got'] != null) 'got ${s['got']}', '${s['ms']} ms'].join('   '),
        ),
      ],
    ],
    if (d['save'] == true || used > 0) Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 0), child: Wrap(spacing: 8, runSpacing: 8, children: [
      if (d['save'] == true) Btn('Save to library', () => go(() async {
        final name = await askText(context, 'Name this tag', 'Where it is, or what it does', 'Save');
        if (name == null || !context.mounted) return;
        final id = await _try(context, () => Phone.ask<String>('nfc.keep', {'run': run, 'item': item, 'name': name}));
        if (id != null && context.mounted) await context.go(TagPage(id));
      }), icon: LucideIcons.library),
      if (used > 0 && run != null) Btn('Copy to another tag', () => go(() => writeTag(context, run: run, copy: true)), icon: LucideIcons.copy, kind: Kind.outline),
    ])),
  ];
}

bool _secret(List<Rec> l) => l.any((r) => r['kind'] == 'wifi' && '${(r['v'] as Map)['p'] ?? ''}'.isNotEmpty);

/// One record: what kind it is and its fields. A Wi-Fi password waits for a tap.
class RecordView extends StatefulWidget {
  const RecordView(this.r, {super.key});
  final Rec r;
  @override
  State<RecordView> createState() => _RecordViewState();
}

class _RecordViewState extends State<RecordView> {
  bool shown = false;
  @override
  Widget build(BuildContext context) {
    final t = context.t, r = widget.r, k = tagKinds[r['kind']], v = Rec.from(r['v'] as Map? ?? const {});
    final hides = r['kind'] == 'wifi' && '${v['p'] ?? ''}'.isNotEmpty && !shown;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Head(k?.$2 ?? 'Something else', top: 14, link: hides ? 'Show password' : null, onLink: () => setState(() => shown = true)),
      if (k == null) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 6), child: Text('${r['say']}', style: mono(13.5, c: t.ink)))
      else Facts([if (r['title'] != null) ('Says', r['title'] as String), for (final (id, label, _) in k.$3) (label, hides && id == 'p' ? '••••••••' : '${v[id] ?? ''}')]),
      if (r['kind'] == 'link') Padding(padding: const EdgeInsets.fromLTRB(16, 2, 16, 0), child: Text('Backchatter never opens a link by itself. Hold it to copy.', style: sans(12.5, c: t.dim))),
    ]);
  }
}

/// A tag's bytes. Filled ones hold contents; a tap names one.
class HexMap extends StatefulWidget {
  const HexMap(this.map, this.mark, {super.key, this.secret = false, this.title = 'Bytes', this.most = 12});
  final String map, mark, title;
  final bool secret;
  /// Rows before the rest waits behind a button.
  final int most;
  @override
  State<HexMap> createState() => _HexMapState();
}

const _marks = {'2': 'Contents', '1': 'What kind it is', '0': 'Length and end', '3': 'The tag’s own', '4': 'Unused', 'x': 'Not readable'};

class _HexMapState extends State<HexMap> {
  int? on;
  bool all = false;
  late bool hidden = widget.secret;
  @override
  Widget build(BuildContext context) {
    final t = context.t, n = min(widget.map.length ~/ 2, widget.mark.length);
    final head = Head(widget.title, note: '$n');
    if (hidden) return Column(children: [head, Line(icon: LucideIcons.eyeOff, title: 'Hidden, they contain the password', lines: 2, rule: false, end: Text('Show', style: sans(13.5, w: 500, c: t.read)), onTap: () => setState(() => hidden = false))]);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      head,
      LayoutBuilder(builder: (context, z) {
        final big = MediaQuery.textScalerOf(context).scale(12), w = z.maxWidth - 32, label = big * 2.4;
        final cols = [16, 12, 8, 4].firstWhere((c) => (w - label) / c >= big * 1.55, orElse: () => 4), cell = (w - label) / cols, row = big * 1.85;
        final rows = (n / cols).ceil(), seen = all ? rows : min(rows, widget.most), at = on;
        int? hit(Offset p) { final x = ((p.dx - label) / cell).floor(), i = (p.dy / row).floor() * cols + x; return x >= 0 && x < cols && i < n ? i : null; }
        final v = at == null ? 0 : int.parse(widget.map.substring(at * 2, at * 2 + 2), radix: 16);
        return Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Semantics(
            label: '$n bytes. ${[for (final e in _marks.entries) if (widget.mark.contains(e.key)) '${e.value}: ${e.key.allMatches(widget.mark).length}'].join(', ')}',
            child: GestureDetector(onTapUp: (d) => setState(() => on = hit(d.localPosition)), child: RepaintBoundary(child: CustomPaint(size: Size(w, seen * row), painter: _Bytes(widget.map, widget.mark, n, cols, label, cell, row, big, at, t)))),
          ),
          const SizedBox(height: 8),
          if (at != null) Text('Byte $at: ${widget.mark[at] == 'x' ? 'not readable' : '0x${widget.map.substring(at * 2, at * 2 + 2)}${v > 32 && v < 127 ? ' “${String.fromCharCode(v)}”' : ''}, ${_marks[widget.mark[at]]?.toLowerCase()}'}', style: sans(13, c: t.ink))
          else Wrap(spacing: 14, runSpacing: 4, children: [for (final e in _marks.entries) if (widget.mark.contains(e.key)) Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 12, height: 12, decoration: BoxDecoration(color: _fill(e.key, t), borderRadius: BorderRadius.circular(2), border: const {'3', '4', 'x'}.contains(e.key) ? Border.all(color: e.key == 'x' ? t.faint : t.p3) : null), child: e.key == 'x' ? Icon(LucideIcons.x, size: 9, color: t.faint) : null),
            const SizedBox(width: 6), Flexible(child: Text(e.value, style: sans(12.5, c: t.dim))),
          ])]),
          if (rows > widget.most) Padding(padding: const EdgeInsets.only(top: 10), child: Btn(all ? 'Show less' : 'Show all $n bytes', () => setState(() => all = !all), kind: Kind.outline)),
        ]));
      }),
    ]);
  }
}

Color? _fill(String mark, Tones t) => switch (mark) { '2' => t.ink, '1' => t.p3, '0' => t.p2, '3' => t.p1, _ => null };

class _Bytes extends CustomPainter {
  _Bytes(this.map, this.mark, this.n, this.cols, this.label, this.cell, this.row, this.big, this.on, this.t);
  final String map, mark;
  final int n, cols;
  final double label, cell, row, big;
  final int? on;
  final Tones t;
  @override
  bool shouldRepaint(_Bytes o) => o.map != map || o.mark != mark || o.cols != cols || o.cell != cell || o.row != row || o.on != on || o.t != t;

  @override
  void paint(Canvas c, Size z) {
    final made = <(String, Color), TextPainter>{};
    void put(String s, Color k, Offset mid) { final p = made[(s, k)] ??= TextPainter(text: TextSpan(text: s, style: mono(big, c: k)), textDirection: TextDirection.ltr)..layout(); p.paint(c, mid - Offset(p.width / 2, p.height / 2)); }
    final edge = Paint()..color = t.line..style = PaintingStyle.stroke;
    for (var i = 0; i < n; i++) {
      final y = i ~/ cols * row;
      if (y >= z.height) break;
      if (i % cols == 0) put(i.toRadixString(16).padLeft(2, '0'), t.faint, Offset(label * .4, y + row / 2));
      final m = mark[i], f = i == on ? t.read : _fill(m, t), b = RRect.fromRectAndRadius(Rect.fromLTWH(label + i % cols * cell + 1, y + 1, cell - 2, row - 2), const Radius.circular(3));
      if (f != null) c.drawRRect(b, Paint()..color = f);
      if (i != on && const {'3', '4', 'x'}.contains(m)) c.drawRRect(b, edge);
      put(m == 'x' ? '×' : map.substring(i * 2, i * 2 + 2), i == on || m == '2' ? t.bg : m == '4' || m == 'x' ? t.faint : t.ink, b.center);
    }
  }
}

class TagHistoryPage extends StatelessWidget {
  const TagHistoryPage({super.key});
  @override
  Widget build(BuildContext context) => FutureBuilder(future: Phone.rows('nfc.history'), builder: (context, s) {
    String? d;
    return Page(title: 'Reads and writes', children: [
      for (final r in s.data ?? const <Rec>[]) ...[
        if (day(r['at'] as int) != d) Head(d = day(r['at'] as int), top: 14),
        Line(lead: Text(hm(r['at'] as int), softWrap: false, overflow: TextOverflow.visible, style: mono(11.5, c: context.t.dim)), title: r['result'] as String, subColor: context.t.state(r['state'] as String), onTap: () => context.go(TagRunPage(r['id'] as int)),
          sub: switch (r['state']) { 'stop' => 'Something odd', 'wait' => 'Look closer', 'ok' => 'Written', _ => 'Read' }),
      ],
      if (s.data?.isEmpty ?? false) const Empty(LucideIcons.history, 'Nothing yet', 'Every tag you read or write is listed here for 3 months.'),
    ]);
  });
}

class TagRunPage extends StatelessWidget {
  const TagRunPage(this.id, {super.key});
  final int id;
  @override
  Widget build(BuildContext context) => FutureBuilder(future: Phone.row('nfc.ran', id), builder: (context, s) {
    final r = s.data;
    return Page(title: 'NFC', actions: const [LabTime()], children: r == null ? const [] : tagRead(context, Rec.from(jsonDecode(r['data'] as String) as Map), id, r['at'] as int, go: (to) => to()));
  });
}

// ---------- library ----------

class TagsPage extends StatefulWidget {
  const TagsPage({super.key, this.show = false});
  /// Picks a tag to show from the phone.
  final bool show;
  @override
  State<TagsPage> createState() => _TagsPageState();
}

class _TagsPageState extends State<TagsPage> {
  List<Rec>? l;
  int tab = 0;
  String find = '';
  @override
  void initState() { super.initState(); load(); Phone.it.about('tags').addListener(load); }
  @override
  void dispose() { Phone.it.about('tags').removeListener(load); super.dispose(); }
  Future<void> load() async { final v = await Phone.rows('nfc.list'); if (mounted) setState(() => l = v); }

  @override
  Widget build(BuildContext context) {
    final every = [for (final r in l ?? const <Rec>[]) if (!widget.show || r['size'] != 0) r], read = every.where((r) => r['uid'] != null).length;
    final shown = every.where((r) => (tab == 0 || (tab == 1) == (r['uid'] != null)) && '${r['name']} ${r['say']} ${r['uid'] ?? ''}'.toLowerCase().contains(find)).toList();
    return Page(
      title: widget.show ? 'Show which tag?' : 'Tag library', tabs: widget.show ? null : Tabs([('All', every.length), ('Read', read), ('Made', every.length - read)], tab, (i) => setState(() => tab = i)),
      bottom: [
        if (!widget.show) Btn('Read a tag', () => Navigator.pop(context), icon: LucideIcons.nfc, kind: Kind.outline, wide: true),
        Btn('Make a tag', () => context.go(const MakeTagPage()), icon: LucideIcons.plus, wide: true),
      ],
      children: [
        if (every.isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(12, 10, 12, 4), child: Field(hint: 'Name, contents or ID', icon: LucideIcons.search, onChanged: (v) => setState(() => find = v.trim().toLowerCase()))),
        for (final r in shown) Line(
          icon: _icon(r['kind'], r['size'] as int), title: r['name'] as String, sub: r['size'] == 0 ? 'Protected, contents not readable' : r['say'] as String,
          end: Text(r['uid'] != null ? day(r['made'] as int) : r['written'] == 0 ? 'Not written' : 'Written ${r['written']}×', style: sans(12.5, c: context.t.dim)),
          onTap: () => context.go(widget.show ? ShowTagPage(r) : TagPage(r['id'] as String)),
        ),
        if (l != null && shown.isEmpty) every.isEmpty
            ? const Empty(LucideIcons.library, 'No tags yet', 'Tags you save after reading and tags you make are kept here. Make one, and write it when you have an empty tag.')
            : const Empty(LucideIcons.searchX, 'No tag found', 'Try part of its name or of what it says.'),
      ],
    );
  }
}

class TagPage extends StatefulWidget {
  const TagPage(this.id, {super.key, this.write = false});
  final String id;
  final bool write;
  @override
  State<TagPage> createState() => _TagPageState();
}

class _TagPageState extends State<TagPage> {
  Rec? r;
  bool gone = false;
  @override
  void initState() {
    super.initState();
    Phone.it.about('tags').addListener(load);
    load().then((_) { if (mounted && widget.write && r != null) write(); });
  }
  @override
  void dispose() { Phone.it.about('tags').removeListener(load); super.dispose(); }
  Future<void> load() async {
    try { final v = await Phone.row('nfc.tag', {'id': widget.id}); if (mounted) setState(() => r = v); } on PlatformException { if (mounted) setState(() => gone = true); }
  }
  Future<void> write() => writeTag(context, id: widget.id, lock: r!['lock'] == 1, copy: r!['uid'] != null);

  Future<void> delete() async {
    final bar = ScaffoldMessenger.of(context), nav = Navigator.of(context);
    Phone.it.about('tags').removeListener(load);
    final was = await _try(context, () => Phone.row('nfc.delete', {'id': widget.id}));
    if (was == null) return;
    nav.pop();
    bar..hideCurrentSnackBar()..showSnackBar(SnackBar(content: Text('${was['name']} is deleted from this phone'), persist: false, action: SnackBarAction(label: 'Undo', onPressed: () => Phone.ask('nfc.back', was))));
  }

  @override
  Widget build(BuildContext context) {
    final r = this.r;
    if (r == null) return Page(title: 'Tag', children: [if (gone) const Empty(LucideIcons.nfc, 'This tag is gone', 'It isn’t in the library any more.')]);
    final records = recs(r['records']), size = r['size'] as int, mine = r['uid'] == null, log = recs(r['log']), bytes = (r['map'] as String).length ~/ 2;
    final edits = records.length == 1 && tagKinds.containsKey(r['kind']);
    return Page(
      title: r['name'] as String,
      actions: [const LabTime(), Tap(LucideIcons.textCursorInput, 'Rename', () async {
        final n = await askText(context, 'Rename', 'Name', 'Save', start: r['name'] as String);
        if (n != null && context.mounted) await _try(context, () => Phone.ask('nfc.rename', {'id': widget.id, 'name': n}));
      }), Tap(LucideIcons.trash2, 'Delete', delete)],
      bottom: size == 0 ? null : [
        if (edits) Btn(mine ? 'Edit' : 'Edit a copy', () => context.go(MakeTagPage(tag: r)), icon: mine ? LucideIcons.pencil : LucideIcons.copy, kind: Kind.outline, wide: true),
        Btn('Write', write, icon: LucideIcons.nfc, wide: true),
      ],
      children: [
        if (size == 0) Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 4), child: Text('This tag has nothing in it that could be read. Backchatter keeps its name, its ID and when you read it, and can’t copy it.', style: sans(14.5, c: context.t.ink))),
        for (final s in recs(r['signs'])) Note('${s['text']}.', state: s['state'] as String, icon: LucideIcons.triangleAlert),
        for (final x in records) RecordView(x),
        if (size > 0) ...[
          HexMap(r['map'] as String, r['mark'] as String, secret: _secret(records)),
          const SizedBox(height: 14),
          Line(icon: LucideIcons.smartphoneNfc, title: 'Show it from this phone', sub: 'Another phone reads it, without a real tag', onTap: () => context.go(ShowTagPage(r))),
        ],
        Head(mine ? 'Use' : 'The tag itself', top: 18),
        Facts([('ID', r['uid'] as String?), (mine ? 'Made' : 'Read', when(r['made'] as int)), if (r['changed'] != r['made']) ('Changed', when(r['changed'] as int)), if (size > 0) ('Fits on', _fits(bytes).isEmpty ? 'None of the common tags' : _fits(bytes).join(', ')), if (size > 0) ('Written to', r['written'] == 0 ? 'No tag yet' : many(r['written'] as int, 'tag'))]),
        if (log.isNotEmpty) const Head('Written'),
        for (final w in log) () {
          final d = jsonDecode(w['data'] as String) as Map;
          return Line(icon: d['locked'] == true ? LucideIcons.lock : LucideIcons.check, title: when(w['at'] as int), sub: 'To ${d['uid'] ?? 'a tag'}${d['locked'] == true ? ', then locked' : ''}');
        }(),
      ],
    );
  }
}

/// The common tags, and how many bytes each holds with the length and end marks.
const _chips = {'NTAG213': 144, 'NTAG215': 496, 'NTAG216': 872};
List<String> _fits(int n) => [for (final e in _chips.entries) if (n <= e.value) e.key];

// ---------- making ----------

class MakeTagPage extends StatefulWidget {
  const MakeTagPage({super.key, this.tag, this.kind = 'link'});
  final String kind;
  /// Changes one the owner made, or starts from one that was read.
  final Rec? tag;
  @override
  State<MakeTagPage> createState() => _MakeTagPageState();
}

class _MakeTagPageState extends State<MakeTagPage> {
  late final Rec? from = widget.tag;
  late final bool mine = from != null && from!['uid'] == null;
  late String kind = from?['kind'] as String? ?? widget.kind;
  late final name = TextEditingController(text: from == null ? '' : mine ? from!['name'] as String : '${from!['name']}, copy');
  final text = <String, TextEditingController>{};
  Rec made = const {};
  int turn = 0;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    if (from != null) { final v = Rec.from(recs(from!['records']).first['v'] as Map); for (final (id, _, _) in tagKinds[kind]!.$3) { field(id).text = '${v[id] ?? ''}'; } }
    live();
  }
  @override
  void dispose() { name.dispose(); for (final c in text.values) { c.dispose(); } super.dispose(); }

  /// Each kind keeps what was typed while the owner looks at another.
  TextEditingController field(String id) => text['$kind $id'] ??= TextEditingController();
  Map<String, String> get values => {for (final (id, _, _) in tagKinds[kind]!.$3) id: field(id).text};
  Future<void> live() async { final n = ++turn, m = await Phone.row('nfc.make', {'kind': kind, 'v': values}); if (mounted && n == turn) setState(() => made = m ?? const {}); }

  Future<void> save(bool write) async {
    setState(() => busy = true);
    final k = tagKinds[kind]!;
    final id = await _try(context, () => Phone.ask<String>('nfc.save', {'id': mine ? from!['id'] : null, 'name': name.text.trim().isEmpty ? k.$2 : name.text, 'kind': kind, 'v': values}));
    if (!mounted) return;
    setState(() => busy = false);
    if (id == null) return;
    context.say('Saved to your library');
    if (mine && !write) { Navigator.pop(context); return; }
    if (mine) Navigator.pop(context);
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => TagPage(id, write: write)));
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t, k = tagKinds[kind]!, map = made['map'] as String?, n = (map?.length ?? 0) ~/ 2;
    return Page(
      title: from == null ? 'Make a tag' : mine ? 'Edit tag' : 'Edit a copy', actions: const [LabTime()],
      bottom: [Btn('Save', map == null || busy ? null : () => save(false), kind: Kind.outline, wide: true), Btn('Save and write', map == null || busy ? null : () => save(true), wide: true)],
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: LayoutBuilder(builder: (context, z) {
          final cols = z.maxWidth / MediaQuery.textScalerOf(context).scale(1) < 250 ? 2 : z.maxWidth < 330 ? 3 : 4, w = (z.maxWidth - (cols - 1) * 8) / cols;
          return Wrap(spacing: 8, runSpacing: 8, children: [for (final e in tagKinds.entries) SizedBox(width: w, child: Semantics(button: true, selected: e.key == kind, child: Material(
            color: e.key == kind ? t.ink : Colors.transparent, clipBehavior: Clip.antiAlias, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: e.key == kind ? BorderSide.none : BorderSide(color: t.p3)),
            child: InkWell(onTap: () { setState(() { kind = e.key; made = const {}; }); live(); }, child: Container(
              constraints: const BoxConstraints(minHeight: 72), padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [Icon(e.value.$1, size: 20, color: e.key == kind ? t.bg : t.ink), const SizedBox(height: 6), Text(e.value.$2, textAlign: TextAlign.center, style: sans(13, w: 500, h: 1.2, c: e.key == kind ? t.bg : t.ink))]),
            )),
          )))]);
        })),
        for (final (id, label, hint) in k.$3) _Labelled(label, Field(key: ValueKey('$kind $id'), controller: field(id), hint: hint, lines: kind == 'text' ? 6 : 1, data: kind != 'text' && id != 'n' && !(kind == 'mail' && id == 's'), onChanged: (_) => live())),
        if (kind == 'app') Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 0), child: Row(children: [Btn('Pick an app', () async { final l = await pickApps(context, one: true); if (l != null && mounted) { field('a').text = l.first; live(); } }, icon: LucideIcons.layoutGrid, kind: Kind.outline)])),
        _Labelled('Name in your library', Field(controller: name, hint: k.$2)),
        if (kind == 'wifi') const Note('Anyone who touches this tag can read the password. Use a guest network.', state: 'wait', icon: LucideIcons.triangleAlert),
        if (from != null && from!['whole'] != true && kind == from!['kind']) const Note('The original holds more than these fields. Only what you see here is saved.', state: 'wait', icon: LucideIcons.triangleAlert),
        if (from != null && !mine) const Note('This copies what the tag says. A tag’s ID is fixed by its maker, so a door that checks the ID won’t accept a copy.'),
        if (map == null) Padding(padding: const EdgeInsets.fromLTRB(16, 18, 16, 0), child: Text('${made['why'] ?? ''}', style: sans(13.5, c: t.dim)))
        else ...[
          HexMap(map, made['mark'] as String, title: 'What goes on the tag', most: 8),
          const Head('Fits on', top: 16),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Wrap(spacing: 22, runSpacing: 8, children: [for (final e in _chips.entries) Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(padding: const EdgeInsets.only(top: 2, right: 6), child: Icon(n <= e.value ? LucideIcons.check : LucideIcons.x, size: 16, color: n <= e.value ? t.ok : t.stop, semanticLabel: n <= e.value ? 'Fits' : 'Too long')),
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(e.key, style: sans(14, c: n <= e.value ? t.ink : t.dim)), Text('${e.value} bytes', style: sans(12.5, c: t.dim))]),
          ])])),
        ],
      ],
    );
  }
}

class _Labelled extends StatelessWidget {
  const _Labelled(this.label, this.child);
  final String label;
  final Widget child;
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 0), child: Semantics(label: label, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [ExcludeSemantics(child: Text(label, style: sans(13, c: context.t.dim))), const SizedBox(height: 5), child])));
}

// ---------- writing ----------

/// Writes a tag from the library ([id]) or one that was read ([run]) to the next tag held to the phone.
Future<void> writeTag(BuildContext context, {String? id, int? run, bool lock = false, bool copy = false}) async {
  final s = await _try(context, () => Phone.row('nfc.status'));
  if (s == null || !context.mounted) return;
  if (s['has'] != true) { context.say('This phone has no NFC'); return; }
  if (s['on'] != true) {
    ScaffoldMessenger.of(context)..hideCurrentSnackBar()..showSnackBar(SnackBar(content: const Text('NFC is off'), persist: false, action: SnackBarAction(label: 'Settings', onPressed: () => Phone.ask('settings', 'android.settings.NFC_SETTINGS'))));
    return;
  }
  if (!await _mine(context, 'Is this tag yours?', 'Only write to a blank tag or a card that is yours, or that you may test. Writing changes what it holds. Bank cards can’t be written.') || !context.mounted) return;
  if (!await _lab(context) || !context.mounted) return;
  await sheet(context, 'Write to a tag', (_) => [_Writer(id, run, lock, copy)]);
  await Phone.ask('nfc.stop');
}

class _Writer extends StatefulWidget {
  const _Writer(this.id, this.run, this.lock, this.copy);
  final String? id;
  final int? run;
  final bool lock, copy;
  @override
  State<_Writer> createState() => _WriterState();
}

class _WriterState extends State<_Writer> with WidgetsBindingObserver, _Hears {
  late bool lock = widget.lock;
  /// ask: a lock waits for the owner's yes. Otherwise the phone's own word for where it is.
  String step = 'ask';
  Rec m = const {};

  @override
  void initState() { super.initState(); if (!lock) start(); }
  Future<void> start() async {
    step = 'wait'; m = const {};
    if (context.mounted) WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) setState(() {}); });
    try { await Phone.ask('nfc.write', {'id': widget.id, 'run': widget.run, 'lock': lock}); } on PlatformException catch (e) { if (mounted) setState(() { step = 'failed'; m = {'why': e.message}; }); }
  }
  @override
  void again() { if (step != 'done' && step != 'ask') start(); }
  @override
  void heard(Rec m) { if (step == 'ask' || step == 'done') return; if (m['step'] == 'done') HapticFeedback.mediumImpact(); setState(() { this.m = m; step = m['step'] as String; }); }

  @override
  Widget build(BuildContext context) {
    final t = context.t, done = step == 'done', busy = const {'found', 'writing'}.contains(step);
    final (IconData icon, Color tone, String title, String text) = switch (step) {
      'ask' => (LucideIcons.lock, t.wait, 'This tag will be locked', 'Nobody can change it after that, you included.'),
      'found' || 'writing' => (LucideIcons.nfc, t.ink, 'Writing', 'Keep it still.'),
      'again' => (LucideIcons.nfc, t.ink, 'Lift the tag, then hold it there again', 'It was empty and is ready now. The second touch checks it.'),
      'full' => (LucideIcons.triangleAlert, t.wait, 'This tag isn’t empty', 'It holds ${m['say'] ?? 'something'}. Replace that, or hold another tag to the phone.'),
      'lost' => (LucideIcons.triangleAlert, t.wait, 'The tag moved away', m['begun'] == true ? 'It may hold only part of it. Hold the same tag there again until it’s done.' : 'Hold it there again, and keep it still.'),
      'failed' => (LucideIcons.circleAlert, t.stop, 'It didn’t work', '${m['why'] ?? 'No reason was given.'}'),
      'done' => (m['note'] == null ? LucideIcons.circleCheck : LucideIcons.triangleAlert, m['note'] == null ? t.ok : t.wait, m['locked'] == true ? 'Written, checked and locked' : 'Written and checked', '${m['note'] ?? '${m['size']} bytes, read back from the tag.'}'),
      _ => (LucideIcons.nfc, t.ink, 'Hold a tag to the back of the phone', 'It’s read back afterwards to check.'),
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Align(alignment: Alignment.centerLeft, child: Padding(padding: EdgeInsets.only(left: 6), child: LabTime())),
      Padding(padding: const EdgeInsets.fromLTRB(24, 6, 24, 14), child: Semantics(liveRegion: true, child: Column(children: [
        SizedBox(width: 40, height: 40, child: Stack(alignment: Alignment.center, children: [if (busy) CircularProgressIndicator(strokeWidth: 2, color: t.ink), Icon(icon, size: busy ? 20 : 32, color: tone)])),
        const SizedBox(height: 12),
        Text(title, textAlign: TextAlign.center, style: sans(16, w: 600, c: t.ink)), const SizedBox(height: 4),
        Text(text, textAlign: TextAlign.center, style: sans(14, c: t.dim)),
      ]))),
      if (!done) Line(icon: LucideIcons.lock, title: 'Lock the tag afterwards', lines: 2, sub: lock ? 'This can’t be undone' : 'Then nobody can change it again, you included', subColor: lock ? t.wait : null, rule: false,
        end: Toggle(lock, busy ? null : (v) async { setState(() { lock = v; if (v) step = 'ask'; }); v ? await Phone.ask('nfc.stop') : await start(); }, name: 'Lock the tag afterwards')),
      if (widget.copy && !done) const Note('This copies what the tag says. A tag’s ID is fixed by its maker, so a door that checks the ID won’t accept a copy.'),
      Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 4), child: Row(spacing: 8, children: [
        Btn(done ? 'Done' : 'Cancel', () => Navigator.pop(context), kind: done ? Kind.solid : Kind.outline, wide: true),
        if (step == 'ask') Btn('Write and lock', start, kind: Kind.stop, wide: true),
        if (step == 'full') Btn('Replace it', () => _try(context, () => Phone.ask('nfc.over')), wide: true),
      ])),
    ]);
  }
}

// ---------- the phone as a tag ----------

class ShowTagPage extends StatefulWidget {
  const ShowTagPage(this.tag, {super.key});
  final Rec tag;
  @override
  State<ShowTagPage> createState() => _ShowTagPageState();
}

class _ShowTagPageState extends State<ShowTagPage> with WidgetsBindingObserver, _Hears {
  Rec? status;
  bool on = false, busy = false;
  int until = 0, times = 0;
  Timer? end;
  @override
  void initState() { super.initState(); look(); }
  @override
  void dispose() { end?.cancel(); Phone.ask('nfc.hide').ignore(); super.dispose(); }
  Future<void> look() async { final s = await Phone.row('nfc.status'); if (mounted) setState(() => status = s); }
  @override
  void heard(Rec m) { if (m['step'] == 'taken') { HapticFeedback.mediumImpact(); setState(() => times++); } }
  /// Android ended it when the owner left.
  @override
  void again() { if (!busy) { setState(() => on = false); look(); } }

  Future<void> start() async {
    if (!await _mine(context, 'Is this yours to show?', 'Only stand in for a tag or card that is yours, or that you may test. Your bank cards aren’t part of this.') || !mounted) return;
    setState(() => busy = true);
    if (await _lab(context) && mounted) {
      final ok = await _try(context, () async { await Phone.ask('nfc.show', {'id': widget.tag['id']}); return true; });
      final left = await Phone.ask<int>('lab') ?? 0;
      if (mounted && ok == true) { on = true; times = 0; until = DateTime.now().millisecondsSinceEpoch + left; end?.cancel(); end = Timer(Duration(milliseconds: left), stop); }
    }
    if (mounted) setState(() => busy = false);
  }
  Future<void> stop() async { end?.cancel(); if (mounted) setState(() => on = false); await Phone.ask('nfc.hide'); }

  @override
  Widget build(BuildContext context) {
    final t = context.t, s = status, r = widget.tag, can = s?['emulate'] == true && s?['on'] == true;
    return Page(
      title: 'Show a tag', actions: const [LabTime()],
      bottom: !can ? null : [Btn(on ? 'Stop' : 'Start', on ? stop : start, icon: on ? LucideIcons.square : LucideIcons.play, kind: on ? Kind.stop : Kind.solid, wide: true, busy: busy)],
      children: [
        if (s != null && s['emulate'] != true) const Empty(LucideIcons.smartphoneNfc, 'This phone can’t do that', 'It has no way to stand in for a tag. Write it to a real one.')
        else if (s != null && s['on'] != true) Empty(LucideIcons.nfc, 'NFC is off', 'Turn it on in Android’s settings.', action: 'Open settings', onAction: () => Phone.ask('settings', 'android.settings.NFC_SETTINGS'))
        else ...[
          Padding(padding: const EdgeInsets.fromLTRB(24, 32, 24, 24), child: Semantics(liveRegion: true, child: Column(children: [
            Icon(LucideIcons.smartphoneNfc, size: 44, color: on ? t.ink : t.faint), const SizedBox(height: 16),
            Text(on ? 'Hold the two phones back to back' : 'Off', textAlign: TextAlign.center, style: sans(17, w: 600, c: t.ink)), const SizedBox(height: 4),
            on ? Ticking(builder: (_, now) => Text('Ends in ${clock(until - now)}', style: sans(14, c: t.dim))) : Text('Press Start, and another phone can read this tag from yours.', textAlign: TextAlign.center, style: sans(14, c: t.dim)),
            if (times > 0) Padding(padding: const EdgeInsets.only(top: 12), child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(LucideIcons.check, size: 16, color: t.ok), const SizedBox(width: 6), Flexible(child: Text(times == 1 ? 'Read once' : 'Read $times times', style: sans(14, w: 500, c: t.ok)))])),
          ]))),
          Line(icon: _icon(r['kind']), title: r['name'] as String, sub: r['say'] as String),
          const Note('Backchatter lists every reader that asks, with how much it read. Android passes on only the one name all readers ask a tag for (D2760000850101), so a payment or door reader that asks for something else isn’t seen.'),
          const Note('Only while this page is open. Anyone who holds a reader to your phone in that time can read it. Your bank cards aren’t part of this.'),
        ],
      ],
    );
  }
}

