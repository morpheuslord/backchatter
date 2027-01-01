import 'package:flutter/services.dart';

import 'apps.dart';
import 'captures.dart';
import 'home.dart';
import 'intercept.dart';
import 'licences.dart';
import 'nfc.dart';
import 'phone.dart';
import 'tool_screens.dart';
import 'tools.dart';
import 'traffic.dart';
import 'ui.dart';
import 'welcome.dart';
import 'words.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // A screen that throws while building shows a plain page with a way back, not a blank grey one.
  ErrorWidget.builder = (d) {
    final pref = Phone.it.prefs['theme'];
    final dark = pref == 'dark' || (pref != 'light' && WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark);
    return FailPage(d, dark ? Tones.night : Tones.day);
  };
  registerLicences();
  Phone.it.start();
  runApp(const Backchatter());
}

class Backchatter extends StatefulWidget {
  const Backchatter({super.key});
  @override
  State<Backchatter> createState() => _BackchatterState();
}

/// The one place that hears the app come back to the foreground, so a screen lock set while away is picked up
/// even on the setup page, before Shell is mounted. Every screen's own resume work can rely on wake() having run.
class _BackchatterState extends State<Backchatter> with WidgetsBindingObserver {
  @override
  void initState() { super.initState(); WidgetsBinding.instance.addObserver(this); }
  @override
  void dispose() { WidgetsBinding.instance.removeObserver(this); super.dispose(); }
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) { if (s == AppLifecycleState.resumed) Phone.it.wake(); }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Phone.it,
    builder: (_, _) => MaterialApp(
      navigatorKey: _nav, title: 'Backchatter', debugShowCheckedModeBanner: false,
      theme: look(Tones.day), darkTheme: look(Tones.night),
      themeMode: switch (Phone.it.prefs['theme']) { 'light' => ThemeMode.light, 'dark' => ThemeMode.dark, _ => ThemeMode.system },
      builder: (_, child) => Stack(children: [Running(child: child!), if (Phone.it.locked) const Positioned.fill(child: LockPage())]),
      home: Phone.it.broken != null && !Phone.it.ready ? const Scaffold(body: BrokenPage()) : !Phone.it.ready ? const Scaffold() : Phone.it.prefs['welcomed'] == null ? const Welcome() : const Shell(),
    ),
  );
}

final _nav = GlobalKey<NavigatorState>();

/// Above every page while a capture or a decryption runs, so neither is forgotten. The page that shows the same thing in full leaves it out.
class Running extends StatelessWidget {
  const Running({super.key, required this.child});
  final Widget child;
  static final shown = ValueNotifier<Set<Type>>(const {});
  static void page(Type t, bool on) => WidgetsBinding.instance.addPostFrameCallback((_) => shown.value = on ? {...shown.value, t} : {...shown.value}..removeWhere((x) => !on && x == t));

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: shown, builder: (context, _) {
    final p = Phone.it, t = context.t, c = shown.value.contains(RecordingPage) ? null : p.running, r = shown.value.contains(DecryptPage) ? null : p.reading;
    final on = p.prefs['welcomed'] != null && (c != null || r != null);
    Widget row(IconData icon, Color fill, Color mark, String name, Widget page, String Function(int) time, {double Function(int)? part}) => Semantics(button: true, child: InkWell(
      onTap: () => _nav.currentState?.push(MaterialPageRoute(builder: (_) => page)),
      child: Ticking(builder: (_, now) => Container(height: 44, color: fill, child: Stack(children: [
        Positioned.fill(left: 16, right: 16, child: Row(children: [
          Icon(icon, size: 18, color: mark), const SizedBox(width: 10), Expanded(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: sans(14, w: 600, c: t.bg))), const SizedBox(width: 8), Text(time(now), style: mono(14, w: 600, c: t.bg)),
        ])),
        if (part != null) Positioned(left: 0, right: 0, bottom: 0, child: FractionallySizedBox(alignment: Alignment.centerLeft, widthFactor: part(now).clamp(0, 1).toDouble(), child: Container(height: 3, color: t.bg.withValues(alpha: .55)))),
      ]))),
    ));
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: t.dark ? SystemUiOverlayStyle.dark : SystemUiOverlayStyle.light,
      child: Column(children: [
        if (on) Material(color: r != null ? t.read : t.ink, child: Padding(padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top), child: Column(children: [
          if (r != null) row(LucideIcons.lockOpen, t.read, t.bg, 'Decrypting ${p.name(r.pkg)}', const DecryptPage(), (now) => clock(r.until - now), part: (now) => (r.until - now) / 900000),
          if (c != null) row(LucideIcons.circleDot, t.ink, t.dark ? Tones.day.wait : Tones.night.wait, 'Recording ${c.name}', const RecordingPage(), (now) => clock(now - c.start)),
        ]))),
        Expanded(key: const ValueKey('pages'), child: MediaQuery.removePadding(context: context, removeTop: on, child: child)),
      ]),
    );
  });
}

/// Covers everything until the owner proves it's them. Recording goes on behind it.
class LockPage extends StatefulWidget {
  const LockPage({super.key});
  @override
  State<LockPage> createState() => _LockPageState();
}

class _LockPageState extends State<LockPage> {
  @override
  void initState() { super.initState(); WidgetsBinding.instance.addPostFrameCallback((_) => Phone.it.unlock()); }
  @override
  Widget build(BuildContext context) => Material(
    color: context.t.bg,
    child: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
      const Icon(LucideIcons.lock, size: 30), const SizedBox(height: 14),
      Text('Backchatter is locked', style: sans(17, w: 600, c: context.t.ink)), const SizedBox(height: 4),
      Text('Recording goes on', style: sans(14, c: context.t.dim)), const SizedBox(height: 20),
      Btn('Unlock', Phone.it.unlock, icon: LucideIcons.fingerprintPattern),
    ])),
  );
}

class BrokenPage extends StatelessWidget {
  const BrokenPage({super.key});
  @override
  Widget build(BuildContext context) => Center(child: Empty(LucideIcons.circleAlert, 'Backchatter can’t open its records', Phone.it.broken ?? '', action: 'Try again', onAction: Phone.it.wake));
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

class _ShellState extends State<Shell> {
  static _ShellState? now;
  int on = 0;
  final seen = {0};
  void pick(int i) => setState(() { on = i; seen.add(i); });

  @override
  void initState() { super.initState(); now = this; Phone.it.about('shared').addListener(shared); Phone.it.about('came').addListener(shared); Phone.it.addListener(opened); shared(); Kit.it.load(); }
  /// A link shared from another app opens the link page, once the owner has unlocked Backchatter. So does a tag that was read while the app was closed.
  void shared() async {
    if (Phone.it.locked) return;
    final s = await Phone.ask<String>('shared'); if (s != null && mounted) context.go(LinkPage(text: s));
    final tag = await Phone.ask<Object>('nfc.came'); if (tag != null && mounted) context.go(NfcPage(came: tag));
  }
  bool locked = Phone.it.locked;
  void opened() { if (locked && !Phone.it.locked) { shared(); Kit.it.load(); } locked = Phone.it.locked; }
  @override
  void dispose() { now = null; Phone.it.about('shared').removeListener(shared); Phone.it.about('came').removeListener(shared); Phone.it.removeListener(opened); super.dispose(); }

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
                        height: 64, decoration: BoxDecoration(border: Border(top: BorderSide(color: i == on ? t.ink : Colors.transparent, width: 2))),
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
