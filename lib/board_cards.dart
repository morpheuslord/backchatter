part of 'board.dart';

String cardName(Object? type) => switch (type) {
  'mifare-mini' => 'MIFARE Mini', 'mifare-1k' => 'MIFARE Classic 1K', 'mifare-4k' => 'MIFARE Classic 4K', 'ultralight' => 'MIFARE Ultralight', 'ultralight-ev1' => 'MIFARE Ultralight EV1',
  'ntag213' => 'NTAG213', 'ntag215' => 'NTAG215', 'ntag216' => 'NTAG216', 'smartcard' => 'Smart card', _ => 'Card of another kind',
};
/// The last block of each sector of a MIFARE Classic card holds its keys.
bool isTrailer(int block) => block < 128 ? block % 4 == 3 : block % 16 == 15;
int sectorOf(int block) => block < 128 ? block ~/ 4 : 32 + (block - 128) ~/ 16;

/// Whether a block can be written without risk to the card: not its maker's block, not keys, not locks or passwords.
bool writable(Rec card, int block) => card['block_bytes'] == 16 ? block > 0 && !isTrailer(block)
    : block > 3 && block <= switch (card['type']) { 'ntag213' => 39, 'ntag215' => 129, 'ntag216' => 225, _ => card['blocks'] == 41 ? 35 : 15 };

/// The keys makers ship cards with. The board tries them by itself when it reads.
const _usual = ['ffffffffffff', 'a0a1a2a3a4a5', 'd3f7d3f7d3f7', 'b0b1b2b3b4b5', '000000000000'];

/// Which keys may write block [n] of [card] by the sector's own rules: 'a', 'b', both, or none. Null when the rules weren't read.
String? mayWrite(Rec card, int n) {
  final t = _at(card, n < 128 ? n | 3 : n | 15), r = t == null ? null : access(t);
  if (t == null) return null;
  if (r == null) return '';
  // With these rules key B can be read, and the card then doesn't accept it as a key.
  final b = const {0, 1, 2}.contains(r[3]) ? '' : 'b';
  if (isTrailer(n)) return switch (r[3]) { 0 || 1 => 'a', 3 || 4 || 5 => 'b', _ => '' };
  return switch (r[n < 128 ? n % 4 : n % 16 ~/ 5]) { 0 => 'a$b', 3 || 4 || 6 => b, _ => '' };
}

/// What to write so that [to] holds [blocks], in lots the board takes: 16 blocks at most. [to] was just read, so each sector has its own key.
/// A sector that wants a key reading didn't show gets a lot of its own, with every known key to try. [no] says what can't be written, and why.
({List<Lot> lots, Map<String, List<int>> no, List<int> same}) lots(Rec to, List<Rec> blocks, {Iterable<String> keys = const []}) {
  final out = <Lot>[], no = <String, List<int>>{}, same = <int>[], classic = to['block_bytes'] == 16, by = {for (final b in recs(to['read'])) b['block'] as int: b};
  final all = {...keys, for (final b in by.values) ?b['key'] as String?, ..._usual};
  void put(List<(String, String)> k, Rec w, {int? alone}) {
    final l = out.lastOrNull;
    if (l != null && l.blocks.length < 16 && l.sector == alone && listEquals(l.keys, k)) { l.blocks.add(w); } else { out.add((keys: k, sector: alone, blocks: [w])); }
  }
  for (final b in blocks) {
    final n = b['block'] as int, w = {'block': n, 'data': b['data']}, was = by[n];
    void not(String why) => (no[why] ??= []).add(n);
    if (b['data'] == null) { not('The copy doesn’t have them, because no key opened them.'); continue; }
    if (was?['data'] == b['data'] && !(classic && isTrailer(n))) { same.add(n); continue; }
    if (!classic) { put(const [], w); continue; }
    final may = mayWrite(to, n), known = {for (final x in by.values) if (x['key'] != null && sectorOf(x['block'] as int) == sectorOf(n)) x['key_type'] as String? ?? 'a': x['key'] as String};
    if (known.isEmpty) { not('None of the keys opens them.'); continue; }
    if (may == '') { not('The card’s rules let nobody write them.'); continue; }
    final t = (may ?? known.keys.first).split('').where(known.containsKey).firstOrNull;
    t != null ? put([(known[t]!, t)], w) : put([for (final k in all) (k, may!)], w, alone: sectorOf(n));
  }
  return (lots: out, no: no, same: same);
}

/// 1, 2, 5 and 8 to 12.
String ranges(List<int> l) {
  final a = [...l]..sort(), out = <String>[];
  for (var i = 0; i < a.length;) { var j = i; while (j + 1 < a.length && a[j + 1] == a[j] + 1) { j++; } if (j - i < 2) { out.addAll([for (var k = i; k <= j; k++) '${a[k]}']); } else { out.add('${a[i]} to ${a[j]}'); } i = j + 1; }
  return out.length < 2 ? out.join() : '${out.take(out.length - 1).join(', ')} and ${out.last}';
}
String _blocks(List<int> l) => '${l.length == 1 ? 'Block' : 'Blocks'} ${ranges(l)}';
String _them(String why, int n) => n > 1 ? why : why.replaceAll('them', 'it');

/// A key being typed, with a count of its digits. [add] gets it once all 12 are there.
class _KeyField extends StatefulWidget {
  const _KeyField(this.add);
  final ValueChanged<String> add;
  @override
  State<_KeyField> createState() => _KeyFieldState();
}

class _KeyFieldState extends State<_KeyField> {
  final c = TextEditingController();
  @override
  void dispose() { c.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    final t = context.t, v = c.text.toLowerCase().replaceAll(RegExp(r'[\s:,-]'), ''), odd = v.contains(RegExp('[^0-9a-f]')), ok = !odd && v.length == 12;
    void go() { if (!ok) return; c.clear(); setState(() {}); widget.add(v); }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(spacing: 8, children: [Expanded(child: Field(controller: c, hint: 'Key', data: true, onChanged: (_) => setState(() {}), onSubmit: (_) => go())), Btn('Add', ok ? go : null, kind: Kind.outline)]),
      const SizedBox(height: 4), Text(odd ? 'A key has only 0 to 9 and a to f' : '${v.length} of 12 digits', style: sans(12.5, c: odd || v.length > 12 ? t.stop : ok ? t.ok : t.dim)),
    ]);
  }
}

/// The RC522 on the board: watch, read, keep and write cards.
class CardsPage extends StatefulWidget {
  const CardsPage({super.key});
  @override
  State<CardsPage> createState() => _CardsPageState();
}

class _CardsPageState extends State<CardsPage> {
  final keys = <String>[];

  Future<void> read() async {
    final e = await Bench.it.run('rfid.read', args: {if (keys.isNotEmpty) 'keys': keys});
    await Bench.it.load();
    final f = Bench.it.files.where(_isCard).firstOrNull;
    // Only a card this run read, and only while this page is still the one that is open.
    if (mounted && (ModalRoute.of(context)?.isCurrent ?? false) && e['op'] == 'rfid.read' && f != null && e['result'] == 'done') await context.go(CardPage(f['name'] as String));
  }
  Future<void> addKey() async {
    final k = await sheet<String>(context, 'A key you know', (x) => [Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: _KeyField((v) => Navigator.pop(x, v)))]);
    if (k == null || !mounted) return;
    if (keys.length >= 16) return context.say('The board takes 16 keys at a time');
    setState(() { if (!keys.contains(k)) keys.add(k); });
  }

  @override
  Widget build(BuildContext context) => BenchPage(title: 'RFID cards', needs: 'rfid.read', build: (context, chip, b) {
    final t = context.t, gone = b.parts != null && b.parts!['rfid'] == null, reads = b.runsOne({'rfid.read'}), scans = b.runsOne({'rfid.scan'}), tags = recs(b.s['tags']), blocks = recs(b.s['blocks']);
    return Page(
      title: 'RFID cards', actions: [chip],
      bottom: _bar(context, [_go(context, 'Read a card', gone ? null : read, icon: LucideIcons.nfc), Btn('Watch', gone ? null : () => attempt(context, () => b.start('rfid.scan')), icon: LucideIcons.eye, kind: Kind.outline, wide: true)]),
      children: [
        if (gone && !reads) ...[
          const Note('The RC522 reader isn’t plugged in, or a wire is loose. Everything else on the board works without it.', state: 'wait', icon: LucideIcons.circleAlert),
          const Head('How to wire it'),
          _draw(330, _Reader(t), 'Wiring. SDA to GPIO20, SCK to GPIO21, MOSI to GPIO22, MISO to GPIO32, RST to GPIO33, ground to GND, 3.3V to 3V3. IRQ stays open.'),
          const Note('Use 3.3 V, never 5 V. It breaks the reader. Unplug the board before you change wires.', state: 'stop', icon: LucideIcons.triangleAlert),
        ] else if (reads || scans) ...[
          Padding(padding: const EdgeInsets.fromLTRB(24, 26, 24, 12), child: Column(children: [
            Icon(LucideIcons.nfc, size: 44, color: tags.any((x) => x['here'] == true) ? t.ok : t.ink), const SizedBox(height: 12),
            Text(reads && blocks.isNotEmpty ? 'Reading. Leave it there' : 'Lay a card on the reader', style: sans(17, w: 600, c: t.ink)),
          ])),
          if (reads && tags.isNotEmpty) _CardMap({...tags.first, 'block_bytes': tags.first['size'], 'read': blocks}),
          if (scans) for (final x in tags) _tag(context, x),
        ] else ...[
          ?_ended(context, {'rfid.read', 'rfid.scan', 'rfid.write'}),
          for (final x in tags) _tag(context, x),
          Line(icon: LucideIcons.penLine, title: 'Write a card', sub: 'A text or link, one block, or a saved card', onTap: () => context.go(const NewCardPage())),
          Head('Keys you know', link: 'Add', onLink: addKey),
          if (keys.isEmpty) Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('None yet. The usual factory keys are always tried.', style: sans(14, c: t.ink))),
          for (final k in keys) Line(icon: LucideIcons.keyRound, title: k, data: true, end: Tap(LucideIcons.x, 'Remove', () => setState(() => keys.remove(k)))),
          const Note('Reads MIFARE Classic, Ultralight and NTAG cards at 13.56 MHz. Keys are only tried, never guessed. Bank cards and newer door cards show their ID only. Only read cards that are yours or yours to test.'),
        ],
        if (!reads && !scans) ..._captures(context, end: '.json', title: 'Cards'),
      ],
    );
  });

  Widget _tag(BuildContext c, Rec x) => Line(icon: LucideIcons.creditCard, title: x['uid'] as String, data: true, sub: '${cardName(x['type'])}${x['here'] == true ? '' : ', taken away'}', end: x['here'] == true ? Icon(LucideIcons.check, size: 18, color: c.t.ok) : const SizedBox());
}

/// Every block of a card as a small square, sector by sector.
class _CardMap extends StatelessWidget {
  const _CardMap(this.card);
  final Rec card;
  @override
  Widget build(BuildContext context) {
    final t = context.t, n = card['blocks'] as int? ?? 0, by = {for (final b in recs(card['read'])) b['block'] as int: b}, got = by.values.where((b) => b['data'] != null).length;
    if (n == 0) return const SizedBox();
    Widget key(Color? k, String s, {bool edge = false}) => Row(mainAxisSize: MainAxisSize.min, spacing: 6, children: [Container(width: 12, height: 12, decoration: BoxDecoration(color: k, borderRadius: BorderRadius.circular(2), border: edge ? Border.all(color: t.faint) : null)), Text(s, style: sans(12.5, c: t.dim))]);
    return LayoutBuilder(builder: (_, z) {
      final cols = card['block_bytes'] == 16 ? 32 : 24, w = (z.maxWidth - 32) / cols;
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Semantics(label: '$got of $n blocks read', child: SizedBox(height: (n / cols).ceil() * w + 8, width: double.infinity, child: CustomPaint(painter: _Blocks(n, cols, w, by, card['block_bytes'] == 16, t)))),
        Padding(padding: const EdgeInsets.fromLTRB(16, 2, 16, 6), child: Wrap(spacing: 14, runSpacing: 4, children: [key(t.ink, '$got read'), if (card['block_bytes'] == 16) key(t.read, 'Keys'), if (by.length > got) key(t.stop, '${by.length - got} closed'), if (by.length < n) key(null, 'Not yet', edge: true)])),
      ]);
    });
  }
}

class _Blocks extends _Still {
  _Blocks(this.n, this.cols, this.w, this.by, this.classic, super.t);
  final int n, cols;
  final double w;
  final Map<int, Rec> by;
  final bool classic;
  @override
  void paint(Canvas c, Size z) {
    for (var i = 0; i < n; i++) {
      final r = RRect.fromRectAndRadius(Rect.fromLTWH(16 + i % cols * w + .8, 4 + i ~/ cols * w + .8, w - 1.6, w - 1.6), const Radius.circular(2)), b = by[i];
      if (b == null) { c.drawRRect(r, pen(t.p3, 1)); } else { c.drawRRect(r, fill(b['data'] == null ? t.stop : classic && isTrailer(i) ? t.read : t.ink)); }
    }
  }
}

/// The reader's pins and where each wire goes.
class _Reader extends _Still {
  _Reader(super.t);
  @override
  void paint(Canvas c, Size z) {
    text(c, 'RC522', const Offset(16, 6), sans(13, c: t.dim)); text(c, 'Board', Offset(z.width - 16, 6), sans(13, c: t.dim), right: true);
    for (final (i, (a, b, k)) in [('SDA', 'GPIO20', t.read), ('SCK', 'GPIO21', t.read), ('MOSI', 'GPIO22', t.read), ('MISO', 'GPIO32', t.read), ('IRQ', 'No wire', t.p3), ('GND', 'GND', t.ink), ('RST', 'GPIO33', t.read), ('3.3V', '3V3', t.stop)].indexed) {
      final y = 46.0 + i * 36, none = a == 'IRQ', l = Offset(86, y), r = Offset(z.width - 96, y);
      text(c, a, Offset(16, y - 9), mono(14, w: 600, c: none ? t.dim : t.ink)); text(c, b, Offset(z.width - 16, y - 9), mono(14, c: none ? t.dim : t.ink), right: true);
      if (none) { dashes(c, l, r, k); } else { c..drawLine(l, r, pen(k, 2.2))..drawCircle(l, 4, fill(k))..drawCircle(r, 4, fill(k)); }
    }
  }
}

/// A card that was read: what each block holds, and writing it back or to another card.
class CardPage extends StatefulWidget {
  const CardPage(this.name, {super.key});
  final String name;
  @override
  State<CardPage> createState() => _CardPageState();
}

class _CardPageState extends State<CardPage> {
  Rec? card;
  bool all = false;
  String as = 'hex';
  /// The blocks with NFC data, and what it says.
  Set<int> nfc = const {};
  String? says;

  Future<void> load() async { await attempt(context, () async { final s = await Phone.ask<String>('board.card', widget.name); if (mounted && s != null) await keep(Rec.from(jsonDecode(s) as Map)); }); }
  Future<void> keep(Rec k) async {
    final m = message(k), l = m == null ? null : await Phone.ask<List>('board.ndef', _hex2(m.bytes));
    if (mounted) setState(() { card = k; nfc = m?.blocks ?? const {}; says = l?.last as String?; });
  }

  @override
  Widget build(BuildContext context) => BenchPage(title: 'Card', needs: 'rfid.read', build: (context, chip, b) {
    final k = card;
    if (k == null) { if (_asked != widget.name) { _asked = widget.name; WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) load(); }); } return Page(title: 'Card', actions: [chip], children: const []); }
    final t = context.t, l = recs(k['read']), classic = k['block_bytes'] == 16, known = <String>{for (final x in l) if (x['key'] != null) x['key'] as String}, full = l.where((x) => x['data'] != null && !RegExp(r'^0*$').hasMatch(x['data'] as String)).toList(), visible = all ? l : full.take(24).toList();
    int? last;
    return Page(title: cardName(k['type']), actions: [chip], bottom: _bar(context, [Btn('Write to a card', () => context.go(WritePage(k)), icon: LucideIcons.penLine, wide: true)]), children: [
      if (b.runsOne({'rfid.write'})) Note(onReader(b, k['uid'] as String), state: 'wait', icon: LucideIcons.nfc),
      const SizedBox(height: 8), _CardMap(k),
      Facts([('ID', k['uid'] as String), ('Type', cardName(k['type'])), ('Read', k['at'] == null ? null : when(k['at'] as int)), ('Keys', known.join(', ')), ('NFC data', says), ('ATQA, SAK', [?k['atqa'], ?k['sak']].join(', '))]),
      ?_ended(context, {'rfid.write'}),
      Head(all ? 'All blocks' : 'Blocks with something in them', note: '${all ? l.length : full.length}', link: all ? 'Filled only' : 'Show all', onLink: () => setState(() => all = !all)),
      Chips(_forms, as, (v) => setState(() => as = v)), const SizedBox(height: 4),
      for (final x in visible) ...[
        if (classic && sectorOf(x['block'] as int) != last) Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 0), child: Text('Sector ${last = sectorOf(x['block'] as int)}', style: sans(12.5, c: t.dim))),
        _block(k, x),
      ],
      if (!all && full.length > visible.length) Line(title: 'Show all ${l.length} blocks', onTap: () => setState(() => all = true)),
      const Head('This copy'),
      Line(icon: LucideIcons.download, title: 'Save as a card image', sub: 'For Proxmark, libnfc and other tools. Needs every block and key', onTap: () async { if (await attempt(context, () => Phone.ask('board.image', widget.name)) && context.mounted) context.say('Saved to Downloads'); }),
      Line(icon: LucideIcons.share2, title: 'Share as JSON', sub: 'Holds the card’s keys. Puts a copy in Downloads first', onTap: () => attempt(context, () => Phone.ask('board.share', widget.name))),
      Line(icon: LucideIcons.trash2, title: 'Delete', onTap: () async { if (await sure(context, 'Delete this copy?', 'The card itself stays as it is.', 'Delete') && context.mounted && await attempt(context, () => Phone.ask('board.delete', widget.name))) { await Bench.it.load(); if (context.mounted) Navigator.pop(context); } }),
      const Note('The blocks stay on this phone. Only how many were read goes into the list of past jobs.'),
    ]);
  });
  String? _asked;

  Widget _block(Rec k, Rec x) {
    final n = x['block'] as int, d = x['data'] as String?, named = blockName(k, n, nfc), words = d == null || named != null || as == 'text' ? null : wordsOf(d), b = d == null ? const <int>[] : unhex(d), row = as == 'bin' ? 4 : 8;
    return Line(
      lead: Text('$n', style: mono(13, c: context.t.dim)), title: d == null ? 'Closed. None of the keys opened it' : as == 'text' ? shown(b, as) : [for (var i = 0; i < b.length; i += row) shown(b.skip(i).take(row).toList(), as)].join('\n'), data: d != null, lines: 8,
      sub: named ?? (words == null ? null : '“$words”'), end: const SizedBox(), onTap: d == null ? null : () => _look(k, x),
    );
  }

  Future<void> _look(Rec k, Rec x) => sheet(context, 'Block ${x['block']}', (_) => [StatefulBuilder(builder: (c, set) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    Chips(_forms, as, (v) { set(() => as = v); setState(() {}); }), const SizedBox(height: 6),
    Bits(taken(k, x, nfc), as),
    if (nfc.contains(x['block']) && says != null) _say(c, 'The whole NFC data says: $says'),
    if (writable(k, x['block'] as int)) Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 4), child: Row(children: [Btn('Change this block', () { Navigator.pop(c); _edit(k, x); }, icon: LucideIcons.penLine, wide: true)])),
  ]))]);

  Future<void> _edit(Rec k, Rec x) async {
    final c = TextEditingController(text: _spaced(x['data'] as String)), size = k['block_bytes'] as int;
    final v = await sheet<String>(context, 'Block ${x['block']}', (s) => [
      _label(s, '$size bytes', Field(controller: c, data: true, lines: 3)),
      _say(s, 'Lay card ${k['uid']} on the reader. The board writes this block and reads it back.'),
      Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 4), child: Row(children: [Btn('Write it', () { final b = bytesOf(c.text); b == null || b.length != size * 2 ? s.say('This block has exactly $size bytes') : Navigator.pop(s, b); }, icon: LucideIcons.penLine, wide: true)])),
    ]);
    if (v == null || !mounted) return;
    final n = x['block'] as int, p = lots(k, [{'block': n, 'data': v}]);
    if (p.same.isNotEmpty) return context.say('The block holds exactly this already');
    if (p.no.isNotEmpty) return context.say(_them(p.no.keys.first, 1));
    await attempt(context, () async {
      final r = await writeLots(k['uid'] as String, p.lots, (_) {}, () => mounted);
      if (!mounted) return;
      if (r.wrote.contains(n)) { await keep(written(k, p.lots, r.wrote)); } else { context.say(r.stop ?? 'None of the keys may write this block'); }
    });
  }
}

/// What a job that waits for card [uid] sees right now.
String onReader(Bench b, String uid) => b.s['stranger'] != null ? 'Another card is on the reader, ${b.s['stranger']}. Lay card $uid on it.'
    : recs(b.s['tags']).any((x) => x['here'] == true) ? 'Leave the card there.' : 'No card seen yet. Lay card $uid on the reader.';

/// Puts a card's contents on a card: this one again, or another. The other card is read first, which shows its keys and what it allows.
class WritePage extends StatefulWidget {
  const WritePage(this.card, {super.key});
  final Rec card;
  @override
  State<WritePage> createState() => _WritePageState();
}

class _WritePageState extends State<WritePage> {
  Rec? to;
  /// Keys typed here. They go when the page closes.
  final keys = <String>{};
  int done = 0, total = 0;
  bool reads = false, writes = false, shut = false;
  String? why, stop;
  /// Blocks no key could write, after every one was tried.
  List<int> missed = const [];

  bool get classic => widget.card['block_bytes'] == 16;
  bool get own => to?['uid'] == widget.card['uid'];
  bool get fits => to != null && to!['block_bytes'] == widget.card['block_bytes'] && (to!['type'] == widget.card['type'] || (to!['blocks'] as int) >= (widget.card['blocks'] as int));
  Iterable<String> get known => {...keys, for (final b in recs(widget.card['read'])) ?b['key'] as String?};

  Future<void> find() async {
    setState(() { to = why = stop = null; done = total = 0; missed = const []; shut = false; reads = true; });
    await attempt(context, () async {
      // The board tries the usual keys by itself and takes 16 more.
      final e = await Bench.it.run('rfid.read', args: {if (classic) 'keys': ?_some(known.where((k) => !_usual.contains(k)).take(16).toList())});
      if (!mounted) return;
      if (e['result'] != 'done' || e['file'] == null) return setState(() { shut = e['result'] == 'no_key'; why = e['why'] as String? ?? 'No card was read. Lay it on the reader and try again.'; });
      final s = await Phone.ask<String>('board.card', e['file']);
      await Bench.it.load();
      if (mounted && s != null) setState(() => to = Rec.from(jsonDecode(s) as Map));
    });
    if (mounted) setState(() => reads = false);
  }
  List<String>? _some(List<String> l) => l.isEmpty ? null : l;

  Future<void> write(List<Lot> all, int left) async {
    final uid = to!['uid'] as String, n = all.fold(0, (n, l) => n + l.blocks.length);
    if (!await sure(context, 'Write ${many(n, 'block')} to card $uid?', '${left == 0 ? '' : '${many(left, 'block')} can’t be written and ${left == 1 ? 'stays' : 'stay'} as ${left == 1 ? 'it is' : 'they are'}. '}What the others hold now is gone afterwards. A copy of the card is kept on this phone. Only write cards that are yours or yours to test.', 'Write') || !mounted) return;
    setState(() { writes = true; done = 0; total = n; stop = null; missed = const []; });
    await attempt(context, () async {
      final r = await writeLots(uid, all, (d) { if (mounted) setState(() => done = d); }, () => mounted);
      // What was written counts as the same from now on, so another try does only the rest.
      to = written(to!, all, r.wrote); done = r.wrote.length; stop = r.stop; missed = r.shut;
    });
    if (mounted) setState(() => writes = false);
  }

  @override
  Widget build(BuildContext context) => BenchPage(title: 'Write to a card', needs: 'rfid.write', build: (context, chip, b) {
    final t = context.t, k = to, gone = b.parts != null && b.parts!['rfid'] == null, busy = reads || writes, src = recs(widget.card['read']).where((x) => writable(widget.card, x['block'] as int)).toList();
    final p = k != null && fits ? lots(k, src, keys: known) : null, n = p?.lots.fold(0, (n, l) => n + l.blocks.length) ?? 0, left = p?.no.values.fold(0, (n, l) => n + l.length) ?? 0;
    final tries = [for (final l in p?.lots ?? const <Lot>[]) if (l.keys.length > 1) l], ended = total > 0 && !writes, good = ended && stop == null && missed.isEmpty;
    final asks = classic && !busy && (shut || p != null && (p.no.keys.any((w) => w.startsWith('None')) || tries.isNotEmpty));
    Widget line(String s, {Color? c}) => Padding(padding: const EdgeInsets.only(top: 6), child: Text(s, style: sans(14, c: c ?? t.dim)));
    return Page(
      title: 'Write to a card', actions: [chip],
      bottom: b.runs || busy ? _bar(context, [Btn(writes ? 'Writing' : 'Reading', null, wide: true, busy: true)]) : [
        if (k == null) _go(context, 'Read the card', gone ? null : find, icon: LucideIcons.nfc)
        else ...[Btn('Another card', gone ? null : find, kind: Kind.outline, wide: true), Btn(ended && n > 0 ? 'Write the rest' : 'Write', n > 0 && !gone ? () => write(p!.lots, left) : null, icon: LucideIcons.penLine, wide: true)],
      ],
      children: [
        if (gone) const Note('The RC522 reader isn’t plugged in, or a wire is loose.', state: 'wait', icon: LucideIcons.circleAlert),
        const SizedBox(height: 14),
        Stage(1, 'The card to write', state: k != null ? 'ok' : why != null && !reads ? 'stop' : 'now', child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(k != null ? '${k['uid']}, ${cardName(k['type'])}${own ? '. The same card' : ''}. A copy of it is kept.' : reads ? 'Lay it on the reader and leave it there.' : why ?? 'It’s read first, to find its keys and see what it allows.', style: sans(14, c: why != null && k == null && !reads ? t.wait : t.dim)),
          if (shut && asks) ...[const SizedBox(height: 10), _KeyField((v) { keys.add(v); find(); })],
        ])),
        Stage(2, 'What to write', state: k == null ? 'next' : !fits ? 'stop' : good ? 'ok' : 'now', child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(k != null && !fits ? 'This card is of another kind or too small.' : '${p == null ? 'Everything that was read' : n == 0 ? left == 0 ? 'The card holds all of it' : 'Nothing that can be written' : '$n of ${many(src.length, 'block')}'}, without the maker’s block${classic ? ' and the keys' : ', locks and passwords'}. Its ID stays its own.', style: sans(14, c: k != null && !fits ? t.stop : t.dim)),
          if (p != null && p.same.isNotEmpty && n + left > 0) line('${many(p.same.length, 'block')} already ${p.same.length == 1 ? 'holds' : 'hold'} the same.'),
          if (p != null) for (final x in p.no.entries) line('${_blocks(x.value)} can’t be written. ${_them(x.key, x.value.length)}', c: t.wait),
          if (tries.isNotEmpty && !writes && missed.isEmpty) line('${_blocks([for (final l in tries) for (final x in l.blocks) x['block'] as int])} can only be written with the sector’s other key, which reading doesn’t show. The known keys are tried. Without the right one, the rest is still written.', c: t.wait),
          if (asks && !shut) ...[
            const SizedBox(height: 10), Text('Another key you know', style: sans(13, w: 500, c: t.dim)), const SizedBox(height: 5),
            _KeyField((v) { keys.add(v); p!.no.keys.any((w) => w.startsWith('None')) ? find() : setState(() => missed = const []); }),
            if (keys.isNotEmpty) line('Added: ${keys.join(', ')}'),
          ],
        ])),
        Stage(3, good ? 'Done' : 'Write and check', last: true, state: good ? 'ok' : writes ? 'now' : ended ? 'stop' : 'next', child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(writes ? '${onReader(b, '${k!['uid']}')} $done of $total' : good ? '${many(done, 'block')} written and read back.' : ended ? '$done of $total blocks were written and read back.' : 'Every block is read back after writing.', style: sans(14, c: t.dim)),
          if (ended && stop != null) line(stop!, c: t.stop),
          if (ended && missed.isNotEmpty) line('${_blocks(missed)} ${missed.length == 1 ? 'stays' : 'stay'} as before. None of the known keys may write there.', c: t.stop),
          if (writes) Padding(padding: const EdgeInsets.only(top: 8), child: LinearProgressIndicator(value: total == 0 ? 0 : done / total, minHeight: 3, color: t.ink, backgroundColor: t.p3)),
        ])),
        if (good && !own) const Note('A door that checks the card’s ID still tells the two apart.'),
      ],
    );
  });
}
