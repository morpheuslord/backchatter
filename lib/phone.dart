import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'trackers.dart';
import 'words.dart';

typedef Rec = Map<String, dynamic>;

/// Everything the screens know comes through here, from the Kotlin side.
class Phone extends ChangeNotifier {
  Phone._();
  static final it = Phone._();
  static const api = MethodChannel('backchatter/api');
  static const _live = EventChannel('backchatter/live');

  static Future<T?> ask<T>(String what, [Object? args]) => api.invokeMethod<T>(what, args);
  static Future<List<Rec>> rows(String what, [Object? args]) async => [for (final r in await ask<List>(what, args) ?? const []) Rec.from(r as Map)];
  static Future<Rec?> row(String what, [Object? args]) async { final r = await ask<Map>(what, args); return r == null ? null : Rec.from(r); }

  bool locked = false, lock = false, secure = false, ready = false, on = false, vpn = false, usage = false, battery = false;
  /// The server takes whole packets, and the owner hasn’t said yes or no yet.
  bool streamAsk = false;
  /// Why the phone side couldn't answer, if it couldn't.
  String? broken;
  Capture? running;
  List<App> apps = const [];
  Map<String, App> byPkg = const {};
  List<Capture> captures = const [];
  final minute = ValueNotifier<List<(int, int)>>(const []);
  Map<String, String> prefs = {};
  Reading? reading;
  /// A session sending one app's traffic to Burp, if any.
  Burp? burp;
  /// The rooted system-store cert install: whether the phone is rooted, and whether it's on now.
  Rec root = const {};
  Rec ca = const {};
  /// The plain result of the current or last decryption attempt: title, detail, job.
  Rec verdict = const {};
  int requests = 0;
  Map<String, Rec> rules = const {};
  /// Whether each app's contents can be read: yes, no or never.
  Map<String, String> can = const {};
  int _canFor = 0;
  /// Bumped when the named list has something new: http, held, run, tag.
  final news = <String, ValueNotifier<int>>{};
  ValueNotifier<int> about(String what) => news[what] ??= ValueNotifier(0);
  /// Progress of a tool that is running, straight from the phone.
  final said = StreamController<Rec>.broadcast();
  StreamSubscription? _sub;
  int _beat = 0;

  Future<void> start() async {
    prefs = {...?(await ask<Map>('prefs'))?.cast<String, String>()};
    _sub ??= _live.receiveBroadcastStream().listen((e) {
      final m = e as Map;
      if (locked) return;
      if (m['changed'] == true) { refresh(); return; }
      if (m['new'] == 'link') asks();
      if (m['new'] is String) { said.add(Rec.from(m)); about(m['new'] as String).value++; return; }
      if (m['up'] is! int) return;
      minute.value = [...minute.value.skip(minute.value.length >= 60 ? 1 : 0), (m['down'] as int, m['up'] as int)];
      if (++_beat % 10 == 0) loadApps();
    });
    ask('trackers', trackerNames);
    await wake();
  }

  /// On opening, and on every return to the app.
  Future<void> wake() async {
    locked = await ask<bool>('locked') ?? false;
    try {
      broken = null;
      if (!locked) {
        await glance();
        // Android ended the service, by an update or a forced stop. Pick the recording up where it was.
        if (running != null && !on && vpn) await order('ON');
        return await refresh();
      }
    } on PlatformException catch (e) { broken = e.message ?? e.code; }
    notifyListeners();
  }

  Future<void> unlock() async { if (await ask<bool>('unlock') == true) { locked = false; notifyListeners(); await refresh(); } }

  /// Whether the question about whole packets waits. Looked up on its own, since news about the server comes often.
  Future<void> asks() async {
    try { final v = await ask<bool>('link.asks') == true; if (v != streamAsk) { streamAsk = v; notifyListeners(); } } on PlatformException { /* Locked. The next look at the switches has it. */ }
  }

  /// Only the switches and the running capture, which is quick. A "locked" answer from the phone is not an error:
  /// it just means the screen lock came on, so set locked and let LockPage show instead of throwing.
  Future<void> glance() async {
    try {
      final s = await row('status') ?? {};
      lock = s['lock'] == true; secure = s['secure'] == true; on = s['on'] == true; vpn = s['vpn'] == true; usage = s['usage'] == true; battery = s['battery'] == true; streamAsk = s['streamAsk'] == true;
      running = s['running'] == null ? null : Capture(Rec.from(s['running'] as Map));
      reading = s['reading'] == null ? null : Reading(Rec.from(s['reading'] as Map));
      burp = s['burp'] == null ? null : Burp(Rec.from(s['burp'] as Map));
      root = Rec.from(s['root'] as Map? ?? const {});
      ca = Rec.from(s['ca'] as Map? ?? const {});
      verdict = Rec.from(s['verdict'] as Map? ?? const {});
      requests = s['requests'] as int? ?? 0;
      rules = {for (final r in await rows('rules')) r['pkg'] as String: r};
    } on PlatformException catch (e) {
      if (e.code != 'locked') rethrow;
      locked = true;
    }
    notifyListeners();
  }

  Future<void> refresh() async {
    await glance();
    if (locked) return;
    try {
      final m = await ask<List>('minute') ?? const [];
      minute.value = [for (final p in m) ((p as List)[1] as int, p[0] as int)];
      captures = [for (final c in await rows('captures')) Capture(c)];
      await loadApps();
    } on PlatformException catch (e) {
      if (e.code != 'locked') rethrow;
      locked = true; notifyListeners();
    }
  }

  bool _appsBusy = false, _appsAgain = false;
  /// One at a time, with at most one waiting. The list is heavy, and it’s asked for often, so overlapping reads could pile up.
  Future<void> loadApps() async {
    if (_appsBusy) { _appsAgain = true; return; }
    _appsBusy = true;
    try {
      final l = [for (final a in await rows('apps')) App(a)]..sort();
      apps = l;
      byPkg = {for (final a in l) a.pkg: a};
      ready = true;
      notifyListeners();
      // Asking Android about every app takes a moment, so only after one was installed, updated or removed.
      final now = Object.hashAllUnordered([for (final a in l) if (a.real && !a.removed) Object.hash(a.pkg, a.r['code'])]);
      if (now != _canFor) {
        _canFor = now;
        can = {for (final r in await rows('targets')) r['pkg'] as String: r['can'] as String? ?? 'no'};
        notifyListeners();
      }
    } on PlatformException catch (_) {
      // The app can lock while the list loads. Keep the list we have.
    } finally { _appsBusy = false; if (_appsAgain) { _appsAgain = false; loadApps(); } }
  }

  void set(String key, String? value) {
    value == null ? prefs.remove(key) : prefs[key] = value;
    ask('pref', {'key': key, 'value': value});
    notifyListeners();
  }

  Future<void> order(String what, [String? label]) => ask('service', {'do': what, 'label': label});

  String name(String pkg) => byPkg[pkg]?.label ?? (pkg.isEmpty ? 'Unknown app' : pkg);

  static final Map<String, Future<Uint8List?>> _icons = {};
  static Future<Uint8List?> icon(String pkg) => _icons[pkg] ??= ask<Uint8List>('icon', pkg);
  static void forgetIcons() => _icons.clear();
}

/// Backchatter itself. Its own contacts are no news, so lists of apps leave it out.
const self = 'app.backchatter';

/// A decryption session that is running.
class Reading {
  Reading(this.r);
  final Rec r;
  String get pkg => r['pkg'] as String;
  int get until => r['until'] as int;
  String? get hold => r['hold'] as String?;
  bool get answers => r['holdAnswers'] == true;
}

/// A session sending one app's traffic to an upstream proxy (Burp).
class Burp {
  Burp(this.r);
  final Rec r;
  String get pkg => r['pkg'] as String;
  int get until => r['until'] as int;
  String get host => r['host'] as String;
  int get port => r['port'] as int;
  String get at => '$host:$port';
}

class App implements Comparable<App> {
  App(this.r);
  final Rec r;
  String get pkg => r['pkg'] as String;
  String get label => r['label'] as String? ?? pkg;
  bool get system => r['system'] == 1;
  bool get removed => (r['removed'] as int? ?? 0) > 0;
  int get n => r['n'] as int? ?? 0;
  int get up => r['up'] as int? ?? 0;
  int get down => r['down'] as int? ?? 0;
  int? get used => r['used'] as int?;
  List<int> get hours => (r['hours'] as List?)?.cast<int>() ?? List.filled(24, 0);
  String? get changed => r['changed'] as String?;
  /// Made by Backchatter for testing, in place of the original.
  bool get copy => r['copy'] == true && !removed;
  bool get real => r.containsKey('version');
  String? get installer => r['installer'] as String?;
  bool get fromStore => const {'com.android.vending', 'org.fdroid.fdroid', 'org.fdroid.basic', 'app.accrescent.client'}.contains(installer);
  late final List<String> hosts = (r['hosts'] as String?)?.split(',') ?? const [];
  late final Set<String> trackers = {for (final h in hosts) ?tracker(h)};

  /// What the record already shows: how serious, the short form, the sentence, and the tab that explains it.
  late final List<(String, String, String, int)> finds = [
    if (changed == 'signer') ('stop', 'Risk', 'Its signing key changed in an update, so it may not come from the same maker', 4),
    if (trackers.isNotEmpty) ('leak', 'Tracking', trackers.length == {for (final h in hosts) tracker(h) ?? h}.length ? 'It only contacts trackers: ${trackers.take(3).join(', ')}' : 'It talks to ${trackers.take(3).join(', ')}${trackers.length > 3 ? ' and ${trackers.length - 3} more' : ''}', 2),
    if (changed == 'installer') ('wait', 'Check', 'Another app installs its updates now', 4),
    if (real && !system && !removed && !fromStore) ('wait', 'Check', 'It didn’t come from a store', 3),
    if (real && !system && !removed && (r['sdk'] as int? ?? 99) < 28) ('wait', 'Check', 'Built for an old Android, before limits on background activity', 3),
  ];

  /// What most needs saying about this app, and how serious it is.
  (String, String?) sub({int? now, bool usage = true}) {
    if (removed) return ('Uninstalled ${when(r['removed'] as int, now: now)}', null);
    if (copy) return ('Test copy made by Backchatter', 'wait');
    if (changed == 'signer') return ('Its signing key changed', 'stop');
    if (trackers.isNotEmpty && trackers.length == {for (final h in hosts) tracker(h) ?? h}.length) return ('Only contacts trackers', 'leak');
    if (trackers.isNotEmpty) return (trackers.length == 1 ? 'Talks to ${trackers.first}' : 'Talks to ${trackers.length} trackers', 'leak');
    if (!real) return ('Shared by parts of Android', null);
    if (!usage) return (r['version'] as String? ?? pkg, null);
    return (system && used == null ? 'Part of Android' : opened(used, now: now), null);
  }

  late final int _rank = changed == 'signer' ? 0 : removed ? 4 : n == 0 ? 3 : sub().$1 == 'Only contacts trackers' ? 1 : 2;

  @override
  int compareTo(App o) {
    if (_rank != o._rank) return _rank - o._rank;
    if (_rank == 3 && system != o.system) return system ? 1 : -1;
    if (n != o.n) return o.n - n;
    return label.toLowerCase().compareTo(o.label.toLowerCase());
  }
}

class Conn {
  Conn(this.r);
  final Rec r;
  int get id => r['id'] as int? ?? 0;
  int get at => r['at'] as int;
  int get ended => r['ended'] as int? ?? 0;
  bool get open => ended == 0;
  String get pkg => r['pkg'] as String? ?? '';
  String get ip => r['ip'] as String? ?? '';
  int get port => r['port'] as int? ?? 0;
  bool get udp => r['proto'] == 17;
  String? get host => r['host'] as String?;
  String get server => host ?? ip;
  int get up => r['up'] as int? ?? 0;
  int get down => r['down'] as int? ?? 0;
  bool get failed => r['failed'] == 1;
  bool get blocked => r['blocked'] == 1;
  /// While its app was being decrypted: 'reading', 'refused' (the certificate), 'through' (passed unread), or 'http3'. Null otherwise.
  String? get state => r['state'] as String?;
  late final String? track = tracker(host);

  /// A guess from the port, which is all an encrypted connection shows.
  String get kind => switch (port) {
    443 => udp ? 'HTTP/3' : 'HTTPS', 80 => 'HTTP, not encrypted', 53 => 'DNS', 853 => 'Encrypted DNS', 123 => 'Time',
    5222 || 5228 || 5229 || 5230 => 'Messages', 993 || 143 || 587 || 465 || 25 => 'Mail', 1883 => 'MQTT, not encrypted', 8883 => 'MQTT',
    3478 || 19302 => 'Calls', 21 => 'FTP, not encrypted', 22 => 'SSH', _ => '${udp ? 'UDP' : 'TCP'} $port',
  };
  bool get plain => !udp && (port == 80 || port == 21 || port == 1883 || port == 23 || port == 25);
}

class Step {
  const Step(this.kind, {this.arg = '', this.seconds = 30});
  Step.of(Map m) : kind = m['k'] as String, arg = m['a'] as String? ?? '', seconds = m['n'] as int? ?? 30;

  /// open, wait, lock or mark.
  final String kind, arg;
  final int seconds;
  Map<String, Object> get json => {'k': kind, 'a': arg, 'n': seconds};
  String words(String Function(String) name) => switch (kind) { 'open' => 'Use ${name(arg)}', 'lock' => 'Lock the screen', 'mark' => 'Marker: $arg', _ => 'Leave the phone alone' };
}

class Capture {
  Capture(this.r);
  final Rec r;
  int get id => r['id'] as int;
  String get name => r['name'] as String? ?? 'Capture';
  int get start => r['start'] as int;
  int get ended => r['ended'] as int? ?? 0;
  bool get live => ended == 0;
  int get minutes => r['minutes'] as int? ?? 0;
  int get step => r['step'] as int? ?? 0;
  int get stepAt => r['step_at'] as int? ?? start;
  String? get how => r['how'] as String?;
  late final List<String>? pkgs = r['pkgs'] == null ? null : (jsonDecode(r['pkgs'] as String) as List).cast<String>();
  late final List<Step> steps = [for (final s in jsonDecode(r['steps'] as String? ?? '[]') as List) Step.of(s as Map)];
  Rec get sum => Rec.from(r['sum'] as Map? ?? const {});
  late final List<Conn> flows = [for (final f in r['flows'] as List? ?? const []) Conn(Rec.from(f as Map))];
  late final List<Rec> marks = [for (final f in r['marks'] as List? ?? const []) Rec.from(f as Map)];
  late final List<Rec> gaps = [for (final f in r['gaps'] as List? ?? const []) Rec.from(f as Map)];
  late final List<Rec> usage = [for (final f in r['usage'] as List? ?? const []) Rec.from(f as Map)];
  int end(int now) => live ? now : ended;
}
