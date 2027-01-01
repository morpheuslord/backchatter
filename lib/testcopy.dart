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
  List<Rec>? all;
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
      final list = await Phone.rows('copy.list');
      if (!mounted) return;
      setState(() { r = v; all = list; if (v?['busy'] != true) { now = null; part = null; } });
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
    final play = r!['play'] == true;
    var may = false, force = false;
    final ok = await sheet<bool>(context, 'Make a test copy of ${r!['label']}?', (c) => [StatefulBuilder(builder: (c, set) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (play) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 10), child: Note('Play protects this app, a copy won’t run. It opens Google Play’s licence page instead of the app. There’s no way round this.', state: 'stop')),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('Only test apps that are yours, or whose owner agreed, such as in a bug bounty. Nothing is removed yet.', style: sans(14, c: c.t.dim))),
      Line(title: 'I may test this app', rule: false, end: Toggle(may, (v) => set(() => may = v), name: 'I may test this app'), onTap: () => set(() => may = !may)),
      if (play) Line(title: 'Make it anyway, for research', rule: false, end: Toggle(force, (v) => set(() => force = v), name: 'Make it anyway, for research'), onTap: () => set(() => force = !force)),
      Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 4), child: Row(spacing: 8, children: [Btn('Cancel', () => Navigator.pop(c, false), kind: Kind.outline, wide: true), Btn('Make it', may && (!play || force) ? () => Navigator.pop(c, true) : null, wide: true)])),
    ]))]);
    if (ok == true && mounted) await act('copy.make', {'may': true, if (play) 'force': true});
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

  /// Acts on any record in the list, which may be an app other than this page's, including one no longer installed.
  Future<void> other(String what, String pkg, [Map<String, Object> more = const {}]) async {
    setState(() { busy = true; broken = null; });
    try { await Phone.ask(what, {'pkg': pkg, ...more}); } on PlatformException catch (e) { if (mounted) setState(() => broken = e.message ?? 'That didn’t work'); }
    if (!mounted) return;
    setState(() => busy = false);
    await load();
    Phone.it.refresh();
  }

  Future<void> forget(String pkg, String label) async {
    if (await sure(context, 'Delete the kept files of $label?', 'The kept original is removed from Backchatter. The app on your phone, if it is still there, stays as it is. If it is gone, it then only comes back from its store.', 'Delete') && mounted) await other('copy.drop', pkg);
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
        if (stage != 'missing') Line(icon: LucideIcons.copy, title: 'Clone beside the original', lines: 2, sub: 'Keep the original, and read a renamed copy installed next to it', onTap: () => context.go(ClonePage(widget.pkg))),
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
        if (!making && all != null && all!.isNotEmpty) ...[
          const Head('All test copies'),
          _text(context, 'Every copy and kept original Backchatter holds, including for apps that are no longer installed. Put one back, or delete its kept files to free the space.'),
          for (final e in all!) ...[
            Line(
              lead: AppIcon(e['pkg'] as String), lines: 2, rule: false,
              title: e['label'] as String? ?? e['pkg'] as String,
              sub: '${e['on'] == true ? 'Copy installed' : 'Copy not installed'}, ${e['kept'] == true ? 'original kept here' : 'no kept files'}',
              subColor: e['on'] == true ? t.wait : null,
            ),
            Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 10), child: Row(spacing: 8, children: [
              if (e['kept'] == true)
                Btn('Put it back', e['on'] == true ? null : (allowed ? () => other('copy.original', e['pkg'] as String) : () => other('copy.allow', e['pkg'] as String)), icon: LucideIcons.undo2, kind: Kind.outline, wide: true, busy: busy),
              Btn('Delete kept files', () => forget(e['pkg'] as String, e['label'] as String? ?? e['pkg'] as String), icon: LucideIcons.trash2, kind: Kind.stop, wide: true, busy: busy),
            ])),
          ],
        ],
        if (stage != 'missing') StepLog('copy', widget.pkg, label: label),
      ],
    );
  }
}

Widget _text(BuildContext context, String s) => Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 0), child: Text(s, style: sans(13.5, c: context.t.dim)));

/// Leads to a clone that installs beside the original, for an app the owner may test.
class CloneLine extends StatelessWidget {
  const CloneLine(this.pkg, {super.key});
  final String pkg;
  @override
  Widget build(BuildContext context) => Line(
    icon: LucideIcons.copy, title: 'Clone beside the original', lines: 2, sub: 'A renamed copy installed next to the original, read like any other target',
    onTap: () => context.go(ClonePage(pkg)),
  );
}

/// A copy that installs beside the original under a new name, watched and read like any other target, with its own
/// data the owner can save and put back. The original and its private data are never touched.
class ClonePage extends StatefulWidget {
  const ClonePage(this.pkg, {super.key});
  final String pkg;
  @override
  State<ClonePage> createState() => _ClonePageState();
}

class _ClonePageState extends State<ClonePage> with WidgetsBindingObserver {
  Rec? r;
  String? broken, now;
  double? part;
  bool busy = false;
  List<Rec>? data;
  StreamSubscription? news;
  Map<String, Object> get args => {'pkg': widget.pkg};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    news = Phone.it.said.stream.listen((m) {
      if (m['new'] != 'clone' || m['pkg'] != widget.pkg || !mounted) return;
      if (m['done'] != true) { setState(() { now = m['now'] as String?; part = (m['part'] as num?)?.toDouble(); }); return; }
      if (m['why'] != null && m['ok'] != true) setState(() => broken = '${m['why']}');
      load();
    });
    load();
  }
  @override
  void dispose() { news?.cancel(); WidgetsBinding.instance.removeObserver(this); super.dispose(); }
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) { if (s == AppLifecycleState.resumed) { Phone.it.glance(); load(); } }

  Future<void> load() async {
    try {
      final was = r?['stage'], v = await Phone.row('clone.state', args);
      if (!mounted) return;
      setState(() { r = v; if (v?['busy'] != true) { now = null; part = null; } });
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
    final play = r!['play'] == true;
    var may = false, force = false;
    final ok = await sheet<bool>(context, 'Clone ${r!['label']} beside the original?', (c) => [StatefulBuilder(builder: (c, set) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (play) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 10), child: Note('Play protects this app, a clone won’t run. It opens Google Play’s licence page instead of the app. There’s no way round this.', state: 'stop')),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('Only test apps that are yours, or whose owner agreed, such as in a bug bounty. The original stays as it is. The clone starts with no data.', style: sans(14, c: c.t.dim))),
      Line(title: 'I may test this app', rule: false, end: Toggle(may, (v) => set(() => may = v), name: 'I may test this app'), onTap: () => set(() => may = !may)),
      if (play) Line(title: 'Make it anyway, for research', rule: false, end: Toggle(force, (v) => set(() => force = v), name: 'Make it anyway, for research'), onTap: () => set(() => force = !force)),
      Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 4), child: Row(spacing: 8, children: [Btn('Cancel', () => Navigator.pop(c, false), kind: Kind.outline, wide: true), Btn('Make it', may && (!play || force) ? () => Navigator.pop(c, true) : null, wide: true)])),
    ]))]);
    if (ok == true && mounted) await act('clone.make', {'may': true, if (play) 'force': true});
  }

  Future<void> browse() async {
    setState(() { busy = true; broken = null; });
    try {
      final v = await Phone.row('clone.browse', args);
      if (mounted) setState(() => data = [for (final i in (v?['items'] as List? ?? const [])) Rec.from(i as Map)]);
    } on PlatformException catch (e) { if (mounted) setState(() => broken = e.message ?? 'That didn’t work'); }
    if (mounted) setState(() => busy = false);
  }

  Future<void> save() async {
    setState(() { busy = true; broken = null; });
    try { final n = await Phone.ask<String>('clone.save', args); if (mounted && n != null) context.say('Saved to Downloads as $n'); }
    on PlatformException catch (e) { if (mounted) setState(() => broken = e.message ?? 'That didn’t work'); }
    if (mounted) setState(() => busy = false);
  }

  Future<void> restore() async {
    if (!await sure(context, 'Put data back into the clone?', 'Files in the archive you pick are written into the clone, replacing any with the same name. The original is not touched.', 'Pick a file') || !mounted) return;
    final uri = await Phone.ask<String>('pickFile', 'application/zip');
    if (uri != null && mounted) { await act('clone.restore', {'uri': uri}); if (mounted && broken == null) context.say('The data was put back'); }
  }

  Future<void> uninstall() async {
    if (await sure(context, 'Uninstall the clone?', 'Everything the clone keeps on this phone is deleted. The original and its data are not touched. Save the clone’s data first if you want to keep it.', 'Uninstall') && mounted) await act('clone.uninstall');
  }
  Future<void> drop() async {
    if (await sure(context, 'Delete the built files?', 'The clone on your phone, if installed, stays as it is.', 'Delete') && mounted) await act('clone.drop');
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t, r = this.r, stage = r?['stage'] as String?;
    if (r == null) return Page(title: 'Clone', children: [broken == null ? const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator())) : Note('$broken.', state: 'stop')]);
    final label = r['label'] as String? ?? widget.pkg, why = r['why'] as String?, clonePkg = r['clonePkg'] as String?;
    final making = r['busy'] == true || busy && now != null, allowed = r['allowed'] == true, but = [...?(r['but'] as List?)?.cast<String>()];
    final at = switch (stage) { 'made' => 2, 'on' => 3, _ => making ? 1 : 0 };
    Widget step(int n, String title, String sub) => Opacity(opacity: n > at + 1 ? .55 : 1, child: Line(lead: StepNumber(n, done: n <= at), title: title, sub: sub, lines: 3));
    return Page(
      title: 'Clone',
      bottom: making ? [Btn('Stop', () => Phone.ask('clone.stop', args), icon: LucideIcons.square, kind: Kind.stop, wide: true)] : switch (stage) {
        'none' when why == null => [Btn('Make the clone', make, icon: LucideIcons.copy, wide: true, busy: busy)],
        'made' => [allowed ? Btn('Install beside the original', () => act('clone.install'), icon: LucideIcons.packagePlus, wide: true, busy: busy) : Btn('Allow installing', () => act('clone.allow'), icon: LucideIcons.externalLink, wide: true)],
        'on' => [Btn('Uninstall the clone', uninstall, kind: Kind.outline, icon: LucideIcons.trash2, wide: true), Btn('Decrypt', () { Phone.it.set('target', clonePkg); context.go(const DecryptPage()); }, icon: LucideIcons.lockOpen, kind: Kind.read, wide: true)],
        _ => null,
      },
      children: [
        Line(lead: AppIcon(widget.pkg), title: label, sub: switch (stage) { 'on' => 'The clone is installed beside the original' , 'made' => 'The clone is built. The original is untouched.', 'taken' => 'Another app holds the clone’s name', _ => 'The original is installed' }, subColor: stage == 'on' ? t.ok : stage == 'taken' ? t.stop : null),
        if (broken != null) Note('$broken${broken!.endsWith('.') ? '' : '.'}', state: 'stop'),
        if (stage == 'none' && why != null) Empty(LucideIcons.shield, 'No clone of this app', '$why.'),
        if (stage == 'taken' && why != null) Empty(LucideIcons.shieldAlert, 'This isn’t your clone', why),
        if (stage == 'none' && why == null || at > 0) ...[
          step(1, 'Check', 'The clone keeps the app’s code, under a new package name, with every authority and permission renamed so it installs next to the original.'),
          step(2, 'Build and sign', making ? now ?? 'Working' : at > 1 ? 'Built as $clonePkg, signed with a test key that stays in this phone' : 'Renamed, set to accept your certificate, signed with a test key made on this phone'),
          if (making) LinearProgressIndicator(value: part, minHeight: 3, color: t.ink, backgroundColor: t.p3),
          step(3, 'Install beside the original', at > 2 ? 'Installed' : 'Both stay on the phone. Android asks you before it installs.'),
          () { final certOn = Phone.it.ca['installed'] == true; return Line(
            lead: StepNumber(4, done: certOn), lines: 3, title: 'Read it like any target',
            sub: certOn ? 'Pick the clone as a target and turn on decryption' : 'Install the Backchatter certificate, then pick the clone as a target',
            subColor: certOn ? null : t.wait,
            end: certOn ? null : Btn('Certificate', () => context.go(const CertificatePage()), kind: Kind.outline),
            onTap: certOn ? null : () => context.go(const CertificatePage()),
          ); }(),
        ],
        Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 0), child: Note('The original and its private data stay as they are. The clone starts empty: Android won’t move another app’s private data into a differently signed copy without root.', state: 'wait')),
        if (stage == 'on') ...[
          const Head('The clone’s own data'),
          _text(context, 'Browsing, saving and putting back the clone’s own data is coming in a later build. The clone itself, installed beside the original, is watched now and can be decrypted as a target.'),
        ],
        if (but.isNotEmpty) ...[const Head('Found in this app'), for (final b in but) Line(lead: Icon(LucideIcons.triangleAlert, size: 19, color: t.wait), title: b, lines: 4)],
        if (why == null && stage != 'none' || stage == 'on') ...[
          const Head('What often fails in a clone'),
          Line(icon: LucideIcons.userX, title: 'Signing in with Google, and push messages', lines: 3, sub: 'Google knows the app by its signature'),
          Line(icon: LucideIcons.badgeAlert, title: 'Apps that check their own signature', lines: 3, sub: 'Some stop, or hide parts'),
          Line(icon: LucideIcons.pin, title: 'Keys pinned in the code, and Flutter apps', lines: 3, sub: 'The code stays as it is, so these connections stay closed'),
        ],
        if (!making && stage != 'none' && stage != 'taken') ...[
          const Head('Built files'),
          Line(icon: LucideIcons.hardDrive, title: 'The clone, version ${r['version']}', sub: '${size(r['size'] as int)}, only inside Backchatter', end: Tap(LucideIcons.trash2, 'Delete the built files', drop)),
        ],
        StepLog('clone', widget.pkg, label: label),
      ],
    );
  }
}
