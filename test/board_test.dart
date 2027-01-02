import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:backchatter/board.dart';
import 'package:backchatter/phone.dart';
import 'package:backchatter/ui.dart';
import 'package:backchatter/weak.dart';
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
final Rec card = {'uid': 'dead1001', 'type': 'mifare-1k', 'blocks': 64, 'block_bytes': 16, 'atqa': '0x0004', 'sak': '0x08', 'at': now - 60000, 'read': [for (var b = 0; b < 64; b++) block(b, closed: b >= 60, door: b ~/ 4 == 5 ? '5a' * 6 : null)]};
final tag = {'uid': 'dead1001', 'type': 'mifare-1k', 'blocks': 64, 'size': 16, 'atqa': '0x0004', 'sak': '0x08', 'here': true};
final blank = {...tag, 'uid': '0a0b0c0d'};
Uint8List air([int seed = 0]) { final r = Random(seed); return Uint8List.fromList([for (var i = 0; i < 512; i++) (150 - 70 * exp(-pow((i - 170) / 40, 2)) - 100 * exp(-pow((i - 400) / 3, 2)) + r.nextInt(14)).round()]); }
Rec spectrum(int n) => {'spectrum': {'n': n, 'source': 1, 'center': 2440000000, 'rate': 80000000, 'total': 512, 'loud': false, 'skipped': false, 'values': air(n)}};

final _mad = [for (var i = 0; i < 6; i++) 'a$i'].join(), _ndef = 'd3f7' * 3;
Rec newCard() => {...card, 'read': <Rec>[for (var b = 0; b < 64; b++) {'block': b, 'data': isTrailer(b) ? '${'00' * 6}ff078069${'f' * 12}' : '00' * 16, 'key': 'f' * 12, 'key_type': 'a'}]};
Rec? fresh;
/// A capture of one network, as the phone describes it before and after the password.
final shakes = {'devices': [
  {'address': '02:00:00:11:00:01', 'got': [1, 2, 3, 4], 'ready': true, 'cut': false, 'how': null}, {'address': '02:00:00:11:00:02', 'got': [1, 2], 'ready': true, 'cut': false, 'how': null},
  {'address': '02:00:00:11:00:03', 'got': [1], 'ready': false, 'cut': false, 'how': null}, {'address': '02:00:00:11:00:04', 'got': [2], 'ready': false, 'cut': true, 'how': null}, {'address': '02:00:00:11:00:05', 'got': [1, 2, 3, 4], 'ready': true, 'cut': false, 'how': 'wpa3'},
], 'news': [for (final (i, n) in const [5, 4, 3, 2, 1].indexed) {'n': n, 'address': '02:00:00:11:00:01', 'at': now - i, 'cut': i == 3, 'up': n.isEven}], 'short': 1};
Rec capture({String link = 'wifi', String kind = 'psk', bool confirmed = true, String? ssid = 'Homelab-IoT', List<Rec> inside = const []}) => {'link': link, 'frames': 2203, 'cut': 3, 'confirmed': confirmed, 'net': '02:00:00:aa:00:01', 'ssid': ssid, 'kind': kind, 'data': 400, 'closed': 390, 'shakes': shakes, 'inside': inside, 'over': false};
final held = [
  {'kind': 'dns', 'text': 'cam.example', 'more': '203.0.113.5', 'who': '02:00:00:11:00:01', 'closed': true, 'at': now, 'n': 4}, {'kind': 'http', 'text': 'GET cam.example/status?id=${'1234' * 20}', 'more': null, 'who': '02:00:00:11:00:01', 'closed': true, 'at': now, 'n': 1},
  {'kind': 'tls', 'text': 'update.example', 'more': null, 'who': null, 'closed': false, 'at': now, 'n': 2}, for (var i = 0; i < 30; i++) {'kind': 'server', 'text': '203.0.113.$i:443', 'more': 'TCP', 'who': null, 'closed': true, 'at': now, 'n': i},
];
Rec device(int i, String? why, {int sealed = 40, int opened = 0}) => {'address': i == 0 ? null : '02:00:00:11:00:0$i', 'sealed': sealed, 'opened': opened, 'cut': 1, 'early': 12, 'bad': 2, 'why': why};
Rec result({int opened = 300, bool fits = true, bool wrong = false, String kind = 'psk', String? file, List<Rec>? devices}) => {
  'kind': kind, 'fits': fits, 'wrong': wrong, 'opened': opened, 'sealed': 390, 'plain': 10, 'cut': 3, 'twice': 5, 'inside': opened == 0 ? const [] : held, 'over': false, 'file': file, 'full': false,
  'devices': devices ?? [device(1, null, opened: 40), for (final (i, w) in const ['cut', 'early', 'bad', 'other', 'none', 'half', 'unsure', 'wpa3', 'enterprise', 'fast', 'cipher', 'owe'].indexed) device(i + 2, w), device(0, 'group')],
};
Rec looked = capture(), answered = result();

late Rec state;
List<Rec> files = const [], rows = const [];
int? ear;
/// A line of the cable, with the bytes it came as.
Rec row(int n, String kind, String text, {int type = 3, bool quiet = false, List<int>? raw}) => {'n': n, 'at': now + n * 37, 'kind': kind, 'text': text, 'quiet': quiet, 'raw': kind == 'note' ? null : Uint8List.fromList(raw ?? [1, type, n, 0, ...utf8.encode(text), 1, 2, 3, 4])};
final said = [
  row(1, 'note', 'Opened at 921600 baud, looking for the Backchatter firmware'), row(2, 'text', 'ESP-ROM:esp32p4-eco2-20240710', raw: utf8.encode('ESP-ROM:esp32p4-eco2-20240710')), row(3, 'noise', '212 bytes that aren’t text', raw: [for (var i = 0; i < 64; i++) 255 - i]),
  row(4, 'out', '{"id":1,"op":"status"}', type: 1), row(5, 'in', '{"ev":"status","t":61012,"lab":{"open":true,"left_s":840},"parts":{"rfid":"0x92","display":null}}', quiet: true), row(6, 'log', 'W (1200) radio: the radio chip runs old firmware', type: 0x7f), row(7, 'log', 'E (1300) radio: update stopped at byte 4096', type: 0x7f),
];
/// A saved recording of three snapshots, as the phone draws it.
Rec waves(Rec a) {
  const tall = 128, cols = 120, total = 49140; final v = Uint8List(cols * tall), r = Random(1);
  for (var x = 0; x < cols; x++) { for (var y = 0; y < tall; y++) { v[x * tall + y] = (150 - (x ~/ 40 == 1 ? 100 : 20) * exp(-pow((y - 40 - x ~/ 40 * 20) / 5, 2)) + r.nextInt(14)).round(); } }
  return {'center': 2440000000, 'rate': 16000000, 'total': total, 'at': now, 'shots': [for (var i = 0; i < 3; i++) [i * 16380, 16380, 1000 + i * 200000]], 'from': a['from'] ?? 0, 'to': a['to'] ?? total, 'low': a['low'] ?? 0.0, 'high': a['high'] ?? 1.0, 'cols': cols, 'tall': tall, 'values': v, 'wave': Int32List.fromList([for (var x = 0; x < cols; x++) x ~/ 40 == 1 ? 400 : 60]), 'full': 512};
}
final calls = <(String, Object?)>[];
/// What the phone does when a job starts.
Rec Function(Rec args) begin = (a) => {...state, ...job(a['op'] as String, name: a['name'] as String)};
Object? answer(MethodCall m) {
  calls.add((m.method, m.arguments));
  return switch (m.method) {
    'lab' => 800000, 'board.look' || 'board.open' => state, 'board.files' => files, 'board.card' => jsonEncode(fresh ?? card), 'board.log' => {'rows': [for (final r in rows) if ((r['n'] as int) > (m.arguments as int)) r], 'ear': ear, 'at': state['at']}, 'board.make' => 'd1010f5502${'6261636b636861747465722e6465'}', 'board.air' => waves(Rec.from(m.arguments as Map)), 'board.ndef' => const ['link', 'backchatter.example'], 'board.log.text' => 'lines',
    'board.wifi.look' => looked, 'board.wifi.open' => answered,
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

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(Phone.api, (m) async => answer(m));
  setUpAll(() async {
    Future<void> font(String family, List<String> files) { final l = FontLoader(family); for (final f in files) { l.addFont(File(f).readAsBytes().then((b) => ByteData.sublistView(b))); } return l.load(); }
    await font('Archivo', ['assets/fonts/Archivo.ttf']); await font('Iosevka', ['assets/fonts/Iosevka-400.ttf', 'assets/fonts/Iosevka-600.ttf']);
    final k = jsonDecode(File('.dart_tool/package_config.json').readAsStringSync())['packages'] as List, root = Uri.parse(k.firstWhere((p) => p['name'] == 'lucide_icons_flutter')['rootUri'] as String).toFilePath();
    await font('packages/lucide_icons_flutter/Lucide', ['$root/assets/lucide.ttf']);
  });
  setUp(() { Bench.it.reset(); Feed.it.reset(); rows = said; ear = null; calls.clear(); files = const []; looked = capture(); answered = result(); state = ready(); begin = (a) => {...state, ...job(a['op'] as String, name: a['name'] as String)}; });

  final pages = <String, (Rec, Widget)>{
    'home': (ready(), const BoardPage()),
    'home-bare': (ready(rfid: null, display: null), const BoardPage()),
    'home-old': (ready(can: const ['wifi.survey', 'wifi.capture', 'zigbee.survey', 'zigbee.capture', 'usb.test'], parts: false, sdr: const []), const BoardPage()),
    'home-starting': (ready(more: {'status': {'radio': {'state': 'starting', 'fw': null}, 'temp': 38.0, 'lost': 0, 'baud': 2000000}}), const BoardPage()),
    'home-knob': (ready(more: {...job('sdr.spectrum', knob: true)}), const BoardPage()),
    'absent': ({'at': 'none', 'ended': null}, const CardsPage()),
    'old': (ready(can: const ['wifi.survey'], parts: false), const BlePage()),
    'serial': (ready(), const SerialPage()),
    'serial-blank': ({'at': 'blank', 'ended': null}, const SerialPage()),
    'silent': ({'at': 'silent', 'ended': null}, const BoardPage()),
    'loop': ({'at': 'loop', 'needs': 'rev3', 'ended': null}, const BoardPage()),
    'update': (ready(more: {'update': 40, 'updateAt': 'writing'}), const BoardPage()),
    'update-back': (ready(more: {'update': 100, 'updateAt': 'waiting'}), const BoardPage()),
    'update-failed': (ready(more: {'updateAt': 'failed', 'updateFailed': true, 'updateWhy': 'The board restarted, but the radio chip still runs its old firmware. You can try again.'}), const BoardPage()),
    'nets': (ready(more: {'found': nets}), const JobPage('wifi.survey')),
    'devices': (ready(more: {...job('wifi.devices'), 'found': nets, 'devices': devices, 'progress': {'channel': 6, 'heard': 1822}}), const WifiDevicesPage()),
    'devices-none': (ready(), const WifiDevicesPage()),
    'monitor': (ready(), const MonitorPage(address: 'da:00:00:22:00:07', channel: 6)),
    'monitor-on': (ready(more: {...job('wifi.monitor', frames: 2203), 'progress': {'channel': 6, 'fps': 214}, 'kinds': [410, 377, 1822], 'rain': [for (var i = 0; i < 90; i++) [const [110, 97, 100][i % 3], 60 + i * 15, i * 60]], 'recent': [for (var i = 0; i < 8; i++) {'kind': 'd', 'size': 300 + i, 'hex': '08 01 2c 00 02 00 00 aa 00 01 02 00 00 11 00 0$i', 'rssi': -50 - i, 'cut': false, 'sent': i == 0}]}), const MonitorPage()),
    'capture': (ready(), JobPage('wifi.capture', target: nets[1])),
    'capture-on': (ready(more: {...job('wifi.capture', name: 'Homelab-IoT', frames: 812), 'progress': {'channel': 6, 'fps': 80}, 'kinds': [410, 377, 1822], 'shakes': shakes}), JobPage('wifi.capture', target: nets[1])),
    'capture-none': (ready(more: {...job('wifi.capture', name: 'Homelab-IoT', frames: 12)}), JobPage('wifi.capture', target: nets[1])),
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
    'usb-idle': (ready(), const JobPage('usb.test')),
    'usb-none': (ready(more: {'job': {...job('usb.test')['job'] as Map, 'as': 'keyboard', 'port': 'pins'}, 'usb': {'as': 'keyboard', 'port': 'pins', 'phase': 'no_host', 'verdict': 'no_host'}}), const JobPage('usb.test')),
    'usb-old': (ready(more: {'job': {...job('usb.test')['job'] as Map, 'as': 'keyboard', 'port': 'socket'}, 'usb': {'as': 'keyboard', 'port': null, 'phase': 'waiting', 'verdict': null}}), const JobPage('usb.test')),
    'nets-weak': (ready(more: {'found': [{...nets.first, 'tkip': true, 'wps': true, 'pmf': 'none'}, {...nets.last, 'key': '02:00:00:00:00:99', 'name': 'Old shop', 'security': 'wep'}]}), const JobPage('wifi.survey')),
    'recording': (ready(), const RecordingPage('Air 2440 MHz 80 MSps 2027-01-02 10.00.00.cs16')),
    'new-card': (ready(), const NewCardPage()),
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

  testWidgets('the waterfall also runs while recording, and a recording opens', (t) async {
    await show(t, 'x', const SpectrumPage(), keep: true);
    await t.tap(find.text('Record')); await settle(t); expect(find.text('Waiting for the first samples'), findsOneWidget); expect(find.text('Width'), findsNothing);
    for (var i = 1; i < 30; i++) { tell({...spectrum(i), 'shot': {'n': i, 'total': 16380, 'rate': 80000000, 'wave': [for (var i = 0; i < 240; i++) 400]}}); await t.pump(); await t.runAsync(() => Future.delayed(const Duration(milliseconds: 5))); }
    expect(Bench.it.rows.length, 29); await shoot(t, 'spectrum-record'); await t.scrollUntilVisible(find.textContaining('205 µs at 80 MHz'), 100, scrollable: find.byType(Scrollable).first); expect(find.textContaining('Stop first to change that'), findsOneWidget);
    await t.pumpWidget(const SizedBox()); state = ready();
    await show(t, 'x', const RecordingPage('Air.cs16'), keep: true);
    for (var i = 0; i < 5; i++) { await t.runAsync(() => Future.delayed(const Duration(milliseconds: 30))); await t.pump(); }
    await shoot(t, 'recording-open'); expect(find.text('3 snapshots'), findsOneWidget);
    await t.tapAt(t.getCenter(find.byType(RawImage))); await settle(t); expect(find.textContaining('2440 MHz, '), findsOneWidget); expect(find.textContaining('snapshot 2'), findsOneWidget); await shoot(t, 'recording-read');
    await t.tap(find.bySemanticsLabel('Time, closer')); await settle(t);
    final a = Rec.from(calls.lastWhere((c) => c.$1 == 'board.air').$2 as Map); expect((a['to'] as int) - (a['from'] as int), 24570); expect((a['from'] as int) + 12285, closeTo(24570, 200));
    expect(t.takeException(), isNull); await t.pumpWidget(const SizedBox());
  });

  testWidgets('a link goes on a new card, after it was read and the owner agreed', (t) async {
    await show(t, 'x', const NewCardPage(), keep: true);
    fresh = newCard();
    await t.tap(find.text('Read the card').last); await settle(t); expect(find.text('Fill in a text or a link'), findsOneWidget); expect(starts(), isEmpty); await t.pump(const Duration(seconds: 6)); await settle(t);
    await t.enterText(find.byType(TextField), 'https://backchatter.de'); await settle(t); await t.tap(find.text('Read the card').last); await settle(t);
    tell({'job': null, 'ended': {'op': 'rfid.read', 'result': 'done', 'why': null, 'line': '', 'file': 'Card x.json', 'state': 'ok'}}); await settle(t); await shoot(t, 'new-card-read');
    expect(Rec.from(calls.firstWhere((c) => c.$1 == 'board.make').$2 as Map)['kind'], 'link'); expect(starts().where((s) => s['op'] == 'rfid.write'), isEmpty);
    await t.tap(find.text('Write')); await settle(t); await shoot(t, 'new-card-sure'); expect(find.textContaining('public NFC keys in 16 sectors'), findsOneWidget); await t.tap(find.text('Write').last); await settle(t);
    final w = starts().last['args'] as Map; expect([w['key'], w['trailers'], w['uid']], ['f' * 12, true, 'dead1001']); fresh = null;
    tell({'job': null, 'wrote': const [], 'ended': {'op': 'rfid.write', 'result': 'no_key', 'why': 'None of the keys opens this card.', 'line': '', 'file': null, 'state': 'ok'}}); await settle(t);
    expect(find.textContaining('0 of ${nfcPlan(newCard(), unhex('d1010f5502${'6261636b636861747465722e6465'}')).lots.expand((l) => l.blocks).length} blocks'), findsOneWidget); expect(t.takeException(), isNull); await t.pumpWidget(const SizedBox());
  });

  test('NFC data is laid out so that the card still reads, and nothing is written that shouldn’t be', () {
    final m = [for (var i = 0; i < 60; i++) i];
    final k = newCard(), p = nfcPlan(k, m), all = [for (final l in p.lots) ...l.blocks]; expect([p.why, p.prepares], [null, true]);
    expect(p.lots.every((l) => l.blocks.length <= 16), isTrue); expect(all.last['block'], 3); expect(all.any((b) => b['block'] == 0), isFalse);
    // The contents come before any key.
    expect(all.indexWhere((b) => isTrailer(b['block'] as int)), greaterThan(all.lastIndexWhere((b) => !isTrailer(b['block'] as int))));
    for (final b in all.where((b) => isTrailer(b['block'] as int))) { expect(access(unhex(b['data'] as String)), b['block'] == 3 ? [4, 4, 4, 3] : [0, 0, 0, 3]); }
    Rec after(Rec k, List<Rec> w) => {...k, 'read': [for (final b in k['read'] as List<Rec>) {...b, 'data': w.where((x) => x['block'] == b['block']).firstOrNull?['data'] ?? b['data']}]};
    final done = after(k, all); expect(message(done)!.bytes, m);
    // A second time only the contents change.
    final q = nfcPlan(done, [1, 2, 3]); expect(q.prepares, isFalse); expect([for (final l in q.lots) for (final b in l.blocks) b['block']], [4]); expect(message(after(done, [for (final l in q.lots) ...l.blocks]))!.bytes, [1, 2, 3]);
    final long = nfcPlan(k, List.filled(300, 7)); expect(message(after(k, [for (final l in long.lots) ...l.blocks]))!.bytes.length, 300); expect(nfcPlan(k, List.filled(900, 7)).why, contains('too long'));
    expect(nfcPlan(card, m).why, contains('keys of its own'));
    // Against the app's advice: only what has to change does, and a phone finds the text afterwards.
    List<int> touched(Plan p) => [for (final l in p.lots) for (final b in l.blocks) b['block'] as int];
    final f = nfcPlan(card, m, force: true); expect([f.why, touched(f)], [null, [4, 5, 6, 8, 1, 7, 11, 3]]); expect(f.notes.single, contains('sectors 0 to 2')); expect(message(after(card, [for (final l in f.lots) ...l.blocks]))!.bytes, m);
    for (final l in f.lots) { for (final b in l.blocks) { if (isTrailer(b['block'] as int)) expect(access(unhex(b['data'] as String)), isNotNull); } }
    // The public NFC keys are there and only the list of sectors isn't. That needs no override and no new key.
    final bare = {...done, 'read': <Rec>[for (final b in done['read'] as List<Rec>) {...b, if (b['block'] == 1 || b['block'] == 2) 'data': '00' * 16, 'key': (b['block'] as int) < 4 ? _mad : _ndef}]};
    final g = nfcPlan(bare, m); expect(g.why, isNull); expect(touched(g), [1, 2]); expect(g.notes.single, contains('other key')); expect(message(after(bare, [for (final l in g.lots) ...l.blocks]))!.bytes, m);
    // As some cards are sold: the public keys, but the list twice with a check sum that doesn't fit, and ff where its version stands.
    final sold = {...bare, 'read': <Rec>[for (final b in bare['read'] as List<Rec>) {...b, 'data': switch (b['block'] as int) { 1 || 2 => '7e01${'03e1' * 7}', 3 => '${'00' * 6}787788ff${'00' * 6}', 4 => '0000fe${'00' * 13}', final n => isTrailer(n) ? '${'00' * 6}7f0788ff${'00' * 6}' : '00' * 16 }}]};
    final h = nfcPlan(sold, [1, 2, 3]); expect([h.why, touched(h), h.lots.first.keys], [null, [4, 1, 2], [(_ndef, 'a')]]); expect(message(after(sold, h.lots.first.blocks))!.bytes, [1, 2, 3]); expect(message(after(sold, [for (final l in h.lots) ...l.blocks]))!.bytes, [1, 2, 3]);
    // Nothing opens, or nothing may be written.
    expect(nfcPlan({...card, 'read': <Rec>[for (var b = 0; b < 64; b++) block(b, closed: true)]}, m, force: true).why, contains('No sector'));
    final tag = {'uid': '04112244556677', 'type': 'ntag213', 'blocks': 45, 'block_bytes': 4, 'read': <Rec>[for (var i = 0; i < 45; i++) {'block': i, 'data': const {3: 'e1101200', 4: '0103a00c', 5: '340300fe'}[i] ?? '00000000', 'key': null, 'key_type': null}]};
    final n = nfcPlan(tag, m), w = [for (final l in n.lots) ...l.blocks]; expect(w.first['block'], 5); expect(w.every((b) => (b['block'] as int) < 40), isTrue); expect(message(after(tag, w))!.bytes, m); expect(nfcPlan(tag, List.filled(140, 1)).why, contains('too long'));
    expect(nfcPlan({...tag, 'read': [for (final b in tag['read'] as List<Rec>) b['block'] == 3 ? {...b, 'data': '00000000'} : b]}, m).why, contains('only be set once'));
    expect(blockWrong(k, 0, '00' * 16), contains('never')); expect(blockWrong(k, 4, '00' * 4), contains('exactly 16')); expect(blockWrong(k, 64, '00' * 16), contains('0 to 63')); expect(blockWrong(k, 7, '00' * 16), contains('don’t fit')); expect(blockWrong(k, 4, '00' * 16), isNull); expect(blockWrong(tag, 2, '00' * 4), contains('can’t be undone'));
  });

  test('weak protection is named', () {
    List<String> of(Rec n) => [for (final w in weak(n)) w.name];
    expect(of({'security': 'Open'}), ['open']); expect(of({'security': 'wpa2', 'tkip': true, 'wps': true, 'pmf': 'none'}), ['TKIP', 'WPS', 'no frame protection']); expect(of({'security': 'WPA3', 'pmf': 'required', 'wps': false}), isEmpty); expect(of({'security': 'wep'}), ['WEP']);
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

  testWidgets('a card in use can be written anyway, after what changes was shown', (t) async {
    await show(t, 'x', const NewCardPage(), keep: true);
    await t.enterText(find.byType(TextField), 'hello'); await settle(t); await t.tap(find.text('Read the card').last); await settle(t);
    tell({'job': null, 'ended': {'op': 'rfid.read', 'result': 'done', 'why': null, 'line': '', 'file': 'Card x.json', 'state': 'ok'}}); await settle(t); await shoot(t, 'anyway-asks');
    expect(find.textContaining('keys of its own'), findsOneWidget); await t.ensureVisible(find.text('Write anyway')); await settle(t); await t.tap(find.text('Write anyway')); await settle(t); await shoot(t, 'anyway-plan');
    expect(find.textContaining('change. Key A becomes'), findsOneWidget); await t.tap(find.text('Write').last); await settle(t); await shoot(t, 'anyway-sure');
    expect(find.textContaining('can lock a sector for good'), findsOneWidget); expect(starts().where((s) => s['op'] == 'rfid.write'), isEmpty); await t.tap(find.text('Write').last); await settle(t);
    final w = starts().last['args'] as Map; expect((w['blocks'] as List).any((b) => (b as Map)['block'] == 0), isFalse); expect(t.takeException(), isNull); await t.pumpWidget(const SizedBox());
  });

  // A card a phone made ready for NFC: sector 0 takes only its other key for writing, and nobody knows it yet.
  Rec forNfc() => {...card, 'uid': '0a0b0c0d', 'read': <Rec>[for (var b = 0; b < 64; b++) {'block': b, 'data': isTrailer(b) ? '${'00' * 6}${b == 3 ? '787788c1' : '7f078840'}${'00' * 6}' : '00' * 16, 'key': b < 4 ? _mad : _ndef, 'key_type': 'a'}]};
  final source = {...card, 'read': <Rec>[for (var b = 0; b < 64; b++) {...block(b), if (!isTrailer(b)) 'data': '${b.toRadixString(16).padLeft(2, '0')}11' * 8}]};
  Map<String, Object?> ends(String op, String result, {List<int> wrote = const [], String? why, String? file}) => {'job': null, 'wrote': wrote, 'ended': {'op': op, 'result': result, 'why': why, 'line': '', 'file': file, 'state': 'ok'}};
  List<Rec> went() => [for (final s in starts()) if (s['op'] == 'rfid.write') Rec.from(s['args'] as Map)];
  List<int> of(Rec a) => [for (final b in a['blocks'] as List) (b as Map)['block'] as int];

  testWidgets('a copy goes on a card with other keys, each sector with its own, and the rest goes on', (t) async {
    await show(t, 'x', WritePage(source), keep: true); fresh = forNfc();
    await t.tap(find.text('Read the card')); await settle(t); await shoot(t, 'write-reads');
    tell(ends('rfid.read', 'done', file: 'Card y.json')); await settle(t); await shoot(t, 'write-plan');
    expect(find.textContaining('47 of 47 blocks'), findsOneWidget); expect(find.textContaining('Blocks 1 and 2 can only be written with the sector’s other key'), findsOneWidget); expect(went(), isEmpty);
    await t.enterText(find.byType(TextField), 'a0a1a2a3a4a'); await settle(t); expect(find.text('11 of 12 digits'), findsOneWidget); await t.tap(find.text('Add')); await settle(t); expect(find.textContaining('Added'), findsNothing);
    await t.enterText(find.byType(TextField), 'xy'); await settle(t); expect(find.textContaining('only 0 to 9'), findsOneWidget);
    await t.enterText(find.byType(TextField), '5b' * 6); await settle(t); await shoot(t, 'write-key'); await t.tap(find.text('Add')); await settle(t); expect(find.textContaining('Added: ${'5b' * 6}'), findsOneWidget);
    await t.tap(find.text('Write')); await settle(t); await shoot(t, 'write-sure'); await t.tap(find.text('Write').last); await settle(t);
    expect(find.textContaining('No card seen yet. Lay card 0a0b0c0d on the reader.'), findsOneWidget);
    tell({'stranger': 'dead1001'}); await settle(t); expect(find.textContaining('Another card is on the reader, dead1001.'), findsOneWidget); await shoot(t, 'write-stranger');
    tell({'stranger': null, 'tags': [blank]}); await settle(t); expect(find.textContaining('Leave the card there.'), findsOneWidget);
    // None of the keys is the other key of sector 0.
    for (var i = 0; i < 12 && of(went().last).first == 1; i++) { expect([went().last['key_type'], of(went().last)], ['b', [1, 2]]); tell(ends('rfid.write', 'no_key', why: 'None of the keys opens this card.')); await settle(t); }
    final tried = [for (final a in went()) if (of(a).first == 1) a['key']]; expect(tried.toSet().length, tried.length); expect(tried, containsAll(['5b' * 6, 'f' * 12]));
    for (var i = 0; i < 5 && state['job'] != null; i++) { expect([went().last['key'], went().last['key_type'], went().last['trailers']], [_ndef, 'a', null]); tell(ends('rfid.write', 'done', wrote: of(went().last))); await settle(t); if (i == 0) await shoot(t, 'write-half'); }
    await shoot(t, 'write-most'); expect(find.textContaining('45 of 47 blocks were written'), findsOneWidget); expect(find.textContaining('Blocks 1 and 2 stay as before'), findsOneWidget);
    // Another try does only what is left, and a refusal says where and why.
    await t.tap(find.text('Write the rest')); await settle(t); await t.tap(find.text('Write').last); await settle(t); expect(of(went().last), [1, 2]);
    tell(ends('rfid.write', 'failed', wrote: [1])); await settle(t); expect(find.textContaining('Stopped at block 2. The card didn’t take it.'), findsOneWidget); expect(find.textContaining('1 of 2 blocks'), findsOneWidget); await shoot(t, 'write-failed');
    fresh = null; expect(t.takeException(), isNull); await t.pumpWidget(const SizedBox());
  });

  testWidgets('a card that stays closed asks for its key', (t) async {
    await show(t, 'x', WritePage(source), keep: true);
    await t.tap(find.text('Read the card')); await settle(t); tell(ends('rfid.read', 'no_key', why: 'None of the keys opens this card.')); await settle(t); await shoot(t, 'write-closed');
    await t.enterText(find.byType(TextField), '5b' * 6); await settle(t); await t.tap(find.text('Add')); await settle(t);
    expect([starts().last['op'], (starts().last['args'] as Map)['keys']], ['rfid.read', ['5b' * 6]]); expect(went(), isEmpty); await t.pumpWidget(const SizedBox());
  });

  test('a card’s own rules say what can be written, and with which key', () {
    final k = forNfc(), src = [for (final b in source['read'] as List<Rec>) if (writable(source, b['block'] as int)) b];
    Rec but(int n, String t) => {...k, 'read': <Rec>[for (final b in k['read'] as List<Rec>) b['block'] == n ? {...b, 'data': '${'00' * 6}$t${'00' * 6}'} : b]};
    expect([mayWrite(k, 1), mayWrite(k, 4), mayWrite(k, 3), mayWrite(newCard(), 4), mayWrite(but(7, '0f0f0f69'), 4)], ['b', 'ab', 'b', 'a', '']);
    final p = lots(k, src); expect(p.no, isEmpty); expect(p.lots.first.keys.length, greaterThan(4)); expect(p.lots.skip(1).every((l) => l.keys.length == 1 && l.blocks.length <= 16), isTrue);
    final shut = lots({...k, 'read': <Rec>[for (final b in k['read'] as List<Rec>) b['block'] as int > 59 ? {'block': b['block'], 'data': null, 'key': null, 'key_type': null} : b]}, src); expect(shut.no, {'None of the keys opens them.': [60, 61, 62]});
    expect(lots(source, src).same.length, 47); expect(lots(source, src).lots, isEmpty); expect([ranges([1]), ranges([2, 1]), ranges([1, 2, 5, 8, 9, 10])], ['1', '1 and 2', '1, 2, 5 and 8 to 10']);
  });

  testWidgets('the serial page reads, decodes, and asks before anything is sent', (t) async {
    await show(t, 'x', const SerialPage(), keep: true);
    expect(find.textContaining('left_s'), findsNothing); expect(find.textContaining('ESP-ROM'), findsOneWidget);
    await t.tap(find.text('Binary')); await settle(t); expect(find.textContaining('01000101 01010011 01010000'), findsOneWidget); await shoot(t, 'serial-bin');
    await t.tap(find.text('Hex')); await settle(t); expect(find.textContaining('45 53 50 2d'), findsOneWidget);
    await t.tap(find.text('With heartbeat')); await settle(t); await t.tap(find.textContaining('7b 22 65 76').last); await settle(t); await settle(t); await shoot(t, 'serial-message');
    expect(find.text('lab.left_s'), findsOneWidget); expect(find.text('840'), findsOneWidget); expect(find.text('Version 1'), findsOneWidget);
    await t.tap(find.byIcon(LucideIcons.arrowLeft).last); await settle(t); await settle(t);
    Future<void> send(String s) async { await t.enterText(find.byType(TextField), s); await t.tap(find.text('Send')); await settle(t); }
    await send('wifi.send kind=probe channel=6 count=5'); expect(find.text('Run wifi.send?'), findsOneWidget); expect(starts(), isEmpty); await shoot(t, 'serial-ask');
    await t.tap(find.text('Run it')); await settle(t); expect(starts().single['args'], {'kind': 'probe', 'channel': 6, 'count': 5});
    await send('status'); expect(calls.where((c) => c.$1 == 'board.say').single.$2, 'status');
    await t.pumpWidget(const SizedBox()); await t.pump(const Duration(seconds: 1)); expect(t.takeException(), isNull);
  });

  // What the page of a saved capture shows, for each kind of network and each way it can end.
  final file = {'name': 'Homelab-IoT 2027-01-02 10.00.00.pcap', 'size': 40960, 'at': now};
  final kept = '${(file['name'] as String).replaceAll('.pcap', '')} decrypted.pcap';
  final saved = <String, (Rec, Rec?, String)>{
    'psk': (capture(), null, 'It stays on this page'), 'hidden': (capture(ssid: null), null, 'The network hides it'), 'mixed': (capture(kind: 'mixed'), null, 'WPA2 and WPA3'), 'wep': (capture(kind: 'wep'), null, 'WEP key'), 'open': (capture(kind: 'open'), result(kind: 'open', opened: 0), '10 frames with data'),
    'wpa3': (capture(kind: 'wpa3'), null, 'a new secret for every connection'), 'owe': (capture(kind: 'owe'), null, 'has no password'), 'enterprise': (capture(kind: 'enterprise'), null, 'signs in with an account'),
    'stranger': (capture(confirmed: false), null, 'that you confirmed'), 'zigbee': (capture(link: 'other'), null, 'Save to Downloads'), 'opened': (capture(link: 'opened', inside: held), null, 'Anyone who has the file'),
    'done': (capture(), result(), '300 of 390 encrypted frames decrypted.'), 'kept': (capture(), result(file: kept), 'Tap to open it'), 'wrong': (capture(), result(opened: 0, fits: false, wrong: true), 'This password doesn’t fit'), 'wep-wrong': (capture(kind: 'wep'), result(kind: 'wep', opened: 0, fits: false, wrong: true), 'This key doesn’t fit'),
    'late': (capture(), result(opened: 0, fits: false, devices: [device(1, 'none'), device(0, 'group')]), 'No usable handshake'), 'right': (capture(), result(opened: 0, devices: [device(1, 'early')]), 'The password is right'),
  };
  for (final e in saved.entries) {
    testWidgets('a capture, ${e.key}, fits on every screen', (t) async {
      for (final (n, w, s, d) in [('', 412.0, 1.0, false), ('-dark', 412.0, 1.0, true), ('-big', 320.0, 1.6, false)]) {
        final (a, b, says) = e.value; looked = a; answered = b ?? result();
        await show(t, 'pcap-${e.key}$n', PcapPage(file), w: w, scale: s, dark: d, keep: true);
        if (b != null) { await t.tap(find.byIcon(e.key == 'open' ? LucideIcons.eye : LucideIcons.lockOpen).last); await settle(t); }
        for (var i = 0; i < 200 && find.textContaining(says).evaluate().isEmpty; i++) { await t.drag(find.byType(ListView).first, const Offset(0, -120)); await t.pump(); } expect(find.textContaining(says), findsWidgets); await shoot(t, 'pcap-${e.key}$n-2');
        for (var i = 0; i < 30; i++) { await t.drag(find.byType(ListView).first, const Offset(0, -500)); await t.pump(); if (i == 0) await shoot(t, 'pcap-${e.key}$n-3'); }
        expect(find.text('Delete'), findsOneWidget); expect(t.takeException(), isNull, reason: '${e.key}$n');
        await t.pumpWidget(const SizedBox());
      }
    });
  }

  testWidgets('a password opens a capture, and is gone with the page', (t) async {
    files = [file]; Bench.it.files = files;
    final word = String.fromCharCodes([for (var i = 0; i < 12; i++) 97 + Random().nextInt(26)]);
    await show(t, 'x', JobPage('wifi.capture', target: nets[1]), keep: true);
    await t.tap(find.text(file['name'] as String)); await settle(t); await settle(t); expect(find.byType(PcapPage), findsOneWidget);
    final box = find.descendant(of: find.byType(PcapPage), matching: find.byType(TextField)); final list = find.descendant(of: find.byType(PcapPage), matching: find.byType(Scrollable)).first;
    await t.scrollUntilVisible(box, 150, scrollable: list); expect(t.widget<TextField>(box).obscureText, isTrue);
    await t.enterText(box, word); await t.tap(find.text('Decrypt').last); await settle(t);
    Rec sent() => Rec.from(calls.lastWhere((c) => c.$1 == 'board.wifi.open').$2 as Map);
    expect([sent()['key'], sent()['keep']], [word, false]);
    answered = result(file: kept); files = [file, {...file, 'name': kept}];
    await t.scrollUntilVisible(find.text('Keep a decrypted file'), 300, scrollable: list, maxScrolls: 100); await Scrollable.ensureVisible(t.element(find.text('Keep a decrypted file')), alignment: .5); await t.pump(); await t.tap(find.text('Keep a decrypted file')); await settle(t); expect(sent()['keep'], true);
    looked = capture(link: 'opened', inside: held); await t.scrollUntilVisible(find.text(kept), 100, scrollable: list); await t.tap(find.text(kept)); await settle(t); await settle(t); expect(find.text('Decrypted capture'), findsOneWidget); expect(find.byType(TextField), findsNothing);
    // Only the phone's own answer to this one question ever had it.
    expect(calls.where((c) => '${c.$2}'.contains(word)).every((c) => c.$1 == 'board.wifi.open'), isTrue);
    await t.pumpWidget(const SizedBox());
    await show(t, 'x', PcapPage(file), keep: true); looked = capture(); await show(t, 'x', PcapPage(file), keep: true); await t.scrollUntilVisible(find.byType(TextField), 150, scrollable: find.byType(Scrollable).first); expect(t.widget<TextField>(find.byType(TextField)).controller!.text, ''); await t.pumpWidget(const SizedBox());
  });

  testWidgets('a silent board can still be listened to', (t) async {
    state = {'at': 'silent', 'ended': null};
    await show(t, 'x', const SerialPage(), keep: true);
    await t.tap(find.text('Just listen')); await settle(t); expect(calls.where((c) => c.$1 == 'board.listen').single.$2, 115200);
    ear = 115200; await settle(t); expect(find.text('Listening at 115200 baud'), findsOneWidget);
    await t.pumpWidget(const SizedBox()); expect(calls.last.$1, 'board.hush');
  });

  testWidgets('a block opens into its parts', (t) async {
    await show(t, 'x', const CardPage('Card dead1001 2027-01-02 10.00.00.json'), keep: true);
    await t.scrollUntilVisible(find.text('Keys and access rules').first, 200, scrollable: find.byType(Scrollable).first); await settle(t);
    await t.tap(find.text('Keys and access rules').first); await settle(t); await shoot(t, 'block');
    expect(find.textContaining('Key A changes keys and rules.'), findsOneWidget); expect(t.takeException(), isNull); await t.pumpWidget(const SizedBox());
  });

  test('typed commands', () {
    expect(typed('wifi.survey channels=[1, 6] dwell_ms=300').$2, {'channels': [1, 6], 'dwell_ms': 300});
    // An ID of digits only stays text.
    expect(typed('rfid.read uid=12345678').$2, {'uid': '12345678'}); expect(typed('ble.advertise name="My board"').$2, {'name': 'My board'});
    final (op, args, wrong) = typed('{"id":4,"op":"ble.scan","active":true}'); expect([op, args, wrong], ['ble.scan', {'active': true}, null]);
    for (final s in ['', 'link.baud baud=3000000', 'lab.open seconds=900', 'rm', 'wifi.survey 6', 'wifi.survey foo=1', '{"op":', 'display.chip']) { expect(typed(s).$3, isNotNull, reason: s); }
  });

  test('blocks say only what their bytes show', () {
    Rec c(Map<int, String> b, {String uid = 'dead1001', int size = 16, String type = 'mifare-1k', int blocks = 64}) => {'uid': uid, 'type': type, 'blocks': blocks, 'block_bytes': size, 'read': <Rec>[for (final e in b.entries) {'block': e.key, 'data': e.value, 'key': null, 'key_type': null}]};
    List<Bit> of(Rec k, int n) => taken(k, (k['read'] as List<Rec>).firstWhere((b) => b['block'] == n), message(k)?.blocks ?? const {});
    // The rules every new card has, and the ones of a card with NFC data.
    expect(access(unhex('000000000000ff078069ffffffffffff')), [0, 0, 0, 1]); expect(access(unhex('00000000000078778869ffffffffffff')), [4, 4, 4, 3]); expect(access(unhex('000000000000ff078169ffffffffffff')), isNull);
    final mad = c({0: 'dead1001d2${'00' * 11}', 1: '140103e103e103e103e103e103e103e1', 2: '03e1' * 8, 3: '000000000000787788c1ffffffffffff', 4: '0000030bd1010755026162632e6e6cfe', 5: '00' * 16, 6: '00' * 16, 8: '05000000faffffff0500000000ff00ff', 9: '05000000faffffff0500000000ff00fe'});
    final m = message(mad)!; expect(m.blocks, {4}); expect(_hex(m.bytes), 'd1010755026162632e6e6c');
    expect(blockName(mad, 1, m.blocks), 'List of what each sector is for'); expect(blockName(mad, 4, m.blocks), 'NFC data'); expect(blockName(mad, 5, m.blocks), isNull);
    expect(blockName(mad, 8, const {}), 'A number, stored three times: 5'); expect(blockName(mad, 9, const {}), isNull);
    expect(of(mad, 0)[1].says, 'Doesn’t fit the ID'); expect(of(c({0: 'dead100162${'00' * 11}'}), 0)[1].says, 'Fits the ID');
    // One wrong byte in the list, and nothing is claimed.
    expect(message(c({1: '150103e103e103e103e103e103e103e1', 2: '03e1' * 8, 3: '000000000000787788c1ffffffffffff', 4: '0000030bd1010755026162632e6e6cfe'})), isNull);
    final tag = c({0: '04112233', 1: '44556677', 2: '00480000', 3: 'e1101200', 4: '0103a00c', 5: '34030bd1', 6: '01075502', 7: '6162632e', 8: '6e6cfe00'}, uid: '04112244556677', size: 4, type: 'ntag213', blocks: 45);
    expect(_hex(message(tag)!.bytes), 'd1010755026162632e6e6c'); expect(of(tag, 3)[2].says, '144 bytes'); expect(of(tag, 2)[0].says, 'Fits the ID');
    expect(message(c({3: 'e1101200', 4: '03ff0fff'}, size: 4, type: 'ntag213')), isNull); expect(message(c({3: 'e1101200', 4: '03200000'}, size: 4)), isNull);
  });

  test('a message opens into its fields', () {
    final b = [1, 0x10, 5, 1, 1, 6, 0xcc, 2, 0x40, 0x42, 0x0f, 0, 0, 0, 0, 0, 0x2c, 1, 3, 0, 8, 2, 3, 9, 9, 9, 9];
    expect([for (final x in opened(b)) x.says], containsAll(['Wi-Fi', '6', '-52 dBm', 'sent by the board', '1.000000 s', '300 bytes', '3 bytes'])); expect(opened(b).expand((x) => x.bytes), b);
    expect(shown([0, 65, 255], 'bin'), '00000000 01000001 11111111'); expect(shown([0, 65, 255], 'text'), '.A.'); expect(fields('{"a":{"b":[1,2]},"c":null}'), [('a.b', '1, 2'), ('c', 'null')]);
  });

  test('the same card opens with the keys it was read with, and nothing dangerous is written', () {
    Rec other(Rec k) => {...k, 'read': <Rec>[for (final b in (k['read'] as List).cast<Rec>()) {...b, if (b['data'] != null && !isTrailer(b['block'] as int)) 'data': '77' * ((b['data'] as String).length ~/ 2)}]};
    List<Rec> from(Rec k) => [for (final b in (k['read'] as List).cast<Rec>()) if (writable(k, b['block'] as int)) b];
    final own = lots(other(card), from(card)).lots, all = [for (final l in own) for (final b in l.blocks) b['block'] as int];
    expect(own.every((l) => l.blocks.length <= 16), isTrue); expect(all, isNot(contains(0))); expect(all.where(isTrailer), isEmpty); expect(all.every((b) => b < 60), isTrue);
    expect(own.firstWhere((l) => l.blocks.any((b) => b['block'] == 20)).keys.single.$1, '5a' * 6);
    final ntag = {'uid': '04aabbccddeeff', 'type': 'ntag213', 'blocks': 45, 'block_bytes': 4, 'read': [for (var i = 0; i < 45; i++) {'block': i, 'data': '00000000', 'key': null, 'key_type': null}]};
    final n = lots({...ntag, 'read': [for (final b in ntag['read'] as List<Rec>) {...b, 'data': '11111111'}]}, from(ntag)).lots; expect([for (final l in n) for (final b in l.blocks) b['block']], [for (var i = 4; i < 40; i++) i]); expect(n.every((l) => l.keys.isEmpty), isTrue);
  });

  test('bytes, words and the 31 bytes of a broadcast', () {
    expect(bytesOf('0x08 01:FF'), '0801ff'); expect(bytesOf('abc'), isNull); expect(bytesOf('hello'), isNull);
    expect(wordsOf('446f6f7200'), 'Door'); expect(wordsOf('0102'), isNull); expect(wordsOf('0000'), isNull);
    expect(broadcast(name: 'Backchatter', services: const [], data: ''), (16, null)); expect(broadcast(name: '', services: const [], data: '').$2, isNotNull);
    expect(broadcast(name: 'x' * 26, services: const [], data: ''), (31, null)); expect(broadcast(name: 'x' * 27, services: const [], data: '').$2, isNotNull);
    expect(mhz(2437000000), '2437 MHz'); expect(mhz(2402500000), '2402.5 MHz');
  });
}
