import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:backchatter/phone.dart';
import 'package:backchatter/street.dart';
import 'package:backchatter/tools.dart';
import 'package:backchatter/towers.dart';
import 'package:backchatter/ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// A made-up town in the open sea, in the shape the Kotlin side gives. Set SHOTS to a folder to keep pictures.
final now = DateTime.now().millisecondsSinceEpoch;
const day = 86400000, la = 1.5, lo = 2.5;
Rec tower(String g, int? cell, int level, {bool? own, int? ta, int code = 7, int channel = 1300, int band = 3, String op = 'Test operator'}) =>
  {'gen': g, 'own': ?own, 'mcc': cell == null ? null : '001', 'mnc': cell == null ? null : '01', 'area': cell == null ? null : 12, 'cell': cell, 'code': code, 'channel': channel, 'band': band, 'operator': op, 'level': level, 'ta': ?ta};
/// A place so many metres north and east of the middle.
(double, double) at(double n, double e) => (la + n / 111320, lo + e / 111320);
Rec place(String key, double n, double e, int level, {int? ta}) { final (a, b) = at(n, e); return {'key': key, 'at': now, 'lat': a, 'lon': b, 'level': level, 'ta': ta}; }
Rec kept(Rec t, {int first = 20, int last = 3, int n = 4, int? best}) => {'key': keptKey(t), 'first': now - first * day, 'last': now - last * day, 'n': n, 'data': jsonEncode({...t..remove('own'), 'best': best ?? t['level']})};

final live = [
  tower('4G', 39007, -84, own: true, ta: 5), tower('4G', 39008, -93, own: false, code: 8), tower('4G', 51200, -101, own: false, code: 41),
  tower('4G', null, -104, own: false, code: 112), tower('4G', null, -109, own: false, code: 113, channel: 3050), tower('5G', null, -98, own: false, code: 501, channel: 636000, band: 78),
];
List<Rec> seen = [], near = [], places = [], nears = [], opened = [];
void fill() {
  final old = [for (var i = 0; i < 14; i++) tower(i % 5 == 4 ? '2G' : i % 3 == 2 ? '5G' : '4G', 60000 + i * 300, -88 - i, code: 20 + i, op: i.isEven ? 'Test operator' : 'Another one')];
  seen = [for (final t in live) if (t['cell'] != null) kept({...t}, last: 0, first: 40, n: 31), for (final (i, t) in old.indexed) kept(t, last: 1 + i * 3, first: 30 + i * 3, n: 1 + i)];
  near = [for (final t in live) if (t['cell'] == null) kept({...t}, last: 0, n: 9), kept(tower('4G', null, -99, code: 300), last: 12, first: 12, n: 1)];
  places = [
    for (final t in live) if (t['cell'] != null) place(keptKey(t), 20, -60, t['level'] as int, ta: t['ta'] as int?),
    // Walked around the first two: these get a place of our own guess. The rest was heard at one spot each.
    for (var k = 0; k < 2; k++) for (var i = 0; i < 6; i++) place(keptKey(old[k]), 700.0 - k * 1700 + cos(i) * 420, -600.0 + k * 900 + sin(i) * 420, -80 - i * 4),
    for (final (i, t) in old.indexed.skip(2)) place(keptKey(t), sin(i * 2.1) * (400 + i * 190), cos(i * 2.1) * (400 + i * 190), -86 - i % 4 * 8, ta: i == 6 ? 9 : null),
  ];
  nears = [for (final r in near) place('${r['key']}', -300, 500, -101)];
  opened = [];
}

Object? answer(MethodCall m) => switch ((m.method, m.arguments)) {
  ('seen', 'cell') => seen, ('seen', 'near') => near, ('seen', 'mast') => opened, ('map.places', 'cell') => places, ('map.places', 'near') => nears,
  ('map.here', _) => {'lat': la, 'lon': lo, 'accuracy': 12.0, 'at': now},
  ('map.tile', _) => _tile(m.arguments as Map),
  ('map.mast', final k) => asked.add('$k') ? null : null,
  ('last', _) => lastRun, ('findings' || 'guards' || 'seen' || 'map.places' || 'runs', _) => const [], ('prefs', _) => <String, String>{}, _ => null,
};
final asked = <String>{};
List<Rec> lastRun = const [];

/// Streets for the pictures, drawn here so that nothing is fetched.
final tiles = <bool, Uint8List>{};
Uint8List _tile(Map a) => tiles[((a['x'] as int) + (a['y'] as int)).isEven]!;
Future<Uint8List> streets(int seed) async {
  final r = ui.PictureRecorder(), c = Canvas(r), road = Paint()..color = const Color(0xffffffff)..strokeWidth = 9, rim = Paint()..color = const Color(0xffd0c8c0)..strokeWidth = 11, x = Random(seed);
  c.drawColor(const Color(0xfff2efe9), BlendMode.src);
  for (var i = 0; i < 14; i++) { c.drawRect(Rect.fromLTWH(x.nextDouble() * 230, x.nextDouble() * 230, 16 + x.nextDouble() * 22, 12 + x.nextDouble() * 18), Paint()..color = const Color(0xffd9d0c9)); }
  c.drawRect(const Rect.fromLTWH(150, 30, 70, 50), Paint()..color = const Color(0xffcdebb0));
  for (final p in [rim, road]) { c.drawLine(const Offset(0, 64), const Offset(256, 64), p); c.drawLine(const Offset(0, 192), const Offset(256, 192), p); c.drawLine(const Offset(128, 0), const Offset(128, 256), p); }
  final b = await (await r.endRecording().toImage(256, 256)).toByteData(format: ui.ImageByteFormat.png);
  return b!.buffer.asUint8List();
}

final shots = Platform.environment['SHOTS'], key = GlobalKey();
Future<void> settle(WidgetTester t) async { for (var i = 0; i < 12; i++) { await t.pump(const Duration(milliseconds: 60)); } }
Future<void> shoot(WidgetTester t, String name) async {
  if (shots == null) return;
  for (var i = 0; i < 6; i++) { await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60))); await t.pump(const Duration(milliseconds: 200)); }
  final r = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await t.runAsync(() async { final b = await (await r.toImage(pixelRatio: 2)).toByteData(format: ui.ImageByteFormat.png); File('$shots/$name.png').writeAsBytesSync(b!.buffer.asUint8List()); });
}
Future<void> open(WidgetTester t, Widget w, {double wide = 412, double scale = 1, bool dark = false, double tall = 900}) async {
  t.view.physicalSize = Size(wide, tall); t.view.devicePixelRatio = 1; addTearDown(t.view.reset);
  await t.pumpWidget(RepaintBoundary(key: key, child: MaterialApp(debugShowCheckedModeBanner: false, theme: look(dark ? Tones.night : Tones.day), builder: (_, c) => MediaQuery(data: MediaQueryData(size: Size(wide, tall), textScaler: TextScaler.linear(scale)), child: c!), home: w)));
  await settle(t);
}
Rec busy([List<Rec>? l]) => {'from': now - 42000, 'n': (l ?? live).length, 'towers': [for (final r in l ?? live) {...r, 'gone': false, 'key': keptKey(r), 'id': keptKey(r)}], 'lat': la, 'lon': lo};

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger.setMockMethodCallHandler(Phone.api, (m) async => answer(m));
    Future<void> font(String family, List<String> files) { final l = FontLoader(family); for (final f in files) { l.addFont(File(f).readAsBytes().then((b) => ByteData.sublistView(b))); } return l.load(); }
    await font('Archivo', ['assets/fonts/Archivo.ttf']); await font('Iosevka', ['assets/fonts/Iosevka-400.ttf', 'assets/fonts/Iosevka-600.ttf']);
    final k = jsonDecode(File('.dart_tool/package_config.json').readAsStringSync())['packages'] as List, root = Uri.parse(k.firstWhere((p) => p['name'] == 'lucide_icons_flutter')['rootUri'] as String).toFilePath();
    await font('packages/lucide_icons_flutter/Lucide', ['$root/assets/lucide.ttf']);
    tiles[true] = await streets(1); tiles[false] = await streets(2);
  });
  setUp(() { fill(); asked.clear(); lastRun = const []; picked.value = null; Phone.it.prefs = {}; });

  test('the distance says how sure it is', () {
    // Timing: about a step, and never further than it says.
    final t = towerOff('4G', ta: 6, level: -120)!;
    expect([t.measured, t.mid.round(), t.hi.round()], [true, 508, 586]);
    expect(offWords(t), 'about 500 m, measured');
    expect(offWords(towerOff('4G', ta: 0)!), 'under 100 m, measured');
    expect(towerOff('2G', ta: 2)!.mid, closeTo(1383, 2));
    // 5G steps are half as long on the bands in the middle, and shorter still on the highest.
    expect([taStep('5G', 28), taStep('5G', 78), taStep('5G', 258)], [78.125, 39, 9.8]);
    // Strength alone: nine times as far at one end as at the other, and weaker is further.
    final s = towerOff('4G', level: -98)!;
    expect([s.measured, s.mid.round(), (s.hi / s.lo).round()], [false, 1000, 9]);
    expect(towerOff('4G', level: -110)!.mid, greaterThan(s.mid)); expect(towerOff('2G', level: -98)!.mid, greaterThan(s.mid));
    expect(offWords(s), 'roughly 350 m to 3.0 km, guessed from the strength');
    for (final l in [-139, -30]) { final o = towerOff('5G', level: l)!; expect(o.mid, inInclusiveRange(60, 20000)); expect(o.hi, lessThanOrEqualTo(35000)); }
    // Nothing given, nothing claimed. 3G has no timing here.
    expect(towerOff('4G', level: -140), isNull); expect(towerOff('4G'), isNull); expect(towerOff('3G', ta: 4), isNull);
  });

  test('every tower is there once, now and earlier, the nearest first', () async {
    final g = await Ground.load('cell'), here = (lat: la, lon: lo, off: 0.0), rows = recs0(busy()['towers']);
    final l = masts(g, now: rows, scan: here, here: here);
    expect(l.length, 17 + 4); expect({for (final m in l) m.key}.length, l.length);
    expect(l.where((m) => m.now).length, 6); expect(l.first.key, '001-01-12-39007');
    final far = [for (final m in l) m.away!]; expect(far, [...far]..sort());
    // Heard at one spot: a ring around that spot, never a place. Walked around: a place, and no ring.
    for (final m in l) { expect((m.place == null) != (m.ring == null), isTrue, reason: m.key); }
    expect(l.where((m) => m.place != null).length, 2);
    expect(l.first.ring!.off.measured, isTrue);
    // A neighbour is never taken for a tower that is known, and never gets a place.
    final n = l.where((m) => m.near).toList(); expect(n.length, 4); expect(n.every((m) => m.place == null && m.name.startsWith('Unnamed')), isTrue);
    // An earlier one goes by the spot and the timing it had there.
    final ta = l.firstWhere((m) => m.key == '001-01-12-61800'); expect(ta.ring!.off.measured, isTrue); expect(metres(ta.ring!.lat, ta.ring!.lon, la, lo), closeTo(1540, 20));
    // Without a position nothing is put anywhere that wasn't heard there.
    final blind = masts(g, now: rows); expect(blind.where((m) => m.now && m.ring != null && metres(m.ring!.lat, m.ring!.lon, la, lo) < 1), isEmpty);
    expect(loudest(l).length, lessThanOrEqualTo(4)); expect(loudest(l), contains('001-01-12-39007'));
  });

  test('a spot heard with timing beats one that was only loud', () async {
    places = [place('001-01-12-39007', 0, 0, -60), place('001-01-12-39007', 900, 0, -110, ta: 2), place('001-01-12-39007', 1800, 0, -108, ta: 12)];
    final r = (await Ground.load('cell')).rings['001-01-12-39007']!;
    expect([r.off.measured, metres(r.lat, r.lon, la, lo).round()], [true, closeTo(900, 3)]);
  });

  test('the map opens on what is near, whole', () async {
    final g = await Ground.load('cell'), here = (lat: la, lon: lo, off: 0.0), l = masts(g, now: recs0(busy()['towers']), scan: here, here: here);
    const s = Size(412, 400);
    void whole(List<Near> f) {
      final (x, y, z) = frame(f, s)!; final w = 256 * pow(2, z);
      for (final p in f) {
        final (a, b) = flat(p.lat, p.lon); final r = p.off / 40075017 * w, o = Offset((a - x) * w + s.width / 2, (b - y) * w + s.height / 2);
        expect(o.dx - r >= 0 && o.dx + r <= s.width && o.dy - r >= 0 && o.dy + r <= s.height, isTrue, reason: '$p');
      }
    }
    final f = framing(l, here: here); expect(f.length, greaterThan(4)); whole(f);
    for (final m in l) { whole(framing(l, here: here, picked: m.key)); }
    // Only the phone, or one tower close by: still streets around it, not a single house.
    expect(frame([here], s)!.$3, 16); expect(frame(const [], s), isNull);
    // A long way from every tower heard before, it shows those and not the sea between.
    const away = (lat: 40.0, lon: 30.0, off: 0.0);
    final old = framing(masts(g, here: away), here: away); expect(old, isNotEmpty); expect(old.every((p) => metres(p.lat, p.lon, la, lo) < 9000), isTrue);
    // Two sides of the date line are close together.
    expect(frame([(lat: 0, lon: 179.99, off: 10), (lat: 0, lon: -179.99, off: 10)], s)!.$3, greaterThan(12));
  });

  test('the history finds and sorts', () async {
    final g = await Ground.load('cell');
    expect(history(g).length, 21); expect(history(g).first['last'], greaterThan(now - day));
    expect({for (final r in history(g, find: 'another 4g')) '${r['operator']} ${r['gen']}'}, {'Another one 4G'});
    expect(history(g, find: '39007').single['cell'], 39007); expect(history(g, find: 'neighbour').length, 4); expect(history(g, find: 'nothing like it'), isEmpty);
    expect(history(g, by: 'n').first['n'], 31);
    final best = [for (final r in history(g, by: 'best')) bestOf(g, '${r['key']}')!]; expect(best, [...best]..sort((a, b) => b - a));
    // A record from before strengths were kept takes the best from the places it was heard at.
    seen = [{'key': 'a', 'first': 1, 'last': 2, 'n': 1, 'data': '{"gen":"4G","cell":1}'}]; places = [place('a', 0, 0, -99), place('a', 500, 0, -81), place('a', 900, 0, -140)];
    expect(bestOf(await Ground.load('cell'), 'a'), -81);
  });

  Widget page(Rec d, {bool live = true}) => Page(title: 'Cell towers', children: [CellTabs(d, live, now: [for (final _ in const [0]) const SizedBox()])]);

  testWidgets('the map shows all towers, and a row, a marker and a record lead to the same one', (t) async {
    Phone.it.prefs = {'mapTiles': 'on'};
    await open(t, page(busy())); await t.tap(find.text('Map')); await settle(t);
    StreetMap map() => t.widget<StreetMap>(find.byType(StreetMap));
    expect(find.text('All  21'), findsOneWidget); expect(find.text('Heard now  6'), findsOneWidget);
    // The phone's own place carries the dot for you and no tower.
    expect(map().spots.every((s) => metres(s.at.lat, s.at.lon, la, lo) > 100), isTrue);
    // Cells of one mast share a ring and stay apart when it's tapped.
    final both = map().rings.firstWhere((x) => x.ids.length == 2); expect(both.name, '4G 39007 +1 ~450 m'); expect(both.quiet, isFalse);
    expect(map().rings.where((x) => !x.quiet).length, lessThanOrEqualTo(4)); expect(map().rings.every((x) => !x.measured), isTrue);
    map().ring!(both.ids); await settle(t); expect(find.text('2 towers here'), findsOneWidget);
    await t.tap(find.text('4G 39008').last); await settle(t);
    expect(picked.value, '001-01-12-39008'); expect(map().rings.where((x) => x.hot).single.id, '001-01-12-39008'); expect(map().rings.where((x) => x.hot).single.off, isNotNull);
    await t.ensureVisible(find.text('Its record')); await t.pump(); await t.tap(find.text('Its record')); await settle(t);
    expect(find.text('Times heard'), findsOneWidget); expect(find.text('31'), findsOneWidget); expect(find.text('Show on the map'), findsNothing);
    Navigator.pop(t.element(find.text('Times heard'))); await settle(t);
    await t.ensureVisible(find.text('Heard now  6')); await t.pump(); await t.tap(find.text('Heard now  6')); await settle(t);
    expect([picked.value, map().rings.fold(0, (n, x) => n + x.ids.length)], [null, 6]);
    await t.ensureVisible(find.text('All  21')); await t.pump(); await t.tap(find.text('All  21')); await settle(t);
    expect(asked, isEmpty); await t.ensureVisible(find.text('Ask BeaconDB where towers stand')); expect(Phone.it.prefs['mapCells'], isNull);
  });

  testWidgets('a finger on a ring picks it', (t) async {
    places = [place('001-01-12-39007', 0, 0, -84, ta: 5)]; seen = [kept({...live.first})]; near = []; nears = [];
    await open(t, page(busy([live.first]))); await t.tap(find.text('Map')); await settle(t);
    final box = t.getRect(find.byType(StreetMap)), m = t.widget<StreetMap>(find.byType(StreetMap)); final (x, y, z) = frame(m.frame!, box.size)!;
    final (a, b) = flat(la, lo); final w = 256 * pow(2, z), r = m.rings.single.metres / 40075017 * w;
    await t.tapAt(box.center + Offset((a - x) * w - r, (b - y) * w)); await t.pump(const Duration(milliseconds: 400)); await settle(t);
    expect(picked.value, '001-01-12-39007');
    picked.value = null; await settle(t);
  });

  testWidgets('the history leads to the record and from there to the map', (t) async {
    await open(t, page(busy())); await t.tap(find.textContaining('History', findRichText: true)); await settle(t);
    expect(find.text('Towers'), findsOneWidget);
    await t.enterText(find.byType(TextField), '60000'); await settle(t);
    expect(find.text('4G 60000'), findsOneWidget); expect(find.text('4G 39007'), findsNothing);
    await t.tap(find.text('4G 60000')); await settle(t);
    for (final s in ['First heard', 'Last heard', 'Times heard', 'Best strength', 'Last strength', 'Band', 'Our guess from 6 spots']) { expect(find.text(s), findsOneWidget, reason: s); }
    await t.ensureVisible(find.text('Show on the map')); await t.pump(); await t.tap(find.text('Show on the map')); await settle(t);
    expect(find.byType(StreetMap), findsOneWidget); expect(picked.value, '001-01-12-60000');
    expect(t.widget<StreetMap>(find.byType(StreetMap)).spots.where((s) => s.strong).single.id, '001-01-12-60000');
  });

  testWidgets('an old result is not taken for now, and earlier towers show without any run', (t) async {
    await open(t, page({...busy(), 'at': now - 3 * day, 'lat': la + .1}, live: false)); await t.tap(find.text('Map')); await settle(t);
    expect(find.text('Last look  6'), findsOneWidget); expect(find.textContaining('Heard now'), findsNothing);
    // The phone is where Android has it, and the rings stay where they were heard.
    final m = t.widget<StreetMap>(find.byType(StreetMap)); expect(m.here!.lat, la); expect(m.rings.where((x) => !x.quiet).every((x) => x.at!.lat == la + .1), isTrue);
    await open(t, page(const {}, live: false)); await settle(t);
    expect(t.widget<StreetMap>(find.byType(StreetMap)).spots.length, 2);
  });

  testWidgets('BeaconDB is asked about earlier towers only when the owner says so', (t) async {
    await open(t, page(busy())); await t.tap(find.text('Map')); await settle(t); expect(asked, isEmpty);
    await mapSwitch('mapCells', true); await settle(t);
    expect(asked, {'001-01-12-39007', '001-01-12-39008', '001-01-12-51200'});
    final b = find.textContaining('earlier towers'); await t.ensureVisible(b); await t.pump(); await t.tap(b); await settle(t);
    // Neither 5G nor a neighbour without a number.
    expect(asked.length, seen.where((r) => !'${r['data']}'.contains('"gen":"5G"')).length);
  });

  testWidgets('it fits narrow and wide, light and dark', (t) async {
    Phone.it.prefs = {'mapTiles': 'on', 'mapCells': 'on'};
    final (a, b) = at(-380, 250); final (c, d) = at(-385, 262);
    opened = [for (final (k, x, y) in [('001-01-12-39007', a, b), ('001-01-12-39008', c, d)]) {'key': k, 'lat': x, 'lon': y, 'data': '{"radius":180}'}];
    Future<void> tour(String name, {required double wide, required double scale, required bool dark}) async {
      Kit.it.busy['cell'] = busy();
      await open(t, RunPage(toolOf('cell')), wide: wide, scale: scale, dark: dark);
      for (final (i, tab) in ['Now', 'Map', 'History'].indexed) {
        final f = find.textContaining(tab, findRichText: true).first; await t.ensureVisible(f); await t.pump(); await t.tap(f); await settle(t); await shoot(t, '$name-$tab');
        for (var k = 0; k < (i == 0 ? 2 : 4); k++) { final l = t.getRect(find.byType(ListView).first); await t.dragFrom(Offset(8, l.bottom - 12), Offset(0, 20 - l.height)); await settle(t); if (k < 2) await shoot(t, '$name-$tab-${k + 1}'); }
        expect(t.takeException(), isNull, reason: '$name $tab');
        await t.drag(find.byType(ListView).first, const Offset(0, 6000)); await settle(t);
      }
      picked.value = '001-01-12-51200'; await settle(t); await settle(t); await shoot(t, '$name-picked'); expect(t.takeException(), isNull);
      showTower(t.element(find.byType(StreetMap)), history((await t.runAsync(() => Ground.load('cell')))!, find: '60000').single); await settle(t); await shoot(t, '$name-record'); expect(t.takeException(), isNull);
      picked.value = null; await t.pumpWidget(const SizedBox());
    }
    await tour('light', wide: 412, scale: 1, dark: false); await tour('dark', wide: 412, scale: 1, dark: true);
    await tour('narrow-light', wide: 320, scale: 1.6, dark: false); await tour('narrow-dark', wide: 320, scale: 1.6, dark: true);
    // As it is at first: nothing placed, nothing switched on but the streets.
    opened = []; Phone.it.prefs = {'mapTiles': 'on'};
    Kit.it.busy['cell'] = busy(); await open(t, RunPage(toolOf('cell')), dark: true); await t.tap(find.text('Map')); await settle(t); await shoot(t, 'rings-dark');
    await open(t, Scaffold(body: ListView(children: [TowerMap(now: recs0(busy()['towers']), scan: (lat: la, lon: lo, off: 0))]))); await settle(t); await shoot(t, 'rings-light');
    await open(t, Scaffold(body: WideMap('Towers on the map', TowerMap(now: recs0(busy()['towers']), scan: (lat: la, lon: lo, off: 0), full: true)))); await settle(t); await shoot(t, 'full-light');
    expect(t.takeException(), isNull);
    Kit.it.busy.remove('cell'); await t.pumpWidget(const SizedBox()); await t.pump(const Duration(minutes: 4));
  });
}
List<Rec> recs0(Object? l) => [for (final r in l! as List) Rec.from(r as Map)];
