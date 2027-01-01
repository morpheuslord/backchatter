import 'package:backchatter/captures.dart';
import 'package:backchatter/intercept.dart';
import 'package:backchatter/phone.dart';
import 'package:backchatter/ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The phone answers ordinary questions on 3 threads. A screen that asks again before it has its answer fills them all,
/// and then every screen waits. So no screen may have more than one of the same question open, however slow the phone is.
void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final open = <String, int>{}, most = <String, int>{};
  const slow = Duration(seconds: 3);

  Future<Object?> answer(MethodCall m) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    open[m.method] = (open[m.method] ?? 0) + 1;
    if (open[m.method]! > (most[m.method] ?? 0)) most[m.method] = open[m.method]!;
    await Future.delayed(slow);
    open[m.method] = open[m.method]! - 1;
    return switch (m.method) {
      'capture' => {'id': 1, 'name': 'Test', 'start': now - 60000, 'ended': 0, 'steps': '[]', 'flows': [], 'marks': [], 'gaps': [], 'usage': [], 'now': now, 'sum': {}},
      'status' => {'on': true}, 'readable' => {'can': 'yes', 'why': ''}, 'locked' => false,
      _ => <Object?>[],
    };
  }

  setUp(() { open.clear(); most.clear(); messenger.setMockMethodCallHandler(Phone.api, answer); });

  Future<void> during(WidgetTester t, Widget w, void Function() each) async {
    await t.pumpWidget(MaterialApp(theme: look(Tones.day), home: w));
    for (var i = 0; i < 100; i++) { each(); await t.pump(const Duration(milliseconds: 200)); }
    await t.pumpWidget(const SizedBox());
    for (var i = 0; i < 100; i++) { await t.pump(const Duration(seconds: 4)); }
  }

  testWidgets('decrypting an app that sends many requests', (t) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    Phone.it.reading = Reading({'pkg': 'com.example', 'until': now + 900000});
    await during(t, const DecryptPage(), () => Phone.it.about('http').value++);
    Phone.it.reading = null;
    debugPrint('most open at once: $most');
    expect(most['http'], 1);
  });

  testWidgets('watching a recording', (t) async {
    Phone.it.running = Capture({'id': 1, 'name': 'Test', 'start': DateTime.now().millisecondsSinceEpoch, 'ended': 0, 'steps': '[]'});
    await during(t, const RecordingPage(), () {});
    Phone.it.running = null;
    debugPrint('most open at once: $most');
    expect(most['capture'], 1);
  });

  testWidgets('the list of apps', (t) async {
    for (var i = 0; i < 20; i++) { Phone.it.loadApps(); await t.pump(const Duration(milliseconds: 200)); }
    for (var i = 0; i < 100; i++) { await t.pump(const Duration(seconds: 4)); }
    debugPrint('most open at once: $most');
    expect(most['apps'], 1);
  });
}
