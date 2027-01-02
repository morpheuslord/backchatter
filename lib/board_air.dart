part of 'board.dart';

const _chans = {1: '1', 2: '2', 3: '3', 4: '4', 5: '5', 6: '6', 7: '7', 8: '8', 9: '9', 10: '10', 11: '11', 12: '12', 13: '13'};
final _mac = RegExp(r'^([0-9a-f]{2}:){5}[0-9a-f]{2}$'), _hex = RegExp(r'^([0-9a-f]{2})*$');
/// What someone typed or pasted as bytes, without the spaces and colons. Null if it isn't bytes.
String? bytesOf(String s) { final v = s.toLowerCase().replaceAll(RegExp(r'0x|[\s:,-]'), ''); return _hex.hasMatch(v) ? v : null; }
/// Bytes as words where they are words.
String? wordsOf(String hex) {
  final l = [for (var i = 0; i + 1 < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)];
  while (l.isNotEmpty && l.last == 0) { l.removeLast(); }
  return l.isNotEmpty && l.every((c) => c > 31 && c < 127) ? String.fromCharCodes(l) : null;
}
String _spaced(String hex) => [for (var i = 0; i < hex.length; i += 2) hex.substring(i, min(i + 2, hex.length))].join(' ');
Widget _label(BuildContext c, String s, Widget child) => Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 0), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [Text(s, style: sans(13, w: 500, c: c.t.dim)), const SizedBox(height: 5), child]));
Widget _level(BuildContext c, Rec n) => n['level'] == null ? const SizedBox() : Row(mainAxisSize: MainAxisSize.min, spacing: 8, children: [Text('${n['level']}', style: mono(13, c: c.t.dim)), strength(c, n['level'] as num)]);

// ---------- Wi-Fi ----------

/// Who uses which network, heard from their own frames.
class WifiDevicesPage extends StatelessWidget {
  const WifiDevicesPage({super.key});

  @override
  Widget build(BuildContext context) => BenchPage(title: 'Wi-Fi devices', needs: 'wifi.devices', build: (context, chip, b) {
    final t = context.t, l = b.devices.values.toList()..sort((x, y) => (y['level'] as int? ?? -200) - (x['level'] as int? ?? -200));
    final nets = [for (final n in b.nets.values) if (n['wifi'] == true) n]..sort((x, y) => (y['level'] as int) - (x['level'] as int));
    final by = <String?, List<Rec>>{for (final n in nets) n['key'] as String: []};
    for (final d in l) { (by[d['net']] ??= []).add(d); }
    final on = b.runsOne({'wifi.devices'});
    Widget row(Rec d) { final asks = (d['asks'] as List? ?? const []).cast<String>(); return Line(
      icon: LucideIcons.laptop, title: d['key'] as String, data: true, lines: 2,
      sub: [if (d['random'] == true) 'Made-up address', if (asks.isNotEmpty) 'looks for ${asks.map((a) => '“$a”').join(', ')}' else '${many(d['frames'] as int? ?? 0, 'frame')}, channel ${d['channel']}'].join(', '),
      end: _level(context, d), onTap: () => _open(context, d),
    ); }
    return Page(
      title: 'Wi-Fi devices', actions: [chip], bottom: _bar(context, [_go(context, 'Find devices', () => b.start('wifi.devices'))]),
      children: [
        if (!on) ?_ended(context, {'wifi.devices'}),
        _draw(150, _Hop(false, on ? b.progress['channel'] as int? ?? 0 : 0, nets, t), '${many(l.length, 'device')}, ${many(nets.length, 'network')}'),
        Totals([('Devices', '${l.length}'), ('Networks', '${nets.length}'), ('Frames', '${b.progress['heard'] ?? 0}')]),
        if (l.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Text(on ? 'Devices show up when they send something.' : 'The board listens for phones, laptops and other things, and which network each one uses.', textAlign: TextAlign.center, style: sans(14, c: t.dim))),
        for (final MapEntry(key: k, value: v) in by.entries) if (v.isNotEmpty && k != null) ...[Head(b.nets[k] == null ? k : _called(b.nets[k]!), note: '${v.length}'), for (final d in v) row(d)],
        if (by[null] case final v? when v.isNotEmpty) ...[Head('Not seen on a network', note: '${v.length}'), for (final d in v) row(d)],
      ],
    );
  });

  void _open(BuildContext context, Rec d) => sheet(context, 'Device', (c) => [
    Facts([
      ('Address', d['key'] as String), ('Kind', d['random'] == true ? 'Made up by the device. Most phones do this and change it' : 'Given by its maker'),
      ('Network', d['net'] == null ? null : _called(Bench.it.nets[d['net']] ?? {'name': d['net']})), ('Channel', '${d['channel']}'), ('Signal', d['level'] == null ? null : '${d['level']} dBm'), ('Looks for', (d['asks'] as List? ?? const []).join(', ')),
    ]),
    const SizedBox(height: 8),
    Line(icon: LucideIcons.radar, title: 'Listen to this device only', sub: 'Monitor mode on channel ${d['channel']}', onTap: () { Navigator.pop(c); context.go(MonitorPage(address: d['key'] as String, channel: d['channel'] as int)); }),
  ]);
}

/// Everything in the air on one channel, or on all of them in turn.
class MonitorPage extends StatefulWidget {
  const MonitorPage({super.key, this.address, this.channel});
  final String? address;
  final int? channel;
  @override
  State<MonitorPage> createState() => _MonitorPageState();
}

class _MonitorPageState extends State<MonitorPage> {
  late int channel = widget.channel ?? 0;
  late final address = TextEditingController(text: widget.address);
  final kinds = {'mgmt', 'data', 'ctrl'};
  @override
  void dispose() { address.dispose(); super.dispose(); }

  Future<void> start() async {
    final a = address.text.trim().toLowerCase();
    if (a.isNotEmpty && !_mac.hasMatch(a)) return context.say('An address looks like 02:00:00:aa:00:01');
    await Bench.it.start('wifi.monitor', name: a.isEmpty ? 'Wi-Fi monitor' : a, args: {if (channel > 0) 'channel': channel, if (kinds.length < 3) 'kinds': kinds.toList(), if (a.isNotEmpty) 'address': a});
  }

  @override
  Widget build(BuildContext context) => BenchPage(title: 'Monitor mode', needs: 'wifi.monitor', build: (context, chip, b) {
    final p = b.progress, on = b.runsOne({'wifi.monitor'});
    return Page(title: 'Monitor mode', actions: [chip], bottom: _bar(context, [_go(context, 'Listen', start)]), children: on ? [
      Totals([('Channel', '${p['channel'] ?? '…'}'), ('Kept', '${b.job['frames'] ?? 0}'), ('Per second', '${p['fps'] ?? 0}')]),
      ..._frames(context),
    ] : [
      ?_ended(context, {'wifi.monitor'}),
      const Head('Channel', top: 12), Chips({0: 'All, in turn', ..._chans}, channel, (v) => setState(() => channel = v)),
      const Head('Keep'),
      for (final (k, name, tells) in const [('mgmt', 'Network upkeep', 'Names, joining and leaving'), ('data', 'Data', 'Mostly encrypted'), ('ctrl', 'Acknowledgements', 'Short, and very many')])
        Line(title: name, sub: tells, end: Toggle(kinds.contains(k), (v) => setState(() { if (v) { kinds.add(k); } else if (kinds.length > 1) { kinds.remove(k); } }), name: name)),
      _label(context, 'Only this device or network', Field(controller: address, hint: 'Any. Or 02:00:00:aa:00:01', data: true)),
      const Note('The board only listens here. The file opens in Wireshark and can hold other people’s frames, so keep it to places where you may test.'),
      ..._captures(context, end: '.pcap'),
    ]);
  });
}

/// The three things the board can send over Wi-Fi.
class SendPage extends StatefulWidget {
  const SendPage({super.key});
  @override
  State<SendPage> createState() => _SendPageState();
}

class _SendPageState extends State<SendPage> {
  static const _kinds = ['probe', 'beacon', 'raw'];
  int tab = 0, channel = 6, count = 10, every = 100;
  final name = TextEditingController(), target = TextEditingController(), frame = TextEditingController();
  @override
  void dispose() { for (final c in [name, target, frame]) { c.dispose(); } super.dispose(); }

  Future<void> start() async {
    final n = name.text, to = target.text.trim().toLowerCase(), f = bytesOf(frame.text);
    if (utf8.encode(n).length > 32) return context.say('A network name has at most 32 bytes');
    if (tab == 1 && n.isEmpty) return context.say('Give the network a name');
    if (tab == 2 && (f == null || f.length < 48 || f.length > 2800)) return context.say('A frame has 24 to 1,400 bytes, written as 0 to 9 and a to f');
    if (tab == 2 && !_mac.hasMatch(to)) return context.say('Say who it is for, such as 02:00:00:aa:00:01');
    if (tab == 0 && to.isNotEmpty && !_mac.hasMatch(to)) return context.say('An address looks like 02:00:00:aa:00:01');
    final go = await sheet<bool>(context, 'Send ${many(count, 'frame')} on channel $channel?', (c) => [
      _say(c, '${switch (tab) { 0 => n.isEmpty ? 'Asks every network nearby to say who it is.' : 'Asks for “$n”.', 1 => 'Announces an open network called “$n”. Nobody can join it.', _ => 'Sends your frame to $to.' }} It goes out under the board’s own address, and takes about ${span(max(1, count * every ~/ 1000))}.', top: 0),
      _say(c, _yours, top: 4),
      Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 4), child: Row(children: [Btn('Send', () => Navigator.pop(c, true), icon: LucideIcons.send, wide: true)])),
    ]);
    if (go != true || !mounted) return;
    await attempt(context, () => Bench.it.start('wifi.send', name: switch (tab) { 0 => 'Who is there', 1 => n, _ => 'Own frame' }, args: {
      'kind': _kinds[tab], 'channel': channel, 'count': count, 'every_ms': every, if (tab < 2 && n.isNotEmpty) 'ssid': n, if (tab != 1 && to.isNotEmpty) 'target': to, if (tab == 2) 'frame': f,
    }));
  }

  @override
  Widget build(BuildContext context) => BenchPage(title: 'Send packets', needs: 'wifi.send', build: (context, chip, b) {
    final p = b.progress, on = b.runsOne({'wifi.send'}), sent = p['sent'] as int? ?? 0;
    return Page(title: 'Send packets', actions: [chip], bottom: _bar(context, [Btn('Send', start, icon: LucideIcons.send, wide: true, busy: b.busy)]), children: on ? [
      Totals([('Sent', '$sent'), ('Didn’t go out', '${p['unsent'] ?? 0}'), ('Heard back', '${max(0, (b.job['frames'] as int? ?? 0) - sent)}')]),
      ..._frames(context),
    ] : [
      Tabs(const [('Ask', null), ('Announce', null), ('Own frame', null)], tab, (i) => setState(() => tab = i)),
      _say(context, switch (tab) { 0 => 'Asks who is there. Networks answer, hidden ones only to their own name.', 1 => 'Shows up as an open network on phones nearby. Good to see which ones would try to join a name they know.', _ => 'Any beacon, probe, public action or plain data frame. The board refuses frames that throw devices off a network.' }, top: 12),
      if (tab < 2) _label(context, tab == 0 ? 'Network name' : 'Name to announce', Field(controller: name, hint: tab == 0 ? 'Any network' : 'Test network')),
      if (tab == 2) _label(context, 'Frame, without its checksum', Field(controller: frame, hint: '08 01 …', data: true, lines: 6)),
      if (tab != 1) _label(context, 'For', Field(controller: target, hint: tab == 0 ? 'Everyone. Or 02:00:00:aa:00:01' : '02:00:00:aa:00:01', data: true)),
      const Head('Channel'), Chips(_chans, channel, (v) => setState(() => channel = v)),
      const Head('How many'), Chips(const {1: '1', 10: '10', 50: '50', 200: '200', 500: '500'}, count, (v) => setState(() { count = v; if (count * every > 60000) every = 100; })),
      const Head('How often'), Chips({20: '50 a second', 100: '10 a second', if (count <= 200) 250: '4 a second', if (count <= 50) 1000: '1 a second'}, every, (v) => setState(() => every = v)),
      ?_ended(context, {'wifi.send'}),
      const Note('$_yours The frames and every answer are kept as a file for Wireshark.'),
    ]);
  });
}

// ---------- Bluetooth ----------

/// Names from the public list of the Bluetooth group.
const _uuids = {
  '1800': 'General access', '1801': 'General attributes', '180a': 'Device information', '180d': 'Heart rate', '180f': 'Battery', '1812': 'Keyboard, mouse or remote', '1809': 'Thermometer', '181a': 'Environment', '1816': 'Cycling speed', '1818': 'Cycling power', '1826': 'Fitness machine', '1802': 'Immediate alert', '1803': 'Link loss', '1804': 'Signal strength', '1805': 'Time', '110b': 'Sound', '184e': 'Sound (LE Audio)', '1844': 'Volume',
  'feaa': 'Eddystone beacon', 'fd5a': 'Samsung SmartTag', 'feed': 'Tile', 'fe2c': 'Google Fast Pair', 'fcf1': 'Google', 'fd6f': 'Exposure notification', 'fe59': 'Nordic firmware update', '6e400001-b5a3-f393-e0a9-e50e24dcca9e': 'Serial port (Nordic)',
  '2a00': 'Name', '2a01': 'Looks like', '2a04': 'Connection wishes', '2a05': 'Service changed', '2a19': 'Battery level', '2a23': 'System ID', '2a24': 'Model', '2a25': 'Serial number', '2a26': 'Firmware', '2a27': 'Hardware', '2a28': 'Software', '2a29': 'Maker', '2a37': 'Heart rate', '2a38': 'Worn on', '2a4d': 'Key reports', '2a50': 'Product ID', '2aa6': 'Address resolution',
};
String uuidName(String u) => _uuids[u] ?? (u.length > 8 ? 'The maker’s own' : 'Not in our list');
String _bleName(Rec d) {
  final f = Rec.from(d['fields'] as Map? ?? const {});
  return d['name'] as String? ?? (f['apple'] as String?) ?? (f['beacon'] as String?) ?? (d['tag'] == true ? '${d['maker']} tracker' : d['maker'] != null ? '${d['maker']} device' : 'No name');
}
String _bleSays(Rec d) {
  final s = [for (final u in d['services'] as List? ?? const []) if (_uuids[u] != null) _uuids[u]!];
  return [if (s.isNotEmpty) s.take(3).join(', ') else if (d['company'] != null) 'Company ${d['company']}', if (d['reads'] == true) 'accepts connections'].join(', ');
}

class BlePage extends StatefulWidget {
  const BlePage({super.key});
  @override
  State<BlePage> createState() => _BlePageState();
}

class _BlePageState extends State<BlePage> {
  bool active = true;
  @override
  Widget build(BuildContext context) => BenchPage(title: 'Bluetooth devices', needs: 'ble.scan', build: (context, chip, b) {
    final t = context.t, l = b.ble.values.toList()..sort((x, y) => (y['level'] as int) - (x['level'] as int)), on = b.runsOne({'ble.scan'}), names = l.where((d) => d['name'] != null).length;
    return Page(title: 'Bluetooth devices', actions: [chip], bottom: _bar(context, [_go(context, 'Find devices', () => b.start('ble.scan', args: {'active': active}))]), children: [
      if (!on) ?_ended(context, {'ble.scan', 'ble.read'}),
      if (!on) Line(title: 'Ask each one for its name', sub: active ? 'The board sends a short question to each' : 'The board only listens. Fewer names', end: Toggle(active, (v) => setState(() => active = v), name: 'Ask each one for its name')),
      Totals([('Devices', '${l.length}'), ('With a name', '$names'), ('Connectable', '${l.where((d) => d['reads'] == true).length}')]),
      for (final d in l) Line(icon: d['tag'] == true ? LucideIcons.tag : LucideIcons.bluetooth, title: _bleName(d), sub: b.gave[d['key']] != null ? '${many(b.gave[d['key']]!, 'value')} readable without pairing' : _bleSays(d).isEmpty ? d['key'] as String : _bleSays(d), subColor: b.gave[d['key']] != null ? t.wait : null, lines: 1, end: _level(context, d), onTap: () => context.go(BleDevicePage(d['key'] as String))),
      if (l.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Text('Headphones, watches, sensors, beacons and trackers show up here. Classic Bluetooth isn’t heard, only the low energy kind. Open one and read it to see what it gives away without pairing.', textAlign: TextAlign.center, style: sans(14, c: t.dim))),
    ]);
  });
}

/// One device: what it broadcasts, and what it lets the board read.
class BleDevicePage extends StatefulWidget {
  const BleDevicePage(this.id, {super.key});
  final String id;
  @override
  State<BleDevicePage> createState() => _BleDevicePageState();
}

class _BleDevicePageState extends State<BleDevicePage> {
  /// Kept here, because the board's list goes away with the connection.
  Rec d = const {};
  bool mine = false;

  Future<void> read() async {
    mine = true;
    await Bench.it.start('ble.read', name: _bleName(d), args: {'address': widget.id, 'addr_type': d['type']});
  }

  @override
  Widget build(BuildContext context) => BenchPage(title: 'Bluetooth device', needs: 'ble.read', build: (context, chip, b) {
    d = b.ble[widget.id] ?? d;
    final f = Rec.from(d['fields'] as Map? ?? const {}), gatt = mine ? recs(b.s['gatt']) : const <Rec>[], on = b.runsOne({'ble.read'});
    if (d.isEmpty) return Page(title: 'Bluetooth device', actions: [chip], children: const [Empty(LucideIcons.bluetooth, 'Not heard any more', 'Find devices again.')]);
    final open = gatt.where((g) => g['what'] == 'value').length, shut = gatt.where((g) => g['what'] == 'refused').length;
    if (open > 0) b.gave[widget.id] = open;
    return Page(title: _bleName(d), actions: [chip], bottom: _bar(context, [_go(context, 'Read it', d['reads'] == true ? read : null, icon: LucideIcons.bookOpen)]), children: [
      Facts([
        ('Address', widget.id), ('Kind', d['type'] == 'public' ? 'Given by its maker' : 'Made up, and may change'), ('Signal', '${d['level']} dBm'), ('Sends at', d['tx'] == null ? null : '${d['tx']} dBm'), ('Company', [?d['maker'], ?d['company']].join(', ')),
        ('Offers', (d['services'] as List? ?? const []).map((u) => uuidName('$u') == 'Not in our list' ? '$u' : uuidName('$u')).join(', ')), for (final e in f.entries) (e.key == 'uuid' ? 'Beacon ID' : '${e.key[0].toUpperCase()}${e.key.substring(1).replaceAll('_', ' ')}', '${e.value}'),
      ], first: true),
      if (mine && !on) ?_ended(context, {'ble.read'}),
      if (d['reads'] != true) const Note('This one only broadcasts. There is nothing to connect to.')
      else if (gatt.isEmpty) Note(on ? 'Connecting. This takes up to 10 seconds.' : 'Reading connects to the device for a moment and changes nothing on it. $_yours'),
      if (!on && open > 0) Note('${many(open, 'value')} could be read without pairing, by anyone nearby.${shut > 0 ? ' It kept $shut closed.' : ''}', state: 'wait', icon: LucideIcons.lockOpen),
      for (final g in gatt) ?switch (g['what']) {
        'service' => Head(uuidName('${g['uuid']}'), note: '${g['uuid']}'.length > 8 ? null : '${g['uuid']}'),
        'characteristic' => Line(title: uuidName('${g['uuid']}'), sub: '${'${g['uuid']}'.length > 8 ? '${g['uuid']}\n' : ''}${(g['can'] as List).map((c) => '$c'.replaceAll('_', ' ')).join(', ')}', lines: 1),
        'value' => Padding(padding: const EdgeInsets.fromLTRB(28, 8, 16, 8), child: SelectableText(_value(gatt, g), style: mono(13.5, c: context.t.ink))),
        'refused' => Padding(padding: const EdgeInsets.fromLTRB(28, 8, 16, 8), child: Text('It didn’t let us read this', style: sans(13, c: context.t.dim))),
        _ => null,
      },
      const Head('What it broadcasts'),
      for (final (n, k) in const [('First message', 'data'), ('Answer', 'answer')]) if (d[k] != null) Padding(padding: const EdgeInsets.fromLTRB(16, 2, 16, 10), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(n, style: sans(13, c: context.t.dim)), const SizedBox(height: 3), SelectableText(_spaced(d[k] as String), style: mono(13, c: context.t.ink))])),
    ]);
  });

  String _value(List<Rec> l, Rec g) {
    final hex = g['data'] as String? ?? '', of = l.lastWhere((c) => c['what'] == 'characteristic' && c['handle'] == g['handle'], orElse: () => const {});
    if (of['uuid'] == '2a19' && hex.length == 2) return '${int.parse(hex, radix: 16)} %';
    return hex.isEmpty ? 'Empty' : wordsOf(hex) ?? _spaced(hex);
  }
}

/// How many bytes a broadcast takes, and why it can't go out. 31 is all there is.
(int, String?) broadcast({required String name, required List<String> services, required String data}) {
  final n = 3 + (services.isEmpty ? 0 : 2 + 2 * services.length) + (data.isEmpty ? 0 : 4 + data.length ~/ 2) + (name.isEmpty ? 0 : 2 + utf8.encode(name).length);
  return (n, name.isEmpty && services.isEmpty && data.isEmpty ? 'Fill in a name or some data' : n > 31 ? 'That is $n bytes, and a broadcast has 31' : null);
}

class BroadcastPage extends StatefulWidget {
  const BroadcastPage({super.key});
  @override
  State<BroadcastPage> createState() => _BroadcastPageState();
}

class _BroadcastPageState extends State<BroadcastPage> {
  final name = TextEditingController(text: 'Backchatter'), data = TextEditingController(), raw = TextEditingController();
  final services = <String>{};
  int tab = 0, every = 500;
  @override
  void dispose() { for (final c in [name, data, raw]) { c.dispose(); } super.dispose(); }

  Future<void> start() async {
    final v = bytesOf((tab == 0 ? data : raw).text);
    if (v == null) return context.say('Bytes are written as 0 to 9 and a to f, two for each');
    if (tab == 1 && (v.isEmpty || v.length > 62)) return context.say('A whole broadcast has 1 to 31 bytes');
    if (tab == 0) { final why = broadcast(name: name.text, services: services.toList(), data: v).$2; if (why != null) return context.say(why); }
    await Bench.it.start('ble.advertise', name: tab == 0 && name.text.isNotEmpty ? '“${name.text}”' : 'your own bytes', args: {
      if (tab == 1) 'raw': v else ...{if (name.text.isNotEmpty) 'name': name.text, if (services.isNotEmpty) 'services': services.toList(), if (v.isNotEmpty) 'data': v}, 'every_ms': every,
    });
  }

  @override
  Widget build(BuildContext context) => BenchPage(title: 'Bluetooth broadcast', needs: 'ble.advertise', build: (context, chip, b) {
    final on = b.runsOne({'ble.advertise'}), used = tab == 0 ? broadcast(name: name.text, services: services.toList(), data: bytesOf(data.text) ?? '').$1 : (bytesOf(raw.text) ?? '').length ~/ 2;
    return Page(title: 'Bluetooth broadcast', actions: [chip], bottom: _bar(context, [_go(context, 'Broadcast', start, icon: LucideIcons.radioTower)]), children: on ? [
      _Figure(s: b.s),
      _say(context, 'Anything nearby that looks for Bluetooth devices sees ${'${b.job['name']}'.isEmpty ? 'this broadcast' : b.job['name']}. It goes on until you stop it or the Lab closes.'),
    ] : [
      Tabs(const [('Build one', null), ('Own bytes', null)], tab, (i) => setState(() => tab = i)),
      if (tab == 0) ...[
        _label(context, 'Name', Field(controller: name, hint: 'None', onChanged: (_) => setState(() {}))),
        const Head('Says it offers'),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Wrap(spacing: 8, children: [for (final u in const ['180f', '180d', '180a', '181a', '1812']) InkWell(onTap: () => setState(() => services.contains(u) ? services.remove(u) : services.add(u)), child: Chip(_uuids[u]!.split(',').first, on: services.contains(u)))])),
        _label(context, 'Extra bytes, under the number for tests (ffff)', Field(controller: data, hint: 'None. Or 01 02 03', data: true, onChanged: (_) => setState(() {}))),
      ] else _label(context, 'The whole broadcast', Field(controller: raw, hint: '02 01 06 …', data: true, lines: 4, onChanged: (_) => setState(() {}))),
      Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 0), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        LinearProgressIndicator(value: min(1, used / 31), minHeight: 4, color: used > 31 ? context.t.stop : context.t.ink, backgroundColor: context.t.p3), const SizedBox(height: 5),
        Text('$used of 31 bytes', style: sans(13, c: used > 31 ? context.t.stop : context.t.dim)),
      ])),
      const Head('How often'), Chips(const {100: '10 a second', 500: '2 a second', 1000: 'Every second', 5000: 'Every 5 seconds'}, every, (v) => setState(() => every = v)),
      ?_ended(context, {'ble.advertise'}),
      const Note('The board refuses broadcasts that make other people’s phones open a pairing window.'),
    ]);
  });
}

// ---------- the air ----------

/// Live spectrum from whatever source the board says it has, and recordings of it.
class SpectrumPage extends StatefulWidget {
  const SpectrumPage({super.key});
  @override
  State<SpectrumPage> createState() => _SpectrumPageState();
}

String mhz(num hz) { final v = hz / 1e6; return '${v == v.roundToDouble() ? v.round() : v.toStringAsFixed(v * 10 == (v * 10).roundToDouble() ? 1 : 2)} MHz'; }

class _SpectrumPageState extends State<SpectrumPage> {
  static const _ops = {'sdr.spectrum', 'sdr.capture'};
  int? source, center, rate;
  int gain = 0, count = 1;
  double? finger;
  final field = TextEditingController();
  @override
  void dispose() { field.dispose(); super.dispose(); }

  Rec get src { final l = Bench.it.sources; return l.firstWhere((x) => x['id'] == source, orElse: () => l.firstOrNull ?? const {}); }
  List<int> get rates => (src['rates'] as List? ?? const [0]).cast<int>();
  int get rateNow => rates.contains(rate) ? rate! : rates.first;
  int get centerNow { final from = src['from'] as int? ?? 0, to = src['to'] as int? ?? 0; final c = center ?? 2440000000; return c < from || c > to ? (from + to) ~/ 2 : c; }
  Map<String, Object?> get base => {'source': src['id'], 'center_hz': centerNow, 'rate_hz': rateNow, 'gain': gain};

  Future<void> watch() => Bench.it.start('sdr.spectrum', args: {...base, 'bins': 512});
  Future<void> record() => Bench.it.start('sdr.capture', name: 'Air ${mhz(centerNow).replaceAll('.', '-')} ${rateNow ~/ 1000000} MSps', args: {...base, 'samples': src['most'] as int? ?? 4096, 'count': count, 'every_ms': 200});
  /// A new setting takes effect at once while the picture runs.
  Future<void> change(VoidCallback f) async { setState(f); Bench.it.clean(); if (Bench.it.runsOne({'sdr.spectrum'})) await attempt(context, watch); }
  Future<void> tune() async {
    final v = await askText(context, 'Middle of the picture', 'MHz, such as 2437', 'Tune');
    final hz = ((double.tryParse('${v?.replaceAll(',', '.')}') ?? 0) * 1e6).round();
    if (v == null || !mounted) return;
    if (hz < (src['from'] as int) || hz > (src['to'] as int)) return context.say('This radio tunes from ${mhz(src['from'] as int)} to ${mhz(src['to'] as int)}');
    await change(() => center = hz);
  }

  @override
  Widget build(BuildContext context) => BenchPage(title: 'Spectrum', needs: 'sdr.spectrum', build: (context, chip, b) {
    final t = context.t, now = Rec.from(b.s['spectrum'] as Map? ?? const {}), shot = Rec.from(b.s['shot'] as Map? ?? const {}), on = b.runsOne(_ops), rec = b.runsOne({'sdr.capture'});
    if (src.isEmpty) return Page(title: 'Spectrum', actions: [chip], children: const [Empty(LucideIcons.audioWaveform, 'No radio for this', 'The board didn’t name a radio that can show the air.')]);
    final c = b.rows.isNotEmpty && now.isNotEmpty ? now['center'] as int : centerNow, w = b.rows.isNotEmpty && now.isNotEmpty ? now['rate'] as int : rateNow;
    String at(double x) { final i = (x * b.rows.last.length).floor().clamp(0, b.rows.last.length - 1); return '${mhz(((c - w / 2 + w * x) / 1e5).round() * 1e5)}, ${(b.rows.last[i] / 2).toStringAsFixed(1)} dB below full'; }
    return Page(
      title: 'Spectrum', actions: [chip],
      bottom: on ? _bar(context, const []) : _bar(context, [_go(context, 'Watch', watch), Btn('Record', () => attempt(context, record), icon: LucideIcons.circleDot, kind: Kind.outline, wide: true, busy: b.busy)]),
      children: [
        LayoutBuilder(builder: (_, z) => GestureDetector(
          onTapDown: (d) => setState(() => finger = b.rows.isEmpty ? null : ((d.localPosition.dx - 16) / (z.maxWidth - 32)).clamp(0, 1)), onHorizontalDragUpdate: (d) => setState(() => finger = b.rows.isEmpty ? null : ((d.localPosition.dx - 16) / (z.maxWidth - 32)).clamp(0, 1)),
          child: _draw(200, _Curve(b.rows.lastOrNull, b.top, c, w, finger, t), 'Spectrum around ${mhz(c)}'),
        )),
        Waterfall(b.rows, t),
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 2), child: Text(
          b.rows.isEmpty ? on ? 'Waiting for the first samples' : 'Press Watch to see what is on the air' : finger != null ? at(finger!) : now['loud'] == true ? 'Too strong to measure. Turn the gain down.' : 'Touch the curve to read it. The thin line is the strongest so far.',
          style: sans(13.5, c: now['loud'] == true && finger == null ? t.wait : t.dim),
        )),
        if ((shot['wave'] as List?)?.isNotEmpty ?? false) ...[
          Head(rec ? 'Newest snapshot' : 'Last snapshot', note: '${((shot['total'] as int) / (shot['rate'] as int) * 1e6).round()} µs at ${mhz(shot['rate'] as int)}'),
          _draw(90, _Wave((shot['wave'] as List).cast<int>(), t), 'Signal strength over the snapshot'),
        ],
        if (!on) ?_ended(context, _ops),
        // These can't change inside one file.
        if (rec) _say(context, 'Recording ${mhz(c)}, ${mhz(w)} wide. Stop first to change that.') else ...[
        if (b.sources.length > 1) ...[const Head('Radio'), Chips({for (final x in b.sources) x['id'] as int: '${x['name']}'}, src['id'] as int, (v) => change(() { source = v; center = rate = null; }))],
        Head('Middle', note: mhz(centerNow), link: 'Type it', onLink: tune),
        Chips({for (final (hz, n) in const [(2440000000, 'Whole band'), (2412000000, 'Wi-Fi 1'), (2437000000, 'Wi-Fi 6'), (2462000000, 'Wi-Fi 11'), (2402000000, 'Bluetooth 37'), (2426000000, 'Bluetooth 38'), (2480000000, 'Bluetooth 39')]) if (hz >= (src['from'] as int) && hz <= (src['to'] as int)) hz: n}, centerNow, (v) => change(() => center = v)),
        const Head('Width'), Chips({for (final r in rates) r: mhz(r)}, rateNow, (v) => change(() => rate = v)),
        const Head('Gain'), Chips(const {0: 'Automatic', 10: 'Low', 35: 'Middle', 60: 'High'}, gain, (v) => change(() => gain = v)),
        const Head('A recording takes'), Chips(const {1: 'One snapshot', 10: '10 snapshots', 0: 'Until I stop'}, count, (v) => setState(() => count = v)),
        ],
        Note('${src['name']}, ${mhz(src['from'] as int)} to ${mhz(src['to'] as int)}. It only listens. There are gaps between snapshots, and the numbers aren’t dBm. This is the most experimental part of the board.'),
        ..._captures(context, end: '.cs16', title: 'Recordings'),
      ],
    );
  });
}

/// The newest spectrum as a line, with the strongest so far behind it.
class _Curve extends _Still {
  _Curve(this.now, this.top, this.center, this.width, this.finger, super.t);
  final Uint8List? now, top;
  final int center, width;
  final double? finger;
  @override
  void paint(Canvas c, Size z) {
    final r = Rect.fromLTRB(16, 12, z.width - 16, z.height - 24);
    double y(num v) => r.top + (v / 180).clamp(0, 1) * r.height;
    for (final db in const [20, 40, 60, 80]) { c.drawLine(Offset(r.left, y(db * 2)), Offset(r.right, y(db * 2)), pen(t.line, 1)); text(c, '−$db dB', Offset(r.left + 3, y(db * 2) - 15), mono(10.5, c: t.faint)); }
    for (var i = 0; i < 5; i++) { final x = r.left + r.width * i / 4; text(c, ((center - width / 2 + width * i / 4) / 1e6).toStringAsFixed(0), Offset(i == 0 ? r.left : i == 4 ? r.right : x, r.bottom + 6), mono(11.5, c: t.dim), center: i > 0 && i < 4, right: i == 4); }
    c.drawLine(r.bottomLeft, r.bottomRight, pen(t.p3));
    Path of(Uint8List v) { final p = Path(); for (var i = 0; i < v.length; i++) { final o = Offset(r.left + (i + .5) / v.length * r.width, y(v[i])); i == 0 ? p.moveTo(o.dx, o.dy) : p.lineTo(o.dx, o.dy); } return p; }
    if (top != null) c.drawPath(of(top!), pen(t.faint, 1));
    if (now != null) {
      final p = of(now!);
      c..drawPath(Path.from(p)..lineTo(r.right, r.bottom)..lineTo(r.left, r.bottom)..close(), fill(t.ink.withValues(alpha: .08)))..drawPath(p, pen(t.ink, 1.5));
    }
    if (finger != null) { final x = r.left + finger! * r.width; c.drawLine(Offset(x, r.top), Offset(x, r.bottom), pen(t.read, 1.5)); }
  }
}

/// Spectra under each other, the newest on top. Stronger is further from the background.
class Waterfall extends StatefulWidget {
  const Waterfall(this.rows, this.t, {super.key});
  final List<Uint8List> rows;
  final Tones t;
  static const high = 160;
  /// The picture's points, one byte each for red, green, blue and cover.
  static Uint8List points(List<Uint8List> rows, Tones t) {
    final w = rows.last.length, out = Uint8List(w * high * 4);
    final table = _shades(t), a = _shades(t).last;
    for (var y = 0; y < high; y++) {
      final row = y < rows.length ? rows[rows.length - 1 - y] : null;
      for (var x = 0; x < w; x++) { final k = row == null ? a : table[row[x]], i = (y * w + x) * 4; out[i] = k.$1; out[i + 1] = k.$2; out[i + 2] = k.$3; out[i + 3] = 255; }
    }
    return out;
  }
  @override
  State<Waterfall> createState() => _WaterfallState();
}

class _WaterfallState extends State<Waterfall> {
  ui.Image? image;
  bool busy = false;
  Uint8List? shown;
  @override
  void initState() { super.initState(); draw(); }
  @override
  void didUpdateWidget(Waterfall o) { super.didUpdateWidget(o); draw(); }
  @override
  void dispose() { image?.dispose(); super.dispose(); }
  void draw() {
    final l = widget.rows;
    if (l.isEmpty) { image?.dispose(); image = null; shown = null; return; }
    if (busy || identical(shown, l.last)) return;
    busy = true; shown = l.last;
    ui.decodeImageFromPixels(Waterfall.points(l, widget.t), l.last.length, Waterfall.high, ui.PixelFormat.rgba8888, (i) { busy = false; if (!mounted) return i.dispose(); setState(() { image?.dispose(); image = i; }); });
  }
  @override
  Widget build(BuildContext context) => image == null ? const SizedBox() : Semantics(label: 'The last ${widget.rows.length} spectra', child: Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: SizedBox(height: 150, width: double.infinity, child: RawImage(image: image, fit: BoxFit.fill))));
}

class _Wave extends _Still {
  _Wave(this.l, super.t);
  final List<int> l;
  @override
  void paint(Canvas c, Size z) { final w = (z.width - 32) / l.length, m = z.height / 2; for (var i = 0; i < l.length; i++) { final h = max(1.0, l[i] / 1000 * (m - 6)); c.drawLine(Offset(16 + (i + .5) * w, m - h), Offset(16 + (i + .5) * w, m + h), pen(t.ink, max(1, w * .7))); } }
}
