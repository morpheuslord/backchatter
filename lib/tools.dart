import 'phone.dart';
import 'ui.dart';

class ToolsPage extends StatelessWidget {
  const ToolsPage({super.key});
  @override
  Widget build(BuildContext context) => Page(title: 'Tools', root: true, children: [
    Line(icon: LucideIcons.shieldCheck, title: 'Phone checkup', sub: '11 settings that decide how open this phone is', onTap: () => context.go(const CheckupPage())),
  ]);
}

class CheckupPage extends StatefulWidget {
  const CheckupPage({super.key});
  @override
  State<CheckupPage> createState() => _CheckupPageState();
}

class _CheckupPageState extends State<CheckupPage> {
  List<Rec>? l;
  @override
  void initState() { super.initState(); load(); }
  Future<void> load() async { final x = await Phone.rows('checkup'); if (mounted) setState(() => l = x); }

  @override
  Widget build(BuildContext context) {
    final t = context.t, l = this.l;
    if (l == null) return const Page(title: 'Phone checkup', children: [Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator()))]);
    int rank(Rec r) => const ['stop', 'wait', 'unknown', 'ok'].indexOf(r['state'] as String);
    final s = [...l]..sort((a, b) => rank(a) - rank(b));
    final bad = l.where((r) => r['state'] == 'stop' || r['state'] == 'wait').length;
    return Page(title: 'Phone checkup', refresh: load, children: [
      Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 12), child: Text(bad == 0 ? 'Nothing to change' : bad == 1 ? '1 setting to look at' : '$bad settings to look at', style: sans(22, w: 600, c: t.ink))),
      for (final r in s) Line(
        lines: 2, lead: Icon(switch (r['state']) { 'ok' => LucideIcons.circleCheck, 'wait' => LucideIcons.triangleAlert, 'stop' => LucideIcons.circleAlert, _ => LucideIcons.circleQuestionMark }, size: 21, color: t.state(r['state'] as String)),
        title: r['name'] as String, sub: r['found'] as String, onTap: r['settings'] == null ? null : () => Phone.ask('settings', r['settings']),
      ),
    ]);
  }
}
