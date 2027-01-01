import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'access.dart';
import 'captures.dart';
import 'certs.dart';
import 'figures.dart';
import 'home.dart';
import 'phone.dart';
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

/// A new rule that goes back by itself unless it's kept.
class RuleTrial extends StatelessWidget {
  const RuleTrial(this.r, {super.key});
  final Rec r;
  @override
  Widget build(BuildContext context) {
    final t = context.t, pkg = r['pkg'] as String;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Box(fill: true, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Ticking(builder: (_, now) => Text('${pkg == '*' ? 'All apps' : Phone.it.name(pkg)}: ${modes[r['mode']]!.toLowerCase()}. Goes back in ${clock((r['until'] as int) - now)} unless you keep it.', style: sans(14, c: t.ink))),
        const SizedBox(height: 10),
        Row(spacing: 8, children: [
          Btn('Undo', () async { await Phone.ask('ruleBack', pkg); Phone.it.glance(); }, kind: Kind.outline, icon: LucideIcons.undo2, wide: true),
          Btn('Keep', () async { await Phone.ask('ruleKeep', pkg); Phone.it.glance(); }, icon: LucideIcons.check, wide: true),
        ]),
      ])),
    );
  }
}

/// On an app's record: its network rule, and whether it can be decrypted.
class AppNetwork extends StatefulWidget {
  const AppNetwork(this.pkg, {super.key});
  final String pkg;
  @override
  State<AppNetwork> createState() => _AppNetworkState();
}

class _AppNetworkState extends State<AppNetwork> {
  Rec? r;
  @override
  void initState() { super.initState(); Phone.row('readable', widget.pkg).then((v) { if (mounted) setState(() => r = v); }); }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Phone.it, builder: (context, _) {
    final rule = Phone.it.rules[widget.pkg], r = this.r, t = context.t;
    if (r == null) return const SizedBox(height: 120);
    final fixed = r['fixed'] as String?, can = r['can'];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Head('Network access'),
      if (fixed != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('$fixed, so it can’t be blocked.', style: sans(13.5, c: t.dim)))
      else Chips(modes, rule?['mode'] as String?, (m) => setRule(context, widget.pkg, m)),
      if (rule != null && (rule['until'] as int) > 0) RuleTrial(rule),
      if (rule?['mode'] == 'back' && !Phone.it.usage) Note('Needs usage access to know when this app is open.', state: 'wait', action: 'Allow', onAction: () => allowUsage(context)),
      const SizedBox(height: 10),
      Line(
        icon: can == 'yes' ? LucideIcons.lockOpen : can == 'no' ? LucideIcons.lock : LucideIcons.shield,
        title: can == 'yes' ? 'Contents can be read' : can == 'no' ? 'Contents stay encrypted' : 'Contents are never read', sub: r['why'] as String,
        onTap: can == 'yes' ? () { Phone.it.set('target', widget.pkg); context.go(const DecryptPage()); } : null,
      ),
    ]);
  });
}

// ---------- pick, certificate, decrypt ----------

class InterceptionCard extends StatelessWidget {
  const InterceptionCard({super.key});
  @override
  Widget build(BuildContext context) {
    final p = Phone.it, t = context.t, target = p.prefs['target'], installed = p.ca['installed'] == true, r = p.reading;
    Widget step(String a, Widget b, bool done) => Expanded(child: Container(
      padding: const EdgeInsets.only(top: 8), decoration: BoxDecoration(border: Border(top: BorderSide(color: done ? t.ok : t.p3, width: 2))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(a, style: sans(12.5, c: t.dim)), const SizedBox(height: 1), b]),
    ));
    Widget word(String s) => Text(s, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(14, w: 500, c: t.ink));
    return Column(children: [
      const Head('Interception'),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(children: [
          InkWell(onTap: () => context.go(const DecryptPage()), child: Row(children: [
            step('Target', target == null ? word('None') : Row(children: [AppIcon(target, size: 16), const SizedBox(width: 6), Flexible(child: word(p.name(target)))]), target != null),
            step('Certificate', word(installed ? 'Installed' : 'Not installed'), installed),
            step('Decrypt', r == null ? word('Off') : Ticking(builder: (_, now) => Text('${clock(r.until - now)} left', style: mono(14, c: t.read))), r != null),
          ])),
          const SizedBox(height: 12),
          Row(spacing: 8, children: [
            if (p.requests > 0) Btn(many(p.requests, 'request'), () => context.go(const Workbench(root: false, start: 1)), kind: Kind.outline, wide: true),
            Btn(r != null ? 'Stop reading' : target == null ? 'Pick a target' : !installed ? 'Get certificate' : 'Decrypt', () => r != null ? stopReading() : context.go(const DecryptPage()), kind: r != null ? Kind.stop : Kind.solid, wide: true),
          ]),
        ]),
      ),
    ]);
  }
}

Future<void> stopReading() async { await Phone.it.order('UNREAD'); await Future.delayed(const Duration(milliseconds: 400)); await Phone.it.glance(); }

class TargetsPage extends StatefulWidget {
  const TargetsPage({super.key});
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
    bool fits(Rec r) => find.isEmpty ? true : (r['label'] as String).toLowerCase().contains(find) || (r['pkg'] as String).contains(find);
    List<Rec> of(String k) => l.where((r) => r['can'] == k && fits(r) && (k == 'yes' || r['system'] != 1 || find.isNotEmpty)).toList();
    final yes = of('yes'), no = of('no'), never = of('never');
    return Page(title: 'Pick a target', children: [
      Padding(padding: const EdgeInsets.fromLTRB(12, 4, 12, 0), child: Field(hint: 'App or package', icon: LucideIcons.search, onChanged: (v) => setState(() => find = v.trim().toLowerCase()))),
      if (yes.isNotEmpty) const Head('Can be read', top: 14),
      for (final r in yes) Line(lead: AppIcon(r['pkg'] as String), title: r['label'] as String, sub: r['why'] as String, onTap: () => Navigator.pop(context, r['pkg'])),
      if (no.isNotEmpty) ...[
        const Head('Stay encrypted'),
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('These refuse a certificate you add. You still see their servers, times and sizes.', style: sans(13, c: t.dim))),
        for (final r in no) Line(lead: AppIcon(r['pkg'] as String), title: r['label'] as String, end: Icon(LucideIcons.lock, size: 17, color: t.faint), onTap: () => context.go(CertsPage(r['pkg'] as String))),
      ],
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
  bool busy = false;
  Rec? can;

  @override
  void initState() { super.initState(); WidgetsBinding.instance.addObserver(this); check(); }
  @override
  void dispose() { WidgetsBinding.instance.removeObserver(this); super.dispose(); }
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) { if (s == AppLifecycleState.resumed) Phone.it.glance(); }

  Future<void> check() async { final p = Phone.it.prefs['target']; final v = p == null ? null : await Phone.row('readable', p); if (mounted) setState(() => can = v); }
  Future<void> pick() async { final p = await Navigator.of(context).push<Object?>(MaterialPageRoute(builder: (_) => const TargetsPage())); if (p is String) { Phone.it.set('target', p); check(); } }

  Future<void> start() async {
    setState(() => busy = true);
    try {
      if (!await watch(context)) return;
      await Phone.it.order('READ', Phone.it.prefs['target']);
      for (var i = 0; i < 20 && Phone.it.reading == null; i++) { await Future.delayed(const Duration(milliseconds: 250)); await Phone.it.glance(); }
      if (mounted && Phone.it.reading == null) context.say('Android didn’t start it. Try again.');
    } finally { if (mounted) setState(() => busy = false); }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Phone.it, builder: (context, _) {
    final p = Phone.it, t = context.t, target = p.prefs['target'], installed = p.ca['installed'] == true, until = p.ca['until'] as int?, r = p.reading;
    final ok = can?['can'] == 'yes';
    return Page(
      title: 'Interception',
      bottom: [
        if (p.requests > 0) Btn('Requests', () => context.go(const Workbench(root: false, start: 1)), kind: Kind.outline, wide: true),
        if (r != null) Btn('Stop reading', stopReading, kind: Kind.stop, icon: LucideIcons.square, wide: true)
        else Btn('Decrypt', target != null && installed && ok ? start : null, icon: LucideIcons.lockOpen, kind: Kind.read, wide: true, busy: busy),
      ],
      children: [
        if (r != null) Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
            Ticking(builder: (_, now) => Text(clock(r.until - now), style: mono(38, w: 600, c: t.read))), const SizedBox(width: 12),
            Expanded(child: Text('left to read ${p.name(r.pkg)}. Ends when the screen locks.', style: sans(13.5, c: t.dim))),
          ]),
        ),
        Line(lead: StepNumber(1, done: target != null && ok), title: 'Target', sub: target == null ? 'Pick the one app to read' : '${p.name(target)}. ${can?['why'] ?? ''}', lines: 2, subColor: can != null && !ok ? t.stop : null, onTap: r != null ? null : pick, end: target == null ? null : AppIcon(target)),
        if (target != null && can?['can'] == 'no') CopyLine(target, then: check),
        Line(lead: StepNumber(2, done: installed), title: 'Certificate', lines: 2, sub: installed ? 'Installed, works until ${day(until!)}' : 'Android only lets you add it by hand', rule: false),
        if (!installed) Padding(
          padding: const EdgeInsets.fromLTRB(52, 0, 16, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Btn(file == null ? 'Save certificate to Downloads' : 'Save again', () async { try { final f = await Phone.ask<String>('caSave'); if (mounted) setState(() => file = f); Phone.it.glance(); } on PlatformException catch (e) { if (context.mounted) context.say(e.message ?? 'Couldn’t save it'); } }, icon: LucideIcons.download, kind: file == null ? Kind.solid : Kind.outline),
            if (file != null) ...[
              Padding(padding: const EdgeInsets.symmetric(vertical: 10), child: Text('Saved as “$file”. In Android’s settings, search for “CA certificate”, tap Install anyway, then pick that file.', style: sans(13.5, c: t.ink))),
              Btn('Open Android settings', () => Phone.ask('settings', 'android.settings.SECURITY_SETTINGS'), icon: LucideIcons.externalLink),
            ],
          ]),
        ) else Padding(
          padding: const EdgeInsets.fromLTRB(52, 0, 16, 12),
          child: Text('Its key never leaves this phone’s secure hardware. Remove it in Android’s settings when you’re done.', style: sans(13, c: t.dim)),
        ),
        Container(height: .8, color: t.line),
        Line(lead: StepNumber(3, done: r != null), title: 'Decrypt', lines: 3, sub: 'For 15 minutes, or until the screen locks. Only this app passes through. HTTP/3 is blocked for it meanwhile, so it falls back to a connection that can be read.'),
        if (r == null && p.prefs['decryptEnd'] != null) Note('The last session ended because ${p.prefs['decryptEnd']}.'),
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

// ---------- the workbench ----------

class Workbench extends StatefulWidget {
  const Workbench({super.key, this.root = true, this.start = 0});
  final bool root;
  final int start;
  @override
  State<Workbench> createState() => _WorkbenchState();
}

class _WorkbenchState extends State<Workbench> {
  late int tab = widget.start;
  @override
  Widget build(BuildContext context) => ValueListenableBuilder(valueListenable: Phone.it.about('held'), builder: (context, _, _) => FutureBuilder(future: Phone.rows('held'), builder: (context, s) {
    final held = s.data?.length ?? 0;
    final tabs = Tabs([('Connections', null), ('Requests', null), ('Held', held == 0 ? null : held), ('Endpoints', null), ('Personal', null)], tab, (i) => setState(() => tab = i));
    return switch (tab) {
      0 => FlowsPage(title: 'Traffic', root: widget.root, tabs: tabs),
      1 => RequestsPage(root: widget.root, tabs: tabs),
      2 => HeldPage(root: widget.root, tabs: tabs, held: s.data ?? const []),
      3 => EndpointsPage(root: widget.root, tabs: tabs),
      _ => PersonalPage(root: widget.root, tabs: tabs),
    };
  }));
}

Widget _nothing(BuildContext context, String title) => Empty(LucideIcons.lockOpen, title, 'Pick an app and decrypt it to read what it sends.', action: 'Set up interception', onAction: () => context.go(const DecryptPage()));

Color statusColor(Tones t, int s) => s == 0 || s >= 500 ? t.stop : s >= 400 ? t.wait : s >= 300 ? t.dim : t.ok;

class RequestLine extends StatelessWidget {
  const RequestLine(this.r, {super.key});
  final Rec r;
  @override
  Widget build(BuildContext context) {
    final t = context.t, s = r['status'] as int? ?? 0, host = r['host'] as String, track = tracker(host), personal = r['personal'] as int? ?? 0, refused = (r['method'] as String).isEmpty;
    return InkWell(
      onTap: refused ? () => sheet(context, host, (_) => [Note('${r['note']}. This connection now passes untouched, so the app keeps working.', state: 'wait')]) : () => context.go(RequestPage(r['id'] as int)),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8), decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.line, width: .8))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            if (!refused) ...[Text(r['method'] as String, style: mono(13.5, w: 600, c: t.read)), const SizedBox(width: 8)],
            Expanded(child: Text(refused ? host : r['path'] as String, maxLines: 1, overflow: TextOverflow.ellipsis, style: mono(13.5, c: t.ink))), const SizedBox(width: 8),
            refused ? Icon(LucideIcons.lock, size: 15, color: t.dim) : Text(s == 0 ? 'Failed' : '$s', style: mono(13.5, w: 600, c: statusColor(t, s))),
          ]),
          const SizedBox(height: 2),
          Row(children: [
            if (track != null) Padding(padding: const EdgeInsets.only(right: 4), child: Icon(LucideIcons.eye, size: 12.5, color: t.leak)),
            Expanded(child: Text(refused ? r['note'] as String : host, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(12.5, c: track != null ? t.leak : t.dim))),
            if (r['secure'] != 1) Padding(padding: const EdgeInsets.only(left: 6), child: Text('Not encrypted', style: sans(12, c: t.wait))),
            if (personal > 0) Padding(padding: const EdgeInsets.only(left: 6), child: Text('$personal personal', style: sans(12, w: 500, c: t.leak))),
            if (r['note'] != null && !refused) Padding(padding: const EdgeInsets.only(left: 6), child: Text(r['note'] as String, style: sans(12, c: t.dim))),
            const SizedBox(width: 8), Text('${size(r['down'] as int? ?? 0)}  ${hms(r['at'] as int)}', style: mono(12, c: t.dim)),
          ]),
        ]),
      ),
    );
  }
}

class RequestsPage extends StatefulWidget {
  const RequestsPage({super.key, this.root = false, this.tabs, this.title = 'Traffic', this.host, this.path, this.pkg});
  final bool root;
  final Widget? tabs;
  final String title;
  final String? host, path, pkg;
  @override
  State<RequestsPage> createState() => _RequestsPageState();
}

class _RequestsPageState extends State<RequestsPage> {
  List<Rec>? l;
  String find = '', show = 'all';
  Timer? soon;
  @override
  void initState() { super.initState(); load(); Phone.it.about('http').addListener(later); }
  @override
  void dispose() { Phone.it.about('http').removeListener(later); soon?.cancel(); super.dispose(); }
  void later() => soon ??= Timer(const Duration(milliseconds: 500), () { soon = null; load(); });
  Future<void> load() async {
    final v = await Phone.rows('http', {'host': ?widget.host, 'path': ?widget.path, 'pkg': ?widget.pkg, if (find.isNotEmpty) 'find': find, 'limit': 500});
    if (mounted) setState(() => l = v);
  }

  @override
  Widget build(BuildContext context) {
    final l = this.l?.where((r) => switch (show) {
      'personal' => (r['personal'] as int? ?? 0) > 0, 'leak' => tracker(r['host'] as String) != null, 'bad' => (r['status'] as int? ?? 0) >= 400 || r['status'] == 0,
      'send' => const {'POST', 'PUT', 'PATCH', 'DELETE'}.contains(r['method']), 'api' => (r['type'] as String? ?? '').contains('json'), _ => true,
    }).toList();
    return Page(title: widget.title, root: widget.root, tabs: widget.tabs, refresh: load, actions: [Tap(LucideIcons.binary, 'Decode text', () => context.go(const DecodePage()))], children: [
      Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 4), child: Field(hint: 'Search addresses, headers and contents', icon: LucideIcons.search, data: true, onChanged: (v) { find = v.trim(); load(); })),
      Chips(const {'all': 'All', 'personal': 'Personal data', 'send': 'Sends data', 'api': 'JSON', 'leak': 'Trackers', 'bad': 'Errors'}, show, (v) => setState(() => show = v), pad: 12),
      const SizedBox(height: 6),
      for (final r in l ?? const <Rec>[]) RequestLine(r, key: ValueKey(r['id'])),
      if (l != null && l.isEmpty) find.isEmpty && show == 'all' ? _nothing(context, 'No readable requests yet') : const Empty(LucideIcons.searchX, 'Nothing fits', 'Try another word or filter.'),
    ]);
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

class RequestPage extends StatefulWidget {
  const RequestPage(this.id, {super.key});
  final int id;
  @override
  State<RequestPage> createState() => _RequestPageState();
}

class _RequestPageState extends State<RequestPage> {
  Rec? r;
  int tab = 0;
  @override
  void initState() { super.initState(); Phone.row('request', widget.id).then((v) { if (mounted) setState(() => r = v ?? {}); }); }

  List<Widget> body(Rec b) {
    final text = b['text'] as String?, bytes = b['bytes'] as Uint8List?;
    if ((b['size'] as int? ?? 0) == 0) return [Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('No contents', style: sans(13.5, c: context.t.dim)))];
    if (text != null) return [Code(pretty(text))];
    return [Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Image.memory(bytes!, errorBuilder: (_, _, _) => Text(hex(bytes), style: mono(12, c: context.t.ink))),
    )];
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t, r = this.r;
    if (r == null) return const Page(title: 'Request', children: []);
    if (r.isEmpty) return const Page(title: 'Request', children: [Empty(LucideIcons.fileX, 'This request is gone', 'Requests clear after 7 days.')]);
    final q = Rec.from(r['q'] as Map), a = Rec.from(r['r'] as Map), s = r['status'] as int? ?? 0, host = r['host'] as String;
    final personal = [for (final p in r['personal'] as List) Rec.from(p as Map)];
    final path = (r['path'] as String), uri = Uri.tryParse(path);
    return Page(
      title: '${r['method']} ${uri?.path ?? path}',
      tabs: Tabs([('Request', null), ('Answer', null), ('Details', null)], tab, (i) => setState(() => tab = i)),
      bottom: [
        Btn('Copy', () { Clipboard.setData(ClipboardData(text: tab == 1 ? '${r['rh']}\n${a['text'] ?? ''}' : '${r['qh']}\n${q['text'] ?? ''}')); context.say('Copied, without hidden values'); }, kind: Kind.outline, icon: LucideIcons.copy, wide: true),
        Btn('Change and resend', () => context.go(ResendPage(widget.id, host)), icon: LucideIcons.send, wide: true),
      ],
      children: [
        Line(lead: AppIcon(r['pkg'] as String), title: host, data: true, sub: tracker(host) == null ? Phone.it.name(r['pkg'] as String) : '${Phone.it.name(r['pkg'] as String)} to ${tracker(host)}, tracker', subColor: tracker(host) == null ? null : t.leak, onTap: () => context.go(ServerPage(host)), end: Text(s == 0 ? 'Failed' : '$s', style: mono(16, w: 600, c: statusColor(t, s)))),
        if (personal.isNotEmpty) Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Container(
            padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: t.p1, borderRadius: BorderRadius.circular(8)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [Icon(LucideIcons.eye, size: 16, color: t.leak), const SizedBox(width: 8), Text('Personal data it sent', style: sans(13.5, w: 600, c: t.leak))]), const SizedBox(height: 6),
              for (final p in personal) Padding(padding: const EdgeInsets.only(top: 3), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [SizedBox(width: 118, child: Text(p['kind'] as String, style: sans(13, c: t.dim))), Expanded(child: Text(p['value'] as String, style: mono(13, c: t.ink)))])),
            ]),
          ),
        ),
        ...switch (tab) {
          0 => [
            if (uri != null && uri.queryParametersAll.isNotEmpty) ...[const Head('In the address', top: 12), Facts([for (final e in uri.queryParametersAll.entries) (e.key, e.value.join(', '))])],
            const Head('Headers', top: 12), Code(r['qh'] as String), const Head('Contents', top: 8), ...body(q),
          ],
          1 => s == 0 ? [Note('${r['note'] ?? 'No answer came'}.', state: 'stop')] : [const Head('Headers', top: 12), Code(r['rh'] as String? ?? ''), const Head('Contents', top: 8), ...body(a)],
          _ => [
            const SizedBox(height: 10),
            Facts([('Time', '${day(r['at'] as int)}, ${hms(r['at'] as int)}'), ('Took', '${r['ms']} ms'), ('Sent', size(r['up'] as int)), ('Received', size(r['down'] as int)), ('Port', '${r['port']}'), ('Encrypted', r['secure'] == 1 ? 'Yes' : 'No'), ('Note', r['note'] as String?)]),
            const SizedBox(height: 8),
            Line(title: 'Same endpoint', sub: uri?.path ?? path, onTap: () => context.go(RequestsPage(title: uri?.path ?? path, host: host, path: uri?.path ?? path))),
            Line(title: 'Everything to this server', onTap: () => context.go(RequestsPage(title: host, host: host))),
          ],
        },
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

class ResendPage extends StatefulWidget {
  const ResendPage(this.id, this.host, {super.key});
  final int id;
  final String host;
  @override
  State<ResendPage> createState() => _ResendPageState();
}

class _ResendPageState extends State<ResendPage> {
  final text = TextEditingController();
  bool busy = false;
  final sent = <Rec>[];
  @override
  void initState() { super.initState(); Phone.ask<String>('editable', widget.id).then((v) => text.text = (v ?? '').replaceAll('\r\n', '\n')); }
  @override
  void dispose() { text.dispose(); super.dispose(); }

  Future<void> send() async {
    setState(() => busy = true);
    try {
      final id = await Phone.ask<int>('resend', {'id': widget.id, 'text': text.text});
      final r = await Phone.row('request', id);
      if (mounted && r != null) setState(() => sent.insert(0, r));
    } on PlatformException catch (e) { if (mounted) context.say(e.message ?? 'Couldn’t send it'); }
    finally { if (mounted) setState(() => busy = false); }
  }

  @override
  Widget build(BuildContext context) => Page(
    title: 'Resend', bottom: [Btn('Send to ${widget.host}', send, icon: LucideIcons.send, wide: true, busy: busy)],
    children: [
      Padding(padding: const EdgeInsets.fromLTRB(12, 4, 12, 8), child: Field(controller: text, data: true, lines: 18)),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('Hidden values are put back when it’s sent. It goes to the real server, as the signed-in account.', style: sans(13, c: context.t.dim))),
      for (final (i, r) in sent.indexed) ...[
        Head('Answer ${sent.length - i}', note: '${r['ms']} ms', link: 'Open', onLink: () => context.go(RequestPage(r['id'] as int))),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text(r['status'] == 0 ? 'Failed: ${r['note']}' : '${r['status']}, ${size(r['down'] as int)}', style: mono(15, w: 600, c: statusColor(context.t, r['status'] as int)))),
        if ((r['r'] as Map)['text'] != null) Code(pretty(((r['r'] as Map)['text'] as String).characters.take(3000).toString())),
      ],
    ],
  );
}

class HeldPage extends StatelessWidget {
  const HeldPage({super.key, this.root = false, this.tabs, required this.held});
  final bool root;
  final Widget? tabs;
  final List<Rec> held;

  Future<void> hold(String? host, bool answers) async { await Phone.ask('hold', {'host': host, 'answers': answers}); await Phone.it.glance(); Phone.it.about('held').value++; }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Phone.it, builder: (context, _) {
    final r = Phone.it.reading, t = context.t;
    if (r == null) return Page(title: 'Traffic', root: root, tabs: tabs, children: [_nothing(context, 'Nothing is being read')]);
    return Page(title: 'Traffic', root: root, tabs: tabs, children: [
      const SizedBox(height: 4),
      Line(icon: LucideIcons.hand, title: 'Hold requests', sub: r.hold == null ? 'Off. They pass and are only recorded.' : 'Each request waits for you, up to 5 minutes', end: Toggle(r.hold != null, (v) => hold(v ? '' : null, r.answers), name: 'Hold requests')),
      if (r.hold != null) ...[
        Line(icon: LucideIcons.cornerDownLeft, title: 'Hold answers too', end: Toggle(r.answers, (v) => hold(r.hold, v), name: 'Hold answers')),
        Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 6), child: Field(hint: 'Only servers containing…', data: true, icon: LucideIcons.server, onSubmit: (v) => hold(v.trim(), r.answers))),
      ],
      for (final h in held) Line(icon: h['response'] == true ? LucideIcons.cornerDownLeft : LucideIcons.cornerUpRight, title: h['first'] as String, data: true, sub: h['host'] as String, onTap: () => context.go(HeldEditPage(h))),
      if (held.isEmpty) Padding(padding: const EdgeInsets.all(16), child: Text(r.hold == null ? 'Turn it on to change requests before they leave the phone.' : 'Waiting for ${Phone.it.name(r.pkg)} to send something.', style: sans(14, c: t.dim))),
    ]);
  });
}

class HeldEditPage extends StatefulWidget {
  const HeldEditPage(this.h, {super.key});
  final Rec h;
  @override
  State<HeldEditPage> createState() => _HeldEditPageState();
}

class _HeldEditPageState extends State<HeldEditPage> {
  late final start = (widget.h['text'] as String).replaceAll('\r\n', '\n');
  late final text = TextEditingController(text: start);
  Future<void> go({bool drop = false}) async {
    await Phone.ask('release', {'id': widget.h['id'], 'text': text.text == start ? null : text.text, 'drop': drop});
    await Future.delayed(const Duration(milliseconds: 200));
    Phone.it.about('held').value++;
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => Page(
    title: widget.h['response'] == true ? 'Held answer' : 'Held request', bottom: [Btn('Drop', () => go(drop: true), kind: Kind.stop, wide: true), Btn('Send on', go, icon: LucideIcons.send, wide: true)],
    children: [Padding(padding: const EdgeInsets.all(12), child: Field(controller: text, data: true, lines: 30))],
  );
}

class EndpointsPage extends StatelessWidget {
  const EndpointsPage({super.key, this.root = false, this.tabs});
  final bool root;
  final Widget? tabs;
  @override
  Widget build(BuildContext context) => FutureBuilder(future: Phone.rows('endpoints'), builder: (context, s) {
    final l = s.data ?? const <Rec>[], t = context.t;
    String? last;
    return Page(title: 'Traffic', root: root, tabs: tabs, children: [
      if (s.hasData && l.isEmpty) _nothing(context, 'No endpoints yet'),
      for (final e in l) ...[
        if (e['host'] != last) Padding(padding: EdgeInsets.only(top: last == null ? 0 : 6), child: Head(last = e['host'] as String, top: 10)),
        Line(
          data: true, lead: Text((e['method'] as String).substring(0, (e['method'] as String).length.clamp(0, 4)), style: mono(11, w: 600, c: t.read)), title: e['p'] as String,
          sub: [many(e['n'] as int, 'time'), if (e['type'] != null) (e['type'] as String).split(',').first, 'answers ${e['status']}'].join(', '),
          onTap: () => context.go(RequestsPage(title: e['p'] as String, host: e['host'] as String, path: e['p'] as String)),
        ),
      ],
    ]);
  });
}

class PersonalPage extends StatelessWidget {
  const PersonalPage({super.key, this.root = false, this.tabs});
  final bool root;
  final Widget? tabs;
  static const icons = {'Email address': LucideIcons.mail, 'Location': LucideIcons.mapPin, 'Advertising ID': LucideIcons.megaphone, 'Device ID': LucideIcons.fingerprint, 'Phone number': LucideIcons.phone, 'Wi-Fi name': LucideIcons.wifi, 'Phone model': LucideIcons.smartphone};
  @override
  Widget build(BuildContext context) => FutureBuilder(future: Phone.rows('personal'), builder: (context, s) {
    final by = <String, List<Rec>>{};
    for (final r in s.data ?? const <Rec>[]) { (by['${r['kind']}\n${r['value']}'] ??= []).add(r); }
    return Page(title: 'Traffic', root: root, tabs: tabs, children: [
      if (s.hasData && by.isEmpty) _nothing(context, 'No personal data seen'),
      for (final e in by.entries) ...[
        Line(icon: icons[e.key.split('\n').first] ?? LucideIcons.user, title: e.key.split('\n').last, data: true, sub: '${e.key.split('\n').first}, sent to ${many(e.value.length, 'server')}', subColor: context.t.leak, rule: false),
        for (final r in e.value) InkWell(
          onTap: () => context.go(RequestPage(r['http'] as int)),
          child: Padding(padding: const EdgeInsets.fromLTRB(52, 7, 16, 7), child: Row(children: [
            AppIcon(r['pkg'] as String, size: 16), const SizedBox(width: 8), Expanded(child: Text(r['host'] as String, overflow: TextOverflow.ellipsis, style: mono(13, c: context.t.ink))),
            Text(many(r['n'] as int, 'time'), style: sans(12.5, c: context.t.dim)),
          ])),
        ),
        Container(height: .8, color: context.t.line),
      ],
    ]);
  });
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
  const DecodePage({super.key, this.text = ''});
  final String text;
  @override
  State<DecodePage> createState() => _DecodePageState();
}

class _DecodePageState extends State<DecodePage> {
  late final c = TextEditingController(text: widget.text);
  @override
  Widget build(BuildContext context) {
    final l = decode(c.text);
    return Page(title: 'Decode', actions: [Tap(LucideIcons.clipboardPaste, 'Paste', () async { final d = await Clipboard.getData('text/plain'); if (d?.text != null) setState(() => c.text = d!.text!); })], children: [
      Padding(padding: const EdgeInsets.fromLTRB(12, 4, 12, 4), child: Field(controller: c, data: true, lines: 8, hint: 'Paste a token, Base64, hex or an address', onChanged: (_) => setState(() {}))),
      for (final (n, v) in l) ...[Head(n, link: 'Copy', onLink: () { Clipboard.setData(ClipboardData(text: v)); context.say('Copied'); }), Code(v)],
      if (c.text.trim().isNotEmpty && l.isEmpty) const Empty(LucideIcons.searchX, 'Not a form this knows', 'It may be encrypted, or just plain text.'),
    ]);
  }
}
