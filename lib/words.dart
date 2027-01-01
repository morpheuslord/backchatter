/// Numbers and times the way the screens write them.
String size(num b) {
  if (b < 1000) return '${b.round()} B';
  const u = ['KB', 'MB', 'GB', 'TB'];
  var v = b / 1000, i = 0;
  while (v >= 999.5 && i < 3) { v /= 1000; i++; }
  return '${v < 9.95 ? v.toStringAsFixed(1) : v.round()} ${u[i]}';
}

String two(int n) => n.toString().padLeft(2, '0');
DateTime at(int ms) => DateTime.fromMillisecondsSinceEpoch(ms);
String hm(int ms) { final d = at(ms); return '${two(d.hour)}:${two(d.minute)}'; }
String hms(int ms) => '${hm(ms)}:${two(at(ms).second)}';

const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

int _days(int ms, int now) {
  final a = at(ms), b = at(now);
  return DateTime.utc(b.year, b.month, b.day).difference(DateTime.utc(a.year, a.month, a.day)).inDays;
}

String day(int ms, {int? now}) {
  final n = now ?? DateTime.now().millisecondsSinceEpoch, d = at(ms), k = _days(ms, n);
  if (k == 0) return 'Today';
  if (k == 1) return 'Yesterday';
  return '${d.day} ${months[d.month - 1].substring(0, 3)}${d.year == at(n).year ? '' : ' ${d.year}'}';
}

/// Today and yesterday inside a sentence. Names of months keep their capital.
String uncap(String s) => RegExp('^(Today|Yesterday|Just)').hasMatch(s) ? s.toLowerCase() : s;

String when(int ms, {int? now}) => '${day(ms, now: now)}, ${hm(ms)}';

/// A length of time as a clock: 3:24 or 1:03:24.
String clock(int ms) {
  final s = (ms < 0 ? 0 : ms) ~/ 1000;
  return s < 3600 ? '${s ~/ 60}:${two(s % 60)}' : '${s ~/ 3600}:${two(s ~/ 60 % 60)}:${two(s % 60)}';
}

/// A length of time in words: 30 s, 5 min, 8 h.
String span(int seconds) => seconds < 60 ? '$seconds s' : seconds < 3600 ? '${(seconds / 60).round()} min' : '${seconds % 3600 == 0 ? seconds ~/ 3600 : (seconds / 3600).toStringAsFixed(1)} h';

String opened(int? last, {int? now}) {
  if (last == null) return 'Not opened in 30 days';
  final k = _days(last, now ?? DateTime.now().millisecondsSinceEpoch);
  return k <= 0 ? 'Opened today' : k == 1 ? 'Opened yesterday' : 'Unopened for $k days';
}

String many(num n, String one, [String? more]) => '$n ${n == 1 ? one : more ?? '${one}s'}';
