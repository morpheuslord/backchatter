import 'dart:convert';
import 'dart:math';

import 'package:backchatter/globe.dart';
import 'package:backchatter/phone.dart';
import 'package:backchatter/street.dart';
import 'package:backchatter/towers.dart';
import 'package:backchatter/ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Matcher near(num lat, num lon, [double by = .01]) => isA<(double, double)>().having((p) => p.$1, 'latitude', closeTo(lat, by)).having((p) => p.$2, 'longitude', closeTo(lon, by));

void main() {
  test('the ground under a satellite', () {
    // Straight overhead: right where the phone is.
    expect(under(12, 34, 77, 90, 20180), near(12, 34));
    // On the horizon the triangle has its right angle at the phone, so the walk is acos(R / (R + height)). GPS: acos(6371 / 26551) = 76.116°.
    final far = acos(6371 / 26551) * 180 / pi;
    expect(far, closeTo(76.116, .001));
    expect(under(0, 0, 90, 0, 20180), near(0, far));
    expect(under(0, 0, 180, 0, 20180), near(-far, 0));
    // From 40° north, due north over the pole and down the other side.
    expect(under(40, 10, 0, 0, 20180), near(180 - 40 - far, -170));
    // Across the date line.
    expect(under(0, 170, 90, 0, 20180), near(0, 170 + far - 360));
    // A satellite that stands still over 19.2° east, seen from Berlin: 5.8° of longitude away, so a little east of south.
    expect(under(52.52, 13.405, 172.7, 29.9, 35786), near(0, 19.2, .4));
  });

  test('the sun stands over the right place', () {
    int t(int y, int m, int d, int h, int n) => DateTime.utc(y, m, d, h, n).millisecondsSinceEpoch;
    // The equinox of March 2026 was at 14:46 UTC, and clocks ran 7.5 minutes ahead of the sun, which is 1.87°.
    expect(sunOver(t(2026, 3, 20, 14, 46)), near(0, -41.5 + 1.87, .1));
    expect(sunOver(t(2026, 6, 21, 12, 0)).$1, closeTo(23.44, .01));
    expect(sunOver(t(2026, 12, 21, 0, 0)), near(-23.44, 179.5, .2));
  });

  test('one satellite heard on two bands is one satellite', () {
    final l = Bird.all([
      {'sys': 'BeiDou', 'id': 21, 'az': 10.0, 'el': 20.0, 'db': 30.0, 'used': false, 'l5': false}, {'sys': 'BeiDou', 'id': 21, 'az': 10.0, 'el': 20.0, 'db': 35.0, 'used': true, 'l5': true},
      {'sys': 'BeiDou', 'id': 3, 'az': 0.0, 'el': 0.0, 'db': 25.0}, {'sys': 'GPS', 'id': 3, 'db': 0.0}, {'sys': 'QZSS', 'id': 194, 'db': 20, 'az': null, 'el': double.nan},
    ]);
    expect([for (final b in l) b.number], ['C21', 'C03', 'J02']);
    expect([l[0].db, l[0].used, l[0].bands.length, l[0].km], [35, true, 2, 21528]);
    expect([l[1].km, l[1].placed, l[0].placed], [35786, false, true]);
  });

  test('the street map and back', () {
    expect(flat(0, 0), near(.5, .5, 1e-9));
    expect(flat(85.0511, -180), near(0, 0, 1e-4));
    final (x, y) = flat(-33.9, 151.2);
    expect(unflat(x, y), near(-33.9, 151.2, 1e-9));
    // One degree along the equator.
    expect(metres(0, 0, 0, 1), closeTo(111194, 10));
  });

  test('where a tower stands is guessed only from enough places', () {
    Heard at(double north, double east, int level) => (lat: 10 + north / 111195, lon: 20 + east / (111195 * cos(10 * pi / 180)), level: level);
    // Four places around it, equally strong: it stands in the middle.
    final ring = [at(1000, 0, -90), at(-1000, 0, -90), at(0, 1000, -90), at(0, -1000, -90)], g = guess(ring)!;
    expect(metres(g.lat, g.lon, 10, 20), lessThan(5));
    expect(g.off, closeTo(1000, 20));
    // Loud in the north pulls it there, and staying a night in one spot doesn't count more than passing by.
    final loud = guess([...ring.skip(1), at(1000, 0, -60), for (var i = 0; i < 200; i++) at(0, 1000.0 + i % 3, -90)])!;
    expect(metres(loud.lat, loud.lon, 10 + 1000 / 111195, 20), lessThan(250));
    expect(guess(ring.take(3)), isNull);
    expect(guess([for (var i = 0; i < 9; i++) at(i * 70 % 210, i * 30 % 90, -80)]), isNull);
    expect(guess([at(0, 0, -140), at(900, 0, -140)], need: 1), isNull);
    expect(guess([at(0, 0, -50)], need: 1, floor: 60)!.off, 60);
  });

  test('the frequency of a Wi-Fi channel', () {
    expect(freqMhz('2.4 GHz', 6), 2437);
    expect(freqMhz('2.4 GHz', 14), 2484);
    expect(freqMhz('5 GHz', 36), 5180);
    expect(freqMhz('6 GHz', 1), 5955);
    // Without a band the channel number gives it away.
    expect(freqMhz(null, 6), 2437);
    expect(freqMhz(null, 36), 5180);
  });

  test('rough distance from Wi-Fi strength', () {
    // At the one-metre mark on 2.4 GHz the guess is about a metre.
    expect(rssiMetres(-40, band: '2.4 GHz', channel: 6), closeTo(1, .05));
    // Ten metres, then about thirty, as it fades.
    expect(rssiMetres(-70, band: '2.4 GHz', channel: 6), closeTo(10, .2));
    expect(rssiMetres(-85, band: '2.4 GHz', channel: 6), closeTo(31.6, 1));
    // The same strength on 5 GHz means it's nearer, because 5 GHz fades faster.
    expect(rssiMetres(-70, band: '5 GHz', channel: 36), lessThan(rssiMetres(-70, band: '2.4 GHz', channel: 6)));
    // Never a silly number: clamped close up, and large but bounded far off.
    expect(rssiMetres(-5, band: '2.4 GHz', channel: 6), 0.5);
    expect(rssiMetres(-130, band: '2.4 GHz', channel: 6), closeTo(1000, 30));
    expect(rssiMetres(-200, band: '2.4 GHz', channel: 6), 5000);
  });

  test('rough distance from timing advance', () {
    expect(taMetres(0, '4G'), 0);
    expect(taMetres(1, '4G'), closeTo(78.125, .001));
    expect(taMetres(10, '4G'), closeTo(781.25, .01));
    expect(taMetres(1, '2G'), closeTo(553.5, .01));
    // 3G and 5G don't give it, and a missing or bad value is nothing.
    expect(taMetres(5, '3G'), isNull);
    expect(taMetres(null, '4G'), isNull);
    expect(taMetres(-1, '4G'), isNull);
  });

  test('a network is placed only after a walk, not from one spot', () {
    Range at(double north, double east, double dist, int level) =>
        (lat: 10 + north / 111195, lon: 20 + east / (111195 * cos(10 * pi / 180)), dist: dist, level: level);
    // Three spots around it, each with the right distance: found in the middle.
    final found = walk([at(100, 0, 100, -70), at(0, 100, 100, -70), at(-100, 0, 100, -70)])!;
    expect(metres(found.lat, found.lon, 10, 20), lessThan(20));
    expect(found.off, lessThan(60));
    // Too few spots, or standing on one spot, places nothing.
    expect(walk([at(100, 0, 100, -70), at(0, 100, 100, -70)]), isNull);
    expect(walk([at(0, 0, 80, -70), at(5, 5, 80, -70), at(-5, 5, 80, -70)]), isNull);
    // Spots in a straight line can't say which side the transmitter is on.
    expect(walk([at(-100, 0, 128.06, -70), at(0, 0, 80, -70), at(100, 0, 128.06, -70)]), isNull);
  });

  test('Bluetooth distance uses the advertised transmit power when it has one', () {
    // No tx power: the same one-metre figure Wi-Fi uses on 2.4 GHz.
    expect(bleAt1m(null), -40);
    // A beacon that transmits louder reads as farther off for the same strength.
    expect(bleAt1m(4), -36);
    expect(rssiMetres(-70, at1m: bleAt1m(4)), greaterThan(rssiMetres(-70, at1m: bleAt1m(null))));
    // The field comes off the air, so it's bounded.
    expect(bleAt1m(9999), -20);
    expect(bleAt1m(-9999), -100);
  });

  test('Bluetooth readings feed the shared walk: placed from three spots, never from one or from standing still', () async {
    // A device's stable id, each reading's dBm and the spot it was heard from, fed through the same Ground.walk path.
    final places = [
      // Heard from three spots about 100 m apart, each reading a distance of about 100 m: it sits in the middle.
      for (final p in const [[1.5009, 2.5], [1.5, 2.5009], [1.4991, 2.5]]) {'key': 'walked', 'at': 1, 'lat': p[0], 'lon': p[1], 'level': -100},
      // Heard from one spot only.
      {'key': 'onespot', 'at': 1, 'lat': 1.5, 'lon': 2.5, 'level': -90},
      // Three readings, but the phone never moved: one spot seen three times.
      for (var i = 0; i < 3; i++) {'key': 'still', 'at': i, 'lat': 1.5, 'lon': 2.5, 'level': -90},
    ];
    final seen = {
      'walked': {'kind': 'Phone', 'name': 'A walked phone', 'tag': false},
      'onespot': {'kind': 'Headphones', 'name': null, 'tag': false},
      'still': {'kind': 'Tracking tag', 'name': null, 'tag': true},
    };
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger.setMockMethodCallHandler(Phone.api, (m) async => switch (m.method) {
      'seen' when m.arguments == 'ble' => [for (final e in seen.entries) {'key': e.key, 'first': 1, 'last': 2, 'n': 3, 'data': jsonEncode(e.value)}],
      'map.places' when m.arguments == 'ble' => places,
      _ => const [],
    });
    final g = await Ground.load('ble');
    // Placed in the middle, with a sane uncertainty circle (never a false exact point).
    final at = g.guesses['walked'];
    expect(at, isNotNull);
    expect(metres(at!.lat, at.lon, 1.5, 2.5), lessThan(40));
    expect(at.off, inInclusiveRange(25, 300));
    // The movement-detection decision: one spot, or the same spot seen again, can't triangulate, so neither is placed.
    expect(g.guesses.containsKey('onespot'), isFalse);
    expect(g.guesses.containsKey('still'), isFalse);
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger.setMockMethodCallHandler(Phone.api, null);
  });

  group('the map', () {
    final asked = <String>[];
    final tower = {'gen': '4G', 'own': true, 'mcc': '001', 'mnc': '01', 'area': 12, 'cell': 39007, 'operator': 'A test operator with a long name', 'level': -80};
    final towers = [tower, {...tower, 'own': false, 'gen': '5G', 'cell': 5}, {...tower, 'own': false, 'cell': null}];
    setUp(() {
      asked.clear(); Phone.it.prefs = {};
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger.setMockMethodCallHandler(Phone.api, (m) async {
        asked.add(m.method);
        return switch (m.method) {
          'seen' when m.arguments == 'cell' => [for (final t in towers) {'key': towerKey(t), 'first': 1, 'last': 2, 'n': 3, 'data': jsonEncode(t)}],
          'map.places' => [for (var i = 0; i < 6; i++) {'key': towerKey(tower), 'at': i, 'lat': 1.5 + i * .002, 'lon': 2.5, 'level': -90 + i}],
          'seen' || 'last' || 'findings' || 'guards' => const [],
          'map.tile' => throw PlatformException(code: 'cant', message: 'The map server can’t be reached'),
          _ => null,
        };
      });
    });
    Future<void> settle(WidgetTester t) async { for (var i = 0; i < 12; i++) { await t.pump(const Duration(milliseconds: 60)); } }
    Future<void> show(WidgetTester t, Widget w) async {
      t.view.physicalSize = const Size(320, 900); t.view.devicePixelRatio = 1; addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(theme: look(Tones.day), home: MediaQuery(data: const MediaQueryData(size: Size(320, 900), textScaler: TextScaler.linear(1.5)), child: Scaffold(body: ListView(children: [w])))));
      await settle(t);
    }

    testWidgets('asks no server before the owner allows it, and each only for its own', (t) async {
      await show(t, CellTabs({'towers': towers, 'lat': 1.5, 'lon': 2.5}, false, now: const []));
      await t.tap(find.text('Map')); await settle(t);
      await t.drag(find.byType(StreetMap), const Offset(60, 90)); await settle(t);
      expect(asked.where((a) => a == 'map.tile' || a == 'map.mast'), isEmpty);
      await mapSwitch('mapCells', true); await settle(t);
      // The 5G one and the one without a number aren't asked for.
      expect(asked.where((a) => a == 'map.mast').length, 1);
      expect(asked, isNot(contains('map.tile')));
      await mapSwitch('mapTiles', true); await settle(t);
      expect(asked, contains('map.tile'));
      expect(find.textContaining('can’t be reached', findRichText: true), findsOneWidget);
      final n = asked.length; await settle(t); await settle(t);
      // A server that doesn't answer is left alone for a while.
      expect(asked.length, n);
      await t.pumpWidget(const SizedBox()); await t.pump(const Duration(minutes: 1));
    });

    testWidgets('a drag on the map moves it, and not the page', (t) async {
      await show(t, Column(children: [const StreetMap(height: 400, here: (lat: 1, lon: 2, off: 50)), Container(height: 2000)]));
      await t.drag(find.byType(StreetMap), const Offset(0, -200)); await settle(t);
      expect(t.getTopLeft(find.byType(StreetMap)).dy, 0);
      await t.dragFrom(const Offset(160, 700), const Offset(0, -200)); await settle(t);
      expect(t.getTopLeft(find.byType(StreetMap)).dy, lessThan(0));
    });

    testWidgets('the Wi-Fi map shows distances from one spot and a walk to place them', (t) async {
      final nets = [
        {'bssid': 'aa:aa:aa:aa:aa:aa', 'ssid': 'Walked', 'level': -70, 'band': '2.4 GHz', 'channel': 6, 'using': false},
        {'bssid': 'bb:bb:bb:bb:bb:bb', 'ssid': 'OneSpot', 'level': -92, 'band': '5 GHz', 'channel': 36, 'using': true},
      ];
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger.setMockMethodCallHandler(Phone.api, (m) async => switch (m.method) {
        'seen' when m.arguments == 'wifi' => [for (final n in nets) {'key': n['bssid'], 'first': 1, 'last': 2, 'n': 3, 'data': jsonEncode({'ssid': n['ssid'], 'channel': n['channel'], 'band': n['band']})}],
        'map.places' when m.arguments == 'wifi' => [
          for (final p in const [[1.5009, 2.5], [1.5, 2.5009], [1.4991, 2.5]]) {'key': 'aa:aa:aa:aa:aa:aa', 'at': 1, 'lat': p[0], 'lon': p[1], 'level': -70},
          {'key': 'bb:bb:bb:bb:bb:bb', 'at': 1, 'lat': 1.5, 'lon': 2.5, 'level': -82},
        ],
        'map.here' => {'lat': 1.5, 'lon': 2.5, 'accuracy': 20.0, 'at': 2},
        _ => const [],
      });
      await show(t, PlacesMap('wifi', now: nets, here: const (lat: 1.5, lon: 2.5, off: 20), full: false));
      expect(find.text('Walk around to place them'), findsOneWidget);
      expect(find.text('By distance'), findsOneWidget);
      // The one heard from a single spot shows a rough distance, never an exact point.
      expect(find.textContaining('about', findRichText: true), findsWidgets);
      // Tapping it opens its details with the distance and the walk hint.
      await t.tap(find.text('OneSpot').first); await settle(t);
      expect(find.textContaining('direction isn’t known', findRichText: true), findsOneWidget);
    });

    testWidgets('the Bluetooth map places a walked device and asks you to walk for the rest', (t) async {
      final devs = [
        {'key': 'de:ad:be:ef:00:01', 'kind': 'Phone', 'name': 'A walked phone', 'level': -100, 'tag': false, 'follows': false},
        {'key': 'de:ad:be:ef:00:02', 'kind': 'Headphones', 'name': null, 'level': -80, 'tag': false, 'follows': false},
      ];
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger.setMockMethodCallHandler(Phone.api, (m) async => switch (m.method) {
        'seen' when m.arguments == 'ble' => [for (final d in devs) {'key': d['key'], 'first': 1, 'last': 2, 'n': 3, 'data': jsonEncode({'kind': d['kind'], 'name': d['name'], 'tag': d['tag']})}],
        'map.places' when m.arguments == 'ble' => [
          for (final p in const [[1.5009, 2.5], [1.5, 2.5009], [1.4991, 2.5]]) {'key': 'de:ad:be:ef:00:01', 'at': 1, 'lat': p[0], 'lon': p[1], 'level': -100},
          {'key': 'de:ad:be:ef:00:02', 'at': 1, 'lat': 1.5, 'lon': 2.5, 'level': -80},
        ],
        'map.here' => {'lat': 1.5, 'lon': 2.5, 'accuracy': 20.0, 'at': 2},
        _ => const [],
      });
      await show(t, PlacesMap('ble', now: devs, here: const (lat: 1.5, lon: 2.5, off: 20), full: false));
      expect(find.text('Walk around to place them'), findsOneWidget);
      expect(find.text('By distance'), findsOneWidget);
      // The placed device shows as a marker you can open; the one-spot device stays a rough distance, never a point.
      expect(find.textContaining('about', findRichText: true), findsWidgets);
      // Tapping the one-spot device opens its details with the walk hint that only its sheet carries.
      await t.ensureVisible(find.text('Headphones').first); await settle(t);
      await t.tap(find.text('Headphones').first); await settle(t);
      expect(find.textContaining('Backchatter can place it on the map', findRichText: true), findsOneWidget);
    });

    testWidgets('the globe fits a narrow screen with large text', (t) async {
      await show(t, SkyTabs({'lat': 1.5, 'lon': 2.5, 'sats': [for (final (i, s) in ['GPS', 'Galileo', 'GLONASS', 'BeiDou', 'QZSS', 'NavIC', 'SBAS', 'Other'].indexed) {'sys': s, 'id': i + 1, 'az': i * 40.0, 'el': 20.0 + i * 8, 'db': 30.0, 'used': i.isEven}]}, true, sky: const SizedBox()));
      for (final tab in ['Globe', 'Signals']) { await t.tap(find.text(tab)); await settle(t); }
      await t.tap(find.text('BeiDou C04')); await settle(t);
      expect(find.text('China'), findsOneWidget);
    });
  });
}
