import 'apps.dart';
import 'captures.dart';
import 'home.dart';
import 'phone.dart';
import 'tools.dart';
import 'traffic.dart';
import 'ui.dart';
import 'welcome.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  Phone.it.start();
  runApp(const Backchatter());
}

class Backchatter extends StatelessWidget {
  const Backchatter({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Phone.it,
    builder: (_, _) => MaterialApp(
      title: 'Backchatter', debugShowCheckedModeBanner: false,
      theme: look(Tones.day), darkTheme: look(Tones.night),
      themeMode: switch (Phone.it.prefs['theme']) { 'light' => ThemeMode.light, 'dark' => ThemeMode.dark, _ => ThemeMode.system },
      home: !Phone.it.ready ? const Scaffold() : Phone.it.prefs['welcomed'] == null ? const Welcome() : const Shell(),
    ),
  );
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  static void open(BuildContext c, int tab) {
    Navigator.of(c).popUntil((r) => r.isFirst);
    _ShellState.now?.pick(tab);
  }
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> with WidgetsBindingObserver {
  static _ShellState? now;
  int on = 0;
  final seen = {0};
  void pick(int i) => setState(() { on = i; seen.add(i); });

  @override
  void initState() { super.initState(); now = this; WidgetsBinding.instance.addObserver(this); }
  @override
  void dispose() { now = null; WidgetsBinding.instance.removeObserver(this); super.dispose(); }
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) { if (s == AppLifecycleState.resumed) Phone.it.refresh(); }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    const tabs = [(LucideIcons.house, 'Home'), (LucideIcons.layoutGrid, 'Apps'), (LucideIcons.arrowRightLeft, 'Traffic'), (LucideIcons.wrench, 'Tools')];
    final pages = [HomePage(pick: pick), const AppsPage(), const TrafficPage(), const ToolsPage()];
    return PopScope(
      canPop: on == 0,
      onPopInvokedWithResult: (did, _) { if (!did) pick(0); },
      child: Scaffold(
        body: IndexedStack(index: on, children: [for (final (i, p) in pages.indexed) seen.contains(i) ? p : const SizedBox()]),
        bottomNavigationBar: Column(mainAxisSize: MainAxisSize.min, children: [
          ListenableBuilder(listenable: Phone.it, builder: (c, _) => Phone.it.running == null ? const SizedBox() : RecordingStrip(Phone.it.running!)),
          Container(
            decoration: BoxDecoration(color: t.bg, border: Border(top: BorderSide(color: t.line))),
            child: SafeArea(
              top: false,
              child: Row(children: [
                for (final (i, (icon, name)) in tabs.indexed)
                  Expanded(child: Semantics(
                    selected: i == on, button: true,
                    child: InkWell(
                      onTap: () => pick(i),
                      child: Container(
                        height: 62, decoration: BoxDecoration(border: Border(top: BorderSide(color: i == on ? t.ink : Colors.transparent, width: 2))),
                        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                          Icon(icon, size: 21, color: i == on ? t.ink : t.dim), const SizedBox(height: 4),
                          Text(name, style: sans(12, w: i == on ? 600 : 500, c: i == on ? t.ink : t.dim)),
                        ]),
                      ),
                    ),
                  )),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}
