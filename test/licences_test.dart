import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:backchatter/licences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const expected = [
    'Backchatter', 'Bouncy Castle', 'SQLCipher',
    'AndroidX', 'Kotlin', 'apksig', 'ZXing', 'Archivo', 'Iosevka',
  ];

  String textOf(LicenseEntry e) => e.paragraphs.map((p) => p.text).join('\n');

  test('every bundled component is registered with non-empty licence text', () async {
    final entries = await bundledLicences().toList();
    final byComponent = {for (final e in entries) e.packages.single: e};
    for (final c in expected) {
      expect(byComponent.containsKey(c), isTrue, reason: '$c is not registered');
      expect(textOf(byComponent[c]!).trim(), isNotEmpty, reason: '$c has no licence text');
    }
  });

  test('Backchatter’s own entry is GPL-3.0', () async {
    final entries = await bundledLicences().toList();
    final bc = entries.firstWhere((e) => e.packages.contains('Backchatter'));
    final text = textOf(bc);
    expect(text, contains('GPL-3.0'));
    expect(text, contains('GNU GENERAL PUBLIC LICENSE'));
  });

  test('registerLicences adds the entries to the global registry', () async {
    registerLicences();
    final components = (await LicenseRegistry.licenses.toList())
        .expand((e) => e.packages)
        .toSet();
    expect(components, containsAll(expected));
  });
}
