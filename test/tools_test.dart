import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:backchatter/console.dart';
import 'package:backchatter/live.dart';
import 'package:backchatter/phone.dart';
import 'package:backchatter/tool_screens.dart';
import 'package:backchatter/tools.dart';
import 'package:backchatter/ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Answers in the shape the Kotlin side gives them. Set SHOTS to a folder to keep pictures of every page.
final now = DateTime.now().millisecondsSinceEpoch;
Rec net(String s, int ch, String band, int level, String sec, {bool using = false, String? copy}) => {'ssid': s, 'bssid': '02:00:00:00:$ch:${-level}', 'level': level, 'channel': ch, 'band': band, 'security': sec, 'using': using, 'copy': copy};
Rec dev(String kind, int level, double m, {String? name, bool tag = false, bool follows = false}) => {'key': '$kind$level', 'kind': kind, 'name': name, 'tag': tag, 'level': level, 'metres': m, 'follows': follows, 'places': follows ? 2 : 0, 'since': follows ? now - 3600000 : null};
Rec tower(String g, int? cell, int level, {bool own = false, bool odd = false}) => {'gen': g, 'own': own, 'mcc': '001', 'mnc': '01', 'area': 12, 'cell': cell, 'code': 3, 'channel': 620000, 'band': 78, 'operator': 'Test operator', 'level': level, 'signs': odd ? ['It uses a test network number', 'It names no neighbours'] : [], 'odd': odd, 'first': false};
final found = <String, Rec>{
  'wifi': {'nets': [net('Cafe Guest', 1, '2.4 GHz', -60, 'Open', copy: 'Another Cafe Guest here uses WPA2'), net('Cafe Guest', 6, '2.4 GHz', -45, 'WPA2', using: true), net('', 11, '2.4 GHz', -80, 'WEP'), net('Upstairs', 36, '5 GHz', -70, 'WPA3'), net('Six', 37, '6 GHz', -70, 'WPA3')], 'old': true},
  'ble': {'devices': [dev('Find My tag', -60, 1.1, tag: true, follows: true), dev('Samsung SmartTag', -70, 2.8, tag: true), dev('Headphones', -50, .4, name: 'A very long name that someone gave to their headphones'), dev('Unknown device', -90, 17.4)], 'located': false},
  'cell': {'towers': [tower('5G', 40131, -84, own: true), tower('4G', 39007, -70, odd: true), tower('4G', null, -140)], 'lat': null, 'lon': null},
  'sat': {'sats': [for (var i = 0; i < 18; i++) {'sys': ['GPS', 'Galileo', 'GLONASS', 'BeiDou', 'NavIC'][i % 5], 'id': i + 1, 'az': i * 47.0 % 360, 'el': 8.0 + i * 4, 'db': i == 3 ? 0.0 : 20.0 + i, 'used': i.isEven, 'l5': false}], 'signs': ['All signals are equally strong, as from one transmitter', 'Satellite time is 40 s off the phone’s'], 'lat': 1.5, 'lon': 2.5, 'accuracy': 3.4},
  'sound': {'bars': [for (var i = 0; i < 96; i++) i == 74 ? 62 : 50 - i ~/ 3], 'khz': 18.6, 'over': 31},
  'magnet': {'values': [for (var i = 0; i < 80; i++) 45 + (i > 40 ? (i - 40) * 3 : i % 3)], 'start': 45, 'max': 162},
  'home': {'gate': '192.168.1.1', 'devices': [for (final (i, k) in ['Router', 'Camera', 'Computer', 'TV or speaker', 'Printer', 'Smart home device', 'Apple device', 'Device', 'Device', 'Device', 'Device', 'This phone'].indexed) {'ip': '192.168.1.${i + 1}', 'name': i == 2 ? 'Laptop with a long name' : null, 'kind': k, 'ports': [if (i == 1) ...[{'port': 23, 'name': 'Telnet'}, {'port': 554, 'name': 'Live video'}]], 'offers': ['_http._tcp'], 'new': i == 4}], 'maps': [{'out': '8080', 'to': '192.168.1.2:80', 'what': 'camera', 'proto': 'TCP'}]},
  'posture': {'checks': [for (final (i, s) in ['stop', 'wait', 'ok', 'ok', 'ok', 'ok', 'unknown', 'ok', 'ok', 'ok', 'ok'].indexed) {'id': '$i', 'name': 'Check number $i', 'state': s, 'found': 'What was found in this phone’s settings', 'settings': s == 'unknown' ? null : 'x'}]},
  'integrity': {'steps': [for (final (n, s) in [('Key', 'ok'), ('Start', 'ok'), ('System', 'ok'), ('Update', 'wait')]) {'name': n, 'state': s, 'text': 'The bootloader is locked'}], 'chain': [{'name': 'CN=Key', 'to': now}, {'name': 'CN=Root', 'to': now}], 'bootKey': 'ab' * 32},
  'calls': {'answers': [for (final (c, n, s, to) in [('*#21#', 'Every call', 'Not forwarded', null), ('*#67#', 'When busy', 'Forwarded to +10000000000', '+10000000000'), ('*#61#', 'When you don’t answer', null, null)]) {'code': c, 'when': n, 'said': s, 'to': to, 'state': 'ok'}], 'sims': [{'name': 'Work', 'operator': 'Test', 'country': 'in', 'esim': true, 'slot': 1}, {'name': 'Home', 'operator': 'Test', 'country': 'in', 'esim': false, 'slot': 2}]},
  'link': {'url': 'https://short.example/a', 'end': 'https://arnazon.example/login?x=1', 'host': 'arnazon.example', 'hops': [{'url': 'https://short.example/a', 'code': 301, 'type': '', 'note': null}, {'url': 'https://arnazon.example/login?x=1', 'code': 200, 'type': 'text/html', 'note': null}], 'signs': [{'state': 'stop', 'text': 'It looks like amazon.com, but isn’t'}, {'state': 'wait', 'text': 'The page asks for a password'}]},
  'inspect': {'pkg': 'org.example.app', 'label': 'Example', 'version': '1.2', 'target': 28, 'min': 21, 'size': 12345678, 'installed': true, 'sha': 'ab' * 32, 'signer': 'CN=Example', 'notes': [{'state': 'stop', 'text': 'Built for testing, so other tools can open its data'}, {'state': 'leak', 'text': '2 tracking companies inside'}, {'state': 'none', 'text': 'Its data can be part of a backup'}], 'strong': ['Use the camera'], 'permissions': ['android.permission.CAMERA'], 'doors': ['Screen: .Main', 'Data: .Files'], 'trackers': ['Adjust', 'Branch'], 'libs': ['libx.so (arm64-v8a)'], 'hosts': ['api.example.com', 'app.adjust.com'], 'file': 'cd' * 32},
};
const states = {'wifi': 'stop', 'ble': 'stop', 'cell': 'stop', 'sat': 'stop', 'link': 'stop', 'sound': 'leak', 'posture': 'stop', 'inspect': 'stop', 'calls': 'wait', 'integrity': 'wait'};
bool full = true;

Object? answer(MethodCall m) => switch (m.method) {
  'last' => full ? [for (final e in found.entries) {'id': 1, 'tool': e.key, 'at': now - 120000, 'state': states[e.key] ?? 'ok', 'result': 'What it found', 'data': jsonEncode(e.value)}] : const [],
  'findings' => full ? [{'key': 'a', 'tool': 'wifi', 'first': now, 'last': now, 'state': 'stop', 'title': 'A copy', 'detail': 'Detail', 'advice': 'Advice', 'settled': null}] : const [],
  'guards' => full ? ['honey', 'files'] : const [],
  'here' => {'wifi': full, 'listening': full ? [2323, 2222, 1883] : const [], 'android': full ? 36 : 33, 'release': '13'},
  'visits' => !full ? const [] : m.arguments == 'honey'
    ? [{'at': now, 'who': '192.168.1.2', 'what': '2323', 'said': 'root\n1234\n'}, {'at': now, 'who': '192.168.1.9', 'what': '8080', 'said': 'GET /admin HTTP/1.1\nAuthorization: Basic YWRtaW46YWRtaW4='}, {'at': now, 'who': '192.168.1.9', 'what': '1883', 'said': ''}]
    : [{'at': now, 'who': 'passwords-old-123.txt', 'what': 'opened', 'said': 'org.example.app'}],
  'planted' => full ? [{'name': 'passwords-old-123.txt', 'first': now - 86400000}, {'name': 'wallet-recovery-456.txt', 'first': now}] : const [],
  'notices' => {'on': full, 'apps': full ? [{'pkg': 'org.example.app', 'n': 20, 'loud': 12, 'at': now}] : const [], 'times': full ? [for (var i = 0; i < 40; i++) now - i * i * 100000] : const []},
  'server' => [{'pkg': 'org.example.app', 'host': 'x', 'n': 3, 'last': now}],
  'flows' => [{'id': 1, 'at': now, 'host': 'api.example.com', 'ip': '192.0.2.1', 'pkg': 'org.example.app', 'label': 'Example'}],
  'app' => {'servers': [{'host': 'app.adjust.com', 'n': 4, 'last': now}], 'permissions': const []},
  'prefs' => <String, String>{}, 'seen' || 'runs' || 'captures' || 'rules' || 'minute' => const [],
  'apps' => [for (final (i, n) in ['Example', 'Other app with a rather long name'].indexed) {'pkg': i == 0 ? 'org.example.app' : 'org.example.b', 'label': n, 'system': 0, 'removed': 0, 'n': 90 - i * 60, 'up': 1000, 'down': 5000, 'version': '1.2', 'hosts': i == 0 ? 'app.adjust.com' : null}],
  'status' => <String, Object?>{},
  'allow' => true, _ => null,
};

final shots = Platform.environment['SHOTS'];
Future<void> show(WidgetTester t, String name, Widget page, {double w = 320, double scale = 1.5, bool dark = false}) async {
  t.view.physicalSize = Size(w, 900); t.view.devicePixelRatio = 1;
  await t.pumpWidget(RepaintBoundary(key: key, child: MaterialApp(debugShowCheckedModeBanner: false, theme: look(dark ? Tones.night : Tones.day), home: MediaQuery(data: MediaQueryData(size: Size(w, 900), textScaler: TextScaler.linear(scale)), child: page))));
  await t.pump(const Duration(milliseconds: 300)); await t.pump(const Duration(milliseconds: 300));
  await shoot(t, name);
  // Everything further down has to lay out too.
  for (var i = 0; i < 8 && find.byType(ListView).evaluate().isNotEmpty; i++) { await t.drag(find.byType(ListView).first, const Offset(0, -600)); await t.pump(); }
  expect(t.takeException(), isNull, reason: name);
}

final key = GlobalKey();
Future<void> shoot(WidgetTester t, String name) async {
  if (shots != null) {
    final r = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await t.runAsync(() async { final b = await (await r.toImage(pixelRatio: 1.5)).toByteData(format: ui.ImageByteFormat.png); File('$shots/$name.png').writeAsBytesSync(b!.buffer.asUint8List()); });
  }
}

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  setUpAll(() async {
    messenger.setMockMethodCallHandler(Phone.api, (m) async => answer(m));
    Future<void> font(String family, List<String> files) { final l = FontLoader(family); for (final f in files) { l.addFont(File(f).readAsBytes().then((b) => ByteData.sublistView(b))); } return l.load(); }
    await font('Archivo', ['assets/fonts/Archivo.ttf']); await font('Iosevka', ['assets/fonts/Iosevka-400.ttf', 'assets/fonts/Iosevka-600.ttf']);
    final k = jsonDecode(File('.dart_tool/package_config.json').readAsStringSync())['packages'] as List, root = Uri.parse(k.firstWhere((p) => p['name'] == 'lucide_icons_flutter')['rootUri'] as String).toFilePath();
    await font('packages/lucide_icons_flutter/Lucide', ['$root/assets/lucide.ttf']);
  });

  Map<String, Widget> pages() => {
    for (final id in ['wifi', 'ble', 'cell', 'sat', 'sound', 'magnet', 'home', 'posture', 'integrity', 'calls']) id: RunPage(toolOf(id)),
    'honey': const HoneyPage(), 'files': const FilesPage(), 'link': const LinkPage(), 'notif': const NoticesPage(), 'inspect': const InspectPage(), 'quarantine': const QuarantinePage(), 'console': const ConsolePage(),
  };

  for (final f in [true, false]) {
    testWidgets('every tool page fits a narrow screen with large text, ${f ? 'with results' : 'empty'}', (t) async {
      full = f;
      await t.runAsync(() async { await Phone.it.loadApps(); await Kit.it.load(); });
      for (final e in pages().entries) { await show(t, '${e.key}-narrow-$f', e.value, dark: f); if (shots != null) await show(t, '${e.key}-$f', e.value, w: 412, scale: 1); await t.pumpWidget(const SizedBox()); }
    });
  }

  testWidgets('what a running tool says so far is enough to draw', (t) async {
    full = true;
    await t.runAsync(Kit.it.load);
    Rec heard(Rec r, {int ago = 0}) => {...r, 'seen': now - ago, 'gone': ago > 15000};
    final nets = [for (final (i, n) in (found['wifi']!['nets'] as List).indexed) heard(n as Rec, ago: i * 9000)], devs = [for (final (i, n) in (found['ble']!['devices'] as List).indexed) heard(n as Rec, ago: i * 9000)], homes = found['home']!['devices'] as List;
    final towers = [for (final (i, n) in (found['cell']!['towers'] as List).indexed) {...n as Rec, 'id': 't$i', 'gone': i == 1}];
    final said = <String, List<Rec>>{
      'wifi': [{}, {'nets': const [], 'n': 0, 'scanned': 0, 'next': now, 'scanning': true, 'limited': true}, {'nets': nets, 'n': 4, 'scanned': now - 9000, 'next': now + 21000, 'scanning': false, 'limited': true}, {'nets': nets, 'n': 4, 'scanned': now, 'next': now, 'limited': false, 'paused': 40}],
      'ble': [{}, {'n': 0, 'devices': const []}, {'n': 4, 'all': 9, 'devices': devs}],
      'sat': [{'now': 'Waiting for the first satellite'}, {'sats': const [], 'signs': const []}, {'sats': found['sat']!['sats'], 'n': 17, 'signs': const [], 'fix': 23400, 'lat': 1.5, 'lon': 2.5, 'accuracy': 4.0}],
      'sound': [{}, {'bars': found['sound']!['bars'], 'peak': [for (final b in found['sound']!['bars'] as List) (b as int) + 4], 'khz': null, 'over': 4}, {'bars': found['sound']!['bars'], 'khz': 18.6, 'over': 31}],
      'magnet': [{}, {'ut': 50, 'values': [45, 50], 'start': 45, 'max': 50}],
      'cell': [{'now': 'No towers heard. Is a SIM in, and airplane mode off?'}, {'towers': towers, 'n': 2, 'shown': '5G', 'lines': {'t0': [for (var i = 0; i < 60; i++) [i * 2, -84 - i % 7]], 't1': [[0, -70], [90, -75]]}, 'steps': [[0, '4G'], [40, '2G'], [60, null], [70, '5G']], 'changes': [{'at': now, 'state': 'stop', 'text': 'From 4G to 2G 39007'}, {'at': now, 'state': 'none', 'text': 'Moved to 5G 40131'}]}],
      'home': [{'part': .2, 'n': 0, 'devices': const []}, {'n': 12, 'gate': '192.168.1.1', 'partial': true, 'part': .6, 'now': 'Asked 120 of 253 addresses', 'devices': [for (final (i, h) in homes.indexed) {...h as Rec, 'seen': now - 90000, 'gone': i == 5}], 'events': [{'at': now, 'text': 'Laptop joined'}], 'maps': null}],
      'calls': [{'now': 'When busy', 'answers': (found['calls']!['answers'] as List).take(1).toList()}], 'posture': [{'checks': (found['posture']!['checks'] as List).take(3).toList()}], 'integrity': [{'now': 'The chip is signing its answer'}],
    };
    for (final e in said.entries) { for (final d in e.value) {
      Kit.it.busy[e.key] = {'from': now - 42000, ...d};
      await show(t, 'live-${e.key}', RunPage(toolOf(e.key)));
      if (shots != null) { await show(t, 'live-${e.key}', RunPage(toolOf(e.key)), w: 412, scale: 1); await show(t, 'live-${e.key}-dark', RunPage(toolOf(e.key)), w: 412, scale: 1, dark: true); }
      Kit.it.busy.remove(e.key); await t.pumpWidget(const SizedBox());
    } }
  });

  testWidgets('rows stand still under a finger and while the list is held', (t) async {
    full = true;
    await t.runAsync(Kit.it.load);
    void hear(List<(String, int)> l) { Kit.it.busy['ble'] = {'from': now, 'n': l.length, 'devices': [for (final (k, v) in l) {'key': k, 'kind': 'Headphones', 'name': k, 'tag': false, 'follows': false, 'level': v, 'metres': 1.0, 'seen': now, 'gone': false}]}; Kit.it.notifyListeners(); }
    double top(String s) => t.getTopLeft(find.text(s)).dy;
    hear([('one', -50), ('two', -70)]);
    await show(t, 'hold', RunPage(toolOf('ble')), w: 412, scale: 1);
    await t.drag(find.byType(ListView).first, const Offset(0, 2000)); await t.pump(const Duration(seconds: 2));
    final g = await t.startGesture(t.getCenter(find.text('one')));
    hear([('one', -90), ('two', -40), ('new', -30)]); await t.pump();
    expect(top('one') < top('two') && top('two') < top('new'), isTrue);
    await g.cancel(); await t.tap(find.bySemanticsLabel('Hold the list still')); await t.pump();
    hear([('two', -40)]); await t.pump();
    expect(find.text('one'), findsOneWidget);
    Kit.it.busy.remove('ble'); await t.pumpWidget(const SizedBox());
  });

  test('rows only climb when they are clearly stronger', () {
    final l = steady(const [], {'a': (1, -60), 'b': (1, -50), 'tag': (0, -90)});
    expect(l, ['tag', 'b', 'a']);
    expect(steady(l, {'a': (1, -52), 'b': (1, -55), 'tag': (0, -90)}), l);
    expect(steady(l, {'a': (1, -40), 'b': (1, -55), 'tag': (0, -90), 'c': (1, -41)}), ['tag', 'a', 'c', 'b']);
    expect(steady(l, {'a': (1, -40), 'b': (1, -55), 'c': (0, -20)}, held: true), ['b', 'a', 'c']);
  });

  testWidgets('the console answers', (t) async {
    full = true;
    await t.runAsync(() async { await Phone.it.loadApps(); await Kit.it.load(); });
    await show(t, 'console', const ConsolePage(), w: 412, scale: 1);
    Future<void> type(String s, String want) async { await t.enterText(find.byType(TextField), s); await t.testTextInput.receiveAction(TextInputAction.done); await t.pumpAndSettle(); expect(find.textContaining(want, skipOffstage: false), findsWidgets, reason: s); }
    await type('busy', '90'); await type('who api.example.com', '3 times'); await type('app exam', 'Permissions allowed'); await type('find example', 'api.example.com'); await type('wifi', 'Hidden network');
    await type('towers', '5G 40131'); await type('findings', 'A copy'); await type('decode aGVsbG8gd29ybGQ=', 'hello world'); await type('nonsense', 'isn’t a command'); await type('stop', 'Nothing is running'); await type('apps', '2 apps');
    await type('busy', '90'); await shoot(t, 'console-used');
  });

  test('what a visitor of the honeypot did', () {
    expect(visitWords(2323, 'root\n1234\n'), 'Tried root with the password 1234');
    expect(visitWords(8080, 'GET / HTTP/1.1\nAuthorization: Basic YWRtaW46YTpi'), 'Tried admin with the password a:b');
    expect(visitWords(8080, 'GET /x HTTP/1.1'), 'Asked for /x');
    expect(visitWords(1883, ''), 'Looked, and sent nothing');
    expect(codeWords('WIFI:T:WPA;S:My\\;Net;P:x;;')!.$2, contains('“My;Net”'));
    expect(codeWords('hello'), isNull);
  });
}
