import 'package:backchatter/intercept.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const now = 1000000000;
  group('captureState', () {
    test('running, nothing seen yet', () {
      expect(captureState(true, null, now), ('Capturing', 'Waiting for the first connection', 'ok'));
    });
    test('running, a fresh connection reads as live', () {
      expect(captureState(true, now - 10000, now), ('Capturing', 'Newest connection just now', 'ok'));
    });
    test('running but quiet shows the gap, so it can’t be mistaken for live', () {
      expect(captureState(true, now - 7 * 60000, now), ('Capturing', 'Quiet, newest connection 7 min ago', 'ok'));
    });
    test('stopped with no rows', () {
      expect(captureState(false, null, now), ('Stopped', 'Watching is off', 'wait'));
    });
    test('stopped shows when the last row was seen', () {
      expect(captureState(false, now - 7 * 60000, now), ('Stopped', 'Watching is off, last seen 7 min ago', 'wait'));
    });
    test('a time in the future never goes negative', () {
      expect(captureState(true, now + 5000, now).$1, 'Capturing');
    });
  });
}
