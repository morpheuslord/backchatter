import 'access.dart';
import 'apps.dart';
import 'captures.dart';
import 'figures.dart';
import 'intercept.dart';
import 'phone.dart';
import 'settings.dart';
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

class HomePage extends StatelessWidget {
  const HomePage({super.key, required this.pick});
  final void Function(int) pick;

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Phone.it, builder: (context, _) {
    final p = Phone.it, t = context.t;
    final missing = [
      if (!p.usage) ('See when apps were opened', 'Backchatter can then tell background traffic from your own use', () => allowUsage(context)),
      if (!p.battery) ('Keep recording in the background', 'Android may stop long captures unless you allow this', () => Phone.ask('settings', 'battery')),
    ];
    final last = p.captures.where((c) => !c.live).firstOrNull;
    return Page(
      title: 'Backchatter', root: true, refresh: p.refresh,
      actions: [Tap(LucideIcons.settings, 'Settings', () => context.go(const SettingsPage()))],
      children: [
        Head('Network activity', top: 6, link: p.on ? 'Open' : null, onLink: () => pick(2)),
        if (p.on)
          ValueListenableBuilder(valueListenable: p.minute, builder: (context, m, _) => InkWell(
            onTap: () => pick(2),
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(children: [
                  Text.rich(TextSpan(children: [
                    TextSpan(text: size(m.isEmpty ? 0 : m.last.$1), style: mono(13.5, c: t.ink)), TextSpan(text: '/s in    ', style: sans(13, c: t.dim)),
                    TextSpan(text: size(m.isEmpty ? 0 : m.last.$2), style: mono(13.5, c: t.ink)), TextSpan(text: '/s out', style: sans(13, c: t.dim)),
                  ])),
                  const Spacer(), Text('Last minute', style: sans(12.5, c: t.dim)),
                ]),
              ),
              const SizedBox(height: 8), MinuteFigure(m),
            ]),
          ))
        else
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Off. Turn it on to see which servers every app contacts. Nothing leaves this phone.', style: sans(14, c: t.dim)),
              const SizedBox(height: 12), Row(children: [Btn('Turn on', () => watch(context), icon: LucideIcons.power, wide: true)]),
            ]),
          ),
        for (final (title, why, go) in missing) Note('$title. $why.', state: 'wait', action: 'Allow', onAction: go),
        for (final r in p.rules.values) if ((r['until'] as int) > 0) RuleTrial(r),
        Head('Capture', link: p.captures.isEmpty ? null : 'All', onLink: () => context.go(const CapturesPage())),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(spacing: 8, children: [
            if (p.running != null) Btn('Open recording', () => context.go(const RecordingPage()), icon: LucideIcons.circleDot, wide: true)
            else ...[
              if (last != null) Btn(last.name, () => context.go(CapturePage(last.id)), kind: Kind.outline, wide: true),
              Btn('Record', () => context.go(const NewCapturePage()), icon: LucideIcons.circleDot, wide: true),
            ],
          ]),
        ),
        const InterceptionCard(),
        Head('Apps', link: 'All ${p.apps.where((a) => !a.removed && a.real).length}', onLink: () => pick(1)),
        const AppsHeader(),
        for (final a in p.apps.where((a) => a.n > 0 || !a.system && !a.removed).take(12)) AppLine(a),
        if (p.apps.every((a) => a.n == 0)) Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Text(p.on ? 'No app has contacted a server yet. They show up here as they do.' : 'Contacts show up here once it’s on.', style: sans(13.5, c: t.dim)),
        ),
        Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 0), child: Text('Network logs clear after 7 days. App records stay.', style: sans(12.5, c: t.faint))),
      ],
    );
  });
}
