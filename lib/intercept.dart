import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';

import 'apps.dart';
import 'captures.dart';
import 'certs.dart';
import 'figures.dart';
import 'home.dart';
import 'keylog.dart';
import 'lab.dart';
import 'main.dart';
import 'phone.dart';
import 'steps.dart';
import 'testcopy.dart';
import 'traffic.dart';
import 'ui.dart';
import 'words.dart';

// ---------- rules ----------

const modes = {null: 'Allowed', 'trackers': 'No trackers', 'back': 'Only while open', 'all': 'Blocked'};

Future<void> setRule(BuildContext context, String pkg, String? mode) async {
  try {
    await Phone.ask('rule', {'pkg': pkg, 'mode': mode});
    await Phone.it.glance();
    if (context.mounted && mode != null && !Phone.it.on) context.say('Saved. Rules work while watching is on.');
  } on PlatformException catch (e) { if (context.mounted) context.say('${e.message}. It can’t be blocked.'); }
}

Future<void> pickRule(BuildContext context, String pkg) => sheet(context, 'Network access of ${Phone.it.name(pkg)}', (c) => [
  for (final (mode, icon, why) in const [(null, LucideIcons.check, 'It reaches any server'), ('trackers', LucideIcons.eyeOff, 'Known tracking servers are blocked'), ('back', LucideIcons.wifiOff, 'Offline as soon as you leave it'), ('all', LucideIcons.ban, 'It reaches no server at all')])
    Line(icon: icon, title: modes[mode]!, sub: why, onTap: () { Navigator.pop(c); setRule(context, pkg, mode); }, end: Phone.it.rules[pkg]?['mode'] == mode ? const Icon(LucideIcons.check, size: 18) : const SizedBox()),
]);

String _ruleName(String pkg) => pkg == '*' ? 'All apps' : Phone.it.name(pkg);
Widget _ruleIcon(String pkg, {double size = 20}) => pkg == '*' ? Icon(LucideIcons.layoutGrid, size: size) : AppIcon(pkg, size: size);

/// A new rule that goes back by itself unless it's kept.
class RuleTrial extends StatelessWidget {
  const RuleTrial(this.r, {super.key});
  final Rec r;
  @override
  Widget build(BuildContext context) {
    final t = context.t, pkg = r['pkg'] as String;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 4), padding: const EdgeInsets.all(12), decoration: BoxDecoration(border: Border.all(color: t.wait, width: 1.5), borderRadius: BorderRadius.circular(8)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [_ruleIcon(pkg), const SizedBox(width: 10), Expanded(child: Text('${_ruleName(pkg)}: ${modes[r['mode']]!.toLowerCase()}', style: sans(14.5, w: 600, c: t.ink)))]),
        const SizedBox(height: 6),
        Ticking(builder: (_, now) => Text.rich(TextSpan(children: [const TextSpan(text: 'Check that your phone still works. This undoes itself in '), TextSpan(text: clock((r['until'] as int) - now), style: mono(13.5, w: 600, c: t.ink)), const TextSpan(text: '.')]), style: sans(13.5, c: t.dim))),
        const SizedBox(height: 12),
        Row(spacing: 8, children: [
          Btn('Undo now', () async { await Phone.ask('ruleBack', pkg); Phone.it.glance(); }, kind: Kind.outline, wide: true),
          Btn('Keep', () async { await Phone.ask('ruleKeep', pkg); Phone.it.glance(); }, wide: true),
        ]),
      ]),
    );
  }
}

/// Every rule in one place.
class BlockingPage extends StatelessWidget {
  const BlockingPage({super.key});

  Future<void> add(BuildContext context) async {
    final l = await pickApps(context, one: true);
    if (l != null && context.mounted) await pickRule(context, l.first);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Phone.it, builder: (context, _) {
    final l = Phone.it.rules.values.toList(), trial = l.where((r) => (r['until'] as int) > 0).toList(), kept = l.where((r) => (r['until'] as int) == 0).toList(), all = Phone.it.rules['*'];
    final n = all != null ? all['n'] as int? ?? 0 : l.fold(0, (a, r) => a + (r['n'] as int? ?? 0));
    return Page(
      title: 'Blocking', refresh: Phone.it.glance,
      actions: [if (l.isNotEmpty) Tap(LucideIcons.undo2, 'Undo every block', () async {
        if (!await sure(context, 'Undo every block?', 'All ${many(l.length, 'rule')} go, and every app is online again.', 'Undo all')) return;
        await Phone.ask('rulesOff'); await Phone.it.glance();
      })],
      bottom: [Btn('New rule', () => add(context), icon: LucideIcons.plus, wide: true)],
      children: [
        if (trial.isNotEmpty) ...[const Head('Keep this block?', top: 12), for (final r in trial) RuleTrial(r)],
        Head('Rules', top: trial.isEmpty ? 12 : 16, note: l.isEmpty ? null : '${many(n, 'contact')} stopped today'),
        if (kept.isEmpty) Note(trial.isEmpty ? 'None. A rule takes an app offline, or keeps it away from trackers.' : 'The ones you keep are listed here.'),
        for (final r in kept) if (r['pkg'] != '*') Line(
          lead: _ruleIcon(r['pkg'] as String), title: _ruleName(r['pkg'] as String), sub: '${modes[r['mode']]}, ${(r['n'] as int? ?? 0) == 0 ? 'nothing yet' : '${r['n']} stopped today'}',
          onTap: () => pickRule(context, r['pkg'] as String), end: Toggle(true, (_) => setRule(context, r['pkg'] as String, null), name: '${_ruleName(r['pkg'] as String)}, ${modes[r['mode']]}'),
        ),
        const Head('Lists'),
        Line(icon: LucideIcons.list, title: 'Known trackers', sub: 'For every app without a rule of its own', rule: false, end: Toggle(all != null, (on) => setRule(context, '*', on ? 'trackers' : null), name: 'Block known trackers')),
        const Head('Never blocked'), const Note('The phone itself, your messages app, the keyboard, and apps for money, passwords and codes. This list can’t be shortened.'),
        if (!Phone.it.on) Note('Rules work while watching is on.', state: 'wait', action: 'Turn on', onAction: () => watch(context)),
      ],
    );
  });
}

// ---------- pick, certificate, decrypt ----------

class InterceptionCard extends StatelessWidget {
  const InterceptionCard({super.key});
  @override
  Widget build(BuildContext context) {
    final p = Phone.it, t = context.t, target = p.prefs['target'], installed = p.ca['installed'] == true, r = p.reading, no = target != null && p.can[target] != null && p.can[target] != 'yes';
    Widget step(String a, Widget b, Color line) => Expanded(child: Container(
      padding: const EdgeInsets.fromLTRB(0, 7, 8, 8), decoration: BoxDecoration(border: Border(top: BorderSide(color: line, width: 2))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(a, style: sans(12.5, c: t.dim)), b]),
    ));
    Widget word(String s, {bool bad = false}) => Text(s, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(14, w: 600, c: bad ? t.stop : t.ink));
    return Column(children: [
      const Head('Interception'),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        child: Column(children: [
          InkWell(onTap: () => context.go(const DecryptPage()), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            step('Target', target == null ? word('None') : Row(children: [AppIcon(target, size: 16), const SizedBox(width: 5), Flexible(child: word(p.name(target)))]), target != null ? t.ok : t.p3),
            step('Certificate', no ? word('Refused', bad: true) : word(installed ? 'Installed' : 'Not installed'), no ? t.stop : installed ? t.ok : t.p3),
            step('Decrypt', r == null ? word(no ? 'Not possible' : 'Off') : word('Running'), r != null ? t.read : t.p3),
          ])),
          const SizedBox(height: 4),
          Row(spacing: 8, children: [
            if (p.requests > 0) Btn(many(p.requests, 'request'), () => context.go(const Workbench(root: false, start: 1)), kind: Kind.outline, wide: true),
            if (r != null) Expanded(child: Ticking(builder: (_, now) => Row(children: [Btn('Stop, ${clock(r.until - now)}', stopReading, kind: Kind.outline, icon: LucideIcons.square, wide: true)])))
            else Btn(target == null ? 'Pick a target' : no ? 'See why' : !installed ? 'Get certificate' : 'Decrypt', () => context.go(const DecryptPage()), icon: target != null && !no && installed ? LucideIcons.lockOpen : null, wide: true),
          ]),
        ]),
      ),
    ]);
  }
}

Future<void> stopReading() async { await Phone.it.order('UNREAD'); await Future.delayed(const Duration(milliseconds: 400)); await Phone.it.glance(); }

/// Asks for the one app to read, or for all apps. True when the pick changed.
/// [all] offers an “All apps” choice that clears the target so the lists show everything.
Future<bool> pickTarget(BuildContext context, {bool all = false}) async {
  if (Phone.it.reading != null) { context.say('Stop this session before changing the app'); return false; }
  final p = await Navigator.of(context).push<Object?>(MaterialPageRoute(builder: (_) => TargetsPage(all: all)));
  if (p is! String) return false;
  Phone.it.set('target', p.isEmpty ? null : p);
  return true;
}

class TargetsPage extends StatefulWidget {
  const TargetsPage({super.key, this.all = false});
  final bool all;
  @override
  State<TargetsPage> createState() => _TargetsPageState();
}

class _TargetsPageState extends State<TargetsPage> {
  List<Rec>? l;
  String find = '';
  @override
  void initState() { super.initState(); Phone.rows('targets').then((v) { if (mounted) setState(() => l = v..sort((a, b) => (a['label'] as String).toLowerCase().compareTo((b['label'] as String).toLowerCase()))); }); }

  @override
  Widget build(BuildContext context) {
    final t = context.t, l = this.l;
    if (l == null) return const Page(title: 'Pick a target', children: [Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator()))]);
    bool fits(Rec r) => r['pkg'] != self && (find.isEmpty || (r['label'] as String).toLowerCase().contains(find) || (r['pkg'] as String).contains(find));
    List<Rec> of(String k) => l.where((r) => r['can'] == k && fits(r) && (k == 'yes' || r['system'] != 1 || find.isNotEmpty)).toList();
    final yes = of('yes'), no = of('no'), never = of('never');
    return Page(title: 'Pick a target', children: [
      Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 4), child: Field(hint: 'App or package', icon: LucideIcons.search, onChanged: (v) => setState(() => find = v.trim().toLowerCase()))),
      if (widget.all && find.isEmpty) Line(
        lead: Icon(LucideIcons.layoutGrid, size: 22, color: t.ink), title: 'All apps', sub: 'Show every app’s connections',
        onTap: () => Navigator.pop(context, ''), end: Phone.it.prefs['target'] == null ? const Icon(LucideIcons.check, size: 18) : const SizedBox(),
      ),
      if (yes.isNotEmpty) const Head('Can be read', top: 14),
      for (final r in yes) Line(lead: AppIcon(r['pkg'] as String), title: r['label'] as String, sub: r['why'] as String, onTap: () => Navigator.pop(context, r['pkg']), end: Phone.it.prefs['target'] == r['pkg'] ? const Icon(LucideIcons.check, size: 18) : Icon(LucideIcons.lockOpen, size: 16, color: t.read)),
      if (no.isNotEmpty) ...[
        const Head('Stay encrypted'),
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('These refuse a certificate you add. You still see their servers, times and sizes.', style: sans(13, c: t.dim))),
        for (final r in no) Line(lead: AppIcon(r['pkg'] as String), title: r['label'] as String, end: Icon(LucideIcons.lock, size: 17, color: t.faint), onTap: () => context.go(CertsPage(r['pkg'] as String))),
      ],
      if (yes.isEmpty && no.isEmpty && never.isEmpty) Empty(LucideIcons.searchX, 'No app found', 'Nothing matches “$find”.'),
      if (never.isNotEmpty) ...[
        const Head('Never read'),
        for (final r in never) Line(lead: AppIcon(r['pkg'] as String), title: r['label'] as String, sub: r['why'] as String, end: Icon(LucideIcons.shield, size: 17, color: t.faint)),
      ],
    ]);
  }
}

class DecryptPage extends StatefulWidget {
  const DecryptPage({super.key});
  @override
  State<DecryptPage> createState() => _DecryptPageState();
}

class _DecryptPageState extends State<DecryptPage> with WidgetsBindingObserver {
  String? file;
  bool busy = false, pulling = false, pull = false, decrypted = false;
  Timer? soon;
  Rec? can;
  List<Rec> seen = const [];

  @override
  void initState() { super.initState(); Running.page(DecryptPage, true); WidgetsBinding.instance.addObserver(this); check(); news(); Phone.it.about('http').addListener(later); }
  @override
  void dispose() { Running.page(DecryptPage, false); Phone.it.about('http').removeListener(later); soon?.cancel(); WidgetsBinding.instance.removeObserver(this); super.dispose(); }
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) { if (s == AppLifecycleState.resumed) Phone.it.glance(); }

  Future<void> check() async {
    final p = Phone.it.prefs['target'];
    if (mounted) setState(() => can = null);
    final v = p == null ? null : await Phone.row('readable', p);
    final has = p == null ? false : (await Phone.rows('http', {'pkg': p, 'limit': 1})).any((x) => (x['method'] as String).isNotEmpty);
    if (mounted) setState(() { can = v; decrypted = has; });
  }

  /// Writes a pcap Wireshark opens, rebuilt from what was decrypted from this app. It is not the original packets.
  Future<void> exportWireshark(String pkg, String name) => attempt(context, () async {
    final f = await Phone.ask<String>('rebuilt', {'pkg': pkg, 'name': name});
    if (mounted) context.say('Saved to Downloads as $f');
  });
  Future<void> pick() async { if (await pickTarget(context)) check(); }
  /// Fast updates are batched, so a burst becomes one read.
  void later() => soon ??= Timer(const Duration(milliseconds: 400), () { soon = null; news(); });
  /// What this session has read so far. One read at a time, with at most one waiting, so reads can’t pile up.
  Future<void> news() async {
    if (pulling) { pull = true; return; }
    pulling = true;
    try {
      final r = Phone.it.reading;
      final l = r == null ? const <Rec>[] : [for (final x in await Phone.rows('http', {'pkg': r.pkg, 'limit': 500})) if ((x['at'] as int) > r.until - 15 * 60000) x];
      if (mounted) setState(() { seen = l; if (l.any((x) => (x['method'] as String).isNotEmpty)) decrypted = true; });
    } finally { pulling = false; if (pull) { pull = false; later(); } }
  }

  Future<void> start() async {
    setState(() => busy = true);
    try {
      if (!await watch(context)) return;
      await Phone.it.order('READ', Phone.it.prefs['target']);
      for (var i = 0; i < 20 && Phone.it.reading == null; i++) { await Future.delayed(const Duration(milliseconds: 250)); await Phone.it.glance(); }
      if (!mounted) return;
      if (Phone.it.reading == null) context.say('Android didn’t start it. Try again.');
      news();
    } finally { if (mounted) setState(() => busy = false); }
  }

  Future<void> save() async {
    try { final f = await Phone.ask<String>('caSave'); if (mounted) { setState(() => file = f); context.say('Saved to Downloads'); } Phone.it.glance(); }
    on PlatformException catch (e) { if (mounted) context.say(e.message ?? 'Couldn’t save it'); }
  }

  Widget _box(List<Widget> l) => Container(decoration: BoxDecoration(border: Border.all(color: context.t.p3), borderRadius: BorderRadius.circular(8)), clipBehavior: Clip.antiAlias, child: Material(color: Colors.transparent, child: Column(children: l)));
  Widget _sub(int n, bool done, String title, String text, Widget? act, {bool first = false}) => Container(
    constraints: const BoxConstraints(minHeight: 54), padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), decoration: first ? null : BoxDecoration(border: Border(top: BorderSide(color: context.t.line, width: .8))),
    child: Row(children: [
      SizedBox(width: 16, child: Center(child: done ? Icon(LucideIcons.check, size: 16, color: context.t.ok) : Text('$n', style: mono(13.5, c: context.t.dim)))), const SizedBox(width: 10),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: sans(14, w: 600, c: context.t.ink)), Text(text, style: sans(12.5, c: context.t.dim))])),
      if (act != null) Padding(padding: const EdgeInsets.only(left: 10), child: act),
    ]),
  );
  Widget _small(String s) => Text(s, style: sans(13.5, c: context.t.dim));

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Phone.it, builder: (context, _) {
    final p = Phone.it, t = context.t, target = p.prefs['target'], name = target == null ? 'the app' : p.name(target), installed = p.ca['installed'] == true, until = p.ca['until'] as int?, r = p.reading;
    final ok = can?['can'] == 'yes', never = can?['can'] == 'never', shut = can != null && !ok, read = seen.where((x) => (x['method'] as String).isNotEmpty).length, refused = seen.length - read, sha = p.ca['sha'] as String?;
    return Page(
      title: 'Decrypt an app',
      bottom: shut ? null : r != null
          ? [Btn('Stop', stopReading, kind: Kind.stop, icon: LucideIcons.square, wide: true), Btn('Open traffic', () => context.go(const Workbench(root: false, start: 1)), icon: LucideIcons.arrowRight, wide: true)]
          : [Btn('Start decrypting', target != null && installed && ok ? start : null, icon: LucideIcons.lockOpen, kind: Kind.read, wide: true, busy: busy)],
      children: [
        if (r != null) Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Ticking(builder: (_, now) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
              Text(clock(r.until - now), style: mono(34, w: 600, c: t.read)), const SizedBox(width: 12),
              Expanded(child: Text('left to read ${p.name(r.pkg)}. Ends when the screen locks.', style: sans(13.5, c: t.dim))),
            ]),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: ((r.until - now) / 900000).clamp(0, 1).toDouble(), minHeight: 4, color: t.read, backgroundColor: t.p3),
          ])),
        ),
        const SizedBox(height: 12),
        Stage(1, 'Target', state: target == null ? 'now' : never ? 'stop' : can == null ? 'now' : 'ok', child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _box([InkWell(onTap: r != null ? null : pick, child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(children: [
              if (target == null) Icon(LucideIcons.plus, size: 22, color: t.dim) else AppIcon(target), const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(target == null ? 'Pick an app' : name, style: sans(14.5, w: 600, c: t.ink)), Text(target ?? 'Only the one you pick is read', maxLines: 1, overflow: TextOverflow.ellipsis, style: target == null ? sans(12.5, c: t.dim) : mono(13.5, c: t.dim))])),
              if (r == null) Icon(LucideIcons.chevronsUpDown, size: 16, color: t.dim),
            ]),
          ))]),
          if (can != null) Padding(padding: const EdgeInsets.only(top: 8), child: never
              ? Text.rich(TextSpan(children: [TextSpan(text: 'Backchatter never decrypts this app. ', style: sans(13.5, w: 600, c: t.stop)), TextSpan(text: '${can!['why']}. Its connections are still listed by server, time and size.')]), style: sans(13.5, c: t.dim))
              : _small('${can!['why']}.')),
          if (can != null && can!['private'] == true && !never) Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text.rich(TextSpan(children: [
              TextSpan(text: 'This is a money, password or health app. ', style: sans(13.5, w: 600, c: t.leak)),
              const TextSpan(text: 'Its passwords and one-time codes will be recorded on this phone, and on your server if you’ve connected one.'),
            ]), style: sans(13.5, c: t.dim)),
          ),
        ])),
        Stage(2, 'Certificate', state: shut ? never ? 'next' : 'stop' : installed ? 'ok' : target != null ? 'now' : 'next', child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (never) _small('Not needed.')
          else if (shut) Text.rich(TextSpan(children: [TextSpan(text: '$name refuses it. ', style: sans(13.5, w: 600, c: t.stop)), const TextSpan(text: 'A test copy of it can accept it.')]), style: sans(13.5, c: t.dim))
          else if (installed) _small('Installed, works until ${day(until ?? 0)}. Its key never leaves this phone’s secure hardware.')
          else ...[
            _small('Android makes you install this yourself. It stays on this phone and works for 7 days.'), const SizedBox(height: 8),
            _box([
              _sub(1, p.ca['made'] == true, 'Create it', sha == null ? 'Made when you save it' : 'SHA-256 ${sha.substring(0, min(11, sha.length))}…', null, first: true),
              _sub(2, file != null, 'Save it to Downloads', file ?? 'A file that ends in .crt', Btn(file == null ? 'Save' : 'Again', save, kind: file == null ? Kind.solid : Kind.outline)),
              _sub(3, false, 'Install it', 'In Android’s settings, search for “CA certificate”, tap Install anyway, then pick the file', Btn('Settings', file == null && p.ca['made'] != true ? null : () => Phone.ask('settings', 'android.settings.SECURITY_SETTINGS'), kind: file == null ? Kind.outline : Kind.solid)),
            ]),
          ],
        ])),
        Stage(3, shut ? 'What you can still do' : 'Decrypt', state: shut ? 'now' : r != null ? 'ok' : installed && ok ? 'now' : 'next', last: true, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (shut) ...[const SizedBox(height: 6), _box([
            if (!never && target != null) CopyLine(target, then: check),
            if (!never) Line(icon: LucideIcons.fileBadge, title: 'Its certificates', sub: 'In its files and from its servers', onTap: () => context.go(CertsPage(target!))),
            Line(icon: LucideIcons.list, title: 'Read its connection log', sub: 'Server, time and size', onTap: () => context.go(FlowsPage(title: name, pkg: target))),
            Line(icon: LucideIcons.fileChartColumn, title: 'Open its record', sub: 'Servers, findings and permissions', onTap: () => context.go(AppPage(target!)), rule: r != null),
          ])]
          else ...[
            _small('Only $name is read, for 15 minutes or until the screen locks. Everything else passes through untouched. HTTP/3 is blocked for it meanwhile, so it falls back to a connection that can be read.'),
            if (r != null) ...[const SizedBox(height: 10), _box([
              Line(
                icon: read > 0 ? LucideIcons.lockOpen : refused > 0 ? LucideIcons.lock : LucideIcons.lockOpen,
                title: read > 0 ? '${many(read, 'request')} read' : refused > 0 ? 'Refused on ${many(refused, 'connection')}' : 'Waiting for its first request',
                sub: refused > 0 ? '${many(refused, 'connection')} refused your certificate and now pass through unread' : read == 0 ? 'Open ${p.name(r.pkg)} and use it' : 'Use it as you normally do',
                lines: 2, end: read == 0 && refused == 0 ? Btn('Open', () => Phone.ask('launch', r.pkg), kind: Kind.outline) : null,
              ),
              Line(title: 'Hold requests so you can edit them', lines: 2, rule: false, end: Toggle(r.hold != null, (v) => hold(v ? '' : null, r.answers), name: 'Hold requests')),
            ])],
          ],
        ])),
        if (r != null) for (final x in seen.take(3)) RequestLine(x, key: ValueKey(x['id'])),
        if (!shut && (p.verdict['title'] != null || (r == null && p.prefs['decryptEnd'] != null))) Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (r == null && p.prefs['decryptEnd'] != null) Padding(padding: const EdgeInsets.only(bottom: 6), child: _small('The last session ended because ${p.prefs['decryptEnd']}.')),
            if (p.verdict['title'] != null) Note('${p.verdict['title']} ${p.verdict['detail']}', state: p.verdict['job'] as String? ?? 'read'),
          ]),
        ),
        if (!shut && target != null) StepLog('decrypt', target, label: name, title: r != null ? 'What is happening' : 'What happened last time'),
        if (!shut && target != null && decrypted) ...[
          const Head('Open in Wireshark'),
          Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('This rebuilds what was decrypted from $name as plain HTTP in a pcap file, so Wireshark opens it with no keys. The real packets can’t be saved with their keys. The addresses, ports and packets are made up; the host, headers and contents are the real ones that were read.', style: sans(13.5, c: t.dim))),
          const Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 4), child: Note('The file holds the decrypted contents in the clear, including passwords and session tokens. Keep it to yourself.', state: 'leak', icon: LucideIcons.triangleAlert)),
          Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 0), child: Align(alignment: Alignment.centerLeft, child: Btn('Export for Wireshark (rebuilt)', () => exportWireshark(target, name), icon: LucideIcons.fileDown, kind: Kind.outline))),
        ],
        const Head('Open captured packets with a key log'),
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('If you captured whole packets and have a TLS key log from one end of a connection, Backchatter opens them here, for any app. The keys stay encrypted on this phone.', style: sans(13.5, c: t.dim))),
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 4), child: Align(alignment: Alignment.centerLeft, child: Btn('Import TLS keys', () => context.go(const KeyLogPage()), icon: LucideIcons.keyRound, kind: Kind.outline))),
        if (installed) const Padding(padding: EdgeInsets.only(left: 40), child: Note('Remove the certificate in Android’s settings when you finish.')),
        if (!never) BurpSection(target: target),
        if (!never && p.root['have'] == true) RootSection(target: target),
        const Head('Certificates you added'), AddedCertificates(key: ValueKey('$installed$file')),
        if (p.ca['made'] == true) Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 0), child: Align(alignment: Alignment.centerLeft, child: Btn('Delete the certificate’s key', () async {
          if (!await sure(context, 'Delete the certificate’s key?', 'The installed certificate stops working at once. Remove it from Android’s settings too.', 'Delete')) return;
          await Phone.ask('caDelete'); setState(() => file = null); p.glance();
        }, icon: LucideIcons.trash2, kind: Kind.outline))),
      ],
    );
  });
}

class AddedCertificates extends StatelessWidget {
  const AddedCertificates({super.key});
  @override
  Widget build(BuildContext context) => FutureBuilder(future: Phone.rows('certificates'), builder: (context, s) {
    final l = s.data;
    if (l == null) return const SizedBox(height: 40);
    if (l.isEmpty) return Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('None. Nobody added one to this phone.', style: sans(14, c: context.t.dim)));
    return Column(children: [
      for (final c in l) Line(
        lead: Icon(c['own'] == true ? LucideIcons.badgeCheck : LucideIcons.triangleAlert, size: 20, color: c['own'] == true ? context.t.ok : context.t.wait), title: (c['name'] as String).replaceAll(RegExp('CN='), ''),
        sub: c['own'] == true ? 'Yours, until ${day(c['to'] as int)}' : 'Whoever holds its key can read some of your traffic',
        onTap: () => sheet(context, 'Certificate', (_) => [Facts([('Name', c['name'] as String), ('From', when(c['from'] as int)), ('Until', when(c['to'] as int)), ('SHA-256', c['sha'] as String)])]),
      ),
    ]);
  });
}

/// Sends one chosen app's traffic to Burp instead of reading it here. Burp does its own interception,
/// so the phone needs Burp's certificate installed the usual way. Only the target app is sent on.
class BurpSection extends StatefulWidget {
  const BurpSection({super.key, this.target});
  final String? target;
  @override
  State<BurpSection> createState() => _BurpSectionState();
}

class _BurpSectionState extends State<BurpSection> {
  late final host = TextEditingController(text: Phone.it.prefs['burpHost'] ?? '');
  late final port = TextEditingController(text: Phone.it.prefs['burpPort'] ?? '8080');
  bool busy = false, checking = false;
  bool? reachable;
  @override
  void dispose() { host.dispose(); port.dispose(); super.dispose(); }

  int get _port => int.tryParse(port.text.trim()) ?? 0;

  Future<void> check() async {
    final err = await Phone.ask<String>('burp.check', {'host': host.text.trim(), 'port': _port});
    if (!mounted) return;
    if (err != null) { context.say(err); return; }
    setState(() { checking = true; reachable = null; });
    final ok = await Phone.ask<bool>('burp.reachable', {'host': host.text.trim(), 'port': _port}) ?? false;
    if (mounted) setState(() { checking = false; reachable = ok; });
  }

  Future<void> start() async {
    final target = widget.target;
    if (target == null) { context.say('Pick an app first'); return; }
    final err = await Phone.ask<String>('burp.check', {'host': host.text.trim(), 'port': _port});
    if (!mounted) return;
    if (err != null) { context.say(err); return; }
    Phone.it.set('burpHost', host.text.trim());
    Phone.it.set('burpPort', '$_port');
    setState(() => busy = true);
    try {
      if (!await watch(context)) return;
      await Phone.ask('burp.start', {'pkg': target, 'host': host.text.trim(), 'port': _port});
      await Phone.it.glance();
    } on PlatformException catch (e) { if (mounted) context.say(e.message ?? 'Couldn’t start'); }
    finally { if (mounted) setState(() => busy = false); }
  }

  Future<void> stop() async { await Phone.ask('burp.stop'); await Phone.it.glance(); }

  @override
  Widget build(BuildContext context) {
    final t = context.t, b = Phone.it.burp, mine = b != null && b.pkg == widget.target;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Head('Send to Burp', top: 16),
      if (b != null && !mine) Note('Sending ${Phone.it.name(b.pkg)} to Burp at ${b.at}. Stop it to send another app.', state: 'wait')
      else if (mine) Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 4), child: Box(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [Icon(LucideIcons.share2, size: 18, color: t.read), const SizedBox(width: 10), Expanded(child: Text('Going to Burp at ${b.at}', style: sans(14.5, w: 600, c: t.ink)))]),
        const SizedBox(height: 4),
        Ticking(builder: (_, now) => Text('${clock(b.until - now)} left. Open ${Phone.it.name(b.pkg)} and use it. Other apps are untouched.', style: sans(13, c: t.dim))),
        const SizedBox(height: 10),
        Btn('Stop sending to Burp', stop, icon: LucideIcons.square, kind: Kind.outline, wide: true),
      ]))) else ...[
        const Note('Forward this app’s connections to Burp on your computer, so it does the interception. Install Burp’s certificate in Burp and on this phone first. If Burp can’t be reached, the connection is refused, not sent to the server.'),
        Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 4), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(flex: 3, child: Field(controller: host, hint: 'Address, e.g. 192.168.1.5', data: true, onChanged: (_) => setState(() => reachable = null))),
          const SizedBox(width: 8),
          Expanded(child: Field(controller: port, hint: 'Port', number: true, data: true, onChanged: (_) => setState(() => reachable = null))),
        ])),
        if (reachable != null) Padding(padding: const EdgeInsets.fromLTRB(16, 2, 16, 2), child: Row(children: [
          Icon(reachable! ? LucideIcons.check : LucideIcons.x, size: 16, color: reachable! ? t.ok : t.stop), const SizedBox(width: 6),
          Text(reachable! ? 'Burp is reachable' : 'Burp can’t be reached at that address', style: sans(13, c: reachable! ? t.ok : t.stop)),
        ])),
        Padding(padding: const EdgeInsets.fromLTRB(16, 6, 16, 4), child: Row(spacing: 8, children: [
          Btn('Check', checking ? null : check, kind: Kind.outline, busy: checking),
          Expanded(child: Btn('Send to Burp', widget.target == null ? null : start, icon: LucideIcons.share2, busy: busy)),
        ])),
      ],
    ]);
  }
}

/// On a rooted phone only: puts the certificate in the system store for the session so more apps trust it.
/// This was not tested on a device. If any root step fails it says so and changes nothing.
class RootSection extends StatefulWidget {
  const RootSection({super.key, this.target});
  final String? target;
  @override
  State<RootSection> createState() => _RootSectionState();
}

class _RootSectionState extends State<RootSection> {
  bool busy = false;
  Future<void> start() async {
    final target = widget.target;
    if (target == null) { context.say('Pick an app first'); return; }
    setState(() => busy = true);
    try {
      if (!await watch(context)) return;
      await Phone.ask('root.start', {'pkg': target});
      await Phone.it.glance();
      if (mounted) context.say('Certificate added to the system store');
    } on PlatformException catch (e) { if (mounted) context.say(e.message ?? 'Root step failed'); }
    finally { if (mounted) setState(() => busy = false); }
  }
  Future<void> stop() async { await Phone.ask('root.stop'); await Phone.it.glance(); }

  @override
  Widget build(BuildContext context) {
    final t = context.t, on = Phone.it.root['on'] == true, until = Phone.it.root['until'] as int?;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Head('Trust it system-wide (root)', top: 16),
      const Note('Your phone is rooted. Backchatter can put the certificate in the system store for this session, so apps that only trust the system trust it too. It asks for root, and removes the certificate when you stop, the screen locks, or the time runs out.'),
      const Note('While it’s in the system store, every app on the phone trusts this certificate, not only the app you picked. Keep the session short and stop it when you’re done.', state: 'wait'),
      if (on) Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 4), child: Box(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [Icon(LucideIcons.shieldCheck, size: 18, color: t.ok), const SizedBox(width: 10), Expanded(child: Text('In the system store now', style: sans(14.5, w: 600, c: t.ink)))]),
        Text('Every app on the phone trusts it until it’s removed.', style: sans(13, c: t.dim)),
        if (until != null) Ticking(builder: (_, now) => Text('${clock(until - now)} left, then it’s removed.', style: sans(13, c: t.dim))),
        const SizedBox(height: 10),
        Btn('Remove it now', stop, icon: LucideIcons.square, kind: Kind.outline, wide: true),
      ]))) else Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 4), child: Btn('Add with root', widget.target == null ? null : start, icon: LucideIcons.shieldCheck, busy: busy, wide: true)),
    ]);
  }
}

// ---------- the workbench ----------

/// What the pages of the workbench share: the target, the two switches, and the tabs.
class Bench {
  const Bench({required this.root, required this.head, required this.actions, required this.tabs});
  final bool root;
  final Widget head, tabs;
  final List<Widget> actions;
}

class Workbench extends StatefulWidget {
  const Workbench({super.key, this.root = true, this.start = 0});
  final bool root;
  final int start;
  @override
  State<Workbench> createState() => _WorkbenchState();
}

/// Which stays on: requests wait until the owner lets them go.
Future<void> hold(String? host, bool answers) async { await Phone.ask('hold', {'host': host, 'answers': answers}); await Phone.it.glance(); Phone.it.about('held').value++; }

class _WorkbenchState extends State<Workbench> {
  late int tab = widget.start;
  List<Rec> held = const [];
  Timer? timer;
  @override
  void initState() { super.initState(); look(); Phone.it.about('held').addListener(look); timer = Timer.periodic(const Duration(seconds: 1), (_) { if (Phone.it.reading?.hold != null || held.isNotEmpty) look(); }); }
  @override
  void dispose() { timer?.cancel(); Phone.it.about('held').removeListener(look); super.dispose(); }
  Future<void> look() async { final l = await Phone.rows('held'); if (mounted && (l.isNotEmpty || held.isNotEmpty)) setState(() => held = l); }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Listenable.merge([Phone.it, drafts]), builder: (context, _) {
    final p = Phone.it, t = context.t, target = p.reading?.pkg ?? p.prefs['target'], r = p.reading;
    final bench = Bench(
      root: widget.root,
      head: Semantics(button: true, label: 'Target: ${target == null ? 'all apps' : p.name(target)}', excludeSemantics: true, child: InkWell(onTap: () => pickTarget(context, all: true), child: SizedBox(height: 48, child: Row(children: [
        if (target != null) Padding(padding: const EdgeInsets.only(right: 8), child: AppIcon(target, size: 22)),
        Flexible(child: Text(target == null ? 'All apps' : p.name(target), maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(widget.root ? 19 : 17, w: 700, c: t.ink))), const SizedBox(width: 6), const Icon(LucideIcons.chevronDown, size: 16),
      ])))),
      actions: [
        const SizedBox(width: 8),
        Semantics(button: true, toggled: r?.hold != null, label: 'Hold requests before they are sent', excludeSemantics: true, child: Material(
          color: r?.hold != null ? t.wait : Colors.transparent, clipBehavior: Clip.antiAlias, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: r?.hold != null ? BorderSide.none : BorderSide(color: t.p3)),
          child: InkWell(onTap: () { if (r == null) { context.say('Requests can wait for you once decryption is running'); } else { hold(r.hold == null ? '' : null, r.answers); setState(() => tab = 2); } }, child: SizedBox(width: 44, height: 44, child: Icon(LucideIcons.hand, size: 19, color: r?.hold != null ? t.bg : t.ink))),
        )),
        const SizedBox(width: 8),
        r != null ? Btn('Stop', stopReading, icon: LucideIcons.square, kind: Kind.outline) : Btn(target == null ? 'Pick app' : 'Decrypt', () async { if (target == null && !await pickTarget(context)) return; if (context.mounted) context.go(const DecryptPage()); }, icon: LucideIcons.lockOpen),
        const SizedBox(width: 8),
      ],
      tabs: Tabs([('Connections', null), ('Requests', null), ('Held', held.isEmpty ? null : held.length), ('Endpoints', null), ('Personal', null), ('Resend', drafts.value.isEmpty ? null : drafts.value.length), ('Decode', null)], tab, (i) => setState(() => tab = i)),
    );
    // A picked target filters every list to that app; none means all apps.
    return switch (tab) {
      0 => FlowsPage(title: 'Traffic', pkg: target, bench: bench), 1 => RequestsPage(pkg: target, bench: bench), 2 => HeldPage(bench: bench, held: held), 3 => EndpointsPage(pkg: target, bench: bench), 4 => PersonalPage(pkg: target, bench: bench), 5 => ResendPage.tab(bench), _ => DecodePage(bench: bench),
    };
  });
}

Widget _nothing(BuildContext context, String title) => Empty(LucideIcons.lockOpen, title, 'Pick an app and decrypt it to read what it sends.', action: 'Set up interception', onAction: () => context.go(const DecryptPage()));

/// The capture state above a live list: a word, a detail and a tone.
/// [on] is whether watching is running, [seen] the newest connection’s time (null if none yet).
/// So a list that has stopped updating, or an app that has gone quiet, can’t be mistaken for live.
(String, String, String) captureState(bool on, int? seen, int now) {
  final ago = seen == null ? null : ((now - seen) / 1000).round().clamp(0, 1 << 31);
  if (on) {
    if (ago == null) return ('Capturing', 'Waiting for the first connection', 'ok');
    if (ago < 75) return ('Capturing', 'Newest connection just now', 'ok');
    return ('Capturing', 'Quiet, newest connection ${span(ago)} ago', 'ok');
  }
  if (ago == null) return ('Stopped', 'Watching is off', 'wait');
  return ('Stopped', 'Watching is off, last seen ${span(ago)} ago', 'wait');
}

/// A line above the Connections list that shows whether packets are being captured now
/// and how fresh the newest row is, with a way to turn watching back on.
class CaptureBar extends StatelessWidget {
  const CaptureBar(this.seen, {super.key});
  final int? seen;
  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Phone.it, builder: (context, _) {
    final t = context.t, on = Phone.it.on;
    return Ticking(builder: (_, now) {
      final (word, detail, tone) = captureState(on, seen, now);
      final c = t.state(tone);
      return Container(
        constraints: const BoxConstraints(minHeight: 40), padding: const EdgeInsets.fromLTRB(16, 7, 12, 7),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.line, width: .8))),
        child: Row(children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: c, shape: BoxShape.circle)), const SizedBox(width: 10),
          Expanded(child: Text.rich(TextSpan(children: [TextSpan(text: word, style: sans(13.5, w: 700, c: c)), TextSpan(text: '  $detail', style: sans(13.5, c: t.dim))]), maxLines: 1, overflow: TextOverflow.ellipsis)),
          if (!on) InkWell(onTap: () => watch(context), child: Padding(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10), child: Text('Turn on', style: sans(13.5, w: 600, c: t.read)))),
        ]),
      );
    });
  });
}

Color statusColor(Tones t, int s) => s == 0 || s >= 400 ? t.stop : t.ink;
String _method(String m) => m == 'DELETE' ? 'DEL' : m == 'OPTIONS' ? 'OPT' : m;

/// The kind of contents in one word.
String typeName(String? t) {
  final s = (t ?? '').toLowerCase();
  for (final (k, v) in const [('json', 'JSON'), ('html', 'HTML'), ('image', 'Image'), ('javascript', 'Script'), ('css', 'Style'), ('font', 'Font'), ('grpc', 'gRPC'), ('proto', 'Protobuf'), ('xml', 'XML'), ('form', 'Form'), ('video', 'Video'), ('audio', 'Audio'), ('text', 'Text'), ('octet', 'Binary')]) { if (s.contains(k)) return v; }
  return '';
}

/// Two lines: how and where on the first, who and how much on the second.
class WireRow extends StatelessWidget {
  const WireRow({super.key, required this.lead, this.under, required this.title, required this.end, required this.sub, this.subColor, required this.note, this.noteColor, this.onTap});
  final Widget lead;
  final Widget? under;
  final String title, sub, note;
  final Widget end;
  final Color? subColor, noteColor;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final t = context.t;
    return InkWell(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 48), padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6), decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.line, width: .8))),
        child: Column(children: [
          Row(children: [SizedBox(width: 46, child: Align(alignment: Alignment.centerLeft, child: FittedBox(fit: BoxFit.scaleDown, child: lead))), const SizedBox(width: 8), Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: mono(14, c: t.ink))), const SizedBox(width: 8), end]),
          Row(children: [SizedBox(width: 46, child: Align(alignment: Alignment.centerLeft, child: under)), const SizedBox(width: 8), Expanded(child: Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(12.5, c: subColor ?? t.dim))), const SizedBox(width: 8), Text(note, style: mono(13, c: noteColor ?? t.dim))]),
        ]),
      ),
    );
  }
}

class RequestLine extends StatelessWidget {
  const RequestLine(this.r, {super.key, this.order});
  final Rec r;
  final List<int>? order;
  @override
  Widget build(BuildContext context) {
    final t = context.t, s = r['status'] as int? ?? 0, host = r['host'] as String, track = tracker(host), personal = r['personal'] as int? ?? 0, refused = (r['method'] as String).isEmpty, plain = r['secure'] != 1;
    if (refused) return WireRow(
      lead: Icon(LucideIcons.lock, size: 16, color: t.dim), title: host, end: const SizedBox(), sub: '${r['note']}', note: hms(r['at'] as int),
      onTap: () => sheet(context, host, (_) => [Note('${r['note']}. This connection now passes untouched, so the app keeps working.', state: 'wait')]),
    );
    return WireRow(
      lead: Text(_method(r['method'] as String), style: mono(14, w: 600, c: t.ink)), title: _plain(r['path'] as String), end: Text(s == 0 ? 'Failed' : '$s', style: mono(14, w: 600, c: statusColor(t, s))),
      under: personal > 0 ? Semantics(label: 'Holds personal data', child: Icon(LucideIcons.userSearch, size: 16, color: t.leak)) : plain ? Semantics(label: 'Not encrypted', child: Icon(LucideIcons.lockOpen, size: 15, color: t.wait)) : null,
      sub: '$host${plain ? ', not encrypted' : ''}${r['note'] == null ? '' : ', ${r['note']}'}', subColor: track != null ? t.leak : plain ? t.wait : null, note: [if (typeName(r['type'] as String?) case final k when k.isNotEmpty) k, '${size(r['down'] as int? ?? 0)}  ${_took(r['ms'] as int? ?? 0)}'].join(' '),
      onTap: () => context.go(RequestPage(r['id'] as int, order: order)),
    );
  }
}

String _took(int ms) => ms < 1000 ? '$ms ms' : '${(ms / 1000).toStringAsFixed(1)} s';
/// An address as people read it.
String _plain(String path) { try { return Uri.decodeFull(path); } catch (_) { return path; } }

class RequestsPage extends StatefulWidget {
  const RequestsPage({super.key, this.bench, this.title = 'Requests', this.host, this.path, this.pkg, this.method, this.find = ''});
  final Bench? bench;
  final String title, find;
  final String? host, path, pkg, method;
  @override
  State<RequestsPage> createState() => _RequestsPageState();
}

const _sorts = {'new': 'Newest first', 'slow': 'Slowest first', 'big': 'Largest first', 'host': 'By server', 'st': 'By status'};
const _filters = {
  'Method': {'m:GET': 'GET', 'm:POST': 'POST', 'm:PUT': 'PUT', 'm:PATCH': 'PATCH', 'm:DELETE': 'DELETE'},
  'Status': {'s:2': '2xx success', 's:3': '3xx moved', 's:4': '4xx refused', 's:5': '5xx failed', 's:0': 'No answer'},
  'Contents': {'t:JSON': 'JSON', 't:HTML': 'HTML', 't:Image': 'Image', 't:Script': 'Script', 't:Form': 'Form', 't:lock': 'Not decrypted'},
  'Show only': {'leak': 'Trackers', 'personal': 'Personal data', 'plain': 'Not encrypted', 'quiet': 'No images or scripts'},
};

class _RequestsPageState extends State<RequestsPage> {
  List<Rec>? l;
  late String find = widget.find;
  late final field = TextEditingController(text: widget.find);
  String sort = 'new';
  final on = <String>{};
  (int, int)? range;
  Timer? soon;
  int known = 0, waiting = 0;
  final scroll = ScrollController();
  @override
  void initState() { super.initState(); load(); Phone.it.about('http').addListener(later); scroll.addListener(() { if (waiting > 0 && scroll.offset < 30) load(); }); }
  @override
  void dispose() { Phone.it.about('http').removeListener(later); soon?.cancel(); scroll.dispose(); field.dispose(); super.dispose(); }
  void later() => soon ??= Timer(const Duration(milliseconds: 400), () { soon = null; load(); });
  Future<void> load() async {
    final q = find;
    final v = [for (final r in await Phone.rows('http', {'host': ?widget.host, 'path': ?widget.path, 'pkg': ?widget.pkg, if (q.isNotEmpty) 'find': q, 'limit': 500})) if (widget.method == null || r['method'] == widget.method) r];
    if (!mounted || q != find) return;
    // Whoever reads further down keeps their place.
    if (l != null && scroll.hasClients && scroll.offset > 30) { final top = l!.firstOrNull?['id']; final n = v.indexWhere((r) => r['id'] == top); setState(() => waiting = n < 0 ? 0 : n); if (waiting > 0) return; }
    setState(() { known = l?.map((r) => r['at'] as int).fold<int>(0, max) ?? 1 << 62; l = v; waiting = 0; });
  }

  bool fits(Rec r) {
    bool any(String k, bool Function(String) f) { final o = on.where((x) => x.startsWith('$k:')); return o.isEmpty || o.any((x) => f(x.substring(2))); }
    final s = r['status'] as int? ?? 0, sealed = (r['method'] as String).isEmpty, type = typeName(r['type'] as String?);
    return any('m', (x) => r['method'] == x) && any('s', (x) => !sealed && '${s ~/ 100}' == x) && any('t', (x) => x == 'lock' ? sealed : type == x)
        && (!on.contains('leak') || tracker(r['host'] as String) != null) && (!on.contains('personal') || (r['personal'] as int? ?? 0) > 0) && (!on.contains('plain') || r['secure'] != 1) && (!on.contains('quiet') || !const {'Image', 'Script', 'Style', 'Font'}.contains(type))
        && (range == null || (r['at'] as int) >= range!.$1 && (r['at'] as int) <= range!.$2);
  }

  void filter() => sheet(context, 'Filter', (c) => [StatefulBuilder(builder: (c, again) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    for (final g in _filters.entries) ...[
      Head(g.key, top: 10),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Wrap(spacing: 8, children: [for (final e in g.value.entries) Semantics(button: true, selected: on.contains(e.key), child: InkWell(onTap: () { setState(() => on.remove(e.key) || on.add(e.key)); again(() {}); }, child: Chip(e.value, on: on.contains(e.key))))])),
    ],
    Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 0), child: Row(spacing: 8, children: [Btn('Clear', () { setState(on.clear); again(() {}); }, kind: Kind.outline, wide: true), Btn('Show ${l?.where(fits).length ?? 0}', () => Navigator.pop(c), wide: true)])),
  ]))]);

  @override
  Widget build(BuildContext context) {
    final t = context.t, all = l ?? const <Rec>[], b = widget.bench;
    final list = all.where(fits).toList();
    if (sort != 'new') list.sort((x, y) => switch (sort) { 'slow' => (y['ms'] as int? ?? 0) - (x['ms'] as int? ?? 0), 'big' => (y['down'] as int? ?? 0) - (x['down'] as int? ?? 0), 'host' => (x['host'] as String).compareTo(y['host'] as String), _ => (y['status'] as int? ?? 0) - (x['status'] as int? ?? 0) });
    final order = [for (final r in list) if ((r['method'] as String).isNotEmpty) r['id'] as int], clear = on.isEmpty && find.isEmpty && range == null;
    return Page(
      title: widget.title, root: b?.root ?? false, head: b?.head, tabs: b?.tabs, actions: b?.actions ?? const [], refresh: load, scroll: scroll, data: widget.host != null,
      pill: waiting == 0 ? null : NewPill(waiting, scroll),
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 8), child: Row(spacing: 8, children: [
          Expanded(child: Field(controller: field, hint: 'Search addresses, headers, contents', icon: LucideIcons.search, onChanged: (v) { find = v.trim(); soon?.cancel(); soon = Timer(const Duration(milliseconds: 250), () { soon = null; load(); }); })),
          Square(LucideIcons.slidersHorizontal, 'Filter', filter, badge: on.length),
        ])),
        TimeFigure([for (final r in all) (r['at'] as int, (r['status'] as int? ?? 0) >= 400 ? 'stop' : tracker(r['host'] as String) != null ? 'leak' : null)], range: range, onRange: (r) => setState(() => range = r)),
        if (on.isNotEmpty || range != null) SingleChildScrollView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), child: Row(spacing: 6, children: [
          for (final k in on) InkWell(onTap: () => setState(() => on.remove(k)), child: Chip(_filters.values.expand((m) => m.entries).firstWhere((e) => e.key == k).value, after: LucideIcons.x)),
          if (range != null) InkWell(onTap: () => setState(() => range = null), child: Chip('${hms(range!.$1)} to ${hms(range!.$2)}', after: LucideIcons.x)),
        ])),
        if (all.isNotEmpty) Padding(padding: const EdgeInsets.only(left: 16), child: Row(children: [
          Expanded(child: Text('${list.length == all.length ? many(all.length, 'request') : '${list.length} of ${many(all.length, 'request')}'}, ${size(list.fold(0, (a, r) => a + (r['down'] as int? ?? 0) + (r['up'] as int? ?? 0)))}', style: sans(13, c: t.dim))),
          InkWell(
            onTap: () => sheet(context, 'Sort', (c) => [for (final e in _sorts.entries) Line(title: e.value, end: sort == e.key ? const Icon(LucideIcons.check, size: 18) : const SizedBox(), onTap: () { Navigator.pop(c); setState(() => sort = e.key); })]),
            child: Container(height: 40, padding: const EdgeInsets.symmetric(horizontal: 14), child: Row(children: [Text(_sorts[sort]!, style: sans(13, w: 600, c: t.ink)), const SizedBox(width: 4), const Icon(LucideIcons.chevronDown, size: 15)])),
          ),
        ])),
        if (list.isNotEmpty) Container(height: .8, color: t.line),
        for (final r in list) Fresh(key: ValueKey(r['id']), on: sort == 'new' && (r['at'] as int) > known, child: RequestLine(r, order: order)),
        if (l != null && list.isEmpty) clear ? _nothing(context, 'No readable requests yet') : Empty(LucideIcons.searchX, 'Nothing matches', 'Remove a filter or search for something else.', action: 'Clear filters', onAction: () { field.clear(); find = ''; setState(() { on.clear(); range = null; }); load(); }),
      ],
    );
  }
}

/// A square button beside a search field.
class Square extends StatelessWidget {
  const Square(this.icon, this.name, this.onTap, {super.key, this.badge = 0});
  final IconData icon;
  final String name;
  final VoidCallback? onTap;
  final int badge;
  @override
  Widget build(BuildContext context) {
    final t = context.t;
    return Semantics(button: true, label: badge == 0 ? name : '$name, $badge on', excludeSemantics: true, child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(8), child: Stack(clipBehavior: Clip.none, children: [
      Container(width: 46, height: 46, decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: t.p3)), child: Icon(icon, size: 19, color: t.ink)),
      if (badge > 0) Positioned(right: -5, top: -6, child: Container(constraints: const BoxConstraints(minWidth: 18), height: 18, alignment: Alignment.center, decoration: BoxDecoration(color: t.read, borderRadius: BorderRadius.circular(9)), child: Text('$badge', textScaler: TextScaler.noScaling, style: mono(12, w: 600, c: t.bg)))),
    ])));
  }
}

String pretty(String s) {
  final x = s.trimLeft();
  if (!x.startsWith('{') && !x.startsWith('[')) return s;
  try { return const JsonEncoder.withIndent('  ').convert(jsonDecode(s)); } catch (_) { return s; }
}

/// Code with names in grey and values in ink. Secrets show as a note.
class Code extends StatelessWidget {
  const Code(this.text, {super.key});
  final String text;
  static final _part = RegExp(r'("(?:[^"\\]|\\.)*")(\s*:)|(⟨hidden \d+⟩)|^([A-Za-z0-9-]+)(: )', multiLine: true);

  @override
  Widget build(BuildContext context) {
    final t = context.t, spans = <TextSpan>[], s = text.length > 60000 ? '${text.substring(0, 60000)}\n… ${size(text.length - 60000)} more' : text;
    var at = 0;
    for (final m in _part.allMatches(s)) {
      if (m.start > at) spans.add(TextSpan(text: s.substring(at, m.start)));
      spans.add(TextSpan(text: m[0], style: TextStyle(color: m[3] != null ? t.wait : t.dim)));
      at = m.end;
    }
    spans.add(TextSpan(text: s.substring(at)));
    return Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 8), child: SelectableText.rich(TextSpan(children: spans), style: mono(13, c: t.ink)));
  }
}

/// What a tapped value can be used for.
void useValue(BuildContext context, String value, [String? name]) {
  if (value.trim().isEmpty) return;
  final hidden = value.contains('⟨hidden');
  sheet(context, name ?? 'Value', (c) => [
    Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 10), child: Text(value, maxLines: 7, overflow: TextOverflow.ellipsis, style: mono(13.5, c: c.t.ink))),
    if (hidden) const Note('A session token stays hidden. Resending still uses the real one.')
    else ...[
      Line(icon: LucideIcons.copy, title: 'Copy', onTap: () { Navigator.pop(c); Clipboard.setData(ClipboardData(text: value)); context.say('Copied'); }),
      Line(icon: LucideIcons.binary, title: 'Open in Decode', onTap: () { Navigator.pop(c); context.go(DecodePage(text: value)); }),
      Line(icon: LucideIcons.search, title: 'Find it in other requests', rule: false, onTap: () { Navigator.pop(c); context.go(RequestsPage(title: 'Requests', find: value.characters.take(60).toString())); }),
    ],
  ]);
}

/// Text with line numbers, one widget a line so long answers stay quick. Names are grey, personal data is marked.
List<Widget> codeLines(BuildContext context, String text, {List<String> personal = const [], List<String>? gutter, Color? Function(int)? back}) {
  final t = context.t, all = const LineSplitter().convert(text), l = all.take(1500).toList();
  List<TextSpan> words(String s, Color c) {
    final out = <TextSpan>[], marks = [for (final p in personal) if (p.length > 2) RegExp.escape(p), r'⟨hidden \d+⟩'];
    var at = 0;
    for (final m in RegExp(marks.join('|')).allMatches(s)) {
      if (m.start > at) out.add(TextSpan(text: s.substring(at, m.start)));
      out.add(m[0]!.startsWith('⟨') ? TextSpan(text: m[0], style: TextStyle(color: t.wait)) : TextSpan(text: m[0], style: TextStyle(color: t.leak, decoration: TextDecoration.underline, decorationColor: t.leak)));
      at = m.end;
    }
    out.add(TextSpan(text: s.substring(at)));
    return [TextSpan(children: out, style: TextStyle(color: c))];
  }
  final key = RegExp(r'^(\s*)("(?:[^"\\]|\\.)*")(: ?)(.*)$'), head = RegExp(r'^([A-Za-z0-9-]+)(: )(.*)$');
  return [
    for (final (i, raw) in l.indexed) () {
      final s = raw.length > 4000 ? '${raw.substring(0, 4000)}…' : raw, m = key.firstMatch(s), h = m == null ? head.firstMatch(s) : null;
      final name = m != null ? m[2]!.substring(1, m[2]!.length - 1) : h?[1], value = m?[4] ?? h?[3];
      return InkWell(
        onTap: () => useValue(context, (value ?? s).trim().replaceAll(RegExp(r',$'), '').replaceAll(RegExp(r'^"|"$'), ''), name),
        child: Container(
          color: back?.call(i), padding: const EdgeInsets.only(right: 14),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 38, child: Padding(padding: const EdgeInsets.only(right: 10), child: Text(gutter?[i] ?? '${i + 1}', textAlign: TextAlign.right, style: mono(13.5, c: t.faint)))),
            Expanded(child: Text.rich(TextSpan(children: [
              if (m != null) ...[TextSpan(text: m[1]), TextSpan(text: name, style: TextStyle(color: t.dim)), TextSpan(text: m[3]), ...words(m[4]!, t.ink)]
              else if (h != null) ...[TextSpan(text: '${h[1]}${h[2]}', style: TextStyle(color: t.dim)), ...words(h[3]!, t.ink)]
              else ...words(s.isEmpty ? ' ' : s, t.ink),
            ]), style: mono(13.5, c: t.ink).copyWith(height: 1.48))),
          ]),
        ),
      );
    }(),
    if (all.length > l.length) Note('${all.length - l.length} more lines.'),
    const SizedBox(height: 12),
  ];
}

/// Names and values of a request, each one tappable.
List<Widget> _pairs(BuildContext context, List<(String, String)> l, {Set<String> personal = const {}}) => [
  for (final (k, v) in l) InkWell(
    onTap: () => useValue(context, v, k),
    child: Container(
      constraints: const BoxConstraints(minHeight: 44), padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8), decoration: BoxDecoration(border: Border(top: BorderSide(color: context.t.line, width: .8))),
      child: Row(children: [
        SizedBox(width: 118, child: Text(k, style: mono(13.5, c: context.t.dim))), const SizedBox(width: 10),
        Expanded(child: Text(v, maxLines: 6, overflow: TextOverflow.ellipsis, style: mono(13.5, c: v.contains('⟨hidden') ? context.t.wait : personal.any(v.contains) ? context.t.leak : context.t.ink))),
      ]),
    ),
  ),
  if (l.any((e) => e.$2.contains('⟨hidden'))) const Note('Session tokens stay hidden. Resending still uses the real one.'),
];

List<(String, String)> _headers(String? head) => [for (final l in const LineSplitter().convert(head ?? '').skip(1)) if (l.indexOf(':') case final i when i > 0) (l.substring(0, i), l.substring(i + 1).trim())];
const _reasons = {200: 'OK', 201: 'Created', 202: 'Accepted', 204: 'No content', 206: 'Partial', 301: 'Moved', 302: 'Found', 303: 'See other', 304: 'Not changed', 307: 'Moved', 308: 'Moved', 400: 'Bad request', 401: 'Not signed in', 403: 'Forbidden', 404: 'Not found', 405: 'Method not allowed', 409: 'Conflict', 410: 'Gone', 422: 'Not valid', 429: 'Too many requests', 500: 'Server error', 502: 'Bad gateway', 503: 'Unavailable', 504: 'Timed out'};

class RequestPage extends StatefulWidget {
  const RequestPage(this.id, {super.key, this.order});
  final int id;

  /// The list it was opened from, to move through without going back.
  final List<int>? order;
  @override
  State<RequestPage> createState() => _RequestPageState();
}

class _RequestPageState extends State<RequestPage> {
  Rec? r;
  int tab = 0;
  String view = 'body';
  late int id = widget.id;
  @override
  void initState() { super.initState(); load(); }
  Future<void> load() async { final v = await Phone.row('request', id); if (mounted) setState(() => r = v ?? {}); }
  void step(int by) { final o = widget.order!, i = o.indexOf(id) + by; if (i < 0 || i >= o.length) { context.say(by > 0 ? 'This is the last one' : 'This is the first one'); return; } setState(() => id = o[i]); load(); }

  String curl(Rec q) => ["curl -X ${r!['method']} '${_url()}'", for (final (k, v) in _headers(r!['qh'] as String?)) if (!const {'host', 'content-length'}.contains(k.toLowerCase())) "  -H '${'$k: $v'.replaceAll("'", r"'\''")}'", if (q['text'] case final String s when s.isNotEmpty) "  --data '${s.replaceAll("'", r"'\''")}'"].join(' \\\n');
  String _url() => '${r!['secure'] == 1 ? 'https' : 'http'}://${r!['host']}${r!['path']}';

  void more(String host, String path) => sheet(context, 'This request', (c) {
    void copy(String s, String said) { Navigator.pop(c); Clipboard.setData(ClipboardData(text: s)); context.say(said); }
    void go(Widget p) { Navigator.pop(c); context.go(p); }
    return [
      Line(icon: LucideIcons.terminal, title: 'Copy as cURL', sub: 'Without the hidden values', onTap: () => copy(curl(Rec.from(r!['q'] as Map)), 'cURL command copied')),
      Line(icon: LucideIcons.link, title: 'Copy the address', onTap: () => copy(_url(), 'Address copied')),
      Line(icon: LucideIcons.route, title: 'Open its endpoint', onTap: () => go(EndpointPage(host: host, method: r!['method'] as String, path: path))),
      if (Phone.it.reading != null) Line(icon: LucideIcons.hand, title: 'Hold requests to this server', onTap: () { Navigator.pop(c); hold(host, Phone.it.reading!.answers); context.say('Requests to $host will wait for you'); }),
      Line(icon: LucideIcons.server, title: 'Everything to this server', sub: host, rule: false, onTap: () => go(RequestsPage(title: host, host: host))),
    ];
  });

  @override
  Widget build(BuildContext context) {
    final t = context.t, r = this.r;
    if (r == null) return const Page(title: 'Request', children: []);
    if (r.isEmpty) return const Page(title: 'Request', children: [Empty(LucideIcons.fileX, 'This request is gone', 'Requests clear after 7 days.')]);
    final q = Rec.from(r['q'] as Map), a = Rec.from(r['r'] as Map), s = r['status'] as int? ?? 0, host = r['host'] as String, track = tracker(host) != null;
    final personal = [for (final p in r['personal'] as List) Rec.from(p as Map)], marks = {for (final p in personal) p['value'] as String};
    final path = r['path'] as String, bare = path.split('?').first, b = tab == 1 ? a : q, head = tab == 1 ? r['rh'] as String? : r['qh'] as String?, headers = _headers(head), text = b['text'] as String?, bytes = b['bytes'] as Uint8List?, long = b['size'] as int? ?? 0;
    var query = <(String, String)>[];
    if (tab == 0 && path.contains('?')) try { query = [for (final e in Uri.parse('x:$path').queryParametersAll.entries) for (final v in e.value) (e.key, v)]; } catch (_) { query = [('address', path.substring(path.indexOf('?') + 1))]; }
    final cookies = [for (final (k, v) in headers) if (k.toLowerCase() == 'cookie') ...[for (final c in v.split('; ')) (c.split('=').first, c.substring(min(c.length, c.indexOf('=') + 1)))] else if (k.toLowerCase() == 'set-cookie') (v.split('=').first, v.substring(v.indexOf('=') + 1))];
    final views = {if (long > 0) 'body': 'Contents', if (query.isNotEmpty) 'query': 'Query ${query.length}', 'head': 'Headers ${headers.length}', if (cookies.isNotEmpty) 'cook': 'Cookies ${cookies.length}', 'raw': 'Raw', if (long > 0) 'hex': 'Hex'};
    final on = views.containsKey(view) ? view : views.keys.first;
    List<Widget> shown() {
      if (tab == 1 && s == 0) return [Note('${r['note'] ?? 'No answer came'}.', state: 'stop')];
      return switch (on) {
        'body' => text != null ? codeLines(context, pretty(text), personal: [...marks])
            : typeName(_headers(head).where((h) => h.$1.toLowerCase() == 'content-type').firstOrNull?.$2) == 'Image' && long < 100 ? const [Empty(LucideIcons.image, 'A 1 × 1 picture', 'Nobody can see it. Loading it tells the server that you opened the page.')]
            : [Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8), child: Image.memory(bytes ?? Uint8List(0), errorBuilder: (_, _, _) => Text(hex(bytes ?? const []), style: mono(12.5, c: t.ink))))],
        'query' => _pairs(context, query, personal: marks), 'head' => _pairs(context, headers, personal: marks), 'cook' => _pairs(context, cookies),
        'raw' => codeLines(context, '${head ?? ''}\n${text ?? (long > 0 ? '$long bytes of binary follow. Hex shows them.' : '')}', personal: [...marks]),
        _ => [Padding(padding: const EdgeInsets.fromLTRB(16, 6, 16, 12), child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.topLeft, child: Text(hex(bytes ?? utf8.encode(text ?? '')), style: mono(13.5, c: t.ink))))],
      };
    }
    return Page(
      title: '${r['method']} $bare', data: true,
      actions: [
        if (widget.order != null) ...[Tap(LucideIcons.chevronUp, 'Previous in the list', () => step(-1)), Tap(LucideIcons.chevronDown, 'Next in the list', () => step(1))],
        Tap(LucideIcons.ellipsisVertical, 'More', () => more(host, bare)),
      ],
      tabs: Container(
        width: double.infinity, decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.line))),
        child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [for (final (i, (n, z)) in [('Sent', size(q['size'] as int? ?? 0)), ('Received', size(a['size'] as int? ?? 0)), ('Details', '')].indexed) Semantics(button: true, selected: tab == i, child: InkWell(onTap: () => setState(() => tab = i), child: Container(
          height: 44, margin: EdgeInsets.only(left: i == 0 ? 16 : 8, right: 8), alignment: Alignment.center, decoration: BoxDecoration(border: Border(bottom: BorderSide(color: tab == i ? t.ink : Colors.transparent, width: 2))),
          child: Text.rich(TextSpan(text: n, children: [if (z.isNotEmpty) TextSpan(text: '  $z', style: mono(13, c: t.dim))]), style: sans(14, w: tab == i ? 700 : 500, c: tab == i ? t.ink : t.dim)),
        )))])),
      ),
      bottom: [
        Btn('Copy', () { Clipboard.setData(ClipboardData(text: '$head\n${text ?? ''}')); context.say('Copied, without hidden values'); }, kind: Kind.outline, icon: LucideIcons.copy, wide: true),
        Btn('Resend', () => context.go(ResendPage(id, host)), icon: LucideIcons.repeat, wide: true),
      ],
      children: [
        InkWell(onTap: () => context.go(ServerPage(host)), child: Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 2), child: Text.rich(TextSpan(children: [TextSpan(text: host, style: mono(14, w: 600, c: track ? t.leak : t.read)), TextSpan(text: _plain(path))]), maxLines: 6, overflow: TextOverflow.ellipsis, style: mono(14, c: t.ink)))),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Wrap(spacing: 14, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text(s == 0 ? 'Failed' : '$s ${_reasons[s] ?? ''}'.trim(), style: sans(13, w: 700, c: statusColor(t, s))), Text(_took(r['ms'] as int? ?? 0), style: sans(13, c: t.dim)), Text(hms(r['at'] as int), style: sans(13, c: t.dim)),
          InkWell(onTap: () => context.go(AppPage(r['pkg'] as String)), child: Padding(padding: const EdgeInsets.symmetric(vertical: 10), child: Text(Phone.it.name(r['pkg'] as String), style: sans(13, c: t.read)))),
        ])),
        if (tab == 2) ...[
          Facts([('Time', '${day(r['at'] as int)}, ${hms(r['at'] as int)}'), ('Took', _took(r['ms'] as int? ?? 0)), ('Sent', size(r['up'] as int)), ('Received', size(r['down'] as int)), ('Server belongs to', tracker(host)), ('Port', '${r['port']}'), ('Encrypted', r['secure'] == 1 ? 'Yes' : 'No'), ('Note', r['note'] as String?)], color: {if (r['secure'] != 1) 'Encrypted': t.wait, if (track) 'Server belongs to': t.leak}),
          if (personal.isNotEmpty) ...[Head('Personal data it sent', icon: LucideIcons.userSearch, color: t.leak), for (final p in personal) Line(title: p['value'] as String, data: true, sub: '${p['kind']}, in the ${p['place'] ?? 'request'}', subColor: t.leak, onTap: () => useValue(context, p['value'] as String, p['kind'] as String))],
          const Head('Related'),
          Line(icon: LucideIcons.route, title: 'Same endpoint', sub: bare, onTap: () => context.go(EndpointPage(host: host, method: r['method'] as String, path: bare))),
          Line(icon: LucideIcons.server, title: 'Everything to this server', rule: false, onTap: () => context.go(RequestsPage(title: host, host: host))),
        ] else ...[
          Chips(views, on, (v) => setState(() => view = v), pad: 12), const SizedBox(height: 6),
          ...shown(),
        ],
      ],
    );
  }
}

String hex(List<int> b, {int most = 512}) {
  final o = StringBuffer();
  for (var i = 0; i < b.length && i < most; i += 8) {
    final l = b.sublist(i, i + 8 > b.length ? b.length : i + 8);
    o.writeln('${i.toRadixString(16).padLeft(4, '0')}  ${l.map((x) => x.toRadixString(16).padLeft(2, '0')).join(' ').padRight(24)} ${String.fromCharCodes(l.map((x) => x >= 32 && x < 127 ? x : 46))}');
  }
  if (b.length > most) o.write('… ${size(b.length - most)} more');
  return o.toString();
}

/// A wide field for raw text, edge to edge.
class Editor extends StatelessWidget {
  const Editor(this.c, {super.key, this.hint, this.onChanged, this.lines = 16, this.least = 4});
  final TextEditingController c;
  final String? hint;
  final ValueChanged<String>? onChanged;
  final int lines, least;
  @override
  Widget build(BuildContext context) {
    final t = context.t, edge = Border.symmetric(horizontal: BorderSide(color: t.line));
    return Container(decoration: BoxDecoration(color: t.p1, border: edge), child: TextField(
      controller: c, onChanged: onChanged, minLines: least, maxLines: lines, autocorrect: false, enableSuggestions: false, keyboardType: TextInputType.multiline, style: mono(13.5, c: t.ink).copyWith(height: 1.48),
      decoration: InputDecoration(isDense: true, border: InputBorder.none, hintText: hint, hintStyle: mono(13.5, c: t.faint), contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10)),
    ));
  }
}

/// A request that is being changed and sent again, kept while the app runs.
class Draft {
  Draft(this.id, this.host, this.name, this.start, Rec? first) : text = TextEditingController(text: start), sent = [?first], original = first != null;
  final int id;
  final String host, name, start;
  final bool original;
  final TextEditingController text;
  final List<Rec> sent;
  int on = 0;
  String view = 'body';
}

final drafts = ValueNotifier<List<Draft>>(const []);

class ResendPage extends StatefulWidget {
  const ResendPage(int this.id, this.host, {super.key}) : bench = null;
  const ResendPage.tab(this.bench, {super.key}) : id = null, host = '';
  final int? id;
  final String host;
  final Bench? bench;
  @override
  State<ResendPage> createState() => _ResendPageState();
}

class _ResendPageState extends State<ResendPage> {
  bool busy = false;
  Draft? d;
  @override
  void initState() { super.initState(); widget.id == null ? d = drafts.value.lastOrNull : open(); }

  Future<void> open() async {
    d = drafts.value.where((x) => x.id == widget.id).firstOrNull;
    if (d != null) return;
    final text = (await Phone.ask<String>('editable', widget.id) ?? '').replaceAll('\r\n', '\n'), first = await Phone.row('request', widget.id);
    final path = text.split(' ').elementAtOrNull(1) ?? '/';
    if (!mounted) return;
    setState(() => d = Draft(widget.id!, widget.host, path.split('?').first.split('/').where((s) => s.isNotEmpty && int.tryParse(s) == null).lastOrNull ?? '/', text, first));
    drafts.value = [...drafts.value.skip(max(0, drafts.value.length - 9)), d!];
  }

  Future<void> send() async {
    final d = this.d!;
    setState(() => busy = true);
    try {
      final id = await Phone.ask<int>('resend', {'id': d.id, 'text': d.text.text});
      final r = await Phone.row('request', id);
      if (mounted && r != null) setState(() { d.sent.add(r); d.on = d.sent.length - 1; d.view = d.sent.length > 1 ? 'diff' : 'body'; });
    } on PlatformException catch (e) { if (mounted) context.say(e.message ?? 'Couldn’t send it'); }
    finally { if (mounted) setState(() => busy = false); }
  }

  String _body(Rec r) => pretty((r['r'] as Map)['text'] as String? ?? '');

  List<Widget> answers(Draft d) {
    final t = context.t, r = d.sent[d.on], s = r['status'] as int? ?? 0, base = d.on == 0 ? null : d.sent.first, view = base == null && d.view == 'diff' ? 'body' : d.view;
    return [
      const Head('Answers'),
      SingleChildScrollView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), child: Row(spacing: 6, children: [
        for (final (i, x) in d.sent.indexed) Semantics(button: true, selected: i == d.on, child: InkWell(onTap: () => setState(() => d.on = i), child: Chip('${d.original && i == 0 ? 'Original' : d.original ? i : i + 1}  ${x['status'] == 0 ? 'Failed' : x['status']}', on: i == d.on, data: true))),
      ])),
      Padding(padding: const EdgeInsets.fromLTRB(16, 6, 16, 4), child: Row(children: [
        Expanded(child: Text.rich(TextSpan(children: [TextSpan(text: s == 0 ? 'Failed: ${r['note'] ?? 'no answer'}' : '$s ${_reasons[s] ?? ''}'.trim(), style: TextStyle(fontWeight: FontWeight.w600, color: statusColor(t, s))), TextSpan(text: '  ${size(r['down'] as int? ?? 0)}  ${_took(r['ms'] as int? ?? 0)}')]), style: mono(13.5, c: t.ink))),
        InkWell(onTap: () => context.go(RequestPage(r['id'] as int)), child: Padding(padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8), child: Text('Open', style: sans(13.5, w: 600, c: t.read)))),
      ])),
      Tabs([const ('Contents', null), const ('Headers', null), if (base != null) ('Compared with ${d.original ? 'the original' : 'the first'}', null)], const ['body', 'head', 'diff'].indexOf(view), (i) => setState(() => d.view = const ['body', 'head', 'diff'][i])),
      const SizedBox(height: 6),
      if (view == 'head') ..._pairs(context, _headers(r['rh'] as String?))
      else if (view == 'diff') ..._compare(base!, r)
      else if (_body(r).isEmpty) const Note('The answer has no text in it.') else ...codeLines(context, _body(r)),
    ];
  }

  List<Widget> _compare(Rec a, Rec b) {
    final t = context.t, l = diff(_body(a), _body(b)), n = l.where((x) => x.$1 != ' ').length, near = [for (var i = 0; i < l.length; i++) l.sublist(max(0, i - 2), min(l.length, i + 3)).any((x) => x.$1 != ' ')];
    final shown = [for (final (i, x) in l.indexed) if (near[i]) x];
    return [
      Note('${a['status'] != b['status'] ? 'The status went from ${a['status']} to ${b['status']}. ' : ''}${n == 0 ? 'The contents are the same.' : '${many(n, 'line')} differ${n == 1 ? 's' : ''}.'}'),
      if (n > 0) ...codeLines(context, shown.map((x) => x.$2).join('\n'), gutter: [for (final x in shown) x.$1], back: (i) => shown[i].$1 == '+' ? t.ok.withValues(alpha: .2) : shown[i].$1 == '-' ? t.stop.withValues(alpha: .2) : null),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final d = this.d, b = widget.bench;
    return Page(
      title: 'Resend', root: b?.root ?? false, head: b?.head, tabs: b?.tabs, actions: b?.actions ?? const [],
      bottom: d == null ? null : [
        if (b != null) Btn('Close', () { drafts.value = [for (final x in drafts.value) if (x != d) x]; setState(() => this.d = drafts.value.lastOrNull); }, kind: Kind.outline),
        Btn('Original', d.text.text == d.start ? null : () => setState(() => d.text.text = d.start), kind: Kind.outline),
        Btn('Send', send, icon: LucideIcons.send, wide: true, busy: busy),
      ],
      children: [
        if (d == null) if (widget.id == null) const Empty(LucideIcons.repeat, 'No requests here yet', 'Open any request and choose Resend. You can change it, send it again and compare the answers.') else const SizedBox()
        else ...[
          if (b != null) Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: SingleChildScrollView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), child: Row(spacing: 6, children: [
            for (final (i, x) in drafts.value.indexed) Semantics(button: true, selected: x == d, child: InkWell(onTap: () => setState(() => this.d = x), child: Chip('${i + 1} ${x.name}', on: x == d, data: true))),
          ]))),
          Editor(d.text, key: ObjectKey(d), onChanged: (_) => setState(() {})),
          Note('Goes to ${d.host} as the signed-in account. Hidden values are put back when it’s sent.'),
          if (d.sent.isNotEmpty) ...answers(d),
        ],
      ],
    );
  }
}

/// The lines that stayed, went and came, in order. Long texts are compared up to 400 lines.
List<(String, String)> diff(String a, String b) {
  final x = const LineSplitter().convert(a).take(400).toList(), y = const LineSplitter().convert(b).take(400).toList();
  final m = List.generate(x.length + 1, (_) => List.filled(y.length + 1, 0));
  for (var i = x.length - 1; i >= 0; i--) { for (var j = y.length - 1; j >= 0; j--) { m[i][j] = x[i] == y[j] ? m[i + 1][j + 1] + 1 : max(m[i + 1][j], m[i][j + 1]); } }
  final out = <(String, String)>[];
  var i = 0, j = 0;
  while (i < x.length || j < y.length) {
    if (i < x.length && j < y.length && x[i] == y[j]) { out.add((' ', x[i])); i++; j++; }
    else if (j >= y.length || i < x.length && m[i + 1][j] >= m[i][j + 1]) { out.add(('-', x[i++])); }
    else { out.add(('+', y[j++])); }
  }
  return out;
}

class HeldPage extends StatefulWidget {
  const HeldPage({super.key, this.bench, required this.held});
  final Bench? bench;
  final List<Rec> held;
  @override
  State<HeldPage> createState() => _HeldPageState();
}

class _HeldPageState extends State<HeldPage> {
  int? cur;
  String start = '';
  final text = TextEditingController();
  @override
  void dispose() { text.dispose(); super.dispose(); }

  void open(Rec h) { cur = h['id'] as int; start = (h['text'] as String).replaceAll('\r\n', '\n'); text.text = start; }
  Future<void> release(Iterable<Object?> ids, {bool drop = false, String? changed}) async {
    for (final i in ids) { await Phone.ask('release', {'id': i, 'text': changed, 'drop': drop}); }
    await Future.delayed(const Duration(milliseconds: 200));
    Phone.it.about('held').value++;
    if (mounted) context.say(drop ? 'Dropped. The app gets a connection error.' : 'Sent on');
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Phone.it, builder: (context, _) {
    final r = Phone.it.reading, t = context.t, b = widget.bench, l = widget.held, h = l.where((x) => x['id'] == cur).firstOrNull ?? l.firstOrNull;
    if (h != null && h['id'] != cur) open(h);
    return Page(title: 'Held', root: b?.root ?? false, head: b?.head, tabs: b?.tabs, actions: b?.actions ?? const [], children: [
      if (h != null) ...[
        if (l.length > 1) Padding(padding: const EdgeInsets.only(top: 4), child: SingleChildScrollView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), child: Row(spacing: 6, children: [
          for (final x in l) Semantics(button: true, selected: x == h, child: InkWell(onTap: () => setState(() => open(x)), child: Chip((x['first'] as String).replaceAll(RegExp(r' HTTP/[\d.]+'), '').characters.take(24).toString(), on: x == h, data: true))),
        ]))),
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 8), child: Row(children: [
          Expanded(child: Text('${h['response'] == true ? 'Answer from' : 'Request to'} ${h['host']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: sans(13, c: t.dim))), const SizedBox(width: 8),
          if (h['at'] != null) Ticking(builder: (_, now) => Text('Waiting ${clock(now - (h['at'] as int))}', style: sans(13, w: 500, c: t.wait))),
        ])),
        Editor(text, lines: 15, least: 10, onChanged: (_) {}),
        Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 0), child: Row(spacing: 8, children: [
          Btn('Drop', () => release([h['id']], drop: true), kind: Kind.stop, wide: true), Btn('Send on', () => release([h['id']], changed: text.text == start ? null : text.text), icon: LucideIcons.send, wide: true),
        ])),
        if (l.length > 1) Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: Row(children: [Btn('Send all ${l.length} unchanged', () => release([for (final x in l) x['id']]), kind: Kind.outline, wide: true)])),
      ]
      else if (r == null) _nothing(context, 'Nothing is being read')
      else if (r.hold == null) Empty(LucideIcons.hand, 'Holding is off', 'Turn it on to stop requests here, edit them and send them on.', action: 'Hold requests', onAction: () => hold('', r.answers))
      else Empty(LucideIcons.hourglass, 'Nothing is waiting', 'The next request ${Phone.it.name(r.pkg)} sends stops here, for up to 5 minutes, so you can change it.'),
      if (r != null) ...[
        const Head('What to hold'),
        Line(title: 'Requests, before the server sees them', lines: 2, end: Toggle(r.hold != null, (v) => hold(v ? '' : null, r.answers), name: 'Hold requests')),
        Line(title: 'Answers, before the app sees them', lines: 2, end: Toggle(r.hold != null && r.answers, r.hold == null ? null : (v) => hold(r.hold, v), name: 'Hold answers')),
        Line(title: 'Server', sub: r.hold?.isNotEmpty ?? false ? r.hold : 'Any', rule: false, onTap: r.hold == null ? null : () async { final s = await askText(context, 'Hold traffic for', 'Part of the server’s name', 'Use it', start: r.hold ?? ''); if (s != null) hold(s, r.answers); }, end: r.hold?.isNotEmpty ?? false ? Btn('Any', () => hold('', r.answers), kind: Kind.outline) : null),
      ],
    ]);
  });
}

/// One address of a server, whichever values it was asked with.
class EndpointLine extends StatelessWidget {
  const EndpointLine(this.e, {super.key, this.server = false});
  final Rec e;
  final bool server;
  @override
  Widget build(BuildContext context) {
    final t = context.t, q = e['q'] as String? ?? '', names = <String>[];
    if (q.contains('?')) try { names.addAll(Uri.parse('x:$q').queryParametersAll.keys.take(5)); } catch (_) { /* Not every address is well formed. */ }
    final st = '${e['status'] ?? ''}'.split(',').where((s) => s.isNotEmpty).toList()..sort(), bad = st.any((s) => (int.tryParse(s) ?? 0) >= 400 || s == '0');
    return WireRow(
      lead: Text(_method(e['method'] as String), style: mono(14, w: 600, c: t.ink)), title: e['p'] as String, end: Text('${e['n']}×', style: mono(14, c: t.dim)),
      sub: server ? e['host'] as String : names.isNotEmpty ? names.join(', ') : typeName(e['type'] as String?).isEmpty ? 'No query' : typeName(e['type'] as String?), subColor: server && tracker(e['host'] as String) != null ? t.leak : null, note: st.map((s) => s == '0' ? 'failed' : s).join(' '), noteColor: bad ? t.stop : null,
      onTap: () => context.go(EndpointPage(host: e['host'] as String, method: e['method'] as String, path: e['p'] as String)),
    );
  }
}

class EndpointsPage extends StatefulWidget {
  const EndpointsPage({super.key, this.bench, this.pkg});
  final Bench? bench;
  final String? pkg;
  @override
  State<EndpointsPage> createState() => _EndpointsPageState();
}

class _EndpointsPageState extends State<EndpointsPage> {
  List<Rec>? l;
  String find = '';
  final shut = <String>{};
  Timer? soon;
  @override
  void initState() { super.initState(); load(); Phone.it.about('http').addListener(later); }
  @override
  void dispose() { Phone.it.about('http').removeListener(later); soon?.cancel(); super.dispose(); }
  void later() => soon ??= Timer(const Duration(seconds: 1), () { soon = null; load(); });
  Future<void> load() async { final v = await Phone.rows('endpoints', {'pkg': ?widget.pkg}); if (mounted) setState(() => l = v); }

  @override
  Widget build(BuildContext context) {
    final t = context.t, b = widget.bench, by = <String, List<Rec>>{};
    for (final e in l ?? const <Rec>[]) { if (find.isEmpty || '${e['host']}${e['q'] ?? e['p']}'.toLowerCase().contains(find)) (by[e['host'] as String] ??= []).add(e); }
    return Page(title: 'Endpoints', root: b?.root ?? false, head: b?.head, tabs: b?.tabs, actions: b?.actions ?? const [], refresh: load, children: [
      if (l?.isNotEmpty ?? false) Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 8), child: Field(hint: 'Path, parameter or server', icon: LucideIcons.search, onChanged: (v) => setState(() => find = v.trim().toLowerCase()))),
      if (l != null && by.isEmpty) find.isEmpty ? _nothing(context, 'No endpoints yet') : const Empty(LucideIcons.searchX, 'Nothing matches', 'Try part of a path or a server.'),
      for (final MapEntry(key: h, value: es) in by.entries) ...[
        Semantics(button: true, expanded: !shut.contains(h), child: InkWell(onTap: () => setState(() => shut.remove(h) || shut.add(h)), child: Container(
          color: t.p1, constraints: const BoxConstraints(minHeight: 44), padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Row(children: [Icon(shut.contains(h) ? LucideIcons.chevronRight : LucideIcons.chevronDown, size: 16), const SizedBox(width: 12), Expanded(child: Text(h, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(14.5, w: 600, c: tracker(h) == null ? t.ink : t.leak))), Text(many(es.length, 'endpoint'), style: sans(13, c: t.dim))]),
        ))),
        if (!shut.contains(h)) for (final e in es) EndpointLine(e),
      ],
    ]);
  }
}

/// What one endpoint takes and gives back, from the requests that were read.
class EndpointPage extends StatefulWidget {
  const EndpointPage({super.key, required this.host, required this.method, required this.path});
  final String host, method, path;
  @override
  State<EndpointPage> createState() => _EndpointPageState();
}

class _Param { _Param(this.place); final String place; final values = <String>{}; final types = <String>{}; int n = 0; }

class _EndpointPageState extends State<EndpointPage> {
  int tab = 0, read = 0;
  List<Rec>? l;
  final ins = <String, _Param>{}, outs = <String, _Param>{};
  @override
  void initState() { super.initState(); load(); }

  void _add(Map<String, _Param> to, String place, Map<String, Object?> v, Set<String> seen) {
    for (final e in v.entries.take(60)) {
      final p = to['$place ${e.key}'] ??= _Param(place), x = e.value;
      if (seen.add('$place ${e.key}')) p.n++;
      p.types.add(switch (x) { num _ => 'number', bool _ => 'yes or no', null => 'empty', List _ => 'list', Map _ => 'group', _ => 'text' });
      if (p.values.length < 12) p.values.add(x is List ? many(x.length, 'entry', 'entries') : x is Map ? x.keys.take(4).join(', ') : '$x'.characters.take(80).toString());
    }
  }

  Future<void> load() async {
    final v = [for (final r in await Phone.rows('http', {'host': widget.host, 'path': widget.path, 'limit': 200})) if (r['method'] == widget.method) r];
    for (final r in v.take(20)) {
      final d = await Phone.row('request', r['id']);
      if (!mounted) return;
      if (d == null) continue;
      final a = <String>{}, b = <String>{};
      try { _add(ins, 'query', Uri.parse('x:${d['path']}').queryParameters, a); } catch (_) { /* Not every address is well formed. */ }
      for (final (m, to, seen) in [(d['q'] as Map, ins, a), (d['r'] as Map, outs, b)]) {
        try { final j = jsonDecode(m['text'] as String? ?? ''); final o = j is List ? j.firstOrNull : j; if (o is Map<String, dynamic>) _add(to, 'contents', o, seen); } catch (_) { /* Not JSON. */ }
      }
      read++;
    }
    if (mounted) setState(() => l = v);
  }

  List<Widget> params(Map<String, _Param> m, {bool sent = false}) => [for (final e in m.entries) Container(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8), decoration: BoxDecoration(border: Border(top: BorderSide(color: context.t.line, width: .8))),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, spacing: 10, children: [
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(e.key.substring(e.value.place.length + 1), style: mono(13.5, w: 600, c: context.t.ink)),
        Text([if (sent) 'In the ${e.value.place}', e.value.types.join(' or '), if (sent) e.value.n == read ? 'always sent' : 'sent ${e.value.n} of $read'].join(', '), style: sans(12.5, c: context.t.dim)),
      ])),
      Expanded(child: Text.rich(TextSpan(text: e.value.values.take(3).join(', '), children: [if (e.value.values.length > 3) TextSpan(text: ' and ${e.value.values.length - 3} more', style: TextStyle(color: context.t.dim))]), maxLines: 4, overflow: TextOverflow.ellipsis, style: mono(13.5, c: context.t.ink))),
    ]),
  )];

  @override
  Widget build(BuildContext context) {
    final t = context.t, l = this.l, st = <int, int>{};
    for (final r in l ?? const <Rec>[]) { final s = r['status'] as int? ?? 0; st[s] = (st[s] ?? 0) + 1; }
    final apps = {for (final r in l ?? const <Rec>[]) r['pkg'] as String};
    return Page(
      title: '${widget.method} ${widget.path}', data: true,
      tabs: Tabs([('Parameters', ins.isEmpty ? null : ins.length), ('Answer', outs.isEmpty ? null : outs.length), ('Requests', l?.length)], tab, (i) => setState(() => tab = i)),
      bottom: l == null || l.isEmpty ? null : [
        Btn('Show in history', () => context.go(RequestsPage(title: widget.path, host: widget.host, path: widget.path, method: widget.method)), kind: Kind.outline, wide: true),
        Btn('Resend', () { final r = l.firstWhere((r) => (r['status'] as int? ?? 0) ~/ 100 == 2, orElse: () => l.first); context.go(ResendPage(r['id'] as int, widget.host)); }, icon: LucideIcons.repeat, wide: true),
      ],
      children: [
        InkWell(onTap: () => context.go(ServerPage(widget.host)), child: Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 4), child: Text(widget.host, style: sans(13.5, w: 600, c: tracker(widget.host) == null ? t.read : t.leak)))),
        if (l != null) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12), child: Text('Used by ${apps.map(Phone.it.name).join(', ')}. Answers: ${[for (final e in st.entries) '${e.key == 0 ? 'failed' : e.key} ${e.value}×'].join(', ')}.', style: sans(13.5, c: t.dim))),
        ...switch (tab) {
          0 => l == null ? [] : ins.isEmpty ? const [Empty(LucideIcons.braces, 'No parameters', 'Nothing was sent in its query or as JSON.')] : params(ins, sent: true),
          1 => l == null ? [] : outs.isEmpty ? const [Empty(LucideIcons.braces, 'No JSON answer', 'Open one of its requests to see what came back.')] : params(outs),
          _ => [for (final r in l ?? const <Rec>[]) RequestLine(r)],
        },
      ],
    );
  }
}

class PersonalPage extends StatefulWidget {
  const PersonalPage({super.key, this.bench, this.pkg});
  final Bench? bench;
  final String? pkg;
  @override
  State<PersonalPage> createState() => _PersonalPageState();
}

class _PersonalPageState extends State<PersonalPage> {
  static const icons = {'Email address': LucideIcons.mail, 'Location': LucideIcons.mapPin, 'Advertising ID': LucideIcons.megaphone, 'Device ID': LucideIcons.smartphone, 'Phone number': LucideIcons.phone, 'Wi-Fi name': LucideIcons.wifi, 'Phone model': LucideIcons.smartphone};
  List<Rec>? l;
  Timer? soon;
  @override
  void initState() { super.initState(); load(); Phone.it.about('http').addListener(later); }
  @override
  void dispose() { Phone.it.about('http').removeListener(later); soon?.cancel(); super.dispose(); }
  void later() => soon ??= Timer(const Duration(seconds: 1), () { soon = null; load(); });
  Future<void> load() async { final v = await Phone.rows('personal'); if (mounted) setState(() => l = v); }

  @override
  Widget build(BuildContext context) {
    final t = context.t, b = widget.bench, by = <String, Map<String, List<Rec>>>{};
    for (final r in l ?? const <Rec>[]) { if (widget.pkg == null || r['pkg'] == widget.pkg) ((by[r['kind'] as String] ??= {})[r['value'] as String] ??= []).add(r); }
    return Page(title: 'Personal', root: b?.root ?? false, head: b?.head, tabs: b?.tabs, actions: b?.actions ?? const [], refresh: load, children: [
      if (l != null && by.isEmpty) _nothing(context, 'No personal data seen')
      else if (by.isNotEmpty) const Note('Found in what your apps sent. Tap one to see the requests that held it.'),
      for (final g in by.entries) ...[
        Head(g.key, top: 12, icon: icons[g.key] ?? LucideIcons.user, color: t.leak), const SizedBox(height: 4),
        for (final v in g.value.entries) InkWell(
          onTap: () => context.go(RequestsPage(title: g.key, find: v.key)),
          child: Container(
            constraints: const BoxConstraints(minHeight: 48), padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7), decoration: BoxDecoration(border: Border(top: BorderSide(color: t.line, width: .8))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [Expanded(child: Text(v.key, maxLines: 2, overflow: TextOverflow.ellipsis, style: mono(13.5, c: t.ink))), const SizedBox(width: 8), Text('${v.value.fold(0, (a, r) => a + (r['n'] as int))}×', style: mono(13.5, c: t.dim))]),
              Text.rich(TextSpan(text: '${{for (final r in v.value) Phone.it.name(r['pkg'] as String)}.join(', ')} to ', children: [for (final (i, h) in {for (final r in v.value) r['host'] as String}.indexed) ...[if (i > 0) const TextSpan(text: ', '), TextSpan(text: h, style: tracker(h) == null ? null : TextStyle(color: t.leak))]]), style: sans(12.5, c: t.dim)),
            ]),
          ),
        ),
      ],
    ]);
  }
}

/// Turns text into what it stands for, trying every common form.
List<(String, String)> decode(String s) {
  final x = s.trim(), out = <(String, String)>[];
  if (x.isEmpty) return out;
  String? txt(List<int> b) { try { final v = utf8.decode(b); return v.runes.where((r) => r < 32 && r != 10 && r != 13 && r != 9).isEmpty && v.isNotEmpty ? v : null; } catch (_) { return null; } }
  List<int>? b64(String v) { try { final c = v.replaceAll(RegExp(r'\s'), '').replaceAll('-', '+').replaceAll('_', '/'); return RegExp(r'^[A-Za-z0-9+/]+=*$').hasMatch(c) ? base64Decode(c.replaceAll('=', '').padRight((c.replaceAll('=', '').length + 3) ~/ 4 * 4, '=')) : null; } catch (_) { return null; } }
  final jwt = x.split('.');
  if (jwt.length == 3 && x.startsWith('eyJ')) {
    for (final (i, n) in ['Token header', 'Token contents'].indexed) { final v = b64(jwt[i]); final d = v == null ? null : txt(v); if (d != null) out.add((n, pretty(d))); }
    return out;
  }
  if (x.contains('%') || x.contains('+')) { try { final v = Uri.decodeQueryComponent(x); if (v != x) out.add(('Web address text', v)); } catch (_) {} }
  final h = x.replaceAll(RegExp(r'[\s:]'), '');
  List<int>? raw;
  if (h.length.isEven && RegExp(r'^(0x)?[0-9a-fA-F]{2,}$').hasMatch(h)) { final c = h.startsWith('0x') ? h.substring(2) : h; raw = [for (var i = 0; i + 1 < c.length; i += 2) int.parse(c.substring(i, i + 2), radix: 16)]; final d = txt(raw); if (d != null) out.add(('Hex', d)); }
  final b = x.length >= 4 ? b64(x) : null;
  for (final (n, v) in [('Hex', raw), ('Base64', b)]) {
    if (v == null) continue;
    final d = txt(v);
    if (n == 'Base64') out.add(d != null ? ('Base64', pretty(d)) : ('Base64, as bytes', hex(v, most: 128)));
    if (v.length > 2 && v[0] == 0x1f && v[1] == 0x8b) { try { final u = txt(gzip.decode(v)); if (u != null) out.add(('$n, unzipped', pretty(u))); } catch (_) {} }
  }
  final n = int.tryParse(x);
  if (n != null && n > 1e9 && n < 4e12) out.add(('Time', when(n < 1e11 ? n * 1000 : n)));
  if (pretty(x) != x) out.add(('JSON', pretty(x)));
  return out;
}

class DecodePage extends StatefulWidget {
  const DecodePage({super.key, this.text = '', this.bench});
  final String text;
  final Bench? bench;
  @override
  State<DecodePage> createState() => _DecodePageState();
}

class _DecodePageState extends State<DecodePage> {
  late final c = TextEditingController(text: widget.text);
  @override
  void dispose() { c.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    final l = decode(c.text), b = widget.bench;
    return Page(title: 'Decode', root: b?.root ?? false, head: b?.head, tabs: b?.tabs, actions: b?.actions ?? const [], children: [
      Head('Input', top: 12, link: c.text.isEmpty ? 'Paste' : 'Clear', onLink: () async { if (c.text.isNotEmpty) { setState(c.clear); return; } final d = await Clipboard.getData('text/plain'); if (d?.text != null && mounted) setState(() => c.text = d!.text!); }),
      Editor(c, lines: 8, hint: 'Paste Base64, a token, hex, or an encoded address', onChanged: (_) => setState(() {})),
      if (c.text.trim().isEmpty) const Note('Every form it can be read as appears here. You can also tap a value in any request and choose Open in Decode.'),
      for (final (i, (n, v)) in l.indexed) ...[Head('${i + 1}. $n', top: 16, link: 'Copy', onLink: () { Clipboard.setData(ClipboardData(text: v)); context.say('Copied'); }), ...codeLines(context, v)],
      if (c.text.trim().isNotEmpty && l.isEmpty) const Empty(LucideIcons.searchX, 'Not a form this knows', 'It may be encrypted, or just plain text.'),
    ]);
  }
}
