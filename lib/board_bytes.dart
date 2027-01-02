part of 'board.dart';

/// Some bytes in a row that mean one thing together.
class Bit {
  const Bit(this.name, this.bytes, [this.says]);
  final String name;
  final List<int> bytes;
  final String? says;
}

List<int> unhex(String s) => [for (var i = 0; i + 1 < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)];
String _hex2(Iterable<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
int _num(List<int> b) => b.reversed.fold(0, (n, x) => n * 256 + x);

/// The same bytes as hex, binary or text. A dot stands for what isn't a plain character.
String shown(List<int> b, String as) => switch (as) {
  'bin' => b.map((x) => x.toRadixString(2).padLeft(8, '0')).join(' '),
  'text' => String.fromCharCodes(b.map((x) => x >= 32 && x < 127 ? x : 46)),
  _ => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join(' '),
};
const _forms = {'hex': 'Hex', 'bin': 'Binary', 'text': 'Text'};

// ---------- cards ----------

/// Which keys may do what, from the three access bits of a block. Null when the card would refuse the bytes.
List<int>? access(List<int> t) {
  final c1 = t[7] >> 4, c2 = t[8] & 15, c3 = t[8] >> 4;
  if (t[6] != ((~c2 & 15) << 4 | ~c1 & 15) || t[7] & 15 != ~c3 & 15) return null;
  return [for (var i = 0; i < 4; i++) (c1 >> i & 1) << 2 | (c2 >> i & 1) << 1 | c3 >> i & 1];
}
const _data = {
  0: 'Key A or B reads and writes', 2: 'Key A or B reads, nobody writes', 4: 'Key A or B reads, key B writes', 6: 'Key A or B reads and counts down, key B writes',
  1: 'Key A or B reads and counts down, nobody writes', 3: 'Key B reads and writes', 5: 'Key B reads, nobody writes', 7: 'Closed for good',
};
const _rules = {
  0: 'Key A changes the keys. The rules are fixed', 2: 'Keys and rules are fixed', 4: 'Key B changes the keys. The rules are fixed', 6: 'Keys and rules are fixed',
  1: 'Key A changes keys and rules', 3: 'Key B changes keys and rules', 5: 'Key B changes the rules. The keys are fixed', 7: 'Keys and rules are fixed',
};

List<int>? _at(Rec card, int block) { final d = recs(card['read']).where((b) => b['block'] == block).firstOrNull?['data'] as String?; return d == null ? null : unhex(d); }

/// The list of what each sector is for (MAD), if its check sum is right.
bool _listed(Rec card) {
  final a = _at(card, 1), b = _at(card, 2), t = _at(card, 3);
  if (card['block_bytes'] != 16 || a == null || b == null || t == null || t[9] & 0x80 == 0) return false;
  var c = 0xc7;
  for (final x in [...a.skip(1), ...b]) { c ^= x; for (var i = 0; i < 8; i++) { c = c & 0x80 != 0 ? (c << 1 ^ 0x1d) & 255 : c << 1 & 255; } }
  return c == a[0];
}

/// The NFC message on a card (NDEF) and the blocks it lies in.
({List<int> bytes, Set<int> blocks})? message(Rec card) {
  final where = <int>[], classic = card['block_bytes'] == 16;
  if (classic) {
    // Some cards are sold with a wrong check sum in the list. Where sector 0 has the list's public key, the sectors with the NFC key are what counts.
    final by = {for (final b in recs(card['read'])) b['block']: b['key_type'] == 'a' ? b['key'] : null}, t = _at(card, 3), sure = _listed(card);
    if (!sure && (t == null || t[9] & 0x80 == 0 || by[3] != _list)) return null;
    final l = sure ? [..._at(card, 1)!.skip(2), ..._at(card, 2)!] : [for (var s = 1; s < 16; s++) ...by[s * 4] == _nfc ? const [3, 0xe1] : const [0, 0]];
    for (var s = 1; s < 16; s++) { if (l[s * 2 - 2] == 3 && l[s * 2 - 1] == 0xe1) where.addAll([s * 4, s * 4 + 1, s * 4 + 2]); }
  } else {
    final c = _at(card, 3);
    if (c == null || c[0] != 0xe1) return null;
    for (var p = 4; p < 4 + c[2] * 2; p++) { where.add(p); }
  }
  final all = <int>[], of = <int>[];
  for (final b in where) { final d = _at(card, b); if (d == null) break; all.addAll(d); of.addAll([for (final _ in d) b]); }
  for (var i = 0; i < all.length;) {
    final kind = all[i++];
    if (kind == 0) continue;
    if (kind == 0xfe || i >= all.length) return null;
    var n = all[i++];
    if (n == 255) { if (i + 2 > all.length) return null; n = all[i] << 8 | all[i + 1]; i += 2; }
    if (i + n > all.length) return null;
    if (kind == 3) return n == 0 ? null : (bytes: all.sublist(i, i + n), blocks: of.sublist(i, i + n).toSet());
    i += n;
  }
  return null;
}

/// What one block of a card is for, in a few words. Null when its bytes don't tell.
String? blockName(Rec card, int n, Set<int> nfc) {
  final d = _at(card, n);
  if (d == null) return null;
  if (card['block_bytes'] == 16) {
    if (n == 0) return 'The maker’s block';
    if (isTrailer(n)) return 'Keys and access rules';
    if (n < 3 && _listed(card)) return 'List of what each sector is for';
    if (_counter(d)) return 'A number, stored three times: ${_num(d.sublist(0, 4)).toSigned(32)}';
  } else {
    final last = switch (card['type']) { 'ntag213' => 39, 'ntag215' => 129, 'ntag216' => 225, _ => 0 };
    if (n < 2) return 'ID'; if (n == 2) return 'ID check and locks'; if (n == 3) return d[0] == 0xe1 ? 'Mark for NFC data' : 'Bits that can only be set once';
    if (last > 0 && n > last) return const ['More locks', 'Settings', 'Settings', 'Password, never readable', 'Password answer, never readable'][min(n - last - 1, 4)];
  }
  return nfc.contains(n) ? 'NFC data' : null;
}
bool _counter(List<int> d) => d[12] == d[14] && d[13] == d[15] && d[12] ^ d[13] == 255 && [for (var i = 0; i < 4; i++) d[i] == d[i + 8] && d[i] ^ d[i + 4] == 255].every((x) => x);

/// The bytes of one block, taken apart. Only names what the bytes or the card's standard say for certain.
List<Bit> taken(Rec card, Rec x, Set<int> nfc) {
  final n = x['block'] as int, d = unhex(x['data'] as String), id = unhex(card['uid'] as String);
  if (card['block_bytes'] == 16 && d.length == 16) {
    if (n == 0) {
      if (_hex2(d.take(id.length)) != card['uid']) return [Bit('Maker’s data', d)];
      final check = d[0] ^ d[1] ^ d[2] ^ d[3];
      return [Bit('ID', d.sublist(0, id.length)), if (id.length == 4) Bit('ID check', d.sublist(4, 5), check == d[4] ? 'Fits the ID' : 'Doesn’t fit the ID'), Bit('Maker’s data', d.sublist(id.length == 4 ? 5 : id.length))];
    }
    if (isTrailer(n)) {
      final a = access(d), size = n < 128 ? 1 : 5, first = n - (n < 128 ? 3 : 15), open = a != null && const {0, 1, 2}.contains(a[3]);
      String of(int i) => size == 1 ? 'Block ${first + i}' : 'Blocks ${first + i * 5} to ${first + i * 5 + 4}';
      // With these rules key B is readable, and the card then doesn't accept it as a key.
      String who(String s) => open ? s.replaceAll('Key A or B', 'Key A').replaceAll(', key B writes', ', nobody writes').replaceAll(RegExp(r'^Key B.*'), 'Closed') : s;
      return [
        Bit('Key A', d.sublist(0, 6), x['key_type'] == 'a' && x['key'] != null ? 'The card always hides it as zeros. ${x['key']} opened this sector' : 'The card always hides it as zeros'),
        Bit('Access rules', d.sublist(6, 9), a == null ? 'These bytes don’t fit together' : [for (var i = 0; i < 3; i++) '${of(i)}: ${who(_data[a[i]]!)}.', '${_rules[a[3]]!}.'].join('\n')),
        Bit('Free byte', d.sublist(9, 10), n == 3 && _listed(card) ? 'Says that a sector list follows the maker’s block' : null),
        Bit(open ? 'Key B, readable' : 'Key B', d.sublist(10), open ? 'With these rules it’s only data, not a key' : d.skip(10).every((b) => b == 0) ? 'Hidden as zeros' : null),
      ];
    }
    if (n < 3 && _listed(card)) {
      String use(int a, int b) => a == 3 && b == 0xe1 ? 'NFC data' : a == 0 && b == 0 ? 'free' : _hex2([b, a]);
      String l(int from, int sector) => [for (var i = from; i < 16; i += 2) 'Sector ${sector + (i - from) ~/ 2}: ${use(d[i], d[i + 1])}'].join('\n');
      return n == 1 ? [Bit('Check sum', d.sublist(0, 1), 'Fits the list'), Bit('Info', d.sublist(1, 2)), Bit('Used for', d.sublist(2), l(2, 1))] : [Bit('Used for', d, l(0, 8))];
    }
    if (_counter(d)) return [Bit('Number', d.sublist(0, 4), '${_num(d.sublist(0, 4)).toSigned(32)}'), Bit('Inverted', d.sublist(4, 8), 'Fits'), Bit('Again', d.sublist(8, 12), 'Fits'), Bit('Address', d.sublist(12), '${d[12]}')];
  } else if (d.length == 4) {
    if (n == 0) return [Bit('ID, first part', d.sublist(0, 3)), Bit('Check', d.sublist(3), d[3] == 0x88 ^ d[0] ^ d[1] ^ d[2] ? 'Fits the ID' : 'Doesn’t fit the ID')];
    if (n == 1) return [Bit('ID, second part', d)];
    if (n == 2) { final u = _at(card, 1); return [Bit('Check', d.sublist(0, 1), u == null ? null : d[0] == u[0] ^ u[1] ^ u[2] ^ u[3] ? 'Fits the ID' : 'Doesn’t fit the ID'), Bit('Maker’s byte', d.sublist(1, 2)), Bit('Locks', d.sublist(2), d[2] == 0 && d[3] == 0 ? 'Nothing is locked here' : 'Some of the first pages are locked for good')]; }
    if (n == 3 && d[0] == 0xe1) return [Bit('NFC mark', d.sublist(0, 1)), Bit('Version', d.sublist(1, 2), '${d[1] >> 4}.${d[1] & 15}'), Bit('Room', d.sublist(2, 3), '${d[2] * 8} bytes'), Bit('Access', d.sublist(3), switch (d[3]) { 0 => 'Everyone reads and writes', 15 => 'Everyone reads, nobody writes', _ => null })];
  }
  return [Bit(blockName(card, n, nfc) ?? 'Contents', d)];
}

// ---------- messages ----------

const _types = {1: 'Command, from the phone', 2: 'Answer', 3: 'Event', 0x10: 'Radio frame', 0x11: 'Samples', 0x7f: 'Log text'};

/// A message from or to the board, taken apart as firmware/PROTOCOL.md describes it.
List<Bit> opened(List<int> b) {
  if (b.length < 8) return [Bit('Bytes', b)];
  final p = b.sublist(4, b.length - 4);
  return [
    Bit('Format', b.sublist(0, 1), 'Version ${b[0]}'), Bit('Kind', b.sublist(1, 2), _types[b[1]] ?? 'Unknown'), Bit('Number', b.sublist(2, 4), '${_num(b.sublist(2, 4))}'),
    if (b[1] == 0x10 && p.length >= 16) ...[
      Bit('Radio', p.sublist(0, 1), switch (p[0]) { 1 => 'Wi-Fi', 2 => 'Zigbee or Thread', _ => 'Unknown' }), Bit('Channel', p.sublist(1, 2), '${p[1]}'), Bit('Signal', p.sublist(2, 3), '${p[2].toSigned(8)} dBm'),
      Bit('Marks', p.sublist(3, 4), [if (p[3] & 1 != 0) 'cut short', if (p[3] & 2 != 0) 'sent by the board', if (p[3] & 3 == 0) 'none'].join(', ')),
      Bit('Radio’s clock', p.sublist(4, 12), '${(_num(p.sublist(4, 12)) / 1e6).toStringAsFixed(6)} s'), Bit('Length in the air', p.sublist(12, 14), '${_num(p.sublist(12, 14))} bytes'), Bit('Length here', p.sublist(14, 16), '${_num(p.sublist(14, 16))} bytes'), Bit('The frame', p.sublist(16)),
    ] else if (b[1] == 0x11 && p.length >= 40) ...[
      Bit('Source', p.sublist(0, 1), '${p[0]}'), Bit('Form', p.sublist(1, 2), switch (p[1]) { 1 => 'Spectrum', 2 => 'Raw samples', _ => 'Unknown' }), Bit('Marks', p.sublist(2, 4), [if (p[2] & 1 != 0) 'too strong to measure', if (p[2] & 2 != 0) 'one before was skipped', if (p[2] & 3 == 0) 'none'].join(', ')),
      Bit('Snapshot', p.sublist(4, 8), '${_num(p.sublist(4, 8))}'), Bit('Source’s clock', p.sublist(8, 16), '${(_num(p.sublist(8, 16)) / 1e6).toStringAsFixed(6)} s'), Bit('Center', p.sublist(16, 24), mhz(_num(p.sublist(16, 24)))), Bit('Samples a second', p.sublist(24, 28), '${_num(p.sublist(24, 28))}'),
      Bit('Values in all', p.sublist(28, 32), '${_num(p.sublist(28, 32))}'), Bit('First one here', p.sublist(32, 36), '${_num(p.sublist(32, 36))}'), Bit('Values here', p.sublist(36, 40), '${_num(p.sublist(36, 40))}'), Bit('The values', p.sublist(40)),
    ] else Bit('Contents', p),
    Bit('Check sum', b.sublist(b.length - 4), 'CRC-32'),
  ];
}

/// The fields of a JSON message, such as lab.open.
List<(String, String)> fields(String json) {
  final out = <(String, String)>[];
  void walk(String at, Object? v) {
    if (out.length > 200) return;
    if (v is Map) { for (final e in v.entries) { walk(at.isEmpty ? '${e.key}' : '$at.${e.key}', e.value); } }
    else if (v is List && v.any((x) => x is Map)) { for (final (i, x) in v.indexed) { walk('$at.$i', x); } }
    else { out.add((at, v is List ? v.join(', ') : '$v')); }
  }
  try { final v = jsonDecode(json); if (v is Map) walk('', v); } on FormatException { return const []; }
  return out;
}

/// Named bytes, one under the other.
class Bits extends StatelessWidget {
  const Bits(this.l, this.as, {super.key});
  final List<Bit> l;
  final String as;
  @override
  Widget build(BuildContext context) {
    final t = context.t;
    return SelectionArea(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final (i, b) in l.indexed) Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8), decoration: i == 0 ? null : BoxDecoration(border: Border(top: BorderSide(color: t.line, width: .8))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${b.name}, ${many(b.bytes.length, 'byte')}', style: sans(13, c: t.dim)),
          // A long one would make the page slow.
          if (b.bytes.isNotEmpty) Text('${shown(b.bytes.take(1024).toList(), as)}${b.bytes.length > 1024 ? ' …' : ''}', style: mono(13.5, c: t.ink)),
          if (b.says != null) Text(b.says!, style: sans(13.5, c: t.ink)),
        ]),
      ),
    ]));
  }
}
