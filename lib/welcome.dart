import 'access.dart';
import 'home.dart';
import 'phone.dart';
import 'ui.dart';

/// What the app needs and why, each asked for on its own. Everything can be skipped.
class Welcome extends StatefulWidget {
  const Welcome({super.key, this.again = false});

  /// Opened from Settings by someone who uses the app already.
  final bool again;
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
    final steps = [
      ('Let it see which apps run', 'Android calls this usage access. It gives app names and times, never their contents. Pick Backchatter in the list.', 'Open settings', p.usage, () => allowUsage(context)),
      ('Watch connections on this phone', 'It uses Android’s VPN slot, without a server in between. Your traffic goes where it always went. Another VPN can’t run at the same time.', 'Turn on', p.on, () => watch(context)),
      ('Keep going in the background', 'Lets a recording run through the night while you use other apps.', 'Allow', p.battery, () => Phone.ask('settings', 'battery')),
    ];
    final next = steps.indexWhere((s) => !s.$4);
    void done() => widget.again ? Navigator.pop(context) : p.set('welcomed', '1');
    return Page(
      title: 'Set up Backchatter', root: !widget.again,
      actions: [if (next >= 0) InkWell(onTap: done, child: Container(height: 46, padding: const EdgeInsets.symmetric(horizontal: 12), alignment: Alignment.center, child: Text('Skip all', style: sans(13.5, w: 600, c: t.read))))],
      bottom: next >= 0 ? null : [Btn(widget.again ? 'Done' : 'Start', done, wide: true)],
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 16), child: Text('See which apps use the internet and who they talk to, and read the traffic of apps that allow it. It’s all kept encrypted on this phone.', style: sans(14.5, c: t.ink, h: 1.45))),
        for (final (i, (title, why, act, ok, go)) in steps.indexed) Stage(
          i + 1, title, state: ok ? 'ok' : i == next ? 'now' : 'next', last: i == steps.length - 1,
          child: ok ? Text('Done', style: sans(13.5, c: t.dim)) : i != next ? const SizedBox(width: double.infinity) : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(why, style: sans(13.5, c: t.dim)), const SizedBox(height: 10), Btn(act, go)]),
        ),
      ],
    );
  });
}
