import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:backchatter/board.dart';
import 'package:backchatter/phone.dart';
import 'package:backchatter/ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Answers in the shape Board.kt gives them. Set SHOTS to a folder to keep pictures of every page.
final now = DateTime.now().millisecondsSinceEpoch;
const ops = ['wifi.survey', 'wifi.capture', 'wifi.devices', 'wifi.monitor', 'wifi.send', 'ble.scan', 'ble.read', 'ble.advertise', 'rfid.scan', 'rfid.read', 'rfid.write', 'sdr.spectrum', 'sdr.capture', 'zigbee.survey', 'zigbee.capture', 'usb.test'];
const c6 = {'id': 1, 'name': 'On-board radio (ESP32-C6)', 'from': 1950000000, 'to': 2850000000, 'rates': [80000000, 40000000, 16000000], 'most': 16380};
Rec ready({Rec more = const {}, Object? rfid = '0x92', Object? display = 'ssd1306', List<String> can = ops, bool parts = true, List<Rec> sdr = const [c6]}) => {
  'at': 'ready', 'lab': 800000, 'hello': {'board': 'esp32-p4-nano', 'fw': can.length > 5 ? '1.0.1' : '0.1.0', 'simulated': false, 'ops': can, 'sdr': sdr},
  'status': {'radio': {'state': 'ready', 'fw': '1.0.1'}, 'temp': 41.5, 'heap': 402, 'lost': 0, 'baud': 2000000, if (parts) 'parts': {'rfid': rfid, 'display': display}}, 'talked': [['b', 'hello'], ['p', 'lab.open 800 s']], 'job': null, 'ended': null, ...more,
};
Rec job(String op, {String name = '', int frames = 0, bool knob = false}) => {'job': {'op': op, 'name': name, 'at': now - 12000, 'frames': frames, 'size': frames == 0 ? null : 40960, 'knob': knob}};
final nets = [for (final (i, (n, ch, l, s)) in const [('Homelab', 6, -48, 'wpa3'), ('Homelab-IoT', 6, -55, 'wpa2'), ('Neighbour 4B', 1, -71, 'wpa2'), ('Cafe Guest', 11, -80, 'open')].indexed) {'key': '02:00:00:aa:00:0$i', 'wifi': true, 'name': n, 'hidden': false, 'channel': ch, 'level': l, 'security': s, 'frames': 9}];
final devices = [
  {'key': '02:00:00:11:00:01', 'net': '02:00:00:aa:00:00', 'channel': 6, 'level': -50, 'random': false, 'asks': const [], 'frames': 120},
  {'key': 'da:00:00:22:00:07', 'net': null, 'channel': 6, 'level': -63, 'random': true, 'asks': ['Old office', 'Airport free Wi-Fi'], 'frames': 2},
  {'key': '02:00:00:11:00:02', 'net': '02:00:00:aa:00:01', 'channel': 6, 'level': null, 'random': false, 'asks': const [], 'frames': 1},
];
final ble = [
  {'key': 'c1:00:00:00:00:01', 'type': 'random', 'level': -52, 'reads': true, 'name': 'Lab band1', 'company': '0xffff', 'services': ['180f', '180d'], 'tx': 4, 'data': '0201060302180f', 'answer': '0a094c61622062616e6431', 'frames': 12, 'maker': null, 'tag': false, 'fields': const {}},
  {'key': 'c1:00:00:00:00:02', 'type': 'random', 'level': -70, 'reads': false, 'name': null, 'company': '0x004c', 'services': const [], 'tx': null, 'data': '1aff4c000215', 'answer': null, 'frames': 2, 'maker': 'Apple', 'tag': false, 'fields': {'beacon': 'iBeacon', 'uuid': 'ab' * 16, 'major': 1}},
  {'key': 'c1:00:00:00:00:03', 'type': 'random', 'level': -80, 'reads': false, 'name': null, 'company': null, 'services': ['feed'], 'tx': null, 'data': null, 'answer': null, 'frames': 2, 'maker': 'Tile', 'tag': true, 'fields': {'tile': true}},
];
final gatt = [
  {'what': 'connected', 'handle': 0, 'uuid': null, 'can': const [], 'data': null}, {'what': 'service', 'handle': 1, 'uuid': '1800', 'can': const [], 'data': null}, {'what': 'characteristic', 'handle': 3, 'uuid': '2a00', 'can': ['read'], 'data': null}, {'what': 'value', 'handle': 3, 'uuid': null, 'can': const [], 'data': '4c61622062616e6431'},
  {'what': 'service', 'handle': 9, 'uuid': '180f', 'can': const [], 'data': null}, {'what': 'characteristic', 'handle': 11, 'uuid': '2a19', 'can': ['read', 'notify'], 'data': null}, {'what': 'value', 'handle': 11, 'uuid': null, 'can': const [], 'data': '57'},
  {'what': 'service', 'handle': 20, 'uuid': '6e400001-b5a3-f393-e0a9-e50e24dcca9e', 'can': const [], 'data': null}, {'what': 'characteristic', 'handle': 22, 'uuid': '6e400002-b5a3-f393-e0a9-e50e24dcca9e', 'can': ['read', 'write_no_answer'], 'data': null}, {'what': 'refused', 'handle': 22, 'uuid': null, 'can': const [], 'data': null},
];
Rec block(int b, {bool closed = false, String? door}) => {'block': b, 'data': closed ? null : isTrailer(b) ? '000000000000ff078069${'f' * 12}' : b == 1 ? '446f6f722074657374206361726420${'00'}' : b % 9 == 0 ? '${b.toRadixString(16).padLeft(2, '0')}ab' * 8 : '00' * 16, 'key': closed ? null : door ?? 'f' * 12, 'key_type': closed ? null : 'a'};
final card = {'uid': 'dead1001', 'type': 'mifare-1k', 'blocks': 64, 'block_bytes': 16, 'atqa': '0x0004', 'sak': '0x08', 'at': now - 60000, 'read': [for (var b = 0; b < 64; b++) block(b, closed: b >= 60, door: b ~/ 4 == 5 ? '5a' * 6 : null)]};
final tag = {'uid': 'dead1001', 'type': 'mifare-1k', 'blocks': 64, 'size': 16, 'atqa': '0x0004', 'sak': '0x08', 'here': true};
final blank = {...tag, 'uid': '0a0b0c0d'};
Uint8List air([int seed = 0]) { final r = Random(seed); return Uint8List.fromList([for (var i = 0; i < 512; i++) (150 - 70 * exp(-pow((i - 170) / 40, 2)) - 100 * exp(-pow((i - 400) / 3, 2)) + r.nextInt(14)).round()]); }
Rec spectrum(int n) => {'spectrum': {'n': n, 'source': 1, 'center': 2440000000, 'rate': 80000000, 'total': 512, 'loud': false, 'skipped': false, 'values': air(n)}};

late Rec state;
List<Rec> files = const [];
final calls = <(String, Object?)>[];
/// What the phone does when a job starts.
Rec Function(Rec args) begin = (a) => {...state, ...job(a['op'] as String, name: a['name'] as String)};
Object? answer(MethodCall m) {
  calls.add((m.method, m.arguments));
  return switch (m.method) {
    'lab' => 800000, 'board.look' || 'board.open' => state, 'board.files' => files, 'board.card' => jsonEncode(card),
    'board.start' => state = begin(Rec.from(m.arguments as Map)),
    _ => null,
  };
}
void tell(Rec m) { state = {...state, ...m}; Phone.it.said.add({'new': 'board', ...state}); }

final shots = Platform.environment['SHOTS'], key = GlobalKey();
Future<void> shoot(WidgetTester t, String name) async {
  if (shots == null) return;
  final r = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await t.runAsync(() async { final b = await (await r.toImage(pixelRatio: 1.5)).toByteData(format: ui.ImageByteFormat.png); File('$shots/$name.png').writeAsBytesSync(b!.buffer.asUint8List()); });
}
Future<void> settle(WidgetTester t) async { for (var i = 0; i < 4; i++) { await t.pump(const Duration(milliseconds: 250)); } }
Future<void> show(WidgetTester t, String name, Widget page, {double w = 412, double scale = 1, bool dark = false, bool keep = false}) async {
  t.view.physicalSize = Size(w, 900); t.view.devicePixelRatio = 1;
  await t.pumpWidget(RepaintBoundary(key: key, child: MaterialApp(key: UniqueKey(), debugShowCheckedModeBanner: false, theme: look(dark ? Tones.night : Tones.day), home: MediaQuery(data: MediaQueryData(size: Size(w, 900), textScaler: TextScaler.linear(scale), disableAnimations: true), child: page))));
  await settle(t); await shoot(t, name);
  if (keep) return;
  for (var i = 0; i < 6 && find.byType(ListView).evaluate().isNotEmpty; i++) { await t.drag(find.byType(ListView).first, const Offset(0, -600)); await t.pump(); if (i == 0) await shoot(t, '$name-b'); }
  expect(t.takeException(), isNull, reason: name);
  await t.pumpWidget(const SizedBox());
}
List<Rec> starts() => [for (final (m, a) in calls) if (m == 'board.start') Rec.from(a as Map)];

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(Phone.api, (m) async => answer(m));
  setUpAll(() async {
    Future<void> font(String family, List<String> files) { final l = FontLoader(family); for (final f in files) { l.addFont(File(f).readAsBytes().then((b) => ByteData.sublistView(b))); } return l.load(); }
    await font('Archivo', ['assets/fonts/Archivo.ttf']); await font('Iosevka', ['assets/fonts/Iosevka-400.ttf', 'assets/fonts/Iosevka-600.ttf']);
    final k = jsonDecode(File('.dart_tool/package_config.json').readAsStringSync())['packages'] as List, root = Uri.parse(k.firstWhere((p) => p['name'] == 'lucide_icons_flutter')['rootUri'] as String).toFilePath();
    await font('packages/lucide_icons_flutter/Lucide', ['$root/assets/lucide.ttf']);
  });
  setUp(() { Bench.it.reset(); calls.clear(); files = const []; state = ready(); begin = (a) => {...state, ...job(a['op'] as String, name: a['name'] as String)}; });

  final pages = <String, (Rec, Widget)>{
    'home': (ready(), const BoardPage()),
    'home-bare': (ready(rfid: null, display: null), const BoardPage()),
    'home-old': (ready(can: const ['wifi.survey', 'wifi.capture', 'zigbee.survey', 'zigbee.capture', 'usb.test'], parts: false, sdr: const []), const BoardPage()),
    'home-starting': (ready(more: {'status': {'radio': {'state': 'starting', 'fw': null}, 'temp': 38.0, 'lost': 0, 'baud': 2000000}}), const BoardPage()),
    'home-knob': (ready(more: {...job('sdr.spectrum', knob: true)}), const BoardPage()),
    'absent': ({'at': 'none', 'ended': null}, const CardsPage()),
    'old': (ready(can: const ['wifi.survey'], parts: false), const BlePage()),
    'nets': (ready(more: {'found': nets}), const JobPage('wifi.survey')),
    'devices': (ready(more: {...job('wifi.devices'), 'found': nets, 'devices': devices, 'progress': {'channel': 6, 'heard': 1822}}), const WifiDevicesPage()),
    'devices-none': (ready(), const WifiDevicesPage()),
    'monitor': (ready(), const MonitorPage(address: 'da:00:00:22:00:07', channel: 6)),
    'monitor-on': (ready(more: {...job('wifi.monitor', frames: 2203), 'progress': {'channel': 6, 'fps': 214}, 'kinds': [410, 377, 1822], 'rain': [for (var i = 0; i < 90; i++) [const [110, 97, 100][i % 3], 60 + i * 15, i * 60]], 'recent': [for (var i = 0; i < 8; i++) {'kind': 'd', 'size': 300 + i, 'hex': '08 01 2c 00 02 00 00 aa 00 01 02 00 00 11 00 0$i', 'rssi': -50 - i, 'cut': false, 'sent': i == 0}]}), const MonitorPage()),
    'send': (ready(), const SendPage()),
    'send-on': (ready(more: {...job('wifi.send', frames: 15), 'progress': {'sent': 5, 'unsent': 0}, 'kinds': [15, 0, 0]}), const SendPage()),
    'ble': (ready(more: {...job('ble.scan'), 'ble': ble}), const BlePage()),
    'broadcast': (ready(), const BroadcastPage()),
    'broadcast-on': (ready(more: job('ble.advertise', name: '“Backchatter”')), const BroadcastPage()),
    'cards': (ready(), const CardsPage()),
    'cards-wiring': (ready(rfid: null), const CardsPage()),
    'cards-read': (ready(more: {...job('rfid.read'), 'tags': [tag], 'blocks': [for (var b = 0; b < 40; b++) {...block(b, closed: b > 35), 'type': 'a'}]}), const CardsPage()),
    'card': (ready(), const CardPage('Card dead1001 2027-01-02 10.00.00.json')),
    'write': (ready(), WritePage(card)),
    'spectrum-idle': (ready(more: {'shot': {'n': 1, 'total': 16380, 'rate': 16000000, 'wave': [for (var i = 0; i < 240; i++) i > 80 && i < 150 ? 900 - i : 60 + i % 7]}}), const SpectrumPage()),
    'spectrum-none': (ready(sdr: const []), const SpectrumPage()),
    'spectrum-two': (ready(sdr: [c6, {...c6, 'id': 2, 'name': 'A later module', 'from': 24000000, 'to': 1766000000, 'rates': [2400000]}]), const SpectrumPage()),
  };
  for (final e in pages.entries) {
    testWidgets('${e.key} fits on every screen', (t) async {
      for (final (n, w, s, d) in [('', 412.0, 1.0, false), ('-dark', 412.0, 1.0, true), ('-big', 320.0, 1.6, false)]) {
        Bench.it.reset(); state = e.value.$1;
        files = [for (final n in const ['Card dead1001 2027-01-02 10.00.00.json', 'Wi-Fi monitor 2027-01-02 10.00.00.pcap', 'Air 2440 MHz 80 MSps 2027-01-02 10.00.00.cs16']) {'name': n, 'size': 40960, 'at': now}];
        await show(t, '${e.key}$n', e.value.$2, w: w, scale: s, dark: d);
      }
    });
  }

  testWidgets('the spectrum runs live', (t) async {
    await show(t, 'spectrum', const SpectrumPage(), keep: true);
    await t.tap(find.text('Watch')); await settle(t);
    expect(starts().single['args'], {'source': 1, 'center_hz': 2440000000, 'rate_hz': 80000000, 'gain': 0, 'bins': 512});
    for (var i = 1; i < 60; i++) { tell(spectrum(i)); await t.pump(); if (i % 10 == 0) await t.runAsync(() => Future.delayed(const Duration(milliseconds: 30))); }
    expect(Bench.it.rows.length, 59);
    // The same spectrum told again isn't a new one.
    tell(spectrum(59)); await t.pump(); expect(Bench.it.rows.length, 59);
    await t.tapAt(const Offset(300, 120)); await settle(t); expect(find.textContaining('dB below full'), findsOneWidget);
    await shoot(t, 'spectrum-live');
    expect(t.takeException(), isNull); await t.pumpWidget(const SizedBox());
  });

  testWidgets('sending asks first, and checks what was typed', (t) async {
    await show(t, 'x', const SendPage(), keep: true);
    await t.tap(find.text('Own frame')); await settle(t); await t.tap(find.text('Send').last); await settle(t);
    expect(find.textContaining('24 to 1,400 bytes'), findsOneWidget); expect(starts(), isEmpty); await t.pump(const Duration(seconds: 6)); await settle(t);
    await t.enterText(find.byType(TextField).first, '08 01 ff ff 02 00 00 aa 00 01 02 00 00 aa 00 01 02 00 00 aa 00 01 00 00 68 69'); await t.enterText(find.byType(TextField).last, '02:00:00:AA:00:01');
    await t.tap(find.text('Send').last); await settle(t);
    expect(find.text('Send 10 frames on channel 6?'), findsOneWidget); expect(starts(), isEmpty);
    await shoot(t, 'send-ask');
    await t.tap(find.text('Send').last); await settle(t);
    final a = Rec.from(starts().single['args'] as Map);
    expect([a['kind'], a['channel'], a['count'], a['every_ms'], a['target'], (a['frame'] as String).length], ['raw', 6, 10, 100, '02:00:00:aa:00:01', 52]);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a Bluetooth device is read and its values make sense', (t) async {
    state = ready(more: {'ble': ble});
    await show(t, 'x', const BlePage(), keep: true);
    await t.tap(find.text('Lab band1')); await settle(t); await settle(t);
    await t.tap(find.text('Read it')); await settle(t);
    expect(starts().single['args'], {'address': 'c1:00:00:00:00:01', 'addr_type': 'random'});
    tell({'job': null, 'ble': const [], 'gatt': gatt, 'ended': {'op': 'ble.read', 'result': 'done', 'why': null, 'line': '2 values read from Lab band1', 'file': null, 'state': 'ok'}}); await settle(t);
    await shoot(t, 'ble-device');
    expect(find.text('87 %'), findsOneWidget); expect(find.text('Lab band1'), findsNWidgets(2)); expect(find.text('Serial port (Nordic)'), findsOneWidget);
    expect(t.takeException(), isNull); await t.pumpWidget(const SizedBox());
  });

  testWidgets('a copy goes to the card that was laid down, in lots, and stops at the first failure', (t) async {
    begin = (a) => {...state, ...job(a['op'] as String), if (a['op'] == 'rfid.scan') 'tags': [blank]};
    await show(t, 'x', WritePage(card), keep: true);
    await t.tap(find.text('Find the card')); await settle(t);
    expect(calls.map((c) => c.$1), contains('board.stop'));
    tell({'job': null, 'tags': const []}); await settle(t); await shoot(t, 'write-found');
    expect(find.textContaining('44 blocks, without the maker’s block and the keys'), findsOneWidget);
    await t.tap(find.text('Write')); await settle(t); await t.tap(find.text('Write').last); await settle(t);
    expect(find.textContaining('No card seen yet. Lay card 0a0b0c0d on the reader.'), findsOneWidget);
    tell({'stranger': 'dead1001'}); await settle(t); expect(find.textContaining('Another card is on the reader, dead1001.'), findsOneWidget); await shoot(t, 'write-stranger');
    tell({'stranger': null, 'tags': [blank]}); await settle(t); expect(find.textContaining('Leave the card there.'), findsOneWidget);
    void over(String result, int n) => tell({'job': null, 'wrote': [for (var i = 0; i < n; i++) i], 'ended': {'op': 'rfid.write', 'result': result, 'why': result == 'done' ? null : 'None of the keys opens this card.', 'line': '', 'file': null, 'state': 'ok'}});
    over('done', 16); await settle(t); await shoot(t, 'write-half'); over('no_key', 0); await settle(t);
    final w = [for (final s in starts()) if (s['op'] == 'rfid.write') Rec.from(s['args'] as Map)];
    expect(w.length, 2); expect(w.every((a) => a['uid'] == '0a0b0c0d' && a['key'] == 'f' * 12 && a['trailers'] == null && (a['blocks'] as List).length == 16), isTrue);
    expect(find.textContaining('16 of 44 blocks were written'), findsOneWidget); await shoot(t, 'write-failed');
    expect(t.takeException(), isNull); await t.pumpWidget(const SizedBox());
  });

  test('the same card opens with the keys it was read with, and nothing dangerous is written', () {
    final own = lots(card, 'dead1001'), all = [for (final l in own) for (final b in l.blocks) b['block'] as int];
    expect(own.every((l) => l.blocks.length <= 16), isTrue); expect(all, isNot(contains(0))); expect(all.where(isTrailer), isEmpty); expect(all.every((b) => b < 60), isTrue);
    expect(own.firstWhere((l) => l.blocks.any((b) => b['block'] == 20)).key, '5a' * 6);
    final ntag = {'uid': '04aabbccddeeff', 'type': 'ntag213', 'blocks': 45, 'block_bytes': 4, 'read': [for (var i = 0; i < 45; i++) {'block': i, 'data': '00000000', 'key': null, 'key_type': null}]};
    final n = lots(ntag, 'x'); expect([for (final l in n) for (final b in l.blocks) b['block']], [for (var i = 4; i < 40; i++) i]); expect(n.every((l) => l.key == null), isTrue);
  });

  test('bytes, words and the 31 bytes of a broadcast', () {
    expect(bytesOf('0x08 01:FF'), '0801ff'); expect(bytesOf('abc'), isNull); expect(bytesOf('hello'), isNull);
    expect(wordsOf('446f6f7200'), 'Door'); expect(wordsOf('0102'), isNull); expect(wordsOf('0000'), isNull);
    expect(broadcast(name: 'Backchatter', services: const [], data: ''), (16, null)); expect(broadcast(name: '', services: const [], data: '').$2, isNotNull);
    expect(broadcast(name: 'x' * 26, services: const [], data: ''), (31, null)); expect(broadcast(name: 'x' * 27, services: const [], data: '').$2, isNotNull);
    expect(mhz(2437000000), '2437 MHz'); expect(mhz(2402500000), '2402.5 MHz');
  });
}
