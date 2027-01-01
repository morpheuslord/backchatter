import 'dart:async';

import 'package:flutter/services.dart';

import 'phone.dart';
import 'ui.dart';
import 'words.dart';

/// Import a TLS key log (the SSLKEYLOGFILE format a capture tool writes) and use it to open captured packets of any
/// app. The keys decrypt real traffic, so they are kept encrypted on the phone and never leave it. cj’s own captures
/// only.
class KeyLogPage extends StatefulWidget {
  const KeyLogPage({super.key});
  @override
  State<KeyLogPage> createState() => _KeyLogPageState();
}

class _KeyLogPageState extends State<KeyLogPage> {
  Rec? state;
  Rec? result;
  String? broken;
  bool busy = false, scanning = false;

  @override
  void initState() { super.initState(); load(); }

  Future<void> load() async {
    try { final s = await Phone.row('keylog.state'); if (mounted) setState(() { state = s; broken = null; }); }
    on PlatformException catch (e) { if (mounted) setState(() => broken = e.message); }
  }

  Future<void> run(Future<void> Function() work) async {
    setState(() { busy = true; broken = null; });
    try { await work(); }
    on PlatformException catch (e) { if (mounted) setState(() => broken = e.message ?? 'That didn’t work'); }
    if (mounted) setState(() => busy = false);
    await load();
  }

  Future<void> importFile() => run(() async {
    final uri = await Phone.ask<String>('pickFile', 'text/plain application/octet-stream */*');
    if (uri == null) return;
    await Phone.ask('keylog.import', {'uri': uri});
    if (mounted) context.say('Keys imported');
  });

  Future<void> paste() async {
    final c = TextEditingController();
    final go = await sheet<bool>(context, 'Paste a key log', (s) => [
      Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 10), child: Text('Paste the lines a capture tool wrote, such as CLIENT_RANDOM … or the TLS 1.3 traffic-secret lines.', style: sans(14, c: s.t.dim))),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Field(controller: c, hint: 'CLIENT_RANDOM …', data: true, lines: 6)),
      Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 4), child: Row(children: [Btn('Import', () => Navigator.pop(s, true), wide: true)])),
    ]);
    if (go == true && c.text.trim().isNotEmpty) {
      await run(() async { await Phone.ask('keylog.import', {'text': c.text}); if (mounted) context.say('Keys imported'); });
    }
  }

  Future<void> clear() async {
    if (!await sure(context, 'Clear the imported keys?', 'The stored key log is deleted from the phone. Captured packets can’t be opened until you import keys again.', 'Clear') || !mounted) return;
    await run(() async { await Phone.ask('keylog.clear'); if (mounted) setState(() => result = null); });
  }

  Future<void> scan() async {
    setState(() { scanning = true; broken = null; });
    try { final r = await Phone.row('keylog.scan'); if (mounted) setState(() => result = r); }
    on PlatformException catch (e) { if (mounted) setState(() => broken = e.message ?? 'That didn’t work'); }
    if (mounted) setState(() => scanning = false);
  }

  @override
  Widget build(BuildContext context) {
    final s = state;
    final have = s?['have'] == true;
    final total = s?['total'] as int? ?? 0, tls12 = s?['tls12'] as int? ?? 0, tls13 = s?['tls13'] as int? ?? 0;
    return Page(
      title: 'TLS keys',
      refresh: load,
      bottom: have ? [Btn('Decrypt packets', scanning ? null : scan, icon: LucideIcons.unlock, wide: true, busy: scanning)] : null,
      children: [
        if (broken != null) Note('$broken', state: 'stop'),
        Note('Import a TLS key log captured from one end of a connection, and Backchatter opens the matching captured packets, for any app. The keys decrypt real traffic, so they are kept encrypted on this phone and never sent anywhere. Use them only with your own captures.'),
        if (!have) ...[
          const Empty(LucideIcons.keyRound, 'No keys yet', 'Import a key log (the file SSLKEYLOGFILE produces) and Backchatter can open captured TLS 1.2 and 1.3 traffic.'),
        ] else ...[
          const Head('Stored'),
          Facts([
            ('Sessions', '$total'),
            ('TLS 1.2 master keys', '$tls12'),
            ('TLS 1.3 secrets', '$tls13'),
            if (s?['at'] is int) ('Imported', when(s!['at'] as int)),
            ('Kept', 'Encrypted on this phone'),
          ]),
        ],
        const Head('Add keys'),
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Row(spacing: 8, children: [
          Btn('Import a file', busy ? null : importFile, icon: LucideIcons.fileUp, wide: true, busy: busy),
          Btn('Paste', busy ? null : paste, kind: Kind.outline, icon: LucideIcons.clipboard, wide: true),
        ])),
        if (have) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Row(children: [Btn('Clear keys', busy ? null : clear, kind: Kind.stop, icon: LucideIcons.trash2, wide: true)])),
        if (result != null) ...results(context),
        const Note('QUIC (HTTP/3) isn’t covered yet, so those connections show as not opened. TLS 1.2 and TLS 1.3 over TCP are.'),
      ],
    );
  }

  List<Widget> results(BuildContext context) {
    final t = context.t, r = result!;
    final conns = [...?(r['connections'] as List?)];
    final matched = r['matched'] as int? ?? 0, count = r['total'] as int? ?? 0;
    return [
      Head('Connections', note: count == 0 ? null : '$matched of $count opened'),
      if (conns.isEmpty) Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('No captured packets to open. Record a capture with whole packets on, then scan again.', style: sans(14, c: t.dim))),
      for (final conn in conns) _line(context, Rec.from(conn as Map)),
    ];
  }

  Widget _line(BuildContext context, Rec c) {
    final t = context.t;
    final ok = c['matched'] == true;
    final host = c['host'] as String? ?? c['app'] as String? ?? 'Connection';
    final version = c['version'] as String?;
    final sub = ok
        ? '${version == null ? 'TLS' : 'TLS $version'}, ${many(c['records'] as int? ?? 0, 'record')}, ${size(c['bytes'] as num? ?? 0)}'
        : (c['reason'] as String? ?? 'Not opened');
    return Line(
      icon: ok ? LucideIcons.unlock : LucideIcons.lock,
      title: host,
      sub: sub,
      subColor: ok ? t.ok : t.dim,
      lines: 2,
      end: Text(ok ? 'Opened' : 'Closed', style: sans(12.5, w: 600, c: ok ? t.ok : t.faint)),
    );
  }
}
