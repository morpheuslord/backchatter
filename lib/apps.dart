import 'certs.dart';
import 'figures.dart';
import 'intercept.dart';
import 'phone.dart';
import 'tool_screens.dart';
import 'traffic.dart';
import 'ui.dart';
import 'words.dart';

class AppsHeader extends StatelessWidget {
  const AppsHeader({super.key});
  @override
  Widget build(BuildContext context) {
    final s = sans(12.5, c: context.t.dim);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6), decoration: BoxDecoration(border: Border(bottom: BorderSide(color: context.t.line))),
      child: Row(children: [Expanded(child: Text('App', style: s)), SizedBox(width: 66, child: Text('24 hours', style: s)), SizedBox(width: 62, child: Text('Contacts', textAlign: TextAlign.right, style: s))]),
    );
  }
}

class AppLine extends StatelessWidget {
  const AppLine(this.a, {super.key});
  final App a;
  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final (text, state) = a.sub(usage: Phone.it.usage);
    return Line(
      key: ValueKey(a.pkg), lead: AppIcon(a.pkg), title: a.label, sub: text, subColor: state == null ? null : t.state(state),
      subIcon: state == 'stop' ? LucideIcons.circleAlert : state == 'leak' ? LucideIcons.eye : null,
      onTap: () => context.go(AppPage(a.pkg)),
      end: Row(mainAxisSize: MainAxisSize.min, children: [HoursFigure(a.hours), SizedBox(width: 52, child: Text('${a.n}', textAlign: TextAlign.right, style: mono(14, c: a.n == 0 ? t.faint : t.ink)))]),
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
    final q = find.toLowerCase();
    final list = Phone.it.apps.where((a) {
      if (q.isNotEmpty) return a.label.toLowerCase().contains(q) || a.pkg.contains(q) || a.hosts.any((h) => h.contains(q)) || a.trackers.any((h) => h.toLowerCase().contains(q));
      return switch (show) {
        'leak' => a.trackers.isNotEmpty, 'side' => a.real && !a.system && !a.removed && !a.fromStore, 'changed' => a.changed != null,
        'system' => a.system && !a.removed, 'gone' => a.removed, _ => !a.removed && (!a.system || a.n > 0),
      };
    }).toList();
    return Page(title: 'Apps', root: true, refresh: Phone.it.refresh, children: [
      Padding(padding: const EdgeInsets.fromLTRB(12, 4, 12, 4), child: Field(hint: 'App, package, server or tracker', icon: LucideIcons.search, onChanged: (v) => setState(() => find = v.trim()))),
      if (q.isEmpty) Chips(const {'mine': 'Your apps', 'leak': 'With trackers', 'side': 'Not from a store', 'changed': 'Signer or store changed', 'system': 'Part of Android', 'gone': 'Uninstalled'}, show, (v) => setState(() => show = v), pad: 12),
      const SizedBox(height: 10), const AppsHeader(),
      for (final a in list) AppLine(a),
      if (list.isEmpty) Empty(LucideIcons.searchX, 'No app here', q.isEmpty ? 'No app fits this filter right now.' : 'Nothing matches “$find”.'),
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
  Rec? r;

  @override
  void initState() { super.initState(); load(); }
  Future<void> load() async { final x = await Phone.row('app', widget.pkg); if (mounted) setState(() => r = x); }

  @override
  Widget build(BuildContext context) {
    final t = context.t, a = Phone.it.byPkg[widget.pkg] ?? App({'pkg': widget.pkg});
    final servers = [for (final s in r?['servers'] as List? ?? const []) Rec.from(s as Map)];
    final changes = [for (final s in r?['changes'] as List? ?? const []) Rec.from(s as Map)];
    final perms = [for (final s in r?['permissions'] as List? ?? const []) Rec.from(s as Map)]..sort((x, y) => (y['granted'] == true ? 1 : 0) - (x['granted'] == true ? 1 : 0));
    final (text, state) = a.sub(usage: Phone.it.usage);
    return Page(
      title: a.label, refresh: () async { await Phone.it.refresh(); await load(); },
      tabs: Tabs([('Overview', null), ('Servers', servers.length), ('Permissions', perms.where((p) => p['granted'] == true).length), ('History', null)], tab, (i) => setState(() => tab = i)),
      bottom: a.real && !a.removed ? [
        Btn('Android settings', () => Phone.ask('settings', 'app:${a.pkg}'), kind: Kind.outline, wide: true),
        Btn('Connections', () => context.go(FlowsPage(title: a.label, pkg: a.pkg)), icon: LucideIcons.arrowRightLeft, wide: true),
      ] : [Btn('Connections', () => context.go(FlowsPage(title: a.label, pkg: a.pkg)), icon: LucideIcons.arrowRightLeft, wide: true)],
      children: switch (tab) {
        0 => [
          Line(lead: AppIcon(a.pkg), title: text, sub: a.real ? '${a.system ? 'Part of Android' : a.fromStore ? 'From a store' : 'Not from a store'}, version ${a.r['version']}' : null, subColor: null, rule: false),
          if (state == 'stop') const Note('A different signing key means this app isn’t from the same maker as before, unless they announced a new key.', state: 'stop'),
          Totals([('Contacts today', '${a.n}'), ('Sent', size(a.up)), ('Received', size(a.down))]),
          Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 0), child: LayoutBuilder(builder: (_, b) => HoursFigure(a.hours, width: b.maxWidth, height: 56))),
          Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 0), child: Row(children: [Text('24 h ago', style: sans(12, c: t.dim)), const Spacer(), Text('Now', style: sans(12, c: t.dim))])),
          if (a.real && !a.removed) AppNetwork(a.pkg),
          if (a.real && !a.removed) Line(icon: LucideIcons.packageOpen, title: 'Look inside', sub: 'Trackers, permissions, signer and open doors', onTap: () => context.go(InspectPage(pkg: a.pkg))),
          if (a.real && !a.removed) Line(icon: LucideIcons.fileBadge, title: 'Certificates', sub: 'Of its servers, in its files, and what it accepts', onTap: () => context.go(CertsPage(a.pkg))),
          if (servers.isNotEmpty) ...[
            Head('Servers', link: 'All ${servers.length}', onLink: () => setState(() => tab = 1)),
            for (final s in servers.take(4)) ServerLine(s),
          ],
          if (a.real) ...[
            const Head('Record'),
            Facts([
              ('Package', a.pkg), ('Version', '${a.r['version']} (${a.r['code']})'), ('Installed by', a.installer ?? (a.system ? 'Came with the phone' : 'Unknown')),
              ('Built for', 'Android API ${a.r['sdk']}'), ('First seen', when(a.r['seen'] as int)), ('Signing key', a.r['signer'] as String?),
            ]),
            Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: Text('This record stays, also after you uninstall the app.', style: sans(12.5, c: t.faint))),
          ],
        ],
        1 => [
          for (final s in servers) ServerLine(s),
          if (servers.isEmpty) const Empty(LucideIcons.server, 'No servers yet', 'Servers are listed once the app contacts them while watching is on.'),
        ],
        2 => [
          if (perms.isEmpty) const Empty(LucideIcons.shieldCheck, 'No sensitive permissions', 'This app doesn’t ask for any permission that Android makes you confirm.'),
          for (final p in perms) Line(
            icon: _perm(p['name'] as String), title: cap(p['label'] as String), sub: p['granted'] == true ? 'Allowed' : 'Not allowed',
            end: Icon(p['granted'] == true ? LucideIcons.check : LucideIcons.minus, size: 18, color: p['granted'] == true ? t.ink : t.faint),
          ),
        ],
        _ => [
          for (final c in changes) Line(
            icon: switch (c['kind']) { 'signer' => LucideIcons.keyRound, 'removed' => LucideIcons.trash2, 'installed' => LucideIcons.download, 'installer' => LucideIcons.store, _ => LucideIcons.arrowUp },
            title: switch (c['kind']) { 'signer' => 'Signing key changed', 'removed' => 'Uninstalled', 'installed' => 'Installed', 'installer' => 'Now installed by ${c['now'] ?? 'an unknown app'}', _ => 'Updated to ${c['now']}' },
            sub: '${when(c['at'] as int)}${c['kind'] == 'version' ? ', from ${c['was']}' : ''}', subColor: c['kind'] == 'signer' ? t.stop : null,
          ),
          if (a.real) Line(icon: LucideIcons.eye, title: 'First seen by Backchatter', sub: when(a.r['seen'] as int)),
        ],
      },
    );
  }
}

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
      data: true, title: host, sub: '${k == null ? '' : '$k, tracker. '}${many(s['n'] as int, 'time')}, last ${when(s['last'] as int)}', subColor: k == null ? null : context.t.leak,
      icon: k == null ? LucideIcons.server : LucideIcons.eye, onTap: () => context.go(ServerPage(host)),
    );
  }
}
