import 'dart:async';

import 'package:flutter/services.dart';

import 'cert.dart';
import 'figures.dart';
import 'phone.dart';
import 'steps.dart';
import 'testcopy.dart';
import 'ui.dart';
import 'words.dart';

List<Rec> _recs(Object? l) => [for (final x in l as List? ?? const []) Rec.from(x as Map)];
List<String> _words(Object? l) => [...?(l as List?)?.cast<String>()];

/// Runs something on the phone, and says why when it can’t.
Future<T?> tryIt<T>(BuildContext context, String what, [Object? args]) async {
  try { return await Phone.ask<T>(what, args); } on PlatformException catch (e) { if (context.mounted) context.say(e.message ?? 'That didn’t work'); return null; }
}

/// How long a certificate still counts, and how serious that is.
(String, String?) ends(int to) {
  final left = (to - DateTime.now().millisecondsSinceEpoch) / 86400000;
  return left < 0 ? ('Ended ${day(to)}', 'stop') : left < 1 ? ('Ends today', 'stop') : ('Ends in ${many(left.floor(), 'day')}', left < 14 ? 'wait' : null);
}

/// An app's certificates: what its servers show, what it brings along, and what it accepts.
class CertsPage extends StatefulWidget {
  const CertsPage(this.pkg, {super.key});
  final String pkg;
  @override
  State<CertsPage> createState() => _CertsPageState();
}

class _CertsPageState extends State<CertsPage> {
  Rec? r, inside;
  String? broken;
  int tab = 0;
  bool busy = false;
  (int, int)? far;
  StreamSubscription? news;

  @override
  void initState() {
    super.initState();
    news = Phone.it.said.stream.listen((m) { if (m['new'] == 'certs' && m['pkg'] == widget.pkg && mounted) setState(() => far = (m['done'] as int, m['of'] as int)); });
    load().then((_) => look());
  }
  @override
  void dispose() { news?.cancel(); super.dispose(); }

  Future<void> load() async {
    try { final v = await Phone.row('certs.app', widget.pkg); if (mounted) setState(() => r = v); }
    on PlatformException catch (e) { if (mounted) setState(() => broken = e.message ?? 'This app can’t be read'); }
  }
  /// Reading the code takes a while for a large app, so the page is there before it.
  Future<void> look() async {
    if (broken != null) return;
    try { final v = await Phone.row('certs.inside', widget.pkg); if (mounted) { setState(() => inside = v); await load(); } }
    on PlatformException catch (e) { if (mounted) setState(() => inside = {'broken': e.message ?? 'Its files can’t be read'}); }
  }
  Future<void> all() async {
    setState(() { busy = true; far = null; });
    final v = await tryIt<Map>(context, 'certs.fetch', {'pkg': widget.pkg});
    await load();
    if (!mounted) return;
    setState(() => busy = false);
    if (v != null && v['ok'] != v['of']) context.say('${v['ok']} of ${v['of']} servers showed a certificate');
  }

  @override
  Widget build(BuildContext context) {
    final r = this.r, t = context.t, i = inside;
    if (r == null) return Page(title: 'Certificates', children: [broken == null ? const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator())) : Empty(LucideIcons.packageX, 'Nothing to read', '$broken.')]);
    final servers = _recs(r['servers']), files = _recs(i?['files']), domains = _recs(r['domains']);
    return Page(
      title: 'Certificates', refresh: load,
      tabs: Tabs([('Servers', servers.length), ('In the app', i == null ? null : files.length), ('What it accepts', null)], tab, (v) => setState(() => tab = v)),
      bottom: tab == 0 && servers.isNotEmpty ? [Btn(busy ? far == null ? 'Asking the servers' : '${far!.$1} of ${far!.$2}' : 'Get all certificates', all, icon: LucideIcons.download, wide: true, busy: busy)] : null,
      children: switch (tab) {
        0 => [
          Verdict(widget.pkg, Rec.from(r['says'] as Map), reading: i == null),
          if ((r['says'] as Map)['copy'] != null) CopyLine(widget.pkg, on: (r['says'] as Map)['copy'] == 'on', then: load),
          if (servers.isNotEmpty) const Head('Servers it contacted', top: 14),
          if (servers.isNotEmpty) _say(context, 'These are the certificates the servers showed. Use them to check pins, who issued each one, when it expires, and whether it can be intercepted. Each is public and holds no private key, so it can’t decrypt traffic by itself.'),
          for (final s in servers) _server(s),
          if (servers.isEmpty) const Empty(LucideIcons.server, 'No servers yet', 'Servers are listed once the app contacts them while watching is on. Then you can get their certificates here.'),
        ],
        1 => [
          if (i == null) const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator())),
          if (i?['broken'] != null) Note('${i!['broken']}.', state: 'stop'),
          if (i != null && i['broken'] == null) ...[
            Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 0), child: Align(alignment: Alignment.centerLeft, child: Btn('Deep search by content', () => context.go(HuntPage(widget.pkg)), icon: LucideIcons.search, kind: Kind.outline))),
            const Head('Signed by', top: 14),
            for (final x in _recs(i['signer'])) CertLine(x, icon: LucideIcons.penLine, sub: 'Only its owner can publish updates'),
            for (final x in _recs(i['older'])) CertLine(x, icon: LucideIcons.history, sub: 'An earlier key of the same maker'),
            const Head('Certificate files'),
            for (final x in files)
              if (x['replaced'] == true)
                Line(icon: LucideIcons.badgeAlert, title: x['name'] as String, subColor: t.wait, lines: 3, sub: 'An older certificate, replaced. You can remove it on the Backchatter certificate page.', onTap: () => context.go(const CertificatePage()))
              else
                CertLine(x, sub: x['file'] as String),
            if (files.isEmpty) _say(context, 'None. This app brings no certificates of its own.'),
            if (_words(i['stores']).isNotEmpty) ...[const Head('Key stores'), _say(context, 'These files hold keys behind a password. They’re listed by name only.'), for (final s in _words(i['stores'])) Line(icon: LucideIcons.fileKey, title: s, data: true)],
            const Head('Pinned keys in its code'),
            if (_words(i['pins']).isEmpty) _say(context, 'None found. Keys hidden or put together while it runs don’t show here.'),
            for (final s in _words(i['pins'])) Line(icon: LucideIcons.pin, title: s.replaceFirst('sha256/', ''), data: true, lines: 2, end: Icon(LucideIcons.copy, size: 17, color: t.faint), onTap: () => _copy(context, s)),
          ],
        ],
        _ => [
          _say(context, r['given'] == true ? 'The app’s own security settings say which certificates it accepts.' : 'The app has no security settings of its own, so Android’s usual rules count.', top: 12),
          const Head('Every server', top: 14), _scope(Rec.from(r['base'] as Map)),
          for (final d in domains) ...[
            Padding(padding: const EdgeInsets.fromLTRB(16, 22, 16, 6), child: Text([for (final n in _recs(d['names'])) '${n['name']}${n['sub'] == true ? ' and below' : ''}'].join(', '), style: mono(14, w: 600, c: t.ink))),
            _scope(d),
          ],
        ],
      },
    );
  }

  Widget _server(Rec s) {
    final t = context.t, host = s['host'] as String, x = s['cert'] == null ? null : Rec.from(s['cert'] as Map);
    final (left, state) = x == null ? ('', null) : ends(x['to'] as int);
    final recent = (s['changed'] as int? ?? 0) > DateTime.now().millisecondsSinceEpoch - 7 * 86400000, why = s['why'] as String?;
    return Line(
      data: true, title: host, lines: 1,
      sub: x == null ? 'Tap to get its certificate' : why != null ? '$why. ${x['by']}' : recent && s['moved'] == 'issuer' ? 'Now issued by ${x['by']}, another than before' : '${x['by']}. $left${recent ? ', renewed' : ''}',
      subColor: why != null ? t.stop : recent && s['moved'] == 'issuer' ? t.wait : state == null ? null : t.state(state),
      icon: x == null ? LucideIcons.server : why != null ? LucideIcons.shieldAlert : LucideIcons.shieldCheck,
      onTap: () async { await context.go(ServerCertPage(widget.pkg, host)); load(); },
    );
  }

  Widget _scope(Rec s) {
    final own = _words(s['trusts']), until = s['until'] as int?, pins = _words(s['pins']), over = until != null && until < DateTime.now().millisecondsSinceEpoch;
    return Column(children: [
      Line(icon: LucideIcons.shieldCheck, title: own.isEmpty ? 'Accepts no certificate' : [if (own.contains('system')) 'Android’s certificates', if (own.contains('user')) 'certificates you add', for (final o in own) if (o != 'system' && o != 'user') 'its own “$o”'].join(', ').replaceFirstMapped(RegExp('^.'), (m) => m[0]!.toUpperCase()), lines: 3, sub: s['reads'] == true ? 'Yours counts here' : 'Yours doesn’t count here'),
      Line(icon: LucideIcons.lock, title: s['clear'] == true ? 'May connect without encryption' : 'Only connects with encryption', subColor: null),
      if (pins.isNotEmpty) Line(icon: LucideIcons.pin, title: '${many(pins.length, 'pinned key')}${over ? ', no longer used' : ''}', sub: until == null ? 'The server must use one of these' : over ? 'Ended ${day(until)}' : 'Until ${day(until)}', onTap: () => sheet(context, 'Pinned keys', (_) => [Facts([for (final (i, p) in pins.indexed) ('Key ${i + 1}', p)])])),
    ]);
  }
}

Widget _say(BuildContext context, String s, {double top = 0}) => Padding(padding: EdgeInsets.fromLTRB(16, top, 16, 8), child: Text(s, style: sans(13.5, c: context.t.dim)));
void _copy(BuildContext context, String s) { Clipboard.setData(ClipboardData(text: s)); context.say('Copied'); }

/// Whether this app can be decrypted, said before anyone tries.
class Verdict extends StatelessWidget {
  const Verdict(this.pkg, this.says, {super.key, this.reading = false});
  final String pkg;
  final Rec says;
  final bool reading;
  @override
  Widget build(BuildContext context) {
    final t = context.t, can = says['can'], but = _words(says['but']);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          AppIcon(pkg, size: 36), const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(says['title'] as String, style: sans(17, w: 600, c: t.ink)), const SizedBox(height: 2),
            Text('${says['why']}.', style: sans(13.5, c: t.dim)),
          ])),
          const SizedBox(width: 10), Icon(can == 'yes' ? LucideIcons.lockOpen : can == 'no' ? LucideIcons.lock : LucideIcons.shield, size: 20, color: can == 'yes' ? but.isEmpty ? t.ok : t.wait : t.dim),
        ]),
        for (final b in but) Padding(padding: const EdgeInsets.only(top: 8), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(top: 2, left: 10, right: 22), child: Icon(LucideIcons.pin, size: 15, color: t.wait)), Expanded(child: Text(b, style: sans(13.5, c: t.ink))),
        ])),
        if (reading) Padding(padding: const EdgeInsets.only(top: 8, left: 48), child: Text('Still reading its code for pinned keys', style: sans(12.5, c: t.faint))),
      ]),
    );
  }
}

class CertLine extends StatelessWidget {
  const CertLine(this.x, {super.key, this.icon = LucideIcons.fileBadge, this.sub});
  final Rec x;
  final IconData icon;
  final String? sub;
  @override
  Widget build(BuildContext context) => Line(icon: icon, title: x['name'] as String, sub: sub ?? '${ends(x['to'] as int).$1}, from ${x['by']}', onTap: () => context.go(CertPage(x)));
}

List<(String, String?)> _facts(Rec x) => [
  ('Made out to', x['subject'] as String), ('Issued by', x['self'] == true ? 'Itself' : x['issuer'] as String), ('From', when(x['from'] as int)), ('Until', when(x['to'] as int)),
  ('Key', x['key'] as String), ('Signature', x['signed'] as String), ('Serial', x['serial'] as String), ('SHA-256', x['sha'] as String), ('Key pin', x['pin'] as String),
];

Widget _names(BuildContext context, Rec x) {
  final n = _words(x['names']);
  return n.isEmpty ? const SizedBox() : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Head('Good for ${many(n.length, 'name')}'),
    Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: SelectableText(n.join('\n'), style: mono(13.5, c: context.t.ink))),
  ]);
}

Future<void> savePem(BuildContext context, String name, String pem) async {
  final f = await tryIt<String>(context, 'certs.save', {'name': name, 'pem': pem});
  if (f != null && context.mounted) context.say('Saved to Downloads as $f');
}

/// One certificate in full.
class CertPage extends StatelessWidget {
  const CertPage(this.x, {super.key});
  final Rec x;
  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final (left, state) = ends(x['to'] as int);
    return Page(
      title: 'Certificate',
      bottom: [
        Btn('Copy', () => _copy(context, x['pem'] as String), icon: LucideIcons.copy, kind: Kind.outline, wide: true),
        Btn('Save as .pem', () => savePem(context, x['name'] as String, x['pem'] as String), icon: LucideIcons.download, wide: true),
      ],
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 2), child: Text(x['name'] as String, style: sans(18, w: 600, c: t.ink))),
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 10), child: Text('${x['self'] == true ? 'Signed by itself' : 'Issued by ${x['by']}'}. $left.', style: sans(13.5, c: state == null ? t.dim : t.state(state)))),
        Facts(_facts(x)), _names(context, x),
      ],
    );
  }
}

/// The certificate a server shows right now, and how it got there.
class ServerCertPage extends StatefulWidget {
  const ServerCertPage(this.pkg, this.host, {super.key});
  final String pkg, host;
  @override
  State<ServerCertPage> createState() => _ServerCertPageState();
}

class _ServerCertPageState extends State<ServerCertPage> {
  Rec? r;
  String? broken;
  bool busy = true;
  @override
  void initState() { super.initState(); load().then((_) { if (r?['chain'] == null) get(); }); }
  Map<String, String> get args => {'pkg': widget.pkg, 'host': widget.host};
  Future<void> load() async {
    try { final v = await Phone.row('certs.server', args); if (mounted) setState(() { r = v; busy = false; }); }
    on PlatformException catch (e) { if (mounted) setState(() { broken = e.message; busy = false; }); }
  }
  Future<void> get() async {
    if (!mounted) return;
    setState(() { busy = true; broken = null; });
    try { await Phone.ask('certs.fetch', args); await load(); }
    on PlatformException catch (e) { if (mounted) setState(() { broken = e.message ?? 'That didn’t work'; busy = false; }); }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t, r = this.r, l = _recs(r?['chain']), x = l.firstOrNull, why = r?['why'] as String?, pin = r?['pin'], code = r?['code'], changed = r?['changed'] as int?, was = r?['was'] == null ? null : Rec.from(r!['was'] as Map);
    final pem = [for (final c in l) c['pem'] as String].join();
    Widget fact(IconData i, String title, String? sub, String? state) => Line(lead: Icon(i, size: 20, color: state == null ? t.dim : t.state(state)), title: title, sub: sub, lines: 2);
    return Page(
      title: 'Server certificate', refresh: get,
      bottom: [
        Btn('Get again', get, kind: Kind.outline, icon: LucideIcons.refreshCw, wide: true, busy: busy),
        if (x != null) Btn('Save', () => savePem(context, widget.host, pem), icon: LucideIcons.download, wide: true),
      ],
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 8), child: SelectableText(widget.host, style: mono(18, w: 600, c: t.ink))),
        if (broken != null) Note('$broken.', state: 'stop'),
        if (x == null && !busy && broken == null) const Empty(LucideIcons.fileBadge, 'No certificate yet', 'Get it to see who issued it and how long it counts.'),
        if (x == null && busy) _say(context, 'Connecting to the server once to read its certificate. Nothing else is sent.'),
        if (x != null) ...[
          why == null ? fact(LucideIcons.shieldCheck, 'Android trusts it', 'Issued by ${x['by']}. ${ends(x['to'] as int).$1}.', 'ok') : fact(LucideIcons.shieldAlert, 'Android doesn’t trust it', '$why.', 'stop'),
          if (pin != null) pin == true ? fact(LucideIcons.pin, 'Matches the key this app pins', 'The app refuses any other key here', 'ok') : fact(LucideIcons.pinOff, 'Doesn’t match the keys this app pins', 'The app should refuse this server', 'wait')
          else if (code == true) fact(LucideIcons.pin, 'Its key is pinned in the app’s code', 'The app will likely refuse a test certificate here', 'wait')
          else fact(LucideIcons.pinOff, code == null ? 'Not pinned in the app’s settings' : 'No pin found for it', code == null ? null : 'Neither in the app’s settings nor in its code', null),
          r?['reads'] == true ? fact(LucideIcons.lockOpen, 'The app accepts your certificate here', code == true ? 'Unless its code checks the pinned key' : null, 'read') : fact(LucideIcons.lock, 'The app doesn’t accept your certificate here', null, null),
          if (changed != null && was != null) fact(LucideIcons.history, r?['moved'] == 'issuer' ? 'Issued by someone else. Seen ${when(changed)}' : 'Renewed, seen ${day(changed).replaceFirst('Today', 'today').replaceFirst('Yesterday', 'yesterday')}', 'Before that from ${was['by']}, until ${day(was['to'] as int)}', r?['moved'] == 'issuer' ? 'wait' : null),
          const Head('Who vouches for it'),
          for (final (i, c) in l.indexed) Line(
            lead: Text('${i + 1}', style: mono(14, c: t.dim)), title: c['name'] as String, sub: i >= (r?['sent'] as int? ?? 99) ? 'Came with Android' : i == 0 ? 'The server itself' : 'Sent along by the server',
            onTap: () => context.go(CertPage(c)),
          ),
          const Head('Details'), Facts(_facts(x)), _names(context, x),
          Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 0), child: Text('Read ${when(r!['at'] as int)} on port ${r['port']}. Hold a value to copy it.', style: sans(12.5, c: t.faint))),
        ],
      ],
    );
  }
}

/// Searches an app's files by content, not by name, and shows every certificate, key, store and pinned key found.
/// A server certificate or a pin is public and decrypts nothing on its own; a private key is the valuable find.
class HuntPage extends StatefulWidget {
  const HuntPage(this.pkg, {super.key});
  final String pkg;
  @override
  State<HuntPage> createState() => _HuntPageState();
}

class _HuntPageState extends State<HuntPage> {
  Rec? r;
  String? broken;
  bool busy = true;

  @override
  void initState() { super.initState(); run(); }
  Future<void> run() async {
    setState(() { busy = true; broken = null; });
    try { final v = await Phone.row('certs.hunt', widget.pkg); if (mounted) setState(() { r = v; busy = false; }); }
    on PlatformException catch (e) { if (mounted) setState(() { broken = e.message ?? 'Its files can’t be read'; busy = false; }); }
  }

  Future<void> stop() async { await Phone.ask('certs.huntStop', widget.pkg); }

  Future<void> saveFind(String id, String name) async {
    final f = await tryIt<String>(context, 'certs.huntSave', {'id': id, 'name': name});
    if (f != null && mounted) context.say('Saved to Downloads as $f');
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t, r = this.r;
    final certs = _recs(r?['certs']), keys = _recs(r?['keys']), stores = _recs(r?['stores']), pins = _recs(r?['pins']);
    return Page(
      title: 'Deep search', refresh: busy ? null : run,
      bottom: [busy
          ? Btn('Stop', stop, icon: LucideIcons.square, kind: Kind.stop, wide: true)
          : Btn('Search again', run, icon: LucideIcons.refreshCw, wide: true)],
      children: [
        if (broken != null) Note('$broken.', state: 'stop'),
        if (r != null && r['note'] != null) Note(r['note'] as String, state: r['limited'] == true ? 'wait' : 'ok'),
        if (busy && r == null) const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator())),
        if (r != null) ...[
          Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 2), child: Text('${r['opened']} files searched, ${r['skipped']} skipped.', style: sans(13.5, c: t.dim))),
          Padding(padding: const EdgeInsets.fromLTRB(16, 2, 16, 8), child: Text('A server certificate or a pinned key is public and decrypts nothing by itself. A private key is the valuable find.', style: sans(12.5, c: t.faint))),
          if (keys.isNotEmpty) ...[
            const Head('Private keys', top: 12),
            for (final k in keys) Line(lead: Icon(LucideIcons.key, size: 20, color: t.ok), title: k['title'] as String, sub: k['where'] as String, lines: 3, data: true, end: Tap(LucideIcons.download, 'Save this key', () => saveFind(k['id'] as String, '${widget.pkg} ${k['title']}.key'))),
          ],
          if (certs.isNotEmpty) ...[
            const Head('Certificates'),
            for (final x in certs) Line(lead: Icon(LucideIcons.fileBadge, size: 20, color: t.read), title: x['name'] as String, sub: '${x['self'] == true ? 'Signed by itself' : 'From ${x['by']}'}. ${(x['where'] as String).split('!/').last}', lines: 3, data: true,
              onTap: () => context.go(CertPage(x)), end: Tap(LucideIcons.download, 'Save this certificate', () => saveFind(x['id'] as String, '${x['name']}.pem'))),
          ],
          if (stores.isNotEmpty) ...[
            const Head('Key stores'),
            _say(context, 'These hold keys, usually behind a password. Saved as the bytes found.'),
            for (final s in stores) Line(lead: Icon(LucideIcons.fileKey, size: 20, color: t.wait), title: s['title'] as String, sub: s['where'] as String, lines: 3, data: true, end: Tap(LucideIcons.download, 'Save this store', () => saveFind(s['id'] as String, '${widget.pkg} ${s['title']}.store'))),
          ],
          if (pins.isNotEmpty) ...[
            Head('Pinned keys', note: many(pins.length, 'found')),
            _say(context, 'The app demands one of these keys from its servers. A pin is public.'),
            for (final p in pins) Line(
              lead: Icon(p['confirmed'] == true ? LucideIcons.pinOff : LucideIcons.pin, size: 19, color: p['confirmed'] == true ? t.ok : t.dim),
              title: p['value'] as String, lines: 2, data: true,
              sub: p['confirmed'] == true ? 'Matches a certificate found above${p['name'] != null ? ': ${p['name']}' : ''}' : (p['where'] as String).split('!/').last,
              end: Icon(LucideIcons.copy, size: 17, color: t.faint), onTap: () => _copy(context, p['value'] as String),
            ),
          ],
          if (certs.isEmpty && keys.isEmpty && stores.isEmpty && pins.isEmpty) const Empty(LucideIcons.fileSearch, 'Nothing found', 'No certificate, key, store or pinned key turned up in this app’s files.'),
          StepLog('search', widget.pkg, title: 'What was checked'),
        ],
      ],
    );
  }
}
