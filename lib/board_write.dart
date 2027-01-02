part of 'board.dart';

typedef Lot = ({String? key, String? type, List<Rec> blocks});

/// Writes one lot after the other to card [uid] and stops at the first that fails. Returns how the last one ended and how many blocks were written.
Future<(Rec?, int)> writeLots(String uid, List<Lot> all, void Function(int done) step, bool Function() goes) async {
  Rec? end; var done = 0;
  for (final l in all) {
    if (!goes()) break;
    // Only a lot made for it holds a block with keys. The board refuses those unless it's told.
    end = await Bench.it.run('rfid.write', name: uid, args: {'uid': uid, 'blocks': l.blocks, 'key': ?l.key, 'key_type': ?l.type, if (l.key != null && l.blocks.any((b) => isTrailer(b['block'] as int))) 'trailers': true});
    done += (Bench.it.s['wrote'] as List? ?? const []).length; step(done);
    if (end['result'] != 'done') break;
  }
  return (end, done);
}

const _new = 'ffffffffffff', _list = 'a0a1a2a3a4a5', _nfc = 'd3f7d3f7d3f7';

/// How to put the NFC message [m] on [card], which was just read. [prepares] says that a new MIFARE Classic card gets the public NFC keys.
({List<Lot> lots, bool prepares, String? why}) nfcPlan(Rec card, List<int> m) {
  ({List<Lot> lots, bool prepares, String? why}) no(String s) => (lots: const [], prepares: false, why: s);
  final classic = card['block_bytes'] == 16, size = classic ? 16 : 4, uid = card['uid'] as String;
  final data = [3, if (m.length < 255) m.length else ...[255, m.length >> 8, m.length & 255], ...m, 0xfe];
  String full(int room) => 'This is too long. It needs ${data.length} bytes and the card has room for $room';
  List<Rec> cut(List<int> d, List<int> into) { final b = [...d]; while (b.length % size != 0) { b.add(0); } return [for (var i = 0; i * size < b.length; i++) {'block': into[i], 'data': _hex2(b.sublist(i * size, (i + 1) * size))}]; }

  if (!classic) {
    final c = _at(card, 3);
    if (card['block_bytes'] != 4) return no('The board can’t write this kind of card');
    if (c == null || c[0] != 0xe1) return no('This card isn’t prepared for NFC data. The bits for that can only be set once, so Backchatter leaves them alone');
    if (c[3] & 15 != 0) return no('This card is locked. Nobody can write its NFC data any more');
    // What comes before the message says where the card's locks are. It stays.
    final was = <int>[], keep = <int>[];
    for (var p = 4; p < 4 + c[2] * 2; p++) { final d = _at(card, p); if (d == null) break; was.addAll(d); }
    for (var i = 0; i + 1 < was.length && (was[i] == 0 || was[i] == 1 || was[i] == 2);) { final n = was[i] == 0 ? 1 : 2 + was[i + 1]; if (was[i] != 0 && i + n <= was.length) keep.addAll(was.sublist(i, i + n)); i += n; }
    final room = c[2] * 8 - keep.length, l = [for (var p = 4; p < 4 + c[2] * 2; p++) if (writable(card, p)) p];
    if (data.length > room || keep.length + data.length > l.length * 4) return no(full(min(room, l.length * 4 - keep.length)));
    final got = {for (final b in recs(card['read'])) b['block']: b['data']};
    return (lots: lots(card, uid, only: [for (final b in cut([...keep, ...data], l)) if (got[b['block']] != b['data']) b]), prepares: false, why: null);
  }

  final by = {for (final b in recs(card['read'])) b['block'] as int: b}, sectors = card['type'] == 'mifare-mini' ? 5 : 16;
  if (_listed(card)) {
    final a = [..._at(card, 1)!.skip(2), ..._at(card, 2)!], l = [for (var s = 1; s < 16; s++) if (a[s * 2 - 2] == 3 && a[s * 2 - 1] == 0xe1) for (var i = 0; i < 3; i++) s * 4 + i];
    if (l.isEmpty) return no('This card is in use for something else, and none of it is for NFC data');
    if (data.length > l.length * 16) return no(full(l.length * 16));
    final to = cut(data, l);
    if (to.any((b) => by[b['block']]?['key'] == null)) return no('None of the keys opens the NFC part of this card');
    return (lots: lots(card, uid, only: [for (final b in to) {...by[b['block']]!, 'data': b['data']}]), prepares: false, why: null);
  }
  // A card as it leaves the factory: every sector opens with the same key, which may also change the keys.
  for (var s = 0; s < sectors; s++) {
    final t = by[s * 4 + 3], d = t?['data'] as String?;
    if (d == null || t!['key'] != _new || d.substring(12, 18) != 'ff0780') return no('This card has keys of its own, so it can’t be prepared for NFC data. One block can still be written');
  }
  final l = [for (var s = 1; s < sectors; s++) for (var i = 0; i < 3; i++) s * 4 + i];
  if (data.length > l.length * 16) return no(full(l.length * 16));
  final list = [1, for (var s = 1; s < 16; s++) ...s < sectors ? const [3, 0xe1] : const [0, 0]];
  var c = 0xc7;
  for (final x in list) { c ^= x; for (var i = 0; i < 8; i++) { c = c & 0x80 != 0 ? (c << 1 ^ 0x1d) & 255 : c << 1 & 255; } }
  // The contents first and the keys last, the first sector's at the very end. A card taken away too early still opens as before.
  final all = [
    ...cut(data, l), ...cut([c, ...list], const [1, 2]),
    for (var s = 1; s < sectors; s++) {'block': s * 4 + 3, 'data': '${_nfc}7f078840$_new'}, {'block': 3, 'data': '${_list}787788c1$_new'},
  ];
  return (lots: [for (var i = 0; i < all.length; i += 16) (key: _new, type: 'a', blocks: all.sublist(i, min(i + 16, all.length)))], prepares: true, why: null);
}

/// What is wrong with writing [hex] to block [n] of [card], in words.
String? blockWrong(Rec card, int n, String hex) {
  final size = card['block_bytes'] as int, b = recs(card['read']).where((b) => b['block'] == n).firstOrNull;
  if (size == 0) return 'The board can’t write this kind of card';
  if (n >= (card['blocks'] as int)) return 'This card has blocks 0 to ${(card['blocks'] as int) - 1}';
  if (size == 16 && n == 0) return 'Block 0 is the maker’s. Backchatter never writes it';
  final keys = size == 16 && isTrailer(n);
  if (!keys && !writable(card, n)) return 'Block $n holds the ID, locks or a password. A mistake there can’t be undone, so Backchatter leaves it alone';
  if (hex.length != size * 2) return 'A block of this card has exactly $size bytes, and this is ${hex.length ~/ 2}';
  if (size == 16 && b?['key'] == null) return 'None of the keys opens block $n';
  if (keys && access(unhex(hex)) == null) return 'Bytes 7 to 9 are the access rules, and these don’t fit together. The card would close for good';
  return null;
}

/// Writing a card without having a copy of it first: a kept copy, a text or link, or one block.
class NewCardPage extends StatefulWidget {
  const NewCardPage({super.key});
  @override
  State<NewCardPage> createState() => _NewCardPageState();
}

class _NewCardPageState extends State<NewCardPage> {
  int kind = 0, done = 0;
  final words = TextEditingController(), number = TextEditingController(), bytes = TextEditingController();
  Rec? card, end;
  List<Lot> plan = const [];
  List<int> message = const [];
  String? why;
  bool prepares = false, writes = false, reads = false;
  @override
  void dispose() { words.dispose(); number.dispose(); bytes.dispose(); super.dispose(); }

  int get total => plan.fold(0, (n, l) => n + l.blocks.length);
  bool get link { final s = words.text.trim(); return !s.contains(RegExp(r'\s')) && RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*://.+|(mailto|tel|sms|geo):.+|www\..+)$').hasMatch(s); }
  /// Another wish needs another look at the card.
  void fresh() => setState(() { card = end = why = null; plan = const []; done = 0; prepares = false; });

  Future<void> saved(Rec f) => attempt(context, () async { final s = await Phone.ask<String>('board.card', f['name']); if (mounted && s != null) await context.go(WritePage(Rec.from(jsonDecode(s) as Map))); });

  /// Reads the card first. That gives the keys, shows what would go, and leaves a copy on the phone.
  Future<void> find() async {
    final n = int.tryParse(number.text.trim()), hex = bytesOf(bytes.text);
    if (kind == 1 && words.text.trim().isEmpty) return context.say('Fill in a text or a link');
    if (kind == 2 && (n == null || n < 0)) return context.say('Fill in which block');
    if (kind == 2 && (hex == null || hex.length != 32 && hex.length != 8)) return context.say('A block takes 16 bytes in hex, or 4 on Ultralight and NTAG cards');
    fresh(); setState(() => reads = true);
    await attempt(context, () async {
      if (kind == 1) { final s = await Phone.ask<String>('board.make', link ? {'kind': 'link', 'v': {'u': words.text.trim()}} : {'kind': 'text', 'v': {'t': words.text.trim()}}); message = unhex(s ?? ''); }
      final e = await Bench.it.run('rfid.read');
      if (!mounted) return;
      if (e['result'] != 'done' || e['file'] == null) return setState(() => why = e['why'] as String? ?? 'No card was read. Press the button and lay one on the reader.');
      final s = await Phone.ask<String>('board.card', e['file']);
      await Bench.it.load();
      if (!mounted || s == null) return;
      final k = Rec.from(jsonDecode(s) as Map);
      setState(() {
        card = k;
        if (kind == 1) { final p = nfcPlan(k, message); plan = p.lots; prepares = p.prepares; why = p.why ?? (plan.isEmpty ? 'The card says exactly this already' : null); return; }
        why = blockWrong(k, n!, hex!);
        final x = recs(k['read']).where((b) => b['block'] == n).firstOrNull;
        // The factory rules let key A write. Where a card needs key B for it, the board says so.
        if (why == null) plan = [(key: k['block_bytes'] == 16 ? x!['key'] as String : null, type: k['block_bytes'] == 16 ? x!['key_type'] as String? ?? 'a' : null, blocks: [{'block': n, 'data': hex}])];
      });
    });
    if (mounted) setState(() => reads = false);
  }

  Future<void> write() async {
    final k = card!, uid = k['uid'] as String, n = plan.first.blocks.first['block'] as int, keys = kind == 2 && k['block_bytes'] == 16 && isTrailer(n);
    final text = keys ? 'This block holds the keys and rules of sector ${sectorOf(n)}. With a key you forget or a wrong rule, the sector closes for good.\n\nRules: ${taken(k, {'block': n, 'data': plan.first.blocks.first['data']}, const {})[1].says}'
        : prepares ? 'This is a new card. It gets the public NFC keys in ${k['type'] == 'mifare-mini' ? 5 : 16} sectors, so that phones can read it. The key for changing it stays ffffffffffff. Leave the card on the reader until it’s done.'
        : 'What ${total == 1 ? 'this block holds' : 'those blocks hold'} now is gone afterwards. A copy of the card is kept on this phone.';
    if (!await sure(context, keys ? 'Change the keys of sector ${sectorOf(n)}?' : 'Write ${many(total, 'block')} to card $uid?', '$text Only write cards that are yours or yours to test.', 'Write') || !mounted) return;
    setState(() { writes = true; done = 0; end = null; });
    await attempt(context, () async { final (e, d) = await writeLots(uid, plan, (d) { if (mounted) setState(() => done = d); }, () => mounted); end = e; done = d; });
    if (mounted) setState(() => writes = false);
  }

  @override
  Widget build(BuildContext context) => BenchPage(title: 'Write a card', needs: 'rfid.write', build: (context, chip, b) {
    final t = context.t, gone = b.parts != null && b.parts!['rfid'] == null, k = card, good = end?['result'] == 'done' && !writes && done == total, busy = reads || writes;
    final l = [for (final f in b.files) if (_isCard(f)) f];
    return Page(
      title: 'Write a card', actions: [chip],
      bottom: kind == 0 ? null : b.runs || busy ? _bar(context, [Btn(writes ? 'Writing' : 'Reading', null, wide: true, busy: true)]) : [
        if (k == null || good || plan.isEmpty) _go(context, good ? 'Write another' : 'Read the card', gone ? null : find, icon: LucideIcons.nfc)
        else ...[Btn('Another card', gone ? null : find, kind: Kind.outline, wide: true), Btn('Write', write, icon: LucideIcons.penLine, wide: true)],
      ],
      children: [
        Tabs(const [('Text or link', null), ('One block', null), ('A saved card', null)], const {1: 0, 2: 1, 0: 2}[kind]!, (i) { if (busy) return; kind = const [1, 2, 0][i]; fresh(); }),
        if (gone) const Note('The RC522 reader isn’t plugged in, or a wire is loose.', state: 'wait', icon: LucideIcons.circleAlert),
        if (kind == 0) ...[
          if (l.isEmpty) const Empty(LucideIcons.creditCard, 'No cards kept yet', 'Read one first. Then it can go on another card.') else _say(context, 'Pick what goes on the other card.'),
          for (final f in l) Line(icon: LucideIcons.creditCard, title: f['name'] as String, sub: 'Read ${uncap(when(f['at'] as int))}', onTap: () => saved(f)),
        ] else ...[
          if (kind == 1) ...[
            _label(context, 'Text or link', Field(controller: words, hint: 'https://example.com, or any text', lines: 3, onChanged: (_) => fresh())),
            if (words.text.trim().isNotEmpty) _say(context, link ? 'A phone that reads the card offers to open this link.' : 'A phone that reads the card shows this text.', top: 4),
          ] else ...[
            _label(context, 'Block', Field(controller: number, hint: 'Such as 4', number: true, onChanged: (_) => fresh())),
            _label(context, 'Bytes, in hex', Field(controller: bytes, hint: '16 bytes, or 4 on Ultralight and NTAG', data: true, lines: 3, onChanged: (_) => fresh())),
            if (bytesOf(bytes.text) case final h? when h.isNotEmpty) _say(context, '${many(h.length ~/ 2, 'byte')}: ${shown(unhex(h), 'text')}', top: 4),
          ],
          const SizedBox(height: 10),
          Stage(1, 'Read the card', state: k != null ? 'ok' : 'now', child: Text(k != null ? '${k['uid']}, ${cardName(k['type'])}. A copy of it is kept.' : reads ? 'Lay it on the reader and leave it there.' : why ?? 'First the card is read, to find its keys and keep a copy.', style: sans(14, c: k == null && why != null && !reads ? t.wait : t.dim))),
          Stage(2, 'What changes', state: k == null ? 'next' : why != null ? 'stop' : good ? 'ok' : 'now', child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(k == null ? 'You see it before anything is written.' : why ?? (prepares ? 'A new card. ${many(total, 'block')}: your data, the list of sectors, and the public NFC keys.' : '${many(total, 'block')}.'), style: sans(14, c: k != null && why != null ? t.stop : t.dim)),
            if (k != null && why == null) for (final x in plan.expand((l) => l.blocks).take(prepares ? 0 : 6)) Padding(padding: const EdgeInsets.only(top: 8), child: Text('${x['block']}  was  ${_spaced(recs(k['read']).where((b) => b['block'] == x['block']).firstOrNull?['data'] as String? ?? '')}\n${' ' * '${x['block']}'.length}  new  ${_spaced(x['data'] as String)}', style: mono(12.5, c: t.ink))),
          ])),
          Stage(3, good ? 'Done' : 'Write and check', last: true, state: good ? 'ok' : writes ? 'now' : end != null && end!['result'] != 'done' ? 'stop' : 'next', child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(good ? '${many(done, 'block')} written and checked.' : end != null && !writes ? '${end!['why'] ?? 'It stopped.'} $done of $total blocks were written.' : writes ? '${onReader(b, '${k!['uid']}')} $done of $total' : 'The board reads each block back after writing. Keys can’t be read back.', style: sans(14, c: t.dim)),
            if (writes) Padding(padding: const EdgeInsets.only(top: 8), child: LinearProgressIndicator(value: total == 0 ? 0 : done / total, minHeight: 3, color: t.ink, backgroundColor: t.p3)),
          ])),
          if (good && kind == 1 && k?['block_bytes'] == 16) const Note('Some phones can’t read MIFARE Classic cards. NTAG cards work with every NFC phone.'),
        ],
      ],
    );
  });
  _NewCardPageState() { kind = 1; }
}
