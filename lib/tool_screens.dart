import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import 'apps.dart';
import 'figures.dart';
import 'intercept.dart';
import 'phone.dart';
import 'previews.dart';
import 'tool_pages.dart';
import 'tools.dart';
import 'trackers.dart';
import 'traffic.dart' show ServerPage;
import 'ui.dart';
import 'words.dart';

/// Asks the phone, and shows its reason if it can't.
Future<T?> attempt<T>(BuildContext context, String what, [Object? args]) async {
  try { return await Phone.ask<T>(what, args); } on PlatformException catch (e) { if (context.mounted) context.say(e.message ?? 'It didn’t work'); return null; }
}

// ---------- honeypot ----------

const _traps = {2323: (LucideIcons.router, 'Router login'), 2222: (LucideIcons.terminal, 'Remote control (SSH)'), 8080: (LucideIcons.cctv, 'Camera page'), 1883: (LucideIcons.lightbulb, 'Smart home hub')};

/// What a visitor did, from the raw text it sent.
String visitWords(int port, String said) {
  final s = said.trim();
  if (s.isEmpty) return 'Looked, and sent nothing';
  final login = RegExp(r'authorization:\s*basic\s+([A-Za-z0-9+/=]+)', caseSensitive: false).firstMatch(s);
  if (login != null) { try { final p = utf8.decode(base64Decode(login[1]!)).split(':'); return 'Tried ${p.first} with the password ${p.skip(1).join(':')}'; } catch (_) {} }
  if (port == 2323) { final l = s.split('\n').map((x) => x.trim()).where((x) => x.isNotEmpty).toList(); return l.length > 1 ? 'Tried ${l[0]} with the password ${l[1]}' : 'Typed ${l[0]}'; }
  if (port == 8080) return 'Asked for ${s.split('\n').first.split(' ').skip(1).firstOrNull ?? 'a page'}';
  if (port == 2222) return 'Said it is ${s.split('\n').first}';
  return 'Sent ${s.split('\n').first}';
}

class HoneyPage extends StatefulWidget {
  const HoneyPage({super.key});
  @override
  State<HoneyPage> createState() => _HoneyPageState();
}

class _HoneyPageState extends State<HoneyPage> {
  List<Rec>? visits;
  Rec here = const {};
  @override
  void initState() { super.initState(); load(); Phone.it.about('runs').addListener(load); }
  @override
  void dispose() { Phone.it.about('runs').removeListener(load); super.dispose(); }
  Future<void> load() async { final v = await Phone.rows('visits', 'honey'), h = await Phone.row('here'); if (mounted) setState(() { visits = v; here = h ?? const {}; }); }

  /// The home network scan may know who has this address.
  String who(String ip) { final d = recs(Kit.it.data('home')['devices']).where((r) => r['ip'] == ip).firstOrNull; return d == null ? ip : '${d['name'] ?? d['kind']}'; }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Kit.it, builder: (context, _) {
    final t = context.t, on = Kit.it.guards.contains('honey'), up = {...?(here['listening'] as List?)?.cast<int>()}, l = visits ?? const [];
    String? d;
    return Page(title: 'Honeypot', refresh: load, children: [
      Line(title: 'Pretend to be open', sub: on ? 'Waiting for visitors' : 'Off', end: Toggle(on, (v) async { await Kit.it.guard(context, 'honey', v); await Future<void>.delayed(const Duration(milliseconds: 400)); await load(); }, name: 'Honeypot')),
      say(context, 'This phone offers fake services on your Wi-Fi. Nobody has a reason to open them, so every visit is something looking for a way in. Visitors never reach real data.', top: 10),
      if (here['wifi'] == false) const Note('Join a Wi-Fi first. Without one, nothing can reach the fake services.', state: 'wait'),
      Head('Visits', note: l.isEmpty ? null : '${l.length}'),
      for (final v in l) ...[
        if (day(v['at'] as int) != d) Padding(padding: const EdgeInsets.fromLTRB(16, 6, 16, 2), child: Text(d = day(v['at'] as int), style: sans(12.5, c: t.dim))),
        Line(
          lead: Icon(_traps[int.tryParse('${v['what']}')]?.$1 ?? LucideIcons.doorOpen, size: 20, color: t.stop), title: who('${v['who']}'), sub: visitWords(int.tryParse('${v['what']}') ?? 0, '${v['said'] ?? ''}'), lines: 1,
          end: figure(context, hm(v['at'] as int)), onTap: () => sheet(context, who('${v['who']}'), (c) => [
            Facts([('Address', '${v['who']}'), ('When', when(v['at'] as int)), ('Came to', '${_traps[int.tryParse('${v['what']}')]?.$2 ?? 'Port'}, port ${v['what']}')]),
            const Head('What it sent', top: 12), if ('${v['said'] ?? ''}'.trim().isEmpty) say(c, 'Nothing it sent can be read as text.', top: 0) else Code('${v['said']}'.trim()),
            say(c, 'If you don’t know this device, run a home network scan to find it, then change your Wi-Fi password.'),
          ]),
        ),
      ],
      if (visits != null && l.isEmpty) say(context, on ? 'No visits so far. Visitors show up here with what they tried.' : 'Turn it on, and visitors show up here with what they tried.', top: 0),
      const Head('What it pretends to be'),
      for (final MapEntry(key: p, value: (i, n)) in _traps.entries) Line(icon: i, title: n, sub: 'Port $p', end: Text(!on ? 'Off' : up.contains(p) ? 'Open' : 'Not open', style: sans(13.5, c: on && up.contains(p) ? t.ok : t.dim))),
      if (on && here['listening'] != null && up.length < 4) say(context, 'A door that isn’t open is being used by another app on this phone.'),
    ]);
  });
}

// ---------- planted files ----------

const _baits = [('passwords', LucideIcons.keyRound, 'A list of passwords', 'passwords-old.txt'), ('wallet', LucideIcons.wallet, 'A wallet recovery phrase', 'wallet-recovery.txt'), ('passport', LucideIcons.idCard, 'A copy of a passport', 'scan-passport.txt')];
IconData _bait(String n) => n.startsWith('pass') ? LucideIcons.keyRound : n.startsWith('wallet') ? LucideIcons.wallet : LucideIcons.idCard;

class FilesPage extends StatefulWidget {
  const FilesPage({super.key});
  @override
  State<FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<FilesPage> {
  List<Rec>? files;
  List<Rec> visits = const [];
  @override
  void initState() { super.initState(); load(); Phone.it.about('runs').addListener(load); }
  @override
  void dispose() { Phone.it.about('runs').removeListener(load); super.dispose(); }
  Future<void> load() async { final f = await Phone.rows('planted'), v = await Phone.rows('visits', 'files'); if (mounted) setState(() { files = f; visits = v; }); }

  void plant() => sheet(context, 'Plant a file in Downloads', (c) => [
    for (final (id, i, n, f) in _baits) Line(icon: i, title: n, sub: 'Named like $f', onTap: () async { Navigator.pop(c); final made = await attempt<String>(context, 'plant', id); await Kit.it.load(); await load(); if (made != null && mounted) context.say('Planted $made'); }),
    say(c, 'What’s inside is made up.'),
  ]);

  void show(Rec f) { final name = f['name'] as String, l = visits.where((v) => v['who'] == name).toList(); sheet(context, name, (c) => [
    Facts([('In', 'Downloads'), ('Planted', when(f['first'] as int))]),
    for (final v in l) Line(lead: Icon(LucideIcons.eye, size: 20, color: c.t.stop), title: '${cap('${v['what']}')} ${when(v['at'] as int).toLowerCase()}', sub: (v['said'] as String?)?.isNotEmpty == true ? '${Phone.it.name(v['said'] as String)} was the last app on the screen. That doesn’t prove it was the one.' : 'Android doesn’t say by which app', lines: 2),
    if (l.isEmpty) say(c, 'Nothing has opened it.'),
    Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 4), child: Row(children: [Btn('Remove the file', () async { Navigator.pop(c); await attempt<void>(context, 'unplant', name); await Kit.it.load(); await load(); }, kind: Kind.stop, icon: LucideIcons.trash2, wide: true)])),
  ]); }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Kit.it, builder: (context, _) {
    final l = files ?? const <Rec>[], on = Kit.it.guards.contains('files');
    return Page(title: 'Planted files', refresh: load, bottom: [Btn('Plant a file', plant, icon: LucideIcons.plus, wide: true)], children: [
      if (l.isNotEmpty) Line(title: 'Watch the files', sub: on ? 'You get a warning when one is opened' : 'Off, so nothing is noticed', end: Toggle(on, (v) => Kit.it.guard(context, 'files', v), name: 'Watch the files')),
      for (final f in l) Builder(builder: (context) {
        final v = visits.where((v) => v['who'] == f['name']).firstOrNull;
        return Line(lead: Icon(_bait(f['name'] as String), size: 20, color: v == null ? context.t.ink : context.t.stop), title: f['name'] as String, sub: v == null ? 'Untouched since ${when(f['first'] as int).toLowerCase()}' : '${cap('${v['what']}')} ${when(v['at'] as int).toLowerCase()}', subColor: v == null ? null : context.t.stop, onTap: () => show(f));
      }),
      if (files != null && l.isEmpty) Empty(LucideIcons.bird, 'No files planted', 'A planted file looks worth stealing. You never open it, so when something does, an app is going through your files.', action: 'Plant a file', onAction: plant)
      else if (l.isNotEmpty) say(context, 'These files only notice. They don’t stop anyone, and Android doesn’t say which app it was. Your own file manager or a backup app can set one off too.', top: 12),
    ]);
  });
}

// ---------- links ----------

/// What a code means when it isn't a web link, from its first word.
(String, String)? codeWords(String s) {
  final x = s.trim(), k = x.toLowerCase();
  String part(String n) => RegExp('(?:^|[;:])$n:((?:\\\\.|[^;\\\\])*)').firstMatch(x)?[1]?.replaceAllMapped(RegExp(r'\\(.)'), (m) => m[1]!) ?? '';
  if (k.startsWith('wifi:')) return ('Wi-Fi details', 'It joins the network “${part('S')}”${part('T').isEmpty || part('T') == 'nopass' ? ', which has no password' : ''}. Only use it if you know whose network it is.');
  if (k.startsWith('upi:')) return ('A payment', 'It asks you to pay. Check the name and the amount in your payment app. You never need to scan a code or enter your PIN to receive money.');
  if (k.startsWith('tel:')) return ('A phone number', 'It calls ${x.substring(4)}.');
  if (k.startsWith('sms:') || k.startsWith('smsto:')) return ('A text message', 'It prepares a message. Sending it may cost money.');
  if (k.startsWith('otpauth:')) return ('A login secret', 'It sets up login codes. Keep it to yourself.');
  if (k.startsWith('begin:vcard') || k.startsWith('mecard:')) return ('A contact', 'It adds someone to your contacts.');
  if (k.startsWith('intent:') || k.startsWith('market:')) return ('An app link', 'It opens an app or a store page on your phone.');
  return null;
}

class LinkPage extends StatefulWidget {
  const LinkPage({super.key, this.text = ''});
  final String text;
  @override
  State<LinkPage> createState() => _LinkPageState();
}

class _LinkPageState extends State<LinkPage> {
  late final c = TextEditingController(text: widget.text);
  Rec? r;
  bool looking = false;
  @override
  void initState() { super.initState(); if (widget.text.isEmpty) { Kit.it.load().then((_) { if (mounted && r == null) setState(() => r = Kit.it.last['link']); }); } }
  @override
  void dispose() { c.dispose(); super.dispose(); }

  Future<void> check() async {
    if (c.text.trim().isEmpty) return context.say('Paste a link first');
    FocusScope.of(context).unfocus();
    setState(() => r = null);
    final x = await Kit.it.run(context, 'link', args: {'url': c.text});
    if (mounted) setState(() => r = x);
  }

  Future<void> picture() async {
    final u = await attempt<String>(context, 'pickFile', 'image/*');
    if (u == null || !mounted) return;
    setState(() => looking = true);
    final s = await attempt<String>(context, 'qr', u);
    if (mounted) setState(() { looking = false; if (s != null) { c.text = s; r = null; } });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Kit.it, builder: (context, _) {
    final t = context.t, busy = Kit.it.busy['link'], d = Rec.from(r?['data'] as Map? ?? const {}), hops = recs(busy != null ? busy['hops'] : d['hops']), signs = recs(d['signs']), state = r?['state'] as String?;
    final code = busy == null && hops.isEmpty ? codeWords(c.text) : null;
    return Page(
      title: 'Links and QR', actions: [
        Tap(LucideIcons.clipboardPaste, 'Paste', () async { final p = await Clipboard.getData('text/plain'); if (p?.text != null && mounted) setState(() { c.text = p!.text!; r = null; }); }),
        Tap(LucideIcons.scanQrCode, 'QR code from a picture', looking ? null : picture),
      ],
      bottom: [Btn(busy == null ? 'Check' : 'Stop', busy == null ? check : () => Phone.ask('stop', 'link'), icon: busy == null ? LucideIcons.search : LucideIcons.square, kind: busy == null ? Kind.solid : Kind.stop, wide: true)],
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(12, 4, 12, 4), child: Field(controller: c, data: true, lines: 4, hint: 'Paste a link', onChanged: (_) => setState(() => r = null))),
        if (looking) const LinearProgressIndicator(minHeight: 2),
        if (busy != null) say(context, '${busy['now'] ?? 'Looking'}'),
        if (code != null) ...[Head(code.$1, top: 12), say(context, code.$2, top: 0)],
        if (busy == null && r != null && (code == null || hops.isNotEmpty)) Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 2), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(r!['result'] as String, style: sans(21, w: 600, c: state == 'ok' || state == 'none' ? t.ink : t.state(state!))),
          if (c.text.trim().isEmpty || ago(r!['at'] as int) != 'Just now') Text('${d['url']}, ${ago(r!['at'] as int).toLowerCase()}', maxLines: 2, overflow: TextOverflow.ellipsis, style: sans(13, c: t.dim)),
          if (d['host'] != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text.rich(TextSpan(text: 'It ends at ', children: [TextSpan(text: '${d['host']}', style: mono(15, w: 600, c: t.ink))]), style: sans(15, c: t.ink))),
        ])),
        if (busy == null) for (final s in signs) if (!'${s['text']}'.startsWith('It ends at')) sign(context, s['state'] as String, s['text'] as String),
        if (hops.isNotEmpty) const Head('The way there', top: 16),
        for (final (i, h) in hops.indexed) _Hop(i, h, last: i == hops.length - 1, busy: busy != null),
        if (busy == null && hops.isNotEmpty) ...[
          say(context, 'Your phone opened each step without cookies and ran nothing on it. The sites could see your internet address.'),
          Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: Row(children: [Btn('Copy the last address', () { Clipboard.setData(ClipboardData(text: '${d['end']}')); context.say('Copied'); }, kind: Kind.outline, icon: LucideIcons.copy, wide: true)])),
        ],
        if (r == null && busy == null && code == null) Empty(LucideIcons.link, 'Where does it lead?', 'Paste a link, share one to Backchatter from another app, or pick a picture with a QR code. You see every stop before you open it.', action: 'Pick a picture', onAction: picture),
      ],
    );
  });
}

class _Hop extends StatelessWidget {
  const _Hop(this.i, this.h, {required this.last, required this.busy});
  final int i;
  final Rec h;
  final bool last, busy;
  @override
  Widget build(BuildContext context) {
    final t = context.t, code = h['code'] as int? ?? 0, u = Uri.tryParse('${h['url']}');
    final words = h['note'] as String? ?? (!last ? 'Passes you on' : busy ? 'Passes you on' : code == 200 ? 'The page opens' : code == 404 ? 'The page doesn’t exist' : code == 401 || code == 403 ? 'It refuses to show the page' : code >= 500 ? 'The server has a fault' : 'Answers with code $code');
    final k = code == 0 ? t.stop : last && !busy ? t.ink : t.dim;
    return InkWell(
      onLongPress: () { Clipboard.setData(ClipboardData(text: '${h['url']}')); context.say('Copied'); },
      child: Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(width: 26, child: Column(children: [
          Container(width: 26, height: 26, alignment: Alignment.center, decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: k, width: 1.5)), child: Text('${i + 1}', textScaler: TextScaler.noScaling, style: sans(12.5, w: 600, c: k, h: 1))),
          if (!last) Expanded(child: Container(width: 1.5, color: t.p3)),
        ])),
        const SizedBox(width: 12),
        Expanded(child: Padding(padding: const EdgeInsets.only(bottom: 14, top: 2), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(u?.host ?? '${h['url']}', style: mono(14, w: 600, c: t.ink)),
          if (u != null && (u.path.length > 1 || u.hasQuery)) Text('${u.path}${u.hasQuery ? '?${u.query}' : ''}', maxLines: 2, overflow: TextOverflow.ellipsis, style: mono(12.5, c: t.dim)),
          Text(words, style: sans(13, c: code == 0 ? t.stop : t.dim)),
        ]))),
      ]))),
    );
  }
}

// ---------- notifications ----------

class NoticesPage extends StatefulWidget {
  const NoticesPage({super.key});
  @override
  State<NoticesPage> createState() => _NoticesPageState();
}

class _NoticesPageState extends State<NoticesPage> with WidgetsBindingObserver {
  Rec? r;
  @override
  void initState() { super.initState(); WidgetsBinding.instance.addObserver(this); load(); }
  @override
  void dispose() { WidgetsBinding.instance.removeObserver(this); super.dispose(); }
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) { if (s == AppLifecycleState.resumed) load(); }
  Future<void> load() async { final x = await Phone.row('notices'); if (mounted) setState(() => r = x); }
  void open() => Phone.ask('settings', 'android.settings.ACTION_NOTIFICATION_LISTENER_SETTINGS');

  @override
  Widget build(BuildContext context) {
    final t = context.t, on = r?['on'] == true, apps = recs(r?['apps']), times = [...?(r?['times'] as List?)?.cast<int>()];
    final hours = List.filled(24, 0); var today = 0, night = 0;
    for (final x in times) { final h = at(x).hour; hours[h]++; if (h < 6) night++; if (day(x) == 'Today') today++; }
    final top = hours.indexed.reduce((a, b) => b.$2 > a.$2 ? b : a);
    return Page(title: 'Notifications', refresh: load, children: [
      if (r != null && !on) ...[
        Empty(LucideIcons.bellRing, 'Not counting yet', 'Android has to allow it first. Backchatter then counts which app notifies you, and when. It never keeps what a notification says.', action: 'Open the setting', onAction: open),
        Note('If Android calls it a restricted setting, open Backchatter’s app info, tap the three dots at the top and choose Allow restricted settings. Then try again.', action: 'App info', onAction: () => Phone.ask('settings', 'app:app.backchatter')),
      ],
      if (on && times.isEmpty) const Empty(LucideIcons.bellRing, 'Counting from now on', 'Notifications show up here by app and by hour as they come.'),
      if (times.isNotEmpty) ...[
        Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 0), child: Semantics(label: 'Notifications by hour, most at ${top.$1}:00', child: LayoutBuilder(builder: (_, b) => HoursFigure(hours, width: b.maxWidth, height: 120)))),
        Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 4), child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [for (final h in const ['0:00', '6:00', '12:00', '18:00', '24:00']) Text(h, style: sans(12, c: t.dim))])),
        say(context, 'The last 7 days by hour of the day. Most come around ${top.$1}:00.', top: 0),
        Totals([('Today', '$today'), ('7 days', '${times.length}'), ('Midnight to 6', '$night')]),
        const Head('By app', top: 8),
        for (final a in apps) Line(lead: AppIcon(a['pkg'] as String), title: Phone.it.name(a['pkg'] as String), sub: '${(a['loud'] as int? ?? 0) == 0 ? 'All silent' : a['loud'] == a['n'] ? 'All with sound' : '${a['loud']} with sound'}, last ${when(a['at'] as int).toLowerCase()}', end: figure(context, '${a['n']}'), onTap: () => context.go(AppPage(a['pkg'] as String))),
        say(context, 'Only the app and the time are kept, never the words.'),
      ],
    ]);
  }
}

// ---------- package ----------

class InspectPage extends StatefulWidget {
  const InspectPage({super.key, this.pkg});
  final String? pkg;
  @override
  State<InspectPage> createState() => _InspectPageState();
}

class _InspectPageState extends State<InspectPage> {
  int tab = 0;
  Rec? r;
  @override
  void initState() {
    super.initState();
    Kit.it.load().then((_) {
      if (!mounted) return;
      final last = Kit.it.last['inspect'];
      if (widget.pkg == null || Kit.it.data('inspect')['pkg'] == widget.pkg && Kit.it.data('inspect')['installed'] == true) { setState(() => r = last); } else { look({'pkg': widget.pkg}); }
    });
  }

  Future<void> look(Rec args) async {
    if (Kit.it.busy.containsKey('inspect')) return context.say('It’s still looking at another app');
    setState(() { r = null; tab = 0; });
    final x = await Kit.it.run(context, 'inspect', args: args);
    if (mounted) setState(() => r = x);
  }
  Future<void> app() async { final p = await context.go<String>(const PickApp()); if (p != null && mounted) await look({'pkg': p}); }
  Future<void> file() async {
    final u = await attempt<String>(context, 'pickFile', 'application/vnd.android.package-archive application/octet-stream application/zip');
    if (u != null && mounted) await look({'uri': u});
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Kit.it, builder: (context, _) {
    final t = context.t, busy = Kit.it.busy['inspect'], d = busy != null ? const <String, dynamic>{} : Rec.from(r?['data'] as Map? ?? const {}), has = d['pkg'] != null;
    List<String> l(String k) => [...?(d[k] as List?)?.cast<String>()];
    final notes = recs(d['notes']), doors = l('doors'), track = l('trackers'), hosts = l('hosts')..sort((a, b) => (tracker(a) == null ? 1 : 0) - (tracker(b) == null ? 1 : 0)), libs = l('libs');
    return Page(
      title: 'Package',
      tabs: has ? Tabs([('Overview', null), ('Permissions', l('permissions').length), ('Trackers', track.length), ('Doors', doors.length), ('Servers', hosts.length), ('Libraries', libs.length)], tab, (i) => setState(() => tab = i)) : null,
      bottom: busy != null ? [Btn('Stop', () => Phone.ask('stop', 'inspect'), icon: LucideIcons.square, kind: Kind.stop, wide: true)] : [Btn('A file', file, icon: LucideIcons.fileDown, kind: Kind.outline, wide: true), Btn('An app', app, icon: LucideIcons.layoutGrid, wide: true)],
      children: [
        if (busy != null) ...[LinearProgressIndicator(value: (busy['part'] as num?)?.toDouble(), minHeight: 3, color: t.ink, backgroundColor: t.p3), say(context, 'Reading the app’s code. Large apps take up to a minute.', top: 12)],
        if (!has && busy == null) const Empty(LucideIcons.packageOpen, 'Look inside an app', 'Pick an app you have, or an APK file you haven’t installed yet. Nothing in it is run.'),
        if (has) ...switch (tab) {
          0 => [
            Line(lead: AppIcon(d['installed'] == true ? d['pkg'] as String : 'android'), title: '${d['label']} ${d['version'] ?? ''}', sub: d['installed'] == true ? '${ago(r!['at'] as int)}, ${size(d['size'] as num)}' : 'A file, not installed. ${size(d['size'] as num)}', onTap: d['installed'] == true ? () => context.go(AppPage(d['pkg'] as String)) : null),
            Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 4), child: Text(notes.isEmpty ? 'Nothing odd found' : many(notes.length, 'thing to know', 'things to know'), style: sans(21, w: 600, c: t.ink))),
            for (final n in notes) Line(lead: Icon(n['state'] == 'none' ? LucideIcons.info : mark(n['state'] as String), size: 19, color: t.state(n['state'] as String)), title: n['text'] as String, lines: 3, onTap: n['state'] == 'leak' ? () => setState(() => tab = 2) : '${n['text']}'.startsWith('Asks for') ? () => setState(() => tab = 1) : null),
            const Head('Who made it'),
            Facts([('Package', d['pkg'] as String), ('Signed by', d['signer'] as String?), ('Signing key', d['sha'] as String?), ('File', d['file'] as String?), ('Built for', 'Android API ${d['target']}, from ${d['min']}')]),
            say(context, 'Anyone can write any name into a signature. To be sure, compare the signing key with the one the maker publishes. Hold a value to copy it.'),
          ],
          1 => [
            if (l('strong').isNotEmpty) const Head('Far-reaching', top: 12),
            for (final s in l('strong')) Line(lead: Icon(LucideIcons.circleAlert, size: 19, color: t.wait), title: s, lines: 2),
            if (l('permissions').isEmpty) const Empty(LucideIcons.shieldCheck, 'It asks for nothing', 'This app asks for no permission at all.') else const Head('Everything it asks for'),
            for (final p in l('permissions')) Line(title: p.split('.').last, sub: p, data: true),
          ],
          2 => [
            for (final s in track) Line(lead: Icon(LucideIcons.eye, size: 20, color: t.leak), title: s, sub: 'Its code is built in'),
            if (track.isEmpty) const Empty(LucideIcons.eyeOff, 'No known trackers', 'None of the 40 tracking companies this looks for is inside. Hidden or new ones can be missed.') else say(context, 'Built-in code isn’t always used. Under Traffic you see what the app really contacts.'),
          ],
          3 => [
            if (doors.isNotEmpty) say(context, 'Other apps on this phone can open these without any permission. Many are normal, such as the start screen.', top: 12),
            for (final s in doors) Line(icon: s.startsWith('Data') ? LucideIcons.database : s.startsWith('Screen') ? LucideIcons.appWindow : s.startsWith('Service') ? LucideIcons.cog : LucideIcons.bell, title: s.substring(s.indexOf(': ') + 2), data: true, lines: 2, sub: switch (s.split(':').first) { 'Screen' => 'A screen', 'Service' => 'Work in the background', 'Receiver' => 'Reacts to messages', _ => 'Shares data' }),
            if (doors.isEmpty) const Empty(LucideIcons.doorClosed, 'No open doors', 'Other apps can’t reach into this one.'),
          ],
          4 => [
            if (hosts.isNotEmpty) say(context, 'Addresses written in its code. It may never contact some of them.', top: 12),
            for (final h in hosts) Line(data: true, title: h, sub: tracker(h) == null ? null : '${tracker(h)}, tracker', subColor: t.leak, icon: tracker(h) == null ? LucideIcons.server : LucideIcons.eye, onTap: () => context.go(ServerPage(h))),
            if (hosts.isEmpty) const Empty(LucideIcons.server, 'No addresses found', 'No web address stands in its code as plain text.'),
          ],
          _ => [
            if (libs.isNotEmpty) say(context, 'Parts written for the processor. The name in brackets is the processor type.', top: 12),
            for (final s in libs) Line(data: true, title: s),
            if (libs.isEmpty) const Empty(LucideIcons.cpu, 'No libraries', 'This app brings no parts written for the processor.'),
          ],
        },
      ],
    );
  });
}

/// Picks one installed app, and returns its package name.
class PickApp extends StatefulWidget {
  const PickApp({super.key});
  @override
  State<PickApp> createState() => _PickAppState();
}

class _PickAppState extends State<PickApp> {
  String find = '';
  @override
  Widget build(BuildContext context) {
    final l = Phone.it.apps.where((a) => a.real && !a.removed && (find.isEmpty ? !a.system : a.label.toLowerCase().contains(find) || a.pkg.contains(find))).toList()..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    return Page(title: 'Pick an app', children: [
      Padding(padding: const EdgeInsets.fromLTRB(12, 4, 12, 4), child: Field(hint: 'Find an app, system ones too', icon: LucideIcons.search, onChanged: (v) => setState(() => find = v.trim().toLowerCase()))),
      for (final a in l) Line(key: ValueKey(a.pkg), lead: AppIcon(a.pkg), title: a.label, sub: a.pkg, onTap: () => Navigator.pop(context, a.pkg)),
      if (l.isEmpty) Empty(LucideIcons.searchX, 'No app here', find.isEmpty ? 'The app list is still loading.' : 'Nothing matches “$find”.'),
    ]);
  }
}

// ---------- quarantine ----------

class QuarantinePage extends StatefulWidget {
  const QuarantinePage({super.key});
  @override
  State<QuarantinePage> createState() => _QuarantinePageState();
}

class _QuarantinePageState extends State<QuarantinePage> {
  Rec? here;
  @override
  void initState() { super.initState(); Phone.row('here').then((r) { if (mounted) setState(() => here = r); }); }
  @override
  Widget build(BuildContext context) {
    final sdk = here?['android'] as int?, can = sdk == null || sdk >= 35;
    Widget step(int n, String title, String sub) => Line(lead: Text('$n', style: sans(15, w: 600, c: context.t.dim)), title: title, sub: sub, lines: 2);
    return Page(title: 'Quarantine', bottom: can ? [Btn('Open Android’s settings', () async { if (await Phone.ask<bool>('settings', 'android.settings.SECURITY_SETTINGS') != true && context.mounted) context.say('Open Android’s settings and search for Private space'); }, icon: LucideIcons.settings, wide: true)] : null, children: [
      say(context, 'Android can keep an app in a space of its own, called Private space. The app there can’t see your contacts, photos or other apps, and it stops completely while the space is locked.', top: 4),
      if (!can) Note('Private space needs Android 15 or newer. This phone has Android ${here!['release']}, so the best you can do here is not to install the app.', state: 'wait')
      else const Note('A normal app can’t make this space or move apps into it. Only you can, in Android’s settings. It needs Android 15 or newer.'),
      if (can) ...[
        const Head('How to do it'),
        step(1, 'Open Security and privacy', 'The button below goes there'),
        step(2, 'Tap Private space and set it up', 'Some phones list it under Privacy, or only find it by search'),
        step(3, 'Install the app again inside it', 'Open the space at the bottom of the app list. The app starts empty there'),
        step(4, 'Uninstall the copy outside', 'Or it still sees everything it saw before'),
        const Head('Good to know'),
        const Line(icon: LucideIcons.eyeOff, title: 'Backchatter doesn’t see inside', sub: 'Apps in there are missing from your records', lines: 2),
        const Line(icon: LucideIcons.lock, title: 'Lock it after use', sub: 'While it’s locked, the app can’t run or notify you', lines: 2),
        const Line(icon: LucideIcons.wifi, title: 'It still uses your network', sub: 'The app can reach the internet and your home network while it’s open', lines: 2),
      ],
    ]);
  }
}
