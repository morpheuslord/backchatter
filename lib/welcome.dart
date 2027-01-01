import 'home.dart';
import 'phone.dart';
import 'ui.dart';

/// What the app needs and why, each asked for on its own. Everything can be skipped.
class Welcome extends StatefulWidget {
  const Welcome({super.key});
  @override
  State<Welcome> createState() => _WelcomeState();
}

class _WelcomeState extends State<Welcome> with WidgetsBindingObserver {
  @override
  void initState() { super.initState(); WidgetsBinding.instance.addObserver(this); }
  @override
  void dispose() { WidgetsBinding.instance.removeObserver(this); super.dispose(); }
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) { if (s == AppLifecycleState.resumed) Phone.it.refresh(); }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Phone.it, builder: (context, _) {
    final t = context.t, p = Phone.it;
    Widget ask(IconData i, String title, String why, bool done, VoidCallback go) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.only(top: 2, right: 14), child: Icon(i, size: 21)),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: sans(15, w: 600, c: t.ink)), const SizedBox(height: 2), Text(why, style: sans(13.5, c: t.dim))])),
        const SizedBox(width: 12),
        if (done) SizedBox(height: 44, child: Row(children: [Icon(LucideIcons.check, size: 18, color: t.ok), const SizedBox(width: 5), Text('Done', style: sans(14, w: 500, c: t.ok))])) else Btn('Allow', go, kind: Kind.outline),
      ]),
    );
    return Page(
      title: 'Backchatter', root: true,
      bottom: [Btn(p.on ? 'Start' : 'Start without watching', () => p.set('welcomed', '1'), kind: p.on ? Kind.solid : Kind.outline, wide: true)],
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 12, 24, 4), child: Text('See what your apps say behind your back', style: sans(25, w: 600, c: t.ink, h: 1.2))),
        Padding(padding: const EdgeInsets.fromLTRB(16, 4, 24, 10), child: Text('Every server they contact, when, and how much they send. It’s all kept encrypted on this phone.', style: sans(14.5, c: t.dim))),
        ask(LucideIcons.arrowRightLeft, 'Watch connections', 'Uses Android’s VPN slot, on the phone itself. Your traffic goes where it always went. Another VPN can’t run at the same time.', p.on, () => watch(context)),
        ask(LucideIcons.smartphone, 'Know which app is open', 'Usage access tells background traffic from your own use. Pick Backchatter in the list.', p.usage, () => Phone.ask('settings', 'usage')),
        ask(LucideIcons.moon, 'Keep going in the background', 'Lets a recording run through the night while you use other apps.', p.battery, () => Phone.ask('settings', 'battery')),
        Padding(padding: const EdgeInsets.fromLTRB(16, 24, 24, 0), child: Text('Installed from a file? Android may first grey out usage access. Open Android settings for Backchatter, tap the three dots, then Allow restricted settings.', style: sans(13, c: t.dim))),
        Padding(padding: const EdgeInsets.fromLTRB(4, 0, 0, 0), child: Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: () => Phone.ask('settings', 'app:app.backchatter'), child: Text('Android settings for Backchatter', style: sans(13.5, w: 600, c: t.read))))),
      ],
    );
  });
}
