import 'package:backchatter/phone.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(Phone.api, null));

  test('glance() treats a locked answer as locked and notifies, not a crash', () async {
    messenger.setMockMethodCallHandler(Phone.api, (m) async => throw PlatformException(code: 'locked', message: 'Backchatter is locked'));
    final p = Phone.it;
    p.locked = false;
    var notified = 0;
    void bump() => notified++;
    p.addListener(bump);
    await p.glance(); // must not throw when the phone says it’s locked
    p.removeListener(bump);
    expect(p.locked, isTrue);
    expect(notified, greaterThan(0));
  });

  test('glance() still rethrows a non-locked platform error', () async {
    messenger.setMockMethodCallHandler(Phone.api, (m) async => throw PlatformException(code: 'cant', message: 'nope'));
    final p = Phone.it;
    p.locked = false;
    await expectLater(p.glance(), throwsA(isA<PlatformException>()));
  });
}
