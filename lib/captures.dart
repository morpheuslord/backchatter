import 'dart:async';
import 'dart:convert';

import 'access.dart';
import 'figures.dart';
import 'home.dart';
import 'lab.dart';
import 'phone.dart';
import 'server_link.dart';
import 'traffic.dart';
import 'ui.dart';
import 'words.dart';

String limit(int minutes) => minutes == 0 ? 'until you stop it' : 'stops after ${span(minutes * 60)}';

/// Above the tabs while a capture runs.
class RecordingStrip extends StatelessWidget {
  const RecordingStrip(this.c, {super.key});
  final Capture c;
  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: InkWell(
      onTap: () => context.go(const RecordingPage()),
      child: Container(
        height: 44, padding: const EdgeInsets.symmetric(horizontal: 16), color: context.t.p2,
        child: Row(children: [
          Container(width: 9, height: 9, decoration: BoxDecoration(color: context.t.stop, shape: BoxShape.circle)), const SizedBox(width: 10),
          Expanded(child: Text('Recording ${c.name}', overflow: TextOverflow.ellipsis, style: sans(14, w: 500, c: context.t.ink))),
          Ticking(builder: (_, now) => Text(clock(now - c.start), style: mono(14, c: context.t.ink))),
        ]),
      ),
    ),
  );
}

class Ticking extends StatefulWidget {
  const Ticking({super.key, required this.builder});
  final Widget Function(BuildContext, int now) builder;
  @override
  State<Ticking> createState() => _TickingState();
}

class _TickingState extends State<Ticking> {
  late final Timer timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  @override
  void initState() { super.initState(); timer.isActive; }
  @override
  void dispose() { timer.cancel(); super.dispose(); }
  @override
  Widget build(BuildContext context) => widget.builder(context, DateTime.now().millisecondsSinceEpoch);
}

class CapturesPage extends StatelessWidget {
  const CapturesPage({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Phone.it, builder: (context, _) {
    final l = Phone.it.captures, t = context.t;
    Widget start(IconData i, String a, String b, NewCapturePage p) => Expanded(child: Box(
      onTap: Phone.it.running != null ? null : () => context.go(p),
      child: SizedBox(height: 92, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Icon(i, size: 19), const SizedBox(height: 8), Text(a, maxLines: 2, style: sans(14, w: 600, c: t.ink, h: 1.25)), const SizedBox(height: 2), Text(b, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(12.5, c: t.dim))])),
    ));
    return Page(
      title: 'Captures', refresh: Phone.it.refresh,
      bottom: [Phone.it.running != null ? Btn('Open recording', () => context.go(const RecordingPage()), icon: LucideIcons.circleDot, wide: true) : Btn('New capture', () => context.go(const NewCapturePage()), icon: LucideIcons.plus, wide: true)],
      children: [
        const Head('Start from', top: 6),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Column(spacing: 8, children: [
          Row(spacing: 8, children: [
            start(LucideIcons.infinity, 'Everything, until I stop', 'All apps, no steps', const NewCapturePage(name: 'Everything', minutes: 0)),
            start(LucideIcons.eyeOff, 'What apps do behind my back', 'Wait, then lock', const NewCapturePage(name: 'Behind my back', minutes: 60, steps: [Step('wait', seconds: 30), Step('lock', seconds: 300)])),
          ]),
          Row(spacing: 8, children: [
            start(LucideIcons.flaskConical, 'Test one app', 'Use it, wait, lock', const NewCapturePage(name: 'App test', minutes: 15, one: true)),
            start(LucideIcons.moon, 'Overnight', 'Locked, for 8 hours', const NewCapturePage(name: 'Overnight', minutes: 480, steps: [Step('lock', seconds: 28800)])),
          ]),
        ])),
        const Head('Recorded'),
        if (l.isEmpty) Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('Nothing recorded yet.', style: sans(14, c: t.dim))),
        for (final c in l) Line(
          icon: c.live ? LucideIcons.circleDot : LucideIcons.fileClock, title: c.name,
          sub: c.live ? 'Recording since ${hm(c.start)}' : '${when(c.start)}, ${clock(c.ended - c.start)} long, ${size(c.sum['bytes'] as num? ?? 0)}',
          end: Text('${c.sum['n'] ?? 0}', style: mono(14, c: t.ink)), onTap: () => context.go(c.live ? const RecordingPage() : CapturePage(c.id)),
        ),
        Padding(padding: const EdgeInsets.all(16), child: Text('Captures clear after 7 days, like other traffic.', style: sans(12.5, c: t.faint))),
      ],
    );
  });
}

Future<List<String>?> pickApps(BuildContext context, {bool one = false, List<String> on = const []}) => Navigator.of(context).push<List<String>>(MaterialPageRoute(builder: (_) => _PickApps(one, on)));

class _PickApps extends StatefulWidget {
  const _PickApps(this.one, this.on);
  final bool one;
  final List<String> on;
  @override
  State<_PickApps> createState() => _PickAppsState();
}

class _PickAppsState extends State<_PickApps> {
  late final on = {...widget.on};
  String find = '';
  @override
  Widget build(BuildContext context) {
    final l = Phone.it.apps.where((a) => a.real && !a.removed && (find.isEmpty ? !a.system || a.used != null || a.n > 0 || on.contains(a.pkg) : a.label.toLowerCase().contains(find) || a.pkg.contains(find))).toList()
      ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    return Page(
      title: widget.one ? 'Pick an app' : 'Pick apps', bottom: widget.one ? null : [Btn(on.isEmpty ? 'Pick at least one' : 'Use ${many(on.length, 'app')}', on.isEmpty ? null : () => Navigator.pop(context, on.toList()), wide: true)],
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(12, 4, 12, 8), child: Field(hint: 'App or package', icon: LucideIcons.search, onChanged: (v) => setState(() => find = v.trim().toLowerCase()))),
        for (final a in l) Line(
          lead: AppIcon(a.pkg), title: a.label, sub: a.pkg,
          onTap: () => widget.one ? Navigator.pop(context, [a.pkg]) : setState(() => on.contains(a.pkg) ? on.remove(a.pkg) : on.add(a.pkg)),
          end: widget.one ? null : Icon(on.contains(a.pkg) ? LucideIcons.squareCheck : LucideIcons.square, size: 20, color: on.contains(a.pkg) ? context.t.ink : context.t.faint),
        ),
        if (l.isEmpty) const Empty(LucideIcons.searchX, 'No app found', 'Try part of its name.'),
      ],
    );
  }
}

class NewCapturePage extends StatefulWidget {
  const NewCapturePage({super.key, this.name = 'Capture', this.minutes = 60, this.steps = const [], this.one = false, this.pkgs});
  final String name;
  final int minutes;
  final List<Step> steps;
  final bool one;
  final List<String>? pkgs;
  @override
  State<NewCapturePage> createState() => _NewCapturePageState();
}

class _NewCapturePageState extends State<NewCapturePage> {
  late final name = TextEditingController(text: widget.name);
  late int minutes = widget.minutes;
  late List<Step> steps = [...widget.steps];
  late List<String>? only = widget.pkgs;
  bool busy = false, packets = false;

  @override
  void initState() {
    super.initState();
    if (widget.one) WidgetsBinding.instance.addPostFrameCallback((_) async {
      final p = await pickApps(context, one: true);
      if (!mounted) return;
      if (p == null) { Navigator.pop(context); return; }
      setState(() { only = p; name.text = '${Phone.it.name(p.first)} test'; steps = [Step('open', arg: p.first, seconds: 60), const Step('wait', seconds: 30), const Step('lock', seconds: 120)]; });
    });
  }

  @override
  void dispose() { name.dispose(); super.dispose(); }

  Future<void> start() async {
    setState(() => busy = true);
    try {
      if (!await watch(context)) return;
      await Phone.ask('record', {'name': name.text.trim().isEmpty ? 'Capture' : name.text.trim(), 'pkgs': only, 'minutes': minutes, 'packets': packets, 'steps': jsonEncode([for (final s in steps) s.json])});
      await Phone.it.order('RECORD');
      await Phone.it.glance();
      Phone.it.refresh();
      if (mounted) Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const RecordingPage()));
    } finally { if (mounted) setState(() => busy = false); }
  }

  Future<void> add(String kind) async {
    var arg = '';
    if (kind == 'open') { final p = await pickApps(context, one: true); if (p == null) return; arg = p.first; }
    if (!mounted) return;
    if (kind == 'mark') { final m = await askText(context, 'Marker', 'What happens here', 'Add marker'); if (m == null) return; arg = m; }
    if (mounted) setState(() => steps.add(Step(kind, arg: arg, seconds: kind == 'lock' ? 60 : 30)));
  }

  Future<void> edit(int i) => sheet(context, steps[i].words(Phone.it.name), (c) => [
    if (steps[i].kind != 'mark') ...[
      Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 4), child: Text(steps[i].kind == 'open' ? 'About how long. You move on by tapping Next in the notification.' : 'How long', style: sans(13.5, c: c.t.dim))),
      Chips(const {10: '10 s', 30: '30 s', 60: '1 min', 300: '5 min', 1800: '30 min', 3600: '1 h', 28800: '8 h'}, steps[i].seconds, (v) { setState(() => steps[i] = Step(steps[i].kind, arg: steps[i].arg, seconds: v)); Navigator.pop(c); }),
      const SizedBox(height: 8),
    ],
    if (i > 0) Line(icon: LucideIcons.arrowUp, title: 'Move up', onTap: () { setState(() => steps.insert(i - 1, steps.removeAt(i))); Navigator.pop(c); }),
    if (i < steps.length - 1) Line(icon: LucideIcons.arrowDown, title: 'Move down', onTap: () { setState(() => steps.insert(i + 1, steps.removeAt(i))); Navigator.pop(c); }),
    Line(icon: LucideIcons.trash2, title: 'Remove', onTap: () { setState(() => steps.removeAt(i)); Navigator.pop(c); }),
  ]);

  @override
  Widget build(BuildContext context) {
    final t = context.t, p = Phone.it, total = steps.where((s) => s.kind != 'mark').fold(0, (a, s) => a + s.seconds);
    return ListenableBuilder(listenable: p, builder: (context, _) => Page(
      title: 'New capture', bottom: [Btn('Start recording', start, icon: LucideIcons.circleDot, wide: true, busy: busy)],
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 0), child: Field(controller: name, hint: 'Name')),
        const Head('Record'),
        const Line(icon: LucideIcons.arrowRightLeft, title: 'Connections', sub: 'Server, time and size, from every app', end: Icon(LucideIcons.check, size: 20)),
        Line(icon: LucideIcons.smartphone, title: 'App activity', sub: p.usage ? 'Which app is open, and when the screen is off' : 'Needs usage access', subColor: p.usage ? null : t.wait, end: p.usage ? const Icon(LucideIcons.check, size: 20) : Btn('Allow', () => allowUsage(context), kind: Kind.outline)),
        Line(icon: LucideIcons.package, title: 'Packets', sub: 'For Wireshark, up to 64 MB', end: Toggle(packets, (v) => setState(() => packets = v), name: 'Packets'), onTap: () => setState(() => packets = !packets)),
        const Head('From'),
        Chips({false: 'All apps', true: only == null ? 'Only these' : only!.length == 1 ? 'Only ${p.name(only!.first)}' : 'Only ${only!.length} apps'}, only != null, (v) async {
          if (!v) return setState(() => only = null);
          final l = await pickApps(context, on: only ?? const []);
          if (l != null && mounted) setState(() => only = l);
        }),
        Head('Steps', note: steps.isEmpty ? 'Optional' : 'About ${span(total)}'),
        for (final (i, s) in steps.indexed) Line(
          lead: StepNumber(i + 1), title: s.words(p.name), onTap: () => edit(i),
          end: Row(mainAxisSize: MainAxisSize.min, children: [if (s.kind != 'mark') Text(span(s.seconds), style: mono(13, c: t.dim)), const SizedBox(width: 8), Icon(LucideIcons.ellipsis, size: 18, color: t.dim)]),
        ),
        Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 0), child: Wrap(spacing: 8, runSpacing: 8, children: [
          for (final (k, i, n) in const [('open', LucideIcons.squareArrowOutUpRight, 'Use app'), ('wait', LucideIcons.hourglass, 'Wait'), ('lock', LucideIcons.lock, 'Lock'), ('mark', LucideIcons.flag, 'Marker')]) Btn(n, () => add(k), icon: i, kind: Kind.outline),
        ])),
        const Head('Stop by itself after'),
        Chips({15: '15 min', 60: '1 hour', 480: '8 hours', 0: 'Never', if (!const [15, 60, 480, 0].contains(minutes)) minutes: '$minutes min'}, minutes, (v) => setState(() => minutes = v)),
        if (minutes > 0 && total > minutes * 60) Note('The steps take about ${span(total)}, longer than this. Recording would stop before they’re done.', state: 'wait'),
        if (!p.battery) Note('Android may stop a long recording in the background.', state: 'wait', action: 'Allow background use', onAction: () => Phone.ask('settings', 'battery')),
        Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 0), child: Text('Recording goes on while you use other apps or lock the phone. Steer it from the notification.', style: sans(13, c: t.dim))),
      ],
    ));
  }
}

Future<String?> askText(BuildContext context, String title, String hint, String act, {String start = ''}) {
  final c = TextEditingController(text: start);
  return sheet<String>(context, title, (x) => [
    Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Field(controller: c, hint: hint, onSubmit: (v) => Navigator.pop(x, v.trim().isEmpty ? null : v.trim()))),
    Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 4), child: Row(children: [Btn(act, () { final v = c.text.trim(); Navigator.pop(x, v.isEmpty ? null : v); }, wide: true)])),
  ]);
}

class StepNumber extends StatelessWidget {
  const StepNumber(this.n, {super.key, this.on = false, this.done = false});
  final int n;
  final bool on, done;
  @override
  Widget build(BuildContext context) => Container(
    width: 24, height: 24, alignment: Alignment.center,
    decoration: BoxDecoration(shape: BoxShape.circle, color: on ? context.t.ink : null, border: Border.all(color: on ? context.t.ink : context.t.p3)),
    child: done ? Icon(LucideIcons.check, size: 14, color: context.t.ok) : Text('$n', style: mono(12.5, w: 600, c: on ? context.t.bg : context.t.ink)),
  );
}

class RecordingPage extends StatefulWidget {
  const RecordingPage({super.key});
  @override
  State<RecordingPage> createState() => _RecordingPageState();
}

class _RecordingPageState extends State<RecordingPage> {
  Capture? c;
  Timer? timer;
  int? id;
  bool left = false, stopping = false;

  @override
  void initState() { super.initState(); id = Phone.it.running?.id; load(); timer = Timer.periodic(const Duration(seconds: 1), (_) => load()); }
  @override
  void dispose() { timer?.cancel(); super.dispose(); }

  Future<void> load() async {
    if (id == null || left) return;
    final r = await Phone.row('capture', id);
    if (!mounted || left || r == null) return;
    final n = Capture(r);
    if (!n.live) {
      left = true;
      Phone.it.refresh();
      if (mounted) Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => CapturePage(n.id)));
      return;
    }
    setState(() => c = n);
  }

  Future<void> next(Capture c) async {
    await Phone.it.order('NEXT');
    final s = c.step + 1 < c.steps.length ? c.steps[c.step + 1] : null;
    if (s?.kind == 'open') await Phone.ask('launch', s!.arg);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t, c = this.c;
    if (c == null) return Page(title: 'Recording', children: [if (id == null) const Empty(LucideIcons.circleOff, 'Nothing is being recorded', 'Start a capture from Home.')]);
    final now = DateTime.now().millisecondsSinceEpoch, s = c.step < c.steps.length ? c.steps[c.step] : null;
    return Page(
      title: 'Recording',
      bottom: [
        Btn('Mark', () async { final m = await askText(context, 'Marker', 'What just happened', 'Add marker', start: 'Mark ${c.marks.length + 1}'); if (m != null) Phone.it.order('MARK', m); }, icon: LucideIcons.flag, kind: Kind.outline),
        if (s?.kind == 'open' && c.step == 0) Btn('Open ${Phone.it.name(s!.arg)}', () => Phone.ask('launch', s.arg), wide: true)
        else if (s != null) Btn(c.step + 1 < c.steps.length ? 'Next step' : 'Finish steps', () => next(c), icon: LucideIcons.skipForward, wide: true)
        else const Spacer(),
        Btn('Stop', () { setState(() => stopping = true); Phone.it.order('FINISH'); }, icon: LucideIcons.square, kind: Kind.stop, busy: stopping),
      ],
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
            Text(clock(now - c.start), style: mono(38, w: 600, c: t.ink)), const SizedBox(width: 12), Expanded(child: Text('${c.name}, ${limit(c.minutes)}', style: sans(13.5, c: t.dim))),
          ]),
        ),
        Lanes(c, now: now), const LaneKey(),
        if (c.flows.isEmpty) Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 0), child: Text('No connections yet. Use the phone as usual, recording goes on in the background.', style: sans(13.5, c: t.dim))),
        if (c.steps.isNotEmpty) ...[
          const Head('Steps'),
          for (final (i, s) in c.steps.indexed) Container(
            color: i == c.step ? t.p1 : null,
            child: Line(lead: StepNumber(i + 1, on: i == c.step, done: i < c.step), title: s.words(Phone.it.name), end: s.kind == 'mark' ? null : Text(i == c.step ? '${clock(now - c.stepAt)} of ${clock(s.seconds * 1000)}' : span(s.seconds), style: mono(13, c: i == c.step ? t.ink : t.dim))),
          ),
        ],
        const Head('So far'),
        Totals([('Connections', '${c.sum['n']}'), ('Apps', '${c.sum['apps']}'), ('Size', size(c.sum['bytes'] as num? ?? 0))]),
      ],
    );
  }
}

/// Things worth knowing that follow from the recording alone. Each one can be shown in the connections it came from.
List<(String state, String title, String text, String pkg)> findings(Capture c, int now) {
  final out = <(String, String, String, String)>[];
  final off = <(int, int)>[];
  final open = <String, List<(int, int)>>{};
  int? dark;
  final since = <String, int>{};
  for (final u in c.usage) {
    final at = u['at'] as int, p = u['pkg'] as String? ?? '';
    switch (u['what']) {
      case 'off': dark ??= at;
      case 'on': if (dark != null) { off.add((dark, at)); dark = null; }
      case 'open': since[p] = at;
      case 'close': (open[p] ??= []).add((since.remove(p) ?? c.start, at));
    }
  }
  if (dark != null) off.add((dark, c.end(now)));
  since.forEach((p, a) => (open[p] ??= []).add((a, c.end(now))));
  final by = <String, List<Conn>>{};
  for (final f in c.flows) { (by[f.pkg] ??= []).add(f); }
  by.forEach((p, l) {
    final who = Phone.it.name(p), leaks = l.where((f) => f.track != null).toList(), names = {for (final f in leaks) f.track!};
    final plain = l.where((f) => f.plain && !f.failed).toList();
    if (plain.isNotEmpty) out.add(('wait', '$who sends without encryption', '${many(plain.length, 'connection')} to ${plain.first.server}${{for (final f in plain) f.server}.length > 1 ? ' and others' : ''}. Anyone on the network can read them.', p));
    final back = l.where((f) => !(open[p] ?? const []).any((o) => f.at >= o.$1 - 3000 && f.at <= o.$2 + 3000)).toList();
    final night = l.where((f) => off.any((o) => f.at > o.$1 + 5000 && f.at < o.$2)).toList();
    if (c.usage.isNotEmpty && leaks.isNotEmpty && !open.containsKey(p)) out.add(('leak', '$who talks to trackers although you didn’t open it', '${many(leaks.length, 'connection')} to ${names.take(3).join(', ')}.', p));
    else if (leaks.isNotEmpty) out.add(('leak', '$who talks to ${names.length == 1 ? names.first : many(names.length, 'tracker')}', '${many(leaks.length, 'connection')}${names.length > 1 ? ' to ${names.take(4).join(', ')}' : ''}.', p));
    if (night.length >= 3 && p != 'android' && p.isNotEmpty) out.add(('info', '$who stays active with the screen off', '${many(night.length, 'connection')} to ${many({for (final f in night) f.server}.length, 'server')} while the screen was off.', p));
    else if (c.usage.isNotEmpty && back.length >= 5 && open.containsKey(p)) out.add(('info', '$who also connects when it’s closed', '${back.length} of its ${l.length} connections came while it wasn’t on the screen.', p));
  });
  int rank(String s) => const ['stop', 'wait', 'leak', 'info'].indexOf(s);
  return out..sort((a, b) => rank(a.$1) - rank(b.$1));
}

class CapturePage extends StatefulWidget {
  const CapturePage(this.id, {super.key});
  final int id;
  @override
  State<CapturePage> createState() => _CapturePageState();
}

class _CapturePageState extends State<CapturePage> {
  Capture? c;
  int tab = 0, packets = 0;
  void send(Capture c) => attempt(context, () async {
    if (packets > 24 && !await sendsPackets(context, 'Send it with its packets?', 'Send', 'Cancel')) return;
    final n = (await Phone.ask<Map>('link.capture', {'id': c.id}))?['queued'] as int? ?? 0;
    if (mounted) context.say('${many(n, 'record')} waiting for your server');
  });

  void keep(Capture c) => attempt(context, () async {
    final n = await Phone.ask<String>('packetsSave', {'id': c.id, 'name': c.name});
    if (mounted) context.say('Saved to Downloads as $n');
  });

  @override
  void initState() { super.initState(); Phone.ask<int>('packets', widget.id).then((n) { if (mounted) setState(() => packets = n ?? 0); }); Phone.row('capture', widget.id).then((r) { if (mounted && r != null) setState(() => c = Capture(r)); }); }

  @override
  Widget build(BuildContext context) {
    final t = context.t, c = this.c;
    if (c == null) return const Page(title: 'Capture', children: []);
    final apps = <String, List<Conn>>{}, hosts = <String, List<Conn>>{};
    for (final f in c.flows) { (apps[f.pkg] ??= []).add(f); (hosts[f.server] ??= []).add(f); }
    int sum(List<Conn> l) => l.fold(0, (a, f) => a + f.up + f.down);
    final found = findings(c, c.ended);
    FlowsPage only(String title, {String? pkg, String? host}) => FlowsPage(title: title, pkg: pkg, host: host, from: c.start, to: c.ended);
    return Page(
      title: c.name,
      actions: [Tap(LucideIcons.cloudUpload, 'Send to your server', () => send(c)), Tap(LucideIcons.trash2, 'Delete this capture', () async {
        if (!await sure(context, 'Delete ${c.name}?', 'Its marks, steps and app activity go. The connections stay in Traffic until they’re 7 days old.', 'Delete')) return;
        await Phone.ask('forget', c.id); await Phone.it.refresh(); if (context.mounted) Navigator.pop(context);
      })],
      tabs: Tabs([('Findings', found.length), ('Apps', apps.length), ('Servers', hosts.length)], tab, (i) => setState(() => tab = i)),
      bottom: [Btn('Open traffic', c.flows.isEmpty ? null : () => context.go(FlowsPage(title: c.name, pkg: c.pkgs?.length == 1 ? c.pkgs!.first : null, from: c.start, to: c.ended)), icon: LucideIcons.arrowRightLeft, wide: true)],
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 10), child: Text('${when(c.start)}, ${clock(c.ended - c.start)} long, ${many(c.flows.length, 'connection')}, ${size(sum(c.flows))}', style: sans(13.5, c: t.dim))),
        Lanes(c, now: c.ended, onPick: (p, _) => context.go(only(Phone.it.name(p), pkg: p))), const LaneKey(),
        for (final g in c.gaps) Note('Not recorded from ${hms(g['at'] as int)} to ${hms(g['until'] as int)}. ${g['why']}.', state: 'wait', icon: LucideIcons.circleSlash),
        if (c.how != null && c.how != 'stopped' && c.how != 'time') Note('The recording ended early: ${c.how}.', state: 'stop'),
        if (packets > 24) Line(icon: LucideIcons.package, title: 'Packets', sub: '${size(packets)}, opens in Wireshark', end: Btn('Save', () => keep(c), kind: Kind.outline)),
        if (c.usage.isEmpty && !Phone.it.usage) Note('Without usage access, this can’t tell which app was open.', action: 'Allow for next time', onAction: () => allowUsage(context)),
        const SizedBox(height: 8),
        ...switch (tab) {
          0 => [
            if (found.isEmpty) Empty(LucideIcons.searchCheck, c.flows.isEmpty ? 'No connections were made' : 'Nothing stands out', c.flows.isEmpty ? 'The apps in this capture stayed silent.' : 'No trackers, no unencrypted traffic, no unusual background activity.'),
            for (final (s, title, text, pkg) in found) Line(
              lines: 2, icon: null, lead: Icon(switch (s) { 'wait' => LucideIcons.lockOpen, 'leak' => LucideIcons.eye, 'stop' => LucideIcons.circleAlert, _ => LucideIcons.moon }, size: 20, color: t.state(s)),
              title: title, sub: text, onTap: () => context.go(only(Phone.it.name(pkg), pkg: pkg)),
            ),
          ],
          1 => [for (final e in apps.entries.toList()..sort((a, b) => b.value.length - a.value.length)) Line(lead: AppIcon(e.key), title: Phone.it.name(e.key), sub: '${many(e.value.length, 'connection')}, ${size(sum(e.value))}', onTap: () => context.go(only(Phone.it.name(e.key), pkg: e.key)))],
          _ => [for (final e in hosts.entries.toList()..sort((a, b) => b.value.length - a.value.length)) Line(icon: tracker(e.key) == null ? LucideIcons.server : LucideIcons.eye, data: true, title: e.key, sub: '${tracker(e.key) == null ? '' : '${tracker(e.key)}, tracker. '}${many(e.value.length, 'connection')}, ${size(sum(e.value))}', subColor: tracker(e.key) == null ? null : t.leak, onTap: () => context.go(only(e.key, host: e.key)))],
        },
      ],
    );
  }
}
