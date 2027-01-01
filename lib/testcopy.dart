import 'dart:async';

import 'package:flutter/services.dart';

import 'captures.dart' show StepNumber;
import 'cert.dart';
import 'figures.dart';
import 'intercept.dart';
import 'phone.dart';
import 'steps.dart';
import 'ui.dart';
import 'words.dart';

/// Leads to the test copy, from wherever an app turned out to refuse the certificate.
class CopyLine extends StatelessWidget {
  const CopyLine(this.pkg, {super.key, this.on = false, this.then});
  final String pkg;
  final bool on;
  final VoidCallback? then;
  @override
  Widget build(BuildContext context) => Line(
    icon: LucideIcons.copyPlus, title: on ? 'This is a test copy' : 'Make a test copy', lines: 2, sub: on ? 'Put the original back when you’re done' : 'One that accepts your certificate, for an app you may test',
    onTap: () async { await context.go(TestCopyPage(pkg)); then?.call(); },
  );
}

/// Each step to a copy of an app that can be decrypted, and the way back.
class TestCopyPage extends StatefulWidget {
  const TestCopyPage(this.pkg, {super.key});
  final String pkg;
  @override
  State<TestCopyPage> createState() => _TestCopyPageState();
}

class _TestCopyPageState extends State<TestCopyPage> with WidgetsBindingObserver {
  Rec? r;
  String? broken, now;
  double? part;
  bool busy = false;
  StreamSubscription? news;
  Map<String, Object> get args => {'pkg': widget.pkg};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    news = Phone.it.said.stream.listen((m) {
      if (m['new'] != 'copy' || m['pkg'] != widget.pkg || !mounted) return;
      if (m['done'] != true) { setState(() { now = m['now'] as String?; part = (m['part'] as num?)?.toDouble(); }); return; }
      if (m['why'] != null) setState(() => broken = '${m['why']}');
      load();
    });
    load();
  }
  @override
  void dispose() { news?.cancel(); WidgetsBinding.instance.removeObserver(this); super.dispose(); }
  // Android's own screens for removing and installing open over this page.
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) { if (s == AppLifecycleState.resumed) { Phone.it.glance(); load(); } }

  Future<void> load() async {
    try {
      final was = r?['stage'], v = await Phone.row('copy.state', args);
      if (!mounted) return;
      setState(() { r = v; if (v?['busy'] != true) { now = null; part = null; } });
      if (v?['back'] == true) context.say('The original is back. The kept files were deleted.');
      if (was != null && was != v?['stage']) Phone.it.refresh();
    } on PlatformException catch (e) { if (mounted) setState(() => broken = e.message ?? 'This app can’t be read'); }
  }

  Future<void> act(String what, [Map<String, Object> more = const {}]) async {
    setState(() { busy = true; broken = null; });
    try { await Phone.ask(what, {...args, ...more}); } on PlatformException catch (e) { if (mounted) setState(() => broken = e.message ?? 'That didn’t work'); }
    if (!mounted) return;
    setState(() => busy = false);
    await load();
  }

  Future<void> make() async {
    var may = false;
    final ok = await sheet<bool>(context, 'Make a test copy of ${r!['label']}?', (c) => [StatefulBuilder(builder: (c, set) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('Only test apps that are yours, or whose owner agreed, such as in a bug bounty. Nothing is removed yet.', style: sans(14, c: c.t.dim))),
      Line(title: 'I may test this app', rule: false, end: Toggle(may, (v) => set(() => may = v), name: 'I may test this app'), onTap: () => set(() => may = !may)),
      Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 4), child: Row(spacing: 8, children: [Btn('Cancel', () => Navigator.pop(c, false), kind: Kind.outline, wide: true), Btn('Make it', may ? () => Navigator.pop(c, true) : null, wide: true)])),
    ]))]);
    if (ok == true && mounted) await act('copy.make', {'may': true});
  }

  Future<void> remove() async {
    final warn = [...?(r!['but'] as List?)?.cast<String>()].where((b) => b.contains('not start')).toList();
    if (warn.isNotEmpty) {
      if (!await sure(context, 'The copy may not start', '${warn.join(' ')} If it doesn’t start, you’ll have lost the original’s data for nothing. You can get the original back from its store.', 'I understand') || !mounted) return;
    }
    if (await sure(context, 'Uninstall the original?', 'Everything ${r!['label']} keeps on this phone is deleted: accounts, settings and files that aren’t stored online. Android asks you once more.', 'Uninstall') && mounted) await act('copy.uninstall');
  }
  Future<void> back() async {
    if (await sure(context, 'Put the original back?', 'The test copy and its data are uninstalled first. Then you reinstall the original here or from its store.', 'Uninstall copy') && mounted) await act('copy.uninstall');
  }
  Future<void> drop() async {
    final gone = r!['stage'] != 'made';
    if (await sure(context, 'Delete the kept files?', gone ? 'The original then only comes back from its store.' : 'The app on your phone stays as it is.', 'Delete') && mounted) await act('copy.drop');
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t, r = this.r, stage = r?['stage'] as String?;
    if (r == null) return Page(title: 'Test copy', children: [broken == null ? const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator())) : Note('$broken.', state: 'stop')]);
    final label = r['label'] as String? ?? widget.pkg, why = r['why'] as String?, making = r['busy'] == true || busy && now != null, allowed = r['allowed'] == true, but = [...?(r['but'] as List?)?.cast<String>()];
    final at = switch (stage) { 'made' => 2, 'gone' => 3, 'on' => 4, _ => making ? 1 : 0 };
    Btn allow() => Btn('Allow installing', () => act('copy.allow'), icon: LucideIcons.externalLink, wide: true);
    Widget step(int n, String title, String sub) => Opacity(opacity: n > at + 1 ? .55 : 1, child: Line(lead: StepNumber(n, done: n <= at), title: title, sub: sub, lines: 3));
    return Page(
      title: 'Test copy',
      bottom: making ? [Btn('Stop', () => Phone.ask('copy.stop', args), icon: LucideIcons.square, kind: Kind.stop, wide: true)] : switch (stage) {
        'none' when why == null => [Btn('Make a test copy', make, icon: LucideIcons.copyPlus, wide: true, busy: busy)],
        'made' => [Btn('Uninstall the original', remove, icon: LucideIcons.trash2, kind: Kind.stop, wide: true, busy: busy)],
        'gone' => [allowed ? Btn('Install the test copy', () => act('copy.install'), icon: LucideIcons.packagePlus, wide: true, busy: busy) : allow()],
        'on' => [Btn('Put it back', back, kind: Kind.outline, icon: LucideIcons.undo2, wide: true), Btn('Decrypt', () { Phone.it.set('target', widget.pkg); context.go(const DecryptPage()); }, icon: LucideIcons.lockOpen, kind: Kind.read, wide: true)],
        'away' => [Btn('Open its store', () => act('copy.shop'), kind: Kind.outline, icon: LucideIcons.store, wide: true), if (r['kept'] == true) allowed ? Btn('Reinstall', () => act('copy.original'), icon: LucideIcons.packagePlus, wide: true, busy: busy) : allow()],
        'missing' => [Btn('Open its store', () => act('copy.shop'), kind: Kind.outline, icon: LucideIcons.store, wide: true)],
        _ => null,
      },
      children: [
        Line(lead: AppIcon(widget.pkg), title: label, sub: switch (stage) { 'on' => 'The test copy is installed', 'made' => 'The copy is ready. The original is still installed.', 'gone' => 'The original is uninstalled', 'away' => 'The test copy is uninstalled', 'missing' => 'Not installed', _ => 'The original is installed' }, subColor: stage == 'on' ? t.wait : null),
        if (broken != null) Note('$broken${broken!.endsWith('.') ? '' : '.'}', state: 'stop'),
        if (stage == 'none' && why != null) Empty(LucideIcons.shield, 'No test copy of this app', '$why.'),
        if (stage == 'none' && why == null || at > 0) ...[
          step(1, 'Check', 'Android lets an app refuse your certificate. A test copy has other network settings, and accepts it.'),
          step(2, 'Make the copy', making ? now ?? 'Working' : at > 1 ? 'Signed with a test key that stays in this phone' : 'Same code, other network settings, signed with a test key made on this phone'),
          if (making) LinearProgressIndicator(value: part, minHeight: 3, color: t.ink, backgroundColor: t.p3),
          if (at == 2) for (final b in but.where((b) => b.contains('not start'))) Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 4), child: Note('$b Uninstalling the original first would lose its data for nothing.', state: 'stop')),
          step(3, 'Uninstall the original', at > 2 ? 'Done' : 'Android allows only one of the two. The app’s data on this phone is lost.'),
          step(4, 'Install the copy', at > 3 ? 'Done' : allowed || at < 3 ? 'Android asks you before it installs anything' : 'Android first wants you to allow installs from Backchatter'),
          () { final certOn = Phone.it.ca['installed'] == true; return Opacity(opacity: 1, child: Line(
            lead: StepNumber(5, done: certOn), lines: 3,
            title: 'Install the certificate',
            sub: certOn ? 'The Backchatter certificate is installed' : 'The copy trusts added certificates, but the certificate still needs installing on this phone',
            subColor: certOn ? null : t.wait,
            end: certOn ? null : Btn('Certificate', () => context.go(const CertificatePage()), kind: Kind.outline),
            onTap: certOn ? null : () => context.go(const CertificatePage()),
          )); }(),
          step(6, 'Decrypt', 'Use the copy while Backchatter reads it'),
        ],
        if (stage == 'away') _text(context, 'Reinstall ${r['kept'] == true ? 'the original that was kept here, also without internet, or get it from its store' : 'it from its store'}. Its data starts empty.'),
        if (stage == 'on') _text(context, 'Put the original back when you’re done testing. ${r['kept'] == true ? 'It’s kept here, so this also works without internet.' : 'The kept original is gone, so it has to come from its store.'}'),
        if (stage == 'gone') Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: Align(alignment: Alignment.centerLeft, child: Btn('Put the original back', allowed ? () => act('copy.original') : () => act('copy.allow'), icon: LucideIcons.undo2, kind: Kind.outline)),
        ),
        if (but.isNotEmpty) ...[const Head('Found in this app'), for (final b in but) Line(lead: Icon(LucideIcons.triangleAlert, size: 19, color: t.wait), title: b, lines: 4)],
        if (why == null && stage != 'missing' && stage != 'away') ...[
          const Head('What often fails in a copy'),
          Line(icon: LucideIcons.userX, title: 'Signing in with Google, and push messages', lines: 3, sub: 'Google knows the app by its signature'),
          Line(icon: LucideIcons.badgeAlert, title: 'Apps that check their own signature', lines: 3, sub: 'Some stop, or hide parts'),
          Line(icon: LucideIcons.pin, title: 'Keys pinned in the code', lines: 3, sub: 'The code stays as it is, so these servers stay closed'),
          Line(icon: LucideIcons.refreshCwOff, title: 'Updates from the store', lines: 3, sub: 'They come back with the original'),
        ],
        if (!making && r['kept'] == true) ...[
          const Head('Kept files'),
          Line(icon: LucideIcons.hardDrive, title: 'The original, version ${r['version']}', sub: '${size(r['size'] as int)}, only inside Backchatter', end: Tap(LucideIcons.trash2, 'Delete the kept files', drop)),
        ],
        if (stage != 'missing') StepLog('copy', widget.pkg, label: label),
      ],
    );
  }
}

Widget _text(BuildContext context, String s) => Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 0), child: Text(s, style: sans(13.5, c: context.t.dim)));
