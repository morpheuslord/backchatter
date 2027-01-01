import 'package:flutter/services.dart';

import 'access.dart';
import 'cert.dart';
import 'intercept.dart';
import 'phone.dart';
import 'server_link.dart';
import 'tools.dart';
import 'ui.dart';
import 'welcome.dart';
import 'words.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Listenable.merge([Phone.it, Kit.it]), builder: (context, _) {
    final p = Phone.it, t = context.t, theme = p.prefs['theme'] ?? 'system', rules = p.rules.length, on = Kit.it.guards.length + (p.on ? 1 : 0), blocked = p.prefs['shots'] == null ? p.lock && p.secure : p.prefs['shots'] == 'off';
    Widget row(String title, String value, VoidCallback go, {Color? color}) => Line(title: title, lines: 2, onTap: go, end: Row(mainAxisSize: MainAxisSize.min, children: [
      ConstrainedBox(constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .45), child: Text(value, textAlign: TextAlign.end, style: sans(13.5, c: color ?? t.dim))), const SizedBox(width: 8), Icon(LucideIcons.chevronRight, size: 17, color: t.faint),
    ]));
    return Page(title: 'Settings', refresh: p.refresh, children: [
      const Head('Look', top: 12),
      Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 0), child: Row(spacing: 8, children: [
        for (final (k, i, n) in const [('light', LucideIcons.sun, 'Light'), ('dark', LucideIcons.moon, 'Dark'), ('system', LucideIcons.smartphone, 'Automatic')]) Btn(n, () => p.set('theme', k), icon: i, kind: theme == k ? Kind.solid : Kind.outline, wide: true),
      ])),
      const Head('Protection'),
      row('Always on', '$on on', () => context.go(const AlwaysOnPage())),
      row('Blocking', rules == 0 ? 'No rules' : many(rules, 'rule'), () => context.go(const BlockingPage())),
      row('Backchatter certificate', p.ca['installed'] == true ? 'Until ${day(p.ca['until'] as int? ?? 0)}' : 'Not installed', () => context.go(const CertificatePage()), color: p.ca['installed'] == true ? null : t.wait),
      const Head('Access'),
      row('Usage access', p.usage ? 'Allowed' : 'Not allowed', () => allowUsage(context), color: p.usage ? null : t.wait),
      row('Background use', p.battery ? 'Allowed' : 'Not allowed', () => Phone.ask('settings', 'battery'), color: p.battery ? null : t.wait),
      Line(title: 'Start with the phone', sub: 'In Android’s VPN settings, turn on Always-on for Backchatter', lines: 2, onTap: () => Phone.ask('settings', 'android.net.vpn.SETTINGS')),
      const Head('Privacy'),
      Line(title: 'Lock with your fingerprint', sub: p.secure ? 'Asks after the screen was off, or after 5 minutes away' : 'Set a screen lock in Android first', lines: 2, end: Toggle(p.lock, p.secure ? (v) { p.set('lock', v ? null : 'off'); p.glance(); } : null, name: 'Lock with your fingerprint')),
      Line(title: 'Block screenshots', sub: blocked ? 'No screenshots or screen recording of Backchatter, and no preview among recent apps' : 'Screenshots and screen recording work', lines: 2, end: Toggle(blocked, (v) => p.set('shots', v ? 'off' : 'on'), name: 'Block screenshots')),
      const Head('Your data'),
      row('Storage', 'Logs 7 days, tools 3 months', () => context.go(const StoragePage())),
      Line(title: 'Your server', sub: 'Keeps a copy of what you choose, encrypted to your own server', lines: 2, onTap: () => context.go(const ServerLinkPage())),
      const Head('About'),
      Line(title: 'Why the app last closed', sub: 'The recent times Android ended it, with the freeze trace, to save and send on', lines: 2, onTap: () => context.go(const ExitsPage())),
      Line(title: 'Run the setup again', onTap: () => context.go(const Welcome(again: true))),
      Line(title: 'Licences', onTap: () => showLicensePage(context: context, applicationName: 'Backchatter', applicationVersion: p.prefs['version'])),
      Facts([('Version', p.prefs['version'])], first: true),
    ]);
  });
}

/// What is kept, for how long, and how to delete it.
class StoragePage extends StatelessWidget {
  const StoragePage({super.key});
  @override
  Widget build(BuildContext context) {
    final p = Phone.it;
    return Page(title: 'Storage', children: [
      const Head('Kept on this phone', top: 12),
      const Facts([('Network logs', '7 days'), ('Captures', '7 days'), ('Towers, satellites, Wi-Fi and tags', '3 months'), ('Bluetooth', '1 day'), ('Pieces of the street map', '30 days'), ('App records', 'Until you delete them')]),
      const Note('The database is encrypted with a key in the phone’s secure hardware. Packet files are kept beside it, closed to other apps. None of it is part of a backup.'),
      const Head('Delete'),
      Line(icon: LucideIcons.trash2, title: 'Network logs and captures', sub: 'App records stay', onTap: () async {
        if (!await sure(context, 'Delete all logs and captures?', 'Every connection and every capture goes. App records stay.', 'Delete')) return;
        await Phone.ask('wipe'); await p.refresh(); if (context.mounted) context.say('Logs deleted');
      }),
      Line(icon: LucideIcons.trash2, title: 'Tool results', sub: 'Your tags and app records stay', rule: false, onTap: () async {
        if (!await sure(context, 'Delete all tool results?', 'Every scan, finding, seen network, tower and place, and every honeypot visit goes. Your tags stay.', 'Delete')) return;
        await Phone.ask('wipeTools'); await p.refresh(); if (context.mounted) context.say('Tool results deleted');
      }),
    ]);
  }
}

/// Why Android last ended the app. Android keeps the reason, and for a freeze the trace, so a past freeze or crash can be looked at and sent on.
class ExitsPage extends StatefulWidget {
  const ExitsPage({super.key});
  @override
  State<ExitsPage> createState() => _ExitsPageState();
}

class _ExitsPageState extends State<ExitsPage> {
  List<Rec>? l;
  @override
  void initState() { super.initState(); Phone.rows('exits').then((v) { if (mounted) setState(() => l = v); }); }

  Future<void> save() async {
    try { final f = await Phone.ask<String>('exitsSave'); if (mounted) context.say('Saved $f to Downloads'); }
    on PlatformException catch (e) { if (mounted) context.say(e.message ?? 'Couldn’t save it'); }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t, l = this.l;
    if (l == null) return const Page(title: 'Why it last closed', children: [Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator()))]);
    return Page(
      title: 'Why it last closed',
      bottom: l.isEmpty ? null : [Btn('Save to a file', save, icon: LucideIcons.fileDown, kind: Kind.outline, wide: true)],
      children: [
        const Note('Android keeps the last few times it ended Backchatter. A freeze carries the trace that shows where it got stuck. Save it to a file to send us the cause.'),
        if (l.isEmpty) const Empty(LucideIcons.fileClock, 'Nothing recorded yet', 'When Android ends the app, the reason appears here.'),
        for (final e in l) ...[
          Head(when(e['at'] as int)),
          Line(title: e['why'] as String, sub: (e['detail'] as String?)?.isNotEmpty == true ? e['detail'] as String : null, lines: 3, subColor: e['anr'] == true ? t.stop : null, rule: false),
          if ((e['trace'] as String?)?.isNotEmpty == true) ...codeLines(context, e['trace'] as String),
        ],
      ],
    );
  }
}

/// Everything that can go on by itself, in one place.
class AlwaysOnPage extends StatelessWidget {
  const AlwaysOnPage({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Listenable.merge([Phone.it, Kit.it]), builder: (context, _) {
    final p = Phone.it, k = Kit.it;
    Future<void> log(bool v) async {
      if (v) { if (await Phone.ask<bool>('allowVpn') == true) await p.order('ON'); }
      else if (p.running == null || await sure(context, 'Stop the recording too?', '${p.running!.name} is being recorded. Turning this off ends it.', 'Turn off')) await p.order('OFF');
    }
    final l = [
      (LucideIcons.arrowRightLeft, 'Connection log', 'Every server your apps contact, through Android’s VPN slot', p.on, log),
      for (final t in every.where((t) => t.mode == Mode.live || t.id == 'files')) (t.icon, t.name, t.tells, k.guards.contains(t.id), (bool v) => k.guard(context, t.id, v)),
    ];
    return Page(title: 'Always on', refresh: () async { await p.glance(); await k.load(); }, children: [
      const Note('These keep looking while you use other apps, and warn you when something is odd.'),
      for (final (name, on) in const [('On', true), ('Off', false)]) if (l.any((e) => e.$4 == on)) ...[
        Head(name, top: 8),
        for (final (icon, title, sub, now, set) in l) if (now == on) Line(icon: icon, title: title, sub: sub, lines: 2, end: Toggle(now, (v) { set(v); }, name: title)),
      ],
    ]);
  });
}
