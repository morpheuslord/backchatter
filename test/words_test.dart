import 'package:backchatter/captures.dart';
import 'package:backchatter/phone.dart';
import 'package:backchatter/server_link.dart';
import 'package:backchatter/trackers.dart';
import 'package:backchatter/words.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> conn(String pkg, String host, int at, {int port = 443, int failed = 0}) =>
    {'pkg': pkg, 'host': host, 'ip': '192.0.2.1', 'at': at, 'ended': at + 10, 'port': port, 'proto': 6, 'up': 1, 'down': 1, 'failed': failed};

void main() {
  test('sizes and times', () {
    expect([size(0), size(999), size(1500), size(99999), size(999999), size(2.6e9)], ['0 B', '999 B', '1.5 KB', '100 KB', '1.0 MB', '2.6 GB']);
    expect([clock(0), clock(204000), clock(3804000)], ['0:00', '3:24', '1:03:24']);
    expect([span(30), span(300), span(28800)], ['30 s', '5 min', '8 h']);
    final now = DateTime(2027, 1, 2, 0, 30).millisecondsSinceEpoch;
    expect(when(DateTime(2027, 1, 1, 23, 59).millisecondsSinceEpoch, now: now), 'Yesterday, 23:59');
    expect(opened(DateTime(2026, 12, 30).millisecondsSinceEpoch, now: now), 'Unopened for 3 days');
  });

  test('trackers match whole names only', () {
    expect(tracker('stats.g.doubleclick.net'), 'Google Ads');
    expect(tracker('graph.facebook.com'), 'Meta');
    expect(tracker('notdoubleclick.net'), null);
    expect(tracker('facebook.com'), null);
    expect(tracker(null), null);
  });

  test('a capture tells which app connected while nobody used it', () {
    final c = Capture({
      'id': 1, 'start': 0, 'ended': 100000, 'steps': '[]',
      'flows': [
        for (var i = 0; i < 4; i++) conn('app.light', 'x.appsflyer.com', 60000 + i * 1000),
        conn('app.news', 'news.example', 5000, port: 80), conn('app.news', 'dead.example', 6000, port: 80, failed: 1),
      ],
      'usage': [{'at': 1000, 'pkg': 'app.news', 'what': 'open'}, {'at': 20000, 'pkg': 'app.news', 'what': 'close'}, {'at': 50000, 'pkg': '', 'what': 'off'}],
    });
    final f = findings(c, 100000);
    expect(f.map((e) => e.$1), ['wait', 'leak', 'info']);
    expect(f[0].$3, startsWith('1 connection to news.example.'));
    expect(f[1].$2, 'app.light talks to trackers although you didn’t open it');
    expect(f[2].$2, contains('with the screen off'));
  });

  test('"Up to date" waits for packets that stayed behind', () {
    expect([packetsBehind(0, 100000), packetsBehind(95000, 100000), packetsBehind(60000, 100000)], [false, false, true]);
  });
}
