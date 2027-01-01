import 'access.dart';
import 'captures.dart';
import 'certs.dart';
import 'figures.dart';
import 'intercept.dart';
import 'phone.dart';
import 'tool_screens.dart';
import 'tools.dart';
import 'traffic.dart';
import 'ui.dart';
import 'words.dart';

class AppsHeader extends StatelessWidget {
  const AppsHeader({super.key});
  @override
  Widget build(BuildContext context) {
    final s = sans(12.5, c: context.t.dim);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 5, 14, 8), decoration: BoxDecoration(border: Border(bottom: BorderSide(color: context.t.line, width: .8))),
      child: Row(children: [Expanded(child: Text('App', style: s)), SizedBox(width: 74, child: Text('24 hours', maxLines: 1, style: s)), SizedBox(width: 68, child: Text('Contacts', textAlign: TextAlign.right, maxLines: 1, style: s))]),
    );
  }
}

/// Whether an app's contents can be read, as one small mark.
class Trust extends StatelessWidget {
  const Trust(this.pkg, {super.key});
  final String pkg;
  @override
  Widget build(BuildContext context) {
    final k = Phone.it.can[pkg];
    return Semantics(
      label: switch (k) { 'yes' => 'Can be read', 'never' => 'Never read', 'no' => 'Stays encrypted', _ => null },
      child: k == null ? const SizedBox(width: 16) : Icon(k == 'yes' ? LucideIcons.lockOpen : k == 'never' ? LucideIcons.shield : LucideIcons.lock, size: 16, color: k == 'yes' ? context.t.read : context.t.dim),
    );
  }
}

class AppLine extends StatelessWidget {
  const AppLine(this.a, {super.key});
  final App a;
  @override
  Widget build(BuildContext context) {
    final t = context.t, off = Phone.it.rules[a.pkg]?['mode'];
    final (text, state) = switch (off) { 'all' => ('Internet off', null), 'back' => ('Background internet off', null), _ => a.sub(usage: Phone.it.usage) };
    return InkWell(
      key: ValueKey(a.pkg), onTap: () => context.go(AppPage(a.pkg)),
      child: Container(
        constraints: const BoxConstraints(minHeight: 52), padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.line, width: .8))),
        child: Row(children: [
          AppIcon(a.pkg, size: 22), const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(a.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(14, w: 500, c: t.ink)),
            Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(12.5, c: state == null ? t.dim : t.state(state), h: 1.28)),
          ])),
          const SizedBox(width: 10), HoursFigure(a.hours), const SizedBox(width: 4),
          SizedBox(width: 38, child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight, child: Text('${a.n}', style: mono(14, c: a.n == 0 ? t.faint : t.ink)))), const SizedBox(width: 10),
          Trust(a.pkg),
        ]),
      ),
    );
  }
}

class AppsPage extends StatefulWidget {
  const AppsPage({super.key});
  @override
  State<AppsPage> createState() => _AppsPageState();
}

class _AppsPageState extends State<AppsPage> {
  String find = '', show = 'mine';

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Phone.it, builder: (context, _) {
    final q = find.toLowerCase(), p = Phone.it;
    final list = p.apps.where((a) {
      if (q.isNotEmpty) return a.label.toLowerCase().contains(q) || a.pkg.contains(q) || a.hosts.any((h) => h.contains(q)) || a.trackers.any((h) => h.toLowerCase().contains(q));
      if (a.pkg == self) return false;
      return switch (show) {
        'find' => !a.removed && a.finds.any((f) => f.$1 != 'wait'), 'read' => !a.removed && p.can[a.pkg] == 'yes', 'side' => a.real && !a.system && !a.removed && !a.fromStore, 'off' => p.rules.containsKey(a.pkg),
        'system' => a.system && !a.removed, 'gone' => a.removed, _ => !a.removed && (!a.system || a.n > 0),
      };
    }).toList();
    return Page(title: 'Apps', root: true, refresh: p.refresh, children: [
      Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 4), child: Field(hint: 'App, package, server or tracker', icon: LucideIcons.search, onChanged: (v) => setState(() => find = v.trim()))),
      if (q.isEmpty) Chips(const {'mine': 'All', 'find': 'With findings', 'read': 'Readable', 'side': 'Not from a store', 'off': 'Blocked', 'system': 'Part of Android', 'gone': 'Uninstalled'}, show, (v) => setState(() => show = v), pad: 12),
      if (list.isNotEmpty) const AppsHeader(),
      for (final a in list) AppLine(a),
      if (list.isEmpty) q.isEmpty && show == 'off'
          ? Empty(LucideIcons.ban, 'Nothing is blocked', 'Apps you take offline are listed here.', action: 'Make a rule', onAction: () => context.go(const BlockingPage()))
          : Empty(LucideIcons.searchX, 'No app here', q.isEmpty ? 'No app fits this filter right now.' : 'Nothing matches “$find”. Try a package name or a server.'),
      if (q.isEmpty) const Note('Each app keeps one record from the day Backchatter first saw it. Uninstalling the app doesn’t remove it.'),
    ]);
  });
}

/// The permanent record of one app.
class AppPage extends StatefulWidget {
  const AppPage(this.pkg, {super.key});
  final String pkg;
  @override
  State<AppPage> createState() => _AppPageState();
}

class _AppPageState extends State<AppPage> {
  int tab = 0;
  Rec? r, can;
  List<Conn> flows = const [];
  List<Rec> ends = const [];

  @override
  void initState() { super.initState(); load(); Phone.row('readable', widget.pkg).then((v) { if (mounted) setState(() => can = v); }); }
  Future<void> load() async {
    final x = await Phone.row('app', widget.pkg);
    final f = [for (final r in await Phone.rows('flows', {'pkg': widget.pkg, 'limit': 12})) Conn(r)];
    final h = Phone.it.requests == 0 ? const <Rec>[] : await Phone.rows('http', {'pkg': widget.pkg, 'limit': 500});
    if (mounted) setState(() { r = x; flows = f; ends = h; });
  }

  void traffic() => context.go(FlowsPage(title: Phone.it.name(widget.pkg), pkg: widget.pkg));
  void decrypt() { Phone.it.set('target', widget.pkg); context.go(const DecryptPage()); }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Phone.it, builder: (context, _) {
    final a = Phone.it.byPkg[widget.pkg] ?? App({'pkg': widget.pkg});
    final servers = [for (final s in r?['servers'] as List? ?? const []) Rec.from(s as Map)], here = a.real && !a.removed;
    return Page(
      title: a.label, lead: AppIcon(a.pkg, size: 20), refresh: () async { await Phone.it.refresh(); await load(); },
      actions: [if (here) Tap(LucideIcons.ellipsisVertical, 'More', () => more(a))],
      tabs: Tabs([('Summary', null), ('Traffic', a.n == 0 ? null : a.n), ('Servers', servers.isEmpty ? null : servers.length), ('Package', null), ('History', null)], tab, (i) => setState(() => tab = i)),
      bottom: [
        Btn('Traffic', traffic, kind: here ? Kind.outline : Kind.solid, wide: true),
        if (here && can?['can'] != 'never') Btn(can?['can'] == 'yes' ? 'Decrypt' : 'Try to decrypt', decrypt, icon: LucideIcons.lockOpen, wide: true),
      ],
      children: switch (tab) { 0 => summary(a, here), 1 => wire(a), 2 => [
        if (servers.isNotEmpty) const Note('Every server it has contacted since Backchatter first saw it.'),
        for (final s in servers) ServerLine(s),
        if (servers.isEmpty) const Empty(LucideIcons.server, 'No servers yet', 'Servers are listed once the app contacts them while watching is on.'),
      ], 3 => package(a, here), _ => history(a) },
    );
  });

  void more(App a) => sheet(context, a.label, (c) {
    void go(VoidCallback f) { Navigator.pop(c); f(); }
    return [
      Line(icon: LucideIcons.fileBadge, title: 'Certificates', sub: 'In its files, of its servers, and what it accepts', onTap: () => go(() => context.go(CertsPage(a.pkg)))),
      Line(icon: LucideIcons.packageOpen, title: 'Look inside', sub: 'Trackers, permissions, signer and open doors', onTap: () => go(() => context.go(InspectPage(pkg: a.pkg)))),
      Line(icon: LucideIcons.circleDot, title: 'Record a test of it', sub: 'Use it, wait, lock', onTap: () => go(() => context.go(NewCapturePage(name: '${a.label} test', minutes: 15, pkgs: [a.pkg], steps: [Step('open', arg: a.pkg, seconds: 60), const Step('wait', seconds: 30), const Step('lock', seconds: 120)])))),
      Line(icon: LucideIcons.squareArrowOutUpRight, title: 'Open the app', onTap: () => go(() => Phone.ask('launch', a.pkg))),
      Line(icon: LucideIcons.settings2, title: 'Android’s settings for it', rule: false, onTap: () => go(() => Phone.ask('settings', 'app:${a.pkg}'))),
    ];
  });

  List<Widget> summary(App a, bool here) {
    final t = context.t, before = r?['before'] as int?, days = r?['days'] as int? ?? 0, rule = Phone.it.rules[a.pkg], mode = rule?['mode'] as String?, fixed = can?['fixed'] as String?;
    return [
      if (a.real) Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(a.pkg, style: mono(13.5, c: t.dim)),
          Text('Version ${a.r['version']}, recorded since ${day(a.r['seen'] as int)}${a.removed ? '. Uninstalled ${when(a.r['removed'] as int)}' : ''}', style: sans(13.5, c: t.dim)),
        ]),
      ),
      if (a.finds.isNotEmpty) ...[
        const Head('Findings', top: 12),
        for (final (i, (state, word, text, to)) in a.finds.indexed) InkWell(
          onTap: () => setState(() => tab = to),
          child: Container(
            constraints: const BoxConstraints(minHeight: 48), padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10), decoration: i == 0 ? null : BoxDecoration(border: Border(top: BorderSide(color: t.line, width: .8))),
            child: Row(children: [
              Icon(switch (state) { 'stop' => LucideIcons.octagonAlert, 'leak' => LucideIcons.megaphone, _ => LucideIcons.circleQuestionMark }, size: 16, color: t.state(state)), const SizedBox(width: 12),
              Expanded(child: Text.rich(TextSpan(children: [TextSpan(text: '$word ', style: sans(14, w: 500, c: t.state(state))), TextSpan(text: text)]), style: sans(14, c: t.ink))),
              const SizedBox(width: 8), Icon(LucideIcons.chevronRight, size: 18, color: t.faint),
            ]),
          ),
        ),
      ] else if (a.real && a.n > 0) const Note('No findings.'),
      const Head('Last 24 hours'), DayFigure(a.hours),
      Facts([
        ('Contacts', '${a.n} today${before == null || days < 1 ? '' : ', about ${(before / days).round()} on other days'}'),
        ('Sent', size(a.up)), ('Received', size(a.down)),
        if (here && Phone.it.usage) ('You opened it', a.used == null ? 'Not in 30 days' : day(a.used!)),
      ]),
      if (here) ...[
        const Head('Decryption'),
        Line(
          lead: Trust(a.pkg), title: switch (can?['can']) { 'yes' => 'Readable', 'never' => 'Never read', null => 'Checking', _ => 'Refuses' }, sub: can?['why'] as String?, lines: 2, rule: false,
          onTap: can == null ? null : decrypt,
        ),
        const Head('Controls'),
        Line(
          icon: LucideIcons.wifiOff, title: 'Background internet', sub: fixed != null ? '$fixed, so it can’t be blocked' : mode == 'back' || mode == 'all' ? 'Off' : 'On', lines: 2,
          end: Toggle(mode != 'back' && mode != 'all', fixed != null || can == null ? null : (on) => setRule(context, a.pkg, on ? null : 'back'), name: 'Background internet'),
        ),
        if (fixed == null) Line(icon: LucideIcons.ban, title: 'Network access', sub: modes[mode], onTap: () => pickRule(context, a.pkg)),
        if (rule != null && (rule['until'] as int) > 0) RuleTrial(rule),
        if (mode == 'back' && !Phone.it.usage) Note('Needs usage access to know when this app is open.', state: 'wait', action: 'Allow', onAction: () => allowUsage(context)),
        Line(icon: LucideIcons.box, title: 'Move to quarantine', onTap: () => context.go(const QuarantinePage())),
        Line(icon: LucideIcons.settings2, title: 'Permissions and battery', sub: 'Opens Android’s settings', rule: false, end: const Icon(LucideIcons.externalLink, size: 16), onTap: () => Phone.ask('settings', 'app:${a.pkg}')),
      ],
    ];
  }

  List<Widget> wire(App a) {
    final by = <String, List<Rec>>{};
    for (final h in ends) { if ((h['method'] as String? ?? '').isNotEmpty) (by['${h['method']} ${h['host']} ${(h['path'] as String).split('?').first}'] ??= []).add(h); }
    return [
      if (by.isEmpty) Note('${can?['can'] == 'yes' ? 'Its contents can be read once you decrypt it.' : '${can?['why'] ?? 'Its contents stay encrypted'}.'} You can see who it contacts, when and how much.')
      else ...[
        Head('Endpoints', top: 12, link: 'All ${by.length}', onLink: () => context.go(RequestsPage(title: a.label, pkg: a.pkg))),
        for (final e in by.values.take(4)) EndpointLine({'method': e.first['method'], 'p': (e.first['path'] as String).split('?').first, 'host': e.first['host'], 'n': e.length, 'status': {for (final x in e) '${x['status']}'}.join(',')}, server: true),
      ],
      Head('Latest traffic', top: by.isEmpty ? 4 : 20, link: flows.isEmpty ? null : 'All', onLink: traffic),
      for (final f in flows) FlowLine(f, app: false),
      if (flows.isEmpty) const Note('No connection in the last 7 days.'),
    ];
  }

  List<Widget> package(App a, bool here) {
    final t = context.t, perms = [for (final s in r?['permissions'] as List? ?? const []) Rec.from(s as Map)]..sort((x, y) => (y['granted'] == true ? 1 : 0) - (x['granted'] == true ? 1 : 0));
    if (!a.real) return const [Empty(LucideIcons.smartphone, 'Not one app', 'Several parts of Android share these connections, so there is no package to show.')];
    return [
      const Head('Identity', top: 12),
      Facts([
        ('Package', a.pkg), ('Version', '${a.r['version']} (${a.r['code']})'), ('Installed by', a.system && a.installer == null ? 'Came with the phone' : a.installer == null ? 'Unknown' : Phone.it.name(a.installer!)),
        ('Signing key', a.r['signer'] as String?), ('Built for', 'Android ${_android(a.r['sdk'] as int? ?? 0)}, API ${a.r['sdk']}'),
        if (can != null) ('Your certificate', can!['can'] == 'yes' ? 'Accepted' : 'Not accepted'),
      ], color: {if (a.installer == null && !a.system) 'Installed by': t.stop, if (a.changed == 'signer') 'Signing key': t.stop}),
      const Head('Permissions'),
      if (perms.isEmpty) const Note('It asks for none that Android makes you confirm.'),
      for (final p in perms) Container(
        constraints: const BoxConstraints(minHeight: 38), padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8), decoration: BoxDecoration(border: Border(top: BorderSide(color: t.line, width: .8))),
        child: Row(children: [
          Icon(_perm(p['name'] as String), size: 16, color: p['granted'] == true ? t.ink : t.faint), const SizedBox(width: 12), Expanded(child: Text(cap(p['label'] as String), style: sans(13.5, c: p['granted'] == true ? t.ink : t.dim))), const SizedBox(width: 8),
          Text(p['granted'] == true ? 'Allowed' : 'Not allowed', style: sans(13.5, c: p['granted'] == true ? t.ink : t.dim)),
        ]),
      ),
      if (here) ...[
        const Head('Inside'),
        Line(icon: LucideIcons.packageOpen, title: 'Look inside the package', sub: 'Libraries, trackers, and what it opens to other apps', onTap: () => context.go(InspectPage(pkg: a.pkg))),
        Line(icon: LucideIcons.fileBadge, title: 'Certificates', sub: 'In its files, of its servers, and what it accepts', rule: false, onTap: () => context.go(CertsPage(a.pkg))),
      ],
    ];
  }

  List<Widget> history(App a) => [
    for (final s in r?['changes'] as List? ?? const []) if (Rec.from(s as Map) case final c) Line(
      icon: switch (c['kind']) { 'signer' => LucideIcons.keyRound, 'removed' => LucideIcons.trash2, 'installed' => LucideIcons.download, 'installer' => LucideIcons.store, _ => LucideIcons.download }, lines: 2,
      title: switch (c['kind']) { 'signer' => 'Signing key changed', 'removed' => 'Uninstalled', 'installed' => 'Installed', 'installer' => 'Now installed by ${c['now'] == null ? 'an unknown app' : Phone.it.name('${c['now']}')}', _ => 'Updated to ${c['now']}' },
      sub: '${when(c['at'] as int)}${c['kind'] == 'version' ? ', from ${c['was']}' : ''}', subColor: c['kind'] == 'signer' ? context.t.stop : null,
    ),
    if (a.real) Line(icon: LucideIcons.flag, title: 'Record started', sub: when(a.r['seen'] as int), rule: false),
    const Note('The record keeps servers and changes until you delete it, also after you uninstall the app. Traffic is deleted after 7 days.'),
  ];
}

String _android(int sdk) => switch (sdk) { 36 || 37 => '${sdk - 20}', 33 || 34 || 35 => '${sdk - 20}', 31 || 32 => '12', 30 => '11', 29 => '10', 28 => '9', 26 || 27 => '8', 24 || 25 => '7', 23 => '6', _ => 'of an unknown version' };

String cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

IconData _perm(String n) {
  for (final (k, v) in const [
    ('CAMERA', LucideIcons.camera), ('RECORD_AUDIO', LucideIcons.mic), ('LOCATION', LucideIcons.mapPin), ('CONTACTS', LucideIcons.contact), ('CALENDAR', LucideIcons.calendar),
    ('SMS', LucideIcons.messageSquare), ('CALL', LucideIcons.phone), ('PHONE', LucideIcons.phone), ('BLUETOOTH', LucideIcons.bluetooth), ('NEARBY', LucideIcons.wifi),
    ('MEDIA', LucideIcons.image), ('STORAGE', LucideIcons.folder), ('NOTIFICATIONS', LucideIcons.bell), ('SENSORS', LucideIcons.heartPulse), ('ACTIVITY', LucideIcons.footprints), ('ACCOUNTS', LucideIcons.user),
  ]) { if (n.contains(k)) return v; }
  return LucideIcons.shield;
}

class ServerLine extends StatelessWidget {
  const ServerLine(this.s, {super.key});
  final Rec s;
  @override
  Widget build(BuildContext context) {
    final host = s['host'] as String, k = tracker(host);
    return Line(
      data: true, title: host, sub: '${k == null ? '' : '$k, tracker. '}${many(s['n'] as int, 'time')}${s['first'] == null ? '' : ', since ${day(s['first'] as int)}'}', subColor: k == null ? null : context.t.leak,
      end: Row(mainAxisSize: MainAxisSize.min, children: [Text(ago(s['last'] as int), style: sans(13, c: context.t.dim)), const SizedBox(width: 8), Icon(LucideIcons.chevronRight, size: 18, color: context.t.faint)]), onTap: () => context.go(ServerPage(host)),
    );
  }
}
