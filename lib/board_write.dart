part of 'board.dart';

/// Blocks that go together, and the keys that may write them, each with its type. With more than one key, all are tried. None means the card needs no key.
typedef Lot = ({List<(String, String)> keys, int? sector, List<Rec> blocks});
typedef Wrote = ({List<int> wrote, List<int> shut, String? stop});

/// Why the board stopped at [block], in words.
String stopped(Rec end, int block) => switch (end['result']) {
  'no_key' => 'Stopped at block $block. Its key doesn’t fit.',
  'failed' => 'Stopped at block $block. The card didn’t take it. Either its rules forbid it, or the card moved.',
  'no_tag' => 'Stopped at block $block. The card wasn’t on the reader.',
  'not_supported' => 'Stopped at block $block. The board leaves this block alone.',
  'stopped' => 'You stopped it before block $block.',
  'unplugged' => 'Stopped at block $block. The cable came out.',
  'lab_closed' || 'lab_expired' => 'Stopped at block $block. The Lab closed.',
  'phone_gone' => 'Stopped at block $block. The board lost the phone.',
  _ => 'Stopped at block $block. ${end['why'] ?? 'The board gave no reason.'}',
};

/// Writes one lot after the other to card [uid] and stops when the board does. A lot that none of its many keys opens is left out, and the rest goes on.
Future<Wrote> writeLots(String uid, List<Lot> all, void Function(int done) step, bool Function() goes) async {
  final wrote = <int>[], shut = <int>[]; (String, String)? won;
  for (final l in all) {
    final ask = l.keys.isEmpty ? [null] : [if (l.keys.contains(won)) won, for (final k in l.keys) if (k != won) k];
    for (final k in ask) {
      if (!goes()) return (wrote: wrote, shut: shut, stop: null);
      // Only a lot made for it holds a block with keys. The board refuses those unless it's told.
      final end = await Bench.it.run('rfid.write', name: uid, args: {'uid': uid, 'blocks': l.blocks, 'key': ?k?.$1, 'key_type': ?k?.$2, if (k != null && l.blocks.any((b) => isTrailer(b['block'] as int))) 'trailers': true});
      final now = (Bench.it.s['wrote'] as List? ?? const []).cast<int>();
      wrote.addAll(now); step(wrote.length);
      if (end['result'] == 'done') { if (l.keys.length > 1) won = k; break; }
      if (end['result'] == 'no_key' && now.isEmpty && ask.length > 1) { if (k == ask.last) shut.addAll([for (final b in l.blocks) b['block'] as int]); continue; }
      return (wrote: wrote, shut: shut, stop: stopped(end, l.blocks[min(now.length, l.blocks.length - 1)]['block'] as int));
    }
  }
  return (wrote: wrote, shut: shut, stop: null);
}

/// [card] as it is after [wrote] of [all] went on it.
Rec written(Rec card, List<Lot> all, List<int> wrote) {
  final now = {for (final l in all) for (final b in l.blocks) if (wrote.contains(b['block'])) b['block']: b['data']};
  return {...card, 'read': <Rec>[for (final b in recs(card['read'])) now.containsKey(b['block']) ? {...b, 'data': now[b['block']]} : b]};
}

const _new = 'ffffffffffff', _list = 'a0a1a2a3a4a5', _nfc = 'd3f7d3f7d3f7';

typedef Plan = ({List<Lot> lots, bool prepares, String? why, List<String> notes});

/// A list of sectors as it stands in blocks 1 and 2, with its check sum in front.
List<int> _index(List<int> uses) {
  final list = [1, ...uses]; var c = 0xc7;
  for (final x in list) { c ^= x; for (var i = 0; i < 8; i++) { c = c & 0x80 != 0 ? (c << 1 ^ 0x1d) & 255 : c << 1 & 255; } }
  return [c, ...list];
}

/// How to put the NFC message [m] on [card], which was just read. [prepares] says that a new MIFARE Classic card gets the public NFC keys.
/// With [force], a card that is in use or has keys of its own is changed as far as its rules allow. [notes] then says what that means.
Plan nfcPlan(Rec card, List<int> m, {bool force = false, Iterable<String> keys = const []}) {
  Plan no(String s) => (lots: const [], prepares: false, why: s, notes: const []);
  final classic = card['block_bytes'] == 16, size = classic ? 16 : 4;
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
    return (lots: lots(card, cut([...keep, ...data], l)).lots, prepares: false, why: null, notes: const []);
  }

  final by = {for (final b in recs(card['read'])) b['block'] as int: b}, sectors = card['type'] == 'mifare-mini' ? 5 : 16;
  if (force) return _forced(card, data, cut, keys);
  // Already as NFC wants it, and only the list of sectors is missing or wrong. No key has to change for that.
  Plan? light() { final p = _forced(card, data, cut, keys); return p.why == null && !p.lots.any((l) => l.blocks.any((b) => isTrailer(b['block'] as int))) ? p : null; }
  if (_listed(card)) {
    final a = [..._at(card, 1)!.skip(2), ..._at(card, 2)!], l = [for (var s = 1; s < 16; s++) if (a[s * 2 - 2] == 3 && a[s * 2 - 1] == 0xe1) for (var i = 0; i < 3; i++) s * 4 + i];
    if (l.isEmpty) return no('This card is in use for something else, and none of it is for NFC data');
    if (data.length > l.length * 16) return no(full(l.length * 16));
    final to = cut(data, l);
    if (to.any((b) => by[b['block']]?['key'] == null)) return no('None of the keys opens the NFC part of this card');
    final p = lots(card, to, keys: keys);
    if (p.no.entries.firstOrNull case final x?) return no('${_blocks(x.value)} can’t be written. ${_them(x.key, x.value.length)}');
    return (lots: p.lots, prepares: false, why: null, notes: const []);
  }
  // A card as it leaves the factory: every sector opens with the same key, which may also change the keys.
  for (var s = 0; s < sectors; s++) {
    final t = by[s * 4 + 3], d = t?['data'] as String?;
    if (d == null || t!['key'] != _new || d.substring(12, 18) != 'ff0780') return light() ?? no('This card has keys of its own, so it isn’t prepared for NFC data by itself.');
  }
  final l = [for (var s = 1; s < sectors; s++) for (var i = 0; i < 3; i++) s * 4 + i];
  if (data.length > l.length * 16) return no(full(l.length * 16));
  final list = _index([for (var s = 1; s < 16; s++) ...s < sectors ? const [3, 0xe1] : const [0, 0]]);
  // The contents first and the keys last, the first sector's at the very end. A card taken away too early still opens as before.
  final all = [
    ...cut(data, l), ...cut(list, const [1, 2]),
    for (var s = 1; s < sectors; s++) {'block': s * 4 + 3, 'data': '${_nfc}7f078840$_new'}, {'block': 3, 'data': '${_list}787788c1$_new'},
  ];
  return (lots: [for (var i = 0; i < all.length; i += 16) (keys: const [(_new, 'a')], sector: null, blocks: all.sublist(i, min(i + 16, all.length)))], prepares: true, why: null, notes: const []);
}

/// Makes room for NFC data on a MIFARE Classic card whatever it holds. Only sectors that open and may be written are used, and as few keys change as possible.
Plan _forced(Rec card, List<int> data, List<Rec> Function(List<int>, List<int>) cut, Iterable<String> keys) {
  Plan no(String s) => (lots: const [], prepares: false, why: s, notes: const []);
  final by = {for (final b in recs(card['read'])) b['block'] as int: b}, sectors = card['type'] == 'mifare-mini' ? 5 : 16;
  bool public(int s, String k) => [for (var i = 0; i < 4; i++) by[s * 4 + i]].any((b) => b?['key'] == k && b?['key_type'] == 'a');
  List<int>? rules(int s) { final t = _at(card, s * 4 + 3); return t == null ? null : access(t); }
  bool turns(int s) => const {0, 1, 3, 4}.contains(rules(s)?[3]);
  /// The sector's last block with key A [k]. Its rules change too where the card allows that. A key B that is known stays.
  Rec trailer(int s, String k, String std) {
    final t = by[s * 4 + 3]!['data'] as String, r = rules(s)![3], b = [for (var i = 0; i < 4; i++) by[s * 4 + i]].where((b) => b?['key_type'] == 'b').firstOrNull?['key'] as String? ?? (const {0, 1, 2}.contains(r) ? t.substring(20) : _new);
    return {'block': s * 4 + 3, 'data': '$k${r == 1 || r == 3 ? std : '${t.substring(12, 18)}${std.substring(6)}'}$b'};
  }
  bool room(int s) => by[s * 4 + 3]?['data'] != null && rules(s) != null && [0, 1, 2].every((i) => by[s * 4 + i]?['data'] != null && mayWrite(card, s * 4 + i) != '');
  final ready = [for (var s = 1; s < sectors; s++) if (room(s) && public(s, _nfc)) s], any = [for (var s = 1; s < sectors; s++) if (room(s) && (public(s, _nfc) || turns(s))) s];
  final need = (data.length + 47) ~/ 48, from = ready.length >= need ? ready : any;
  if (from.length < need) return no(any.isEmpty ? 'No sector of this card can be written with the keys known so far' : 'This needs ${data.length} bytes, and the sectors that can be written have room for ${any.length * 48}');
  final use = from.take(need).toList(), turn = [for (final s in use) if (!public(s, _nfc)) s], old = _listed(card) ? [..._at(card, 1)!.skip(2), ..._at(card, 2)!] : null;
  final list = _index([for (var s = 1; s < 16; s++) ...use.contains(s) || ready.contains(s) ? const [3, 0xe1] : old?.sublist(s * 2 - 2, s * 2) ?? const [0, 0]]);
  final t0 = _at(card, 3), marked = t0 != null && t0[9] & 0x80 != 0 && public(0, _list), head = !marked && t0 != null && turns(0);
  // The contents first and the keys last, the first sector's at the very end. A card taken away too early still opens as before.
  final p = lots(card, [...cut(data, [for (final s in use) for (var i = 0; i < 3; i++) s * 4 + i]), ...cut(list, const [1, 2]), for (final s in turn) trailer(s, _nfc, '7f078840'), if (head) trailer(0, _list, '787788c1')], keys: keys);
  final keyed = [if (head) 0, ...turn];
  return (lots: p.lots, prepares: false, why: null, notes: [
    if (keyed.isNotEmpty) 'The keys of ${keyed.length == 1 ? 'sector' : 'sectors'} ${ranges(keyed)} change. Key A becomes the public NFC one, and key B becomes ffffffffffff where it isn’t known. Keys you used there before stop working.',
    for (final x in p.no.entries) '${_blocks(x.value)} can’t be written. ${_them(x.key, x.value.length)}',
    if (!marked && !head || p.no.values.any((l) => l.any((n) => n < 3))) 'The first sector can’t be made ready, so phones may not find the text.',
    if ([for (final l in p.lots) if (l.keys.length > 1) for (final b in l.blocks) b['block'] as int] case final l when l.isNotEmpty) '${_blocks(l)} can only be written with the sector’s other key, which reading doesn’t show. The known keys are tried, and the rest is still written.${l.any((n) => n < 3) ? ' Without blocks 1 and 2, phones may not find the text.' : ''}',
  ]);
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
  if (size == 16 && mayWrite(card, n) == '') return 'The card’s rules let nobody write block $n';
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
  Rec? card;
  Wrote? end;
  List<Lot> plan = const [];
  List<int> message = const [];
  String? why;
  /// What to know before writing, and the same wish done against the app's advice.
  List<String> notes = const [];
  Plan? anyway;
  final keys = <String>{};
  bool prepares = false, writes = false, reads = false, forced = false, shut = false;
  @override
  void dispose() { words.dispose(); number.dispose(); bytes.dispose(); super.dispose(); }

  int get total => plan.fold(0, (n, l) => n + l.blocks.length);
  bool get link { final s = words.text.trim(); return !s.contains(RegExp(r'\s')) && RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*://.+|(mailto|tel|sms|geo):.+|www\..+)$').hasMatch(s); }
  /// Another wish needs another look at the card.
  void fresh() => setState(() { card = why = null; end = null; plan = const []; done = 0; prepares = forced = shut = false; notes = const []; anyway = null; });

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
      final e = await Bench.it.run('rfid.read', args: {if (keys.isNotEmpty) 'keys': keys.toList()});
      if (!mounted) return;
      if (e['result'] != 'done' || e['file'] == null) return setState(() { shut = e['result'] == 'no_key'; why = e['why'] as String? ?? 'No card was read. Press the button and lay one on the reader.'; });
      final s = await Phone.ask<String>('board.card', e['file']);
      await Bench.it.load();
      if (!mounted || s == null) return;
      final k = Rec.from(jsonDecode(s) as Map);
      setState(() {
        card = k;
        if (kind == 1) { final p = nfcPlan(k, message, keys: keys); plan = p.lots; prepares = p.prepares; notes = p.notes; if (p.why != null && k['block_bytes'] == 16) { final f = nfcPlan(k, message, force: true, keys: keys); if (f.why == null) anyway = f; else if (!p.why!.startsWith('This is too')) { why = '${p.why} ${f.why}.'; return; } } why = p.why ?? (plan.isEmpty ? 'The card says exactly this already' : null); return; }
        why = blockWrong(k, n!, hex!);
        if (why == null) plan = lots(k, [{'block': n, 'data': hex}], keys: keys).lots;
        if (why == null && plan.isEmpty) why = 'The block holds exactly this already';
      });
    });
    if (mounted) setState(() => reads = false);
  }

  Future<void> add(String k) async { if (keys.length < 16) keys.add(k); await find(); }

  Future<void> write() async {
    final k = card!, uid = k['uid'] as String, n = plan.first.blocks.first['block'] as int, holds = kind == 2 && k['block_bytes'] == 16 && isTrailer(n), turns = [for (final l in plan) for (final b in l.blocks) if (k['block_bytes'] == 16 && isTrailer(b['block'] as int)) sectorOf(b['block'] as int)]..sort();
    final text = holds ? 'This block holds the keys and rules of sector ${sectorOf(n)}. With a key you forget or a wrong rule, the sector closes for good.\n\nRules: ${taken(k, {'block': n, 'data': plan.first.blocks.first['data']}, const {})[1].says}'
        : prepares ? 'This is a new card. It gets the public NFC keys in ${k['type'] == 'mifare-mini' ? 5 : 16} sectors, so that phones can read it. The key for changing it stays ffffffffffff. Leave the card on the reader until it’s done.'
        : forced ? '${_blocks([for (final l in plan) for (final b in l.blocks) b['block'] as int])} get new contents, and the old ones are overwritten.${turns.isEmpty ? '' : ' That changes the keys of ${turns.length == 1 ? 'sector' : 'sectors'} ${ranges(turns)}. A wrong key or rule can lock a sector for good, so leave the card on the reader until it’s done.'} If the card belongs to a door or a machine, it may stop working there. A copy of the card is kept on this phone.'
        : 'What ${total == 1 ? 'this block holds' : 'those blocks hold'} now is gone afterwards. A copy of the card is kept on this phone.';
    if (!await sure(context, holds ? 'Change the keys of sector ${sectorOf(n)}?' : '${forced ? 'Write anyway' : 'Write ${many(total, 'block')}'} to card $uid?', '$text Only write cards that are yours or yours to test.', 'Write') || !mounted) return;
    setState(() { writes = true; done = 0; end = null; });
    await attempt(context, () async { final r = await writeLots(uid, plan, (d) { if (mounted) setState(() => done = d); }, () => mounted); end = r; done = r.wrote.length; });
    if (mounted) setState(() => writes = false);
  }

  @override
  Widget build(BuildContext context) => BenchPage(title: 'Write a card', needs: 'rfid.write', build: (context, chip, b) {
    final t = context.t, gone = b.parts != null && b.parts!['rfid'] == null, k = card, good = end != null && !writes && done == total, busy = reads || writes;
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
          if (shut && !busy) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 14), child: _KeyField(add)),
          Stage(2, 'What changes', state: k == null ? 'next' : why != null ? 'stop' : good ? 'ok' : 'now', child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(k == null ? 'You see it before anything is written.' : why ?? (prepares ? 'A new card. ${many(total, 'block')}: your data, the list of sectors, and the public NFC keys.' : '${many(total, 'block')}.'), style: sans(14, c: k != null && why != null ? t.stop : t.dim)),
            if (k != null && why == null) for (final x in notes) Padding(padding: const EdgeInsets.only(top: 6), child: Text(x, style: sans(14, c: t.wait))),
            if (anyway != null && !forced && !busy) ...[
              const SizedBox(height: 8), Text('It can still be done. You see what would change before anything is written.', style: sans(14, c: t.dim)), const SizedBox(height: 10),
              Row(children: [Btn('Write anyway', () => setState(() { final p = anyway!; forced = true; plan = p.lots; notes = p.notes; why = plan.isEmpty ? 'The card says exactly this already' : null; }), kind: Kind.outline, icon: LucideIcons.triangleAlert)]),
            ],
            if (k != null && !busy && k['block_bytes'] == 16 && (plan.any((l) => l.keys.length > 1) || recs(k['read']).any((b) => b['key'] == null))) ...[const SizedBox(height: 12), Text('Another key you know', style: sans(13, w: 500, c: t.dim)), const SizedBox(height: 5), _KeyField(add)],
            if (k != null && why == null) for (final x in plan.expand((l) => l.blocks).take(prepares ? 0 : forced ? 12 : 6)) Padding(padding: const EdgeInsets.only(top: 8), child: Text('${x['block']}  was  ${_spaced(recs(k['read']).where((b) => b['block'] == x['block']).firstOrNull?['data'] as String? ?? '')}\n${' ' * '${x['block']}'.length}  new  ${_spaced(x['data'] as String)}', style: mono(k['block_bytes'] == 16 ? 10.5 : 12.5, c: t.ink))),
          ])),
          Stage(3, good ? 'Done' : 'Write and check', last: true, state: good ? 'ok' : writes ? 'now' : end != null ? 'stop' : 'next', child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(good ? '${many(done, 'block')} written and checked.' : end != null && !writes ? '${end!.stop ?? 'None of the known keys may write ${_blocks(end!.shut).toLowerCase()}.'} $done of $total blocks were written.' : writes ? '${onReader(b, '${k!['uid']}')} $done of $total' : 'The board reads each block back after writing. Keys can’t be read back.', style: sans(14, c: t.dim)),
            if (writes) Padding(padding: const EdgeInsets.only(top: 8), child: LinearProgressIndicator(value: total == 0 ? 0 : done / total, minHeight: 3, color: t.ink, backgroundColor: t.p3)),
          ])),
          if (good && kind == 1 && k?['block_bytes'] == 16) const Note('Some phones can’t read MIFARE Classic cards. NTAG cards work with every NFC phone.'),
        ],
      ],
    );
  });
  _NewCardPageState() { kind = 1; }
}
