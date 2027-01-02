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

/// What to write so that [to] holds the same as [card], in lots the board takes: 16 blocks at most, each lot with one key.
/// On the card it was read from, each sector opens with its own key. Another card opens with [key].
List<({String? key, String? type, List<Rec> blocks})> lots(Rec card, String to, {String key = 'ffffffffffff', List<Rec>? only}) {
  final out = <({String? key, String? type, List<Rec> blocks})>[], own = to == card['uid'], classic = card['block_bytes'] == 16;
  for (final b in only ?? recs(card['read'])) {
    if (b['data'] == null || !writable(card, b['block'] as int)) continue;
    final k = !classic ? null : own ? b['key'] as String? ?? key : key, t = !classic ? null : own ? b['key_type'] as String? ?? 'a' : 'a', w = {'block': b['block'], 'data': b['data']};
    if (out.isNotEmpty && out.last.key == k && out.last.type == t && out.last.blocks.length < 16) { out.last.blocks.add(w); } else { out.add((key: k, type: t, blocks: [w])); }
  }
  return out;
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
    final v = await askText(context, 'A key you know', '12 digits, 0 to 9 and a to f', 'Add'), k = v == null ? null : bytesOf(v);
    if (v == null || !mounted) return;
    if (k == null || k.length != 12) return context.say('A key has 12 digits, 0 to 9 and a to f');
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
    final lot = lots(k, k['uid'] as String, only: [{...x, 'data': v}]).single;
    Rec? e;
    await attempt(context, () async => e = await Bench.it.run('rfid.write', name: k['uid'] as String, args: {'uid': k['uid'], 'blocks': lot.blocks, 'key': ?lot.key, 'key_type': ?lot.type}));
    if (e?['result'] == 'done' && mounted) await keep({...k, 'read': [for (final b in recs(k['read'])) b['block'] == x['block'] ? {...b, 'data': v} : b]});
  }
}

/// What a job that waits for card [uid] sees right now.
String onReader(Bench b, String uid) => b.s['stranger'] != null ? 'Another card is on the reader, ${b.s['stranger']}. Lay card $uid on it.'
    : recs(b.s['tags']).any((x) => x['here'] == true) ? 'Leave the card there.' : 'No card seen yet. Lay card $uid on the reader.';

/// Puts a card's contents on a card: this one again, or another.
class WritePage extends StatefulWidget {
  const WritePage(this.card, {super.key});
  final Rec card;
  @override
  State<WritePage> createState() => _WritePageState();
}

class _WritePageState extends State<WritePage> {
  Rec? to;
  final key = TextEditingController(text: 'ffffffffffff');
  int done = 0;
  bool writes = false, stopped = false;
  Rec? end;
  @override
  void dispose() { key.dispose(); super.dispose(); }

  bool get own => to?['uid'] == widget.card['uid'];
  bool get fits => to != null && to!['size'] == widget.card['block_bytes'] && (to!['type'] == widget.card['type'] || (to!['blocks'] as int) >= (widget.card['blocks'] as int));
  List<({String? key, String? type, List<Rec> blocks})> plan() => lots(widget.card, '${to?['uid']}', key: bytesOf(key.text) ?? '');
  int get total => plan().fold(0, (n, l) => n + l.blocks.length);

  Future<void> find() async { setState(() { to = null; end = null; done = 0; }); await Bench.it.start('rfid.scan'); }

  Future<void> write() async {
    final all = plan(), uid = to!['uid'] as String;
    if (widget.card['block_bytes'] == 16 && !own && bytesOf(key.text)?.length != 12) return context.say('A key has 12 digits, 0 to 9 and a to f');
    if (!await sure(context, 'Write $total blocks to card $uid?', 'What those blocks hold now is gone afterwards. Only write cards that are yours or yours to test.', 'Write') || !mounted) return;
    setState(() { writes = true; stopped = false; done = 0; end = null; });
    await attempt(context, () async {
      for (final l in all) {
        if (stopped || !mounted) break;
        final e = await Bench.it.run('rfid.write', name: uid, args: {'uid': uid, 'blocks': l.blocks, 'key': ?l.key, 'key_type': ?l.type});
        end = e; done += recs2n(Bench.it.s['wrote']);
        if (mounted) setState(() {});
        if (e['result'] != 'done') break;
      }
    });
    if (mounted) setState(() => writes = false);
  }
  static int recs2n(Object? l) => (l as List? ?? const []).length;

  @override
  Widget build(BuildContext context) => BenchPage(title: 'Write to a card', needs: 'rfid.write', build: (context, chip, b) {
    final t = context.t, here = b.runsOne({'rfid.scan'}) ? recs(b.s['tags']).where((x) => x['here'] == true).firstOrNull : null, classic = widget.card['block_bytes'] == 16, good = end?['result'] == 'done' && !writes && done > 0;
    // The first card that is laid down is the one. It's named before anything is written.
    if (here != null && to == null) { WidgetsBinding.instance.addPostFrameCallback((_) { if (!mounted || to != null) return; setState(() => to = here); Phone.ask('board.stop').ignore(); }); }
    return Page(
      title: 'Write to a card', actions: [chip],
      bottom: b.runs || writes ? _bar(context, [Btn('Writing', null, wide: true, busy: true)]) : [if (to == null) _go(context, 'Find the card', find, icon: LucideIcons.nfc) else ...[Btn('Another card', () => attempt(context, find), kind: Kind.outline, wide: true), Btn('Write', fits ? write : null, icon: LucideIcons.penLine, wide: true)]],
      children: [
        const SizedBox(height: 14),
        Stage(1, 'The card to write', state: to != null ? 'ok' : 'now', child: Text(to == null ? b.runsOne({'rfid.scan'}) ? 'Lay it on the reader.' : 'Press Find the card, then lay it on the reader.' : '${to!['uid']}, ${cardName(to!['type'])}${own ? '. The same card' : ''}', style: sans(14, c: t.dim))),
        Stage(2, 'What to write', state: to == null ? 'next' : fits ? good ? 'ok' : 'now' : 'stop', child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(to != null && !fits ? 'This card is of another kind or too small.' : '${to == null ? 'Everything that was read' : '$total blocks'}, without the maker’s block${classic ? ' and the keys' : ', locks and passwords'}. Its ID stays its own.', style: sans(14, c: to != null && !fits ? t.stop : t.dim)),
          if (to != null && fits && classic && !own) ...[const SizedBox(height: 10), Text('Key of the card you write', style: sans(13, w: 500, c: t.dim)), const SizedBox(height: 5), Field(controller: key, data: true, onChanged: (_) => setState(() {})), const SizedBox(height: 4), Text('New cards have ffffffffffff.', style: sans(12.5, c: t.dim))],
        ])),
        Stage(3, good ? 'Done' : 'Write and check', last: true, state: good ? 'ok' : writes ? 'now' : end != null && end!['result'] != 'done' ? 'stop' : 'next', child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(good ? '$done blocks written and read back.' : end != null && !writes ? '${end!['why'] ?? 'It stopped.'} $done of $total blocks were written.' : writes ? '${onReader(b, '${to!['uid']}')} $done of $total' : 'Every block is read back after writing.', style: sans(14, c: t.dim)),
          if (writes) Padding(padding: const EdgeInsets.only(top: 8), child: LinearProgressIndicator(value: total == 0 ? 0 : done / total, minHeight: 3, color: t.ink, backgroundColor: t.p3)),
        ])),
        if (good && !own) const Note('A door that checks the card’s ID still tells the two apart.'),
      ],
    );
  });
}
