import 'access.dart';
import 'apps.dart';
import 'captures.dart';
import 'cert.dart';
import 'figures.dart';
import 'intercept.dart';
import 'main.dart';
import 'phone.dart';
import 'server_link.dart';
import 'settings.dart';
import 'tools.dart';
import 'traffic.dart';
import 'ui.dart';
import 'words.dart';

/// Asks for Android's VPN slot, then starts watching. True when it runs.
Future<bool> watch(BuildContext context) async {
  final p = Phone.it;
  if (p.on) return true;
  if (await Phone.ask<bool>('allowVpn') != true) {
    if (context.mounted) context.say('Backchatter needs the VPN slot to see connections');
    return false;
  }
  await p.order('ON');
  for (var i = 0; i < 20 && !p.on; i++) { await Future.delayed(const Duration(milliseconds: 250)); await p.glance(); }
  if (!p.on && context.mounted) context.say('Android didn’t start the connection');
  return p.on;
}

/// What a second of traffic looked like, in and out.
class Speed extends StatelessWidget {
  const Speed(this.m, {super.key, this.big = false});
  final List<(int, int)> m;
  final bool big;
  @override
  Widget build(BuildContext context) {
    TextSpan part(int b, String way) => TextSpan(children: [TextSpan(text: size(b), style: big ? sans(19, w: 600, c: context.t.ink) : mono(13.5, w: 600, c: context.t.ink)), TextSpan(text: '/s $way', style: sans(13.5, c: context.t.dim))]);
    return Wrap(spacing: big ? 20 : 16, children: [Text.rich(part(m.isEmpty ? 0 : m.last.$1, 'in')), Text.rich(part(m.isEmpty ? 0 : m.last.$2, 'out'))]);
  }
}

class HomePage extends StatelessWidget {
  const HomePage({super.key, required this.pick});
  final void Function(int) pick;

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Listenable.merge([Phone.it, Kit.it]), builder: (context, _) {
    final p = Phone.it, t = context.t, k = Kit.it;
    final missing = [
      if (!p.usage) ('See when apps were opened', 'Tells background traffic from your own use', () => allowUsage(context)),
      if (!p.battery) ('Keep recording in the background', 'Android may stop long captures otherwise', () { Phone.ask('settings', 'battery'); }),
    ];
    final last = p.captures.where((c) => !c.live).firstOrNull;
    final apps = p.apps.where((a) => a.pkg != self && (a.n > 0 || !a.system && !a.removed)).take(6).toList();
    final always = [for (final id in k.guards) toolOf(id).name, if (p.on) 'Connection log'];
    return Page(
      title: 'Backchatter', root: true, refresh: () async { await p.refresh(); await k.load(); },
      actions: [
        Tap(LucideIcons.sunMoon, 'Switch between light and dark', () => p.set('theme', t.dark ? 'light' : 'dark')),
        Tap(LucideIcons.bell, k.open == 0 ? 'Alerts' : 'Alerts, ${k.open} open', () => context.go(const AlertsPage()), dot: k.open > 0),
        Tap(LucideIcons.settings, 'Settings', () => context.go(const SettingsPage())),
      ],
      children: [
        if (p.streamAsk) Note('Your server is ready for whole packets. None are sent until you answer.', state: 'wait', action: 'Answer now', onAction: () => askStream(context)),
        Head('Network activity', top: p.streamAsk ? 14 : 0, link: 'Open', onLink: () => context.go(const LivePage())),
        if (p.on)
          ValueListenableBuilder(valueListenable: p.minute, builder: (context, m, _) => InkWell(
            onTap: () => context.go(const LivePage()),
            child: Column(children: [
              Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Row(children: [Expanded(child: Speed(m)), Text('Last minute', style: sans(13.5, c: t.dim))])),
              MinuteFigure(m, height: 74),
            ]),
          ))
        else
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Off. Turn it on to see which servers every app contacts. Nothing leaves this phone.', style: sans(13.5, c: t.dim)),
              const SizedBox(height: 12), Row(children: [Btn('Turn on', () => watch(context), icon: LucideIcons.power, wide: true)]),
            ]),
          ),
        for (final (title, why, go) in missing) Line(icon: LucideIcons.circleQuestionMark, title: title, sub: why, subColor: t.wait, rule: false, end: Btn('Allow', go, kind: Kind.outline)),
        for (final r in p.rules.values) if ((r['until'] as int) > 0) RuleTrial(r),
        Head('Capture', link: 'All', onLink: () => context.go(const CapturesPage())),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 12),
          child: Row(spacing: 8, children: [
            if (p.running != null) Btn('Open recording', () => context.go(const RecordingPage()), icon: LucideIcons.circleDot, wide: true)
            else ...[
              if (last != null) Btn(last.name, () => context.go(CapturePage(last.id)), kind: Kind.outline, wide: true),
              Btn('Record', () => context.go(const CapturesPage()), icon: LucideIcons.circleDot, wide: true),
            ],
          ]),
        ),
        const InterceptionCard(),
        Line(
          icon: LucideIcons.badgeCheck, title: 'Backchatter certificate',
          sub: p.ca['installed'] == true ? 'Installed, until ${day(p.ca['until'] as int? ?? 0)}' : p.ca['made'] == true ? 'Not installed yet' : 'Not set up yet',
          subColor: p.ca['installed'] == true ? t.ok : t.wait,
          onTap: () => context.go(const CertificatePage()),
        ),
        Head('Apps', link: 'All ${p.apps.where((a) => !a.removed && a.real && a.pkg != self).length}', onLink: () => pick(1)),
        const AppsHeader(),
        for (final a in apps) AppLine(a),
        if (apps.every((a) => a.n == 0)) Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Text(p.on ? 'No app has contacted a server yet. They show up here as they do.' : 'Contacts show up here once it’s on.', style: sans(13.5, c: t.dim)),
        ),
        Head('Always on', link: 'Change', onLink: () => context.go(const AlwaysOnPage())),
        Padding(padding: const EdgeInsets.fromLTRB(16, 2, 16, 0), child: Text(always.isEmpty ? 'Nothing runs in the background.' : '${always.join(', ')}.', style: sans(13.5, c: t.dim, h: 1.45))),
      ],
    );
  });
}

/// What tools found and nobody settled yet, by day.
class AlertsPage extends StatelessWidget {
  const AlertsPage({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Kit.it, builder: (context, _) {
    final l = Kit.it.findings.where((f) => f['settled'] == null).toList();
    String? d;
    return Page(title: 'Alerts', refresh: Kit.it.load, children: [
      for (final f in l) ...[
        if (day(f['last'] as int) != d) Head(d = day(f['last'] as int), top: 14),
        Line(
          lead: Icon(toolOf(f['tool'] as String).icon, size: 18, color: context.t.state(f['state'] as String)), title: f['title'] as String, lines: 3, sub: toolOf(f['tool'] as String).name,
          end: Text(hm(f['last'] as int), style: mono(13, c: context.t.dim)), onTap: () => finding(context, f),
        ),
      ],
      if (l.isEmpty) Empty(LucideIcons.bell, 'No alerts', 'When a tool finds something, it waits here until you settle it.', action: 'Open tools', onAction: () => Shell.open(context, 3)),
    ]);
  });
}
