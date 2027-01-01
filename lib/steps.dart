import 'dart:async';

import 'package:flutter/services.dart';

import 'phone.dart';
import 'ui.dart';
import 'words.dart';

/// The transparent log of one flow for one app: every file checked, every change, every connection, with its verdict.
/// It shows live as plain rows, newest first, coloured by job with a word too, and can be saved to a file to share.
class StepLog extends StatefulWidget {
  const StepLog(this.flow, this.pkg, {super.key, this.label, this.title = 'What happened'});
  final String flow, pkg, title;
  final String? label;
  @override
  State<StepLog> createState() => _StepLogState();
}

class _StepLogState extends State<StepLog> {
  List<Rec> rows = const [];
  bool loaded = false, busy = false;
  StreamSubscription? news;

  @override
  void initState() {
    super.initState();
    news = Phone.it.said.stream.listen((m) { if (m['new'] == 'steps' && m['flow'] == widget.flow && m['pkg'] == widget.pkg && mounted) load(); });
    load();
  }
  @override
  void dispose() { news?.cancel(); super.dispose(); }

  bool loading = false, again = false;
  Future<void> load() async {
    if (loading) { again = true; return; }
    loading = true;
    try {
      final v = await Phone.rows('steps', {'flow': widget.flow, 'pkg': widget.pkg});
      if (mounted) setState(() { rows = v; loaded = true; });
    } finally { loading = false; if (again && mounted) { again = false; load(); } }
  }

  Future<void> save() async {
    setState(() => busy = true);
    try {
      final f = await Phone.ask<String>('stepsSave', {'flow': widget.flow, 'pkg': widget.pkg, 'label': widget.label ?? widget.pkg});
      if (f != null && mounted) context.say('Saved to Downloads as $f');
    } on PlatformException catch (e) { if (mounted) context.say(e.message ?? 'That didn’t work'); }
    if (mounted) setState(() => busy = false);
  }

  Future<void> clear() async {
    if (!await sure(context, 'Clear this log?', 'The record of what was checked is deleted. It doesn’t change the app or the copy.', 'Clear') || !mounted) return;
    await Phone.ask('stepsClear', {'flow': widget.flow, 'pkg': widget.pkg});
    load();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    if (!loaded) return const SizedBox();
    if (rows.isEmpty) return Empty(LucideIcons.listChecks, 'Nothing yet', 'Each file checked, each change and each connection is listed here as it happens, so you can see nothing was skipped.');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Head(widget.title, note: many(rows.length, 'step'), link: busy ? 'Saving' : 'Save', onLink: busy ? null : save),
      for (final s in rows) Line(
        lead: Padding(padding: const EdgeInsets.only(top: 5), child: Container(width: 10, height: 10, decoration: BoxDecoration(color: t.state(s['job'] as String? ?? 'read'), shape: BoxShape.circle))),
        title: s['word'] as String? ?? '', sub: s['detail'] as String?, lines: 4, data: true,
        subColor: t.dim, end: Text(hm(s['at'] as int), style: mono(12, c: t.faint)),
      ),
      Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 4), child: Align(alignment: Alignment.centerLeft, child: Btn('Clear log', clear, kind: Kind.outline, icon: LucideIcons.trash2))),
    ]);
  }
}
