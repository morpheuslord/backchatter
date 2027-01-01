import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:backchatter/bands.dart';
import 'package:backchatter/nfc.dart';
import 'package:backchatter/phone.dart';
import 'package:backchatter/recorder.dart';
import 'package:backchatter/rfid.dart';
import 'package:backchatter/tools.dart';
import 'package:backchatter/ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Answers in the shape the Kotlin side gives them. Set SHOTS to a folder to keep pictures of every page.
final now = DateTime.now().millisecondsSinceEpoch, ndef = 'd1010f5504652e6578616d706c652f61';
Rec data = {'kind': 'Tag', 'about': null, 'type': 'NFC Forum Type 2', 'chip': 'NTAG213', 'uid': '04:a2:7f:19:52:11:80', 'random': false, 'save': true, 'size': 144, 'locked': false, 'blank': false, 'used': 16, 'techs': ['NfcA', 'MifareUltralight', 'Ndef'], 'atqa': '0044', 'sak': '00', 'hist': null, 'says': const [], 'apps': null, 'facts': [['Family', 'NTAG or MIFARE Ultralight']], 'ndef': ndef, 'records': [{'kind': 'link', 'say': 'https://e.example/a', 'v': {'u': 'https://e.example/a'}}], 'map': '03' '10$ndef' 'fe' '00' * 5, 'mark': '00${'1' * 4}${'2' * 12}0${'4' * 5}', 'signs': const []};
final door = {...data, 'kind': 'Key or travel card', 'about': 'A MIFARE DESFire EV1 card, used for doors and travel. What’s in it answers only a reader that has its key.', 'type': 'Smart card (ISO-DEP)', 'chip': 'MIFARE DESFire EV1', 'random': true, 'uid': '08:11:22:33', 'size': 8192, 'hist': '80', 'says': [['Says it is', 'MIFARE DESFire']], 'apps': [{'id': 'f48120', 'name': null}], 'facts': [['Chip version', '1.1'], ['Made', 'Week 12 of 2019']], 'ndef': '', 'map': '', 'mark': '', 'used': 0, 'records': const []};
final bank = {'kind': 'Bank card', 'about': 'It can pay with Visa. Backchatter asked only what kind of card it is. Its number wasn’t read.', 'type': 'Bank card', 'save': false, 'private': true, 'used': 0, 'ndef': '', 'map': '', 'mark': '', 'records': const [], 'signs': const []};
final typed = {'kind': '125 kHz card (EM4100)', 'about': 'Typed as 8H10D. A 13.56 MHz reader types a card’s ID this way too.', 'uid': '00:bc:61:4e', 'save': true, 'ten': '0012345678', 'facility': '188', 'card': '24910'};
final asked = {'kind': 'A reader asked this phone', 'asked': ['d2760000850101'], 'names': ['Readable tag (NDEF)'], 'far': 'It read the whole tag'};
final l = [('tag', 'NTAG213', '04:a2:7f:19:52:11:80, https://e.example/a', 1, data), ('tag', 'Key or travel card', 'A new ID every time, No message', 3, door), ('tag', 'Bank card', 'It can pay with Visa', 1, bank), ('typed', '125 kHz card (EM4100)', '0012345678, facility 188, card 24910', 1, typed), ('asked', 'A reader asked this phone for Readable tag (NDEF)', 'It read the whole tag', 1, asked)];
bool full = true, recording = false;
final calls = <String>[];
Object? answer(MethodCall m) {
  calls.add(m.method);
  Rec item(int i) => {'id': i, 'rec': 1, 'first': now - 90000, 'at': now - i * 60000, 'n': l[i].$4, 'how': l[i].$1, 'title': l[i].$2, 'sub': l[i].$3, 'run': 7};
  final id = m.arguments is Map ? (m.arguments as Map)['id'] : null;
  return switch (m.method) {
    'nfc.status' => {'has': true, 'on': true, 'emulate': true}, 'nfc.closed' => false, 'lab' => 0,
    'nfc.recs' => [if (recording) {'id': 2, 'name': 'Now', 'start': now - 65000, 'ended': 0, 'items': 2}, if (full) {'id': 1, 'name': 'Recording, January 1, 14:20', 'start': now, 'ended': now, 'items': 5}, if (full) {'id': 3, 'name': 'USB reader', 'start': now, 'ended': now, 'items': 1}],
    'nfc.rec' => {'id': id, 'name': 'Recording, January 1, 14:20', 'start': now - 65000, 'ended': id == 2 ? 0 : now, 'items': [if (full) for (var i = 0; i < l.length; i++) item(i)]},
    'nfc.item' => {...item(id as int), 'rec_name': 'Lobby', 'data': jsonEncode(l[id].$5)},
    'nfc.typed' => {...typed, 'item': 3, 'n': 1, 'at': now},
    'nfc.bands' => full ? {'nfc': {'id': 1, 'at': now - 300000, 'result': 'NTAG213, https://e.example/a'}, 'vicinity': null, 'typed': {'id': 3, 'at': now, 'result': '125 kHz card (EM4100)'}, 'plugged': [{'kind': 'keys', 'name': 'Sycreader RFID'}, {'kind': 'sdr', 'name': 'RTL2838UHIDIR'}]} : {'nfc': null, 'plugged': const []},
    'last' => full ? [{'id': 1, 'tool': 'wifi', 'at': now - 120000, 'state': 'ok', 'result': '9 networks', 'data': jsonEncode({'nets': [for (var i = 0; i < 3; i++) {'band': '5 GHz'}]})}, {'id': 2, 'tool': 'sat', 'at': now - 120000, 'state': 'ok', 'result': '18 satellites, position looks real', 'data': '{}'}] : const [],
    _ => null,
  };
}

final shots = Platform.environment['SHOTS'], key = GlobalKey();
Future<void> shoot(WidgetTester t, String name) async {
  if (shots == null) return;
  final r = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await t.runAsync(() async { final b = await (await r.toImage(pixelRatio: 1.5)).toByteData(format: ui.ImageByteFormat.png); File('$shots/$name.png').writeAsBytesSync(b!.buffer.asUint8List()); });
}
Future<void> show(WidgetTester t, String name, Widget page, {double w = 412, double scale = 1, bool dark = false, bool keep = false}) async {
  t.view.physicalSize = Size(w, 900); t.view.devicePixelRatio = 1;
  await t.pumpWidget(RepaintBoundary(key: key, child: MaterialApp(key: UniqueKey(), debugShowCheckedModeBanner: false, theme: look(dark ? Tones.night : Tones.day), home: MediaQuery(data: MediaQueryData(size: Size(w, 900), textScaler: TextScaler.linear(scale)), child: page))));
  await t.pump(const Duration(milliseconds: 300)); await t.pump(const Duration(milliseconds: 300));
  await shoot(t, name);
  if (keep) return;
  for (var i = 0; i < 6 && find.byType(ListView).evaluate().isNotEmpty; i++) { await t.drag(find.byType(ListView).first, const Offset(0, -600)); await t.pump(); if (i == 0) await shoot(t, '$name-b'); }
  expect(t.takeException(), isNull, reason: name);
  await t.pumpWidget(const SizedBox());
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

  for (final f in [true, false]) {
    testWidgets('every NFC and radio page fits, ${f ? 'full' : 'empty'}', (t) async {
      full = f;
      await t.runAsync(Kit.it.load);
      for (final (w, scale, dark) in [(412.0, 1.0, false), (320.0, 1.5, true), (320.0, 1.0, false), (412.0, 1.0, true)]) {
        final s = '$f-${w.round()}-$scale-$dark';
        for (final r in [false, true]) { recording = r; await show(t, 'record-$r-$s', const NfcPage(tab: 1), w: w, scale: scale, dark: dark); }
        recording = false;
        await show(t, 'read-$s', const NfcPage(), w: w, scale: scale, dark: dark); await show(t, 'make-$s', const NfcPage(tab: 2), w: w, scale: scale, dark: dark);
        await show(t, 'rec-$s', const TagRecordPage(1), w: w, scale: scale, dark: dark);
        await show(t, 'bands-$s', const BandsPage(), w: w, scale: scale, dark: dark); await show(t, 'usb-$s', const UsbReaderPage(), w: w, scale: scale, dark: dark);
        await show(t, 'rfid-$s', const RfidPage(), w: w, scale: scale, dark: dark);
        if (f) { for (var i = 0; i < l.length; i++) { await show(t, 'item$i-$s', RecordedPage(i), w: w, scale: scale, dark: dark); } }
        if (w > 400) await show(t, 'tile-$s', Scaffold(body: ListView(children: [Grid([toolOf('rfid'), toolOf('nfc')])])), w: w, dark: dark);
      }
    });
  }

  testWidgets('a USB reader’s keys become a card', (t) async {
    full = true; calls.clear();
    await show(t, 'typed-wait', const UsbReaderPage(), keep: true);
    for (final k in [LogicalKeyboardKey.digit0, LogicalKeyboardKey.digit0, LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2]) { await t.sendKeyEvent(k, character: k.keyLabel); }
    await t.pump(); expect(find.text('0012'), findsOneWidget);
    expect(calls.contains('nfc.typed'), isFalse);
    await t.sendKeyEvent(LogicalKeyboardKey.enter); await t.pump(); await t.pump();
    expect(calls.contains('nfc.typed'), isTrue); expect(find.text('0012345678'), findsOneWidget); expect(find.text('188'), findsOneWidget);
    await shoot(t, 'typed-done');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the RFID tool scans 13.56 MHz, records and shows a library', (t) async {
    full = true; recording = false; calls.clear();
    await show(t, 'rfid-scan', const RfidPage(), keep: true);
    // It turns the phone's reader on and shows the honest band list.
    expect(calls.contains('nfc.read'), isTrue);
    expect(find.text('This phone hears it too'), findsOneWidget);
    expect(find.text('Needs a reader or the board'), findsOneWidget);
    // A tag read at 13.56 MHz shows itself, reusing the NFC read view.
    Phone.it.said.add({'new': 'nfc', 'step': 'read', 'run': 7, 'at': now, 'data': data, 'item': null});
    await t.pump(); await t.pump();
    expect(find.text('https://e.example/a'), findsWidgets);
    // The Record and Library tabs reuse the shared recordings.
    await t.tap(find.text('Library')); await t.pump(); await t.pump();
    expect(find.text('Recordings'), findsWidgets);
    await t.tap(find.text('Record')); await t.pump(); await t.pump();
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the RFID page builds with a recording running, without a blank page', (t) async {
    // Regression: the running recording is loaded in full, so its item count is a list, not a number.
    full = true; recording = true;
    await show(t, 'rfid-recording', const RfidPage(), keep: true);
    expect(t.takeException(), isNull);
    expect(find.text('RFID and radio'), findsOneWidget);
    recording = false;
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a screen that throws shows the error page, not a blank one', (t) async {
    final prev = ErrorWidget.builder;
    ErrorWidget.builder = (d) => FailPage(d, Tones.day);
    await t.pumpWidget(MaterialApp(debugShowCheckedModeBanner: false, theme: look(Tones.day), home: Builder(builder: (_) => throw StateError('boom on screen'))));
    await t.pump();
    expect(find.text('Stopped'), findsOneWidget);
    expect(find.textContaining('Something went wrong on this screen'), findsOneWidget);
    expect(find.textContaining('boom on screen'), findsOneWidget);
    expect(t.takeException(), isNotNull);
    ErrorWidget.builder = prev;
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a tag that was read shows itself, also while recording', (t) async {
    full = true; recording = false;
    await show(t, 'got', const NfcPage(tab: 1), keep: true);
    Phone.it.said.add({'new': 'nfc', 'step': 'read', 'run': 7, 'at': now, 'data': data, 'item': null});
    await t.pump(); await t.pump(); expect(find.text('https://e.example/a'), findsWidgets);
    await shoot(t, 'got');
    await t.pumpWidget(const SizedBox());
  });
}
