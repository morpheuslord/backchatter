import 'access.dart';
import 'phone.dart';
import 'server_link.dart';
import 'ui.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Phone.it, builder: (context, _) {
    final p = Phone.it, t = context.t;
    Widget access(String title, String sub, bool on, String where) => Line(title: title, sub: on ? sub : 'Not allowed. $sub', subColor: on ? null : t.wait, end: on ? Icon(LucideIcons.check, size: 19, color: t.ok) : null, onTap: () => where == 'usage' ? allowUsage(context) : Phone.ask('settings', where));
    return Page(title: 'Settings', refresh: p.refresh, children: [
      const Head('Look', top: 6),
      Chips(const {'system': 'As the phone', 'light': 'Light', 'dark': 'Dark'}, p.prefs['theme'] ?? 'system', (v) => p.set('theme', v)),
      const Head('Access'),
      Line(title: 'Watch connections', sub: p.on ? 'On, through Android’s VPN slot' : 'Off', end: Toggle(p.on, (v) async {
        if (v) { if (await Phone.ask<bool>('allowVpn') == true) await p.order('ON'); }
        else if (p.running == null || await sure(context, 'Stop the recording too?', '${p.running!.name} is being recorded. Turning this off ends it.', 'Turn off')) await p.order('OFF');
      }, name: 'Watch connections')),
      access('Usage access', 'Tells which app is open', p.usage, 'usage'),
      access('Background use', 'Long recordings keep running', p.battery, 'battery'),
      Line(title: 'Start with the phone', sub: 'In Android’s VPN settings, turn on Always-on for Backchatter', onTap: () => Phone.ask('settings', 'android.net.vpn.SETTINGS')),
      Line(title: 'Lock with your fingerprint', sub: p.secure ? 'Asks after the screen was off, or after 5 minutes away.' : 'Set a screen lock in Android first', lines: 2, end: Toggle(p.lock, p.secure ? (v) { p.set('lock', v ? null : 'off'); p.glance(); } : null, name: 'Lock with your fingerprint')),
      Builder(builder: (_) { final blocked = p.prefs['shots'] == null ? p.lock && p.secure : p.prefs['shots'] == 'off'; return Line(title: 'Block screenshots', sub: blocked ? 'No screenshots or screen recording of Backchatter, and no preview among recent apps' : 'Screenshots and screen recording work', lines: 2, end: Toggle(blocked, (v) => p.set('shots', v ? 'off' : 'on'), name: 'Block screenshots')); }),
      const Head('Kept on this phone'),
      const Facts([('Network logs', '7 days'), ('Captures', '7 days'), ('Towers, satellites, Wi-Fi and tags', '3 months'), ('Bluetooth', '1 day'), ('Pieces of the street map', '30 days'), ('App records', 'Until you delete them')]),
      Padding(padding: const EdgeInsets.fromLTRB(16, 6, 16, 8), child: Text('The database is encrypted with a key in the phone’s secure hardware. Packet files are kept beside it, closed to other apps. None of it is part of a backup.', style: sans(13, c: t.dim))),
      Line(icon: LucideIcons.trash2, title: 'Delete network logs and captures', sub: 'App records stay', onTap: () async {
        if (!await sure(context, 'Delete all logs and captures?', 'Every connection and every capture goes. App records stay.', 'Delete')) return;
        await Phone.ask('wipe'); await p.refresh(); if (context.mounted) context.say('Logs deleted');
      }),
      Line(icon: LucideIcons.trash2, title: 'Delete tool results', sub: 'Your tags and app records stay', onTap: () async {
        if (!await sure(context, 'Delete all tool results?', 'Every scan, finding, seen network, tower and place, and every honeypot visit goes. Your tags stay.', 'Delete')) return;
        await Phone.ask('wipeTools'); await p.refresh(); if (context.mounted) context.say('Tool results deleted');
      }),
      Line(icon: LucideIcons.server, title: 'Your server', sub: 'Keeps a copy of what you choose, encrypted to your own server', lines: 2, onTap: () => context.go(const ServerLinkPage())),
      const Head('About'),
      Line(title: 'Licences', onTap: () => showLicensePage(context: context, applicationName: 'Backchatter', applicationVersion: p.prefs['version'])),
      Facts([('Version', p.prefs['version'])]),
    ]);
  });
}
