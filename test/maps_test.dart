import 'dart:math';

import 'package:backchatter/globe.dart';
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
}
