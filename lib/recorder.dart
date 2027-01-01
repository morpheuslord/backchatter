import 'dart:convert';

import 'package:flutter/services.dart';

import 'captures.dart';
import 'lab.dart';
import 'nfc.dart';
import 'phone.dart';
import 'previews.dart';
import 'ui.dart';
import 'words.dart';

List<Rec> items(Rec? r) => recs(r?['items']);

/// One tag, card, reader or typed number in a recording. Held there again, it counts up.
class RecordedLine extends StatelessWidget {
  const RecordedLine(this.i, this.onTap, {super.key});
  final Rec i;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Line(
    icon: switch (i['how']) { 'typed' => LucideIcons.keyboard, 'asked' => LucideIcons.smartphoneNfc, _ => switch (i['title']) { 'Bank card' => LucideIcons.creditCard, 'Passport or ID card' => LucideIcons.idCard, 'Key or travel card' || 'Key card' || 'Travel card' || 'Smart card' => LucideIcons.keyRound, _ => LucideIcons.nfc } },
    title: i['title'] as String, lines: i['how'] == 'asked' ? 2 : 1, sub: i['sub'] as String?, onTap: onTap,
    end: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [Text(hm(i['at'] as int), style: mono(13, c: context.t.dim)), if (i['n'] as int > 1) Text('${i['n']}×', style: sans(13, w: 600, c: context.t.ink))]),
  );
}

class TagRecordPage extends StatefulWidget {
  const TagRecordPage(this.id, {super.key});
  final int id;
  @override
  State<TagRecordPage> createState() => _TagRecordPageState();
}

class _TagRecordPageState extends State<TagRecordPage> {
  Rec? r;
  bool gone = false;
  String find = '';
  @override
  void initState() { super.initState(); load(); Phone.it.about('recs').addListener(load); }
  @override
  void dispose() { Phone.it.about('recs').removeListener(load); super.dispose(); }
  Future<void> load() async { try { final v = await Phone.row('nfc.rec', {'id': widget.id}); if (mounted) setState(() => r = v); } on PlatformException { if (mounted) setState(() => gone = true); } }

  Future<void> save(String as) async {
    String? name;
    if (await attempt(context, () async => name = await Phone.ask<String>('nfc.export', {'id': widget.id, 'as': as})) && mounted) context.say('$name is in Downloads');
  }
  void export() => sheet(context, 'Save to Downloads', (c) => [
    Line(icon: LucideIcons.fileText, title: 'Text file', lines: 2, sub: 'One block for each card, with its bytes as on a Flipper', onTap: () { Navigator.pop(c); save('text'); }),
    Line(icon: LucideIcons.braces, title: 'JSON', lines: 2, sub: 'For your own scripts', rule: false, onTap: () { Navigator.pop(c); save('json'); }),
    const Note('The file holds what the tags say, a Wi-Fi password included. Bank cards and passports are in it by kind only.'),
  ]);

  @override
  Widget build(BuildContext context) {
    final r = this.r, l = items(r), shown = [for (final i in l) if ('${i['title']} ${i['sub']}'.toLowerCase().contains(find)) i];
    if (gone || r == null) return Page(title: 'Recording', children: [if (gone) const Empty(LucideIcons.nfc, 'This recording is gone', 'It was deleted, or it was older than 3 months.')]);
    return Page(
      title: r['name'] as String,
      actions: [
        Tap(LucideIcons.textCursorInput, 'Rename', () async { final n = await askText(context, 'Rename', 'Name', 'Save', start: r['name'] as String); if (n != null && context.mounted) await attempt(context, () => Phone.ask('nfc.recname', {'id': widget.id, 'name': n})); }),
        Tap(LucideIcons.trash2, 'Delete', () async {
          if (!await sure(context, 'Delete this recording?', 'Tags you saved to the library stay there.', 'Delete')) return;
          Phone.it.about('recs').removeListener(load);
          await Phone.ask('nfc.recdrop', {'id': widget.id});
          if (context.mounted) Navigator.pop(context);
        }),
      ],
      bottom: l.isEmpty ? null : [Btn('Save to Downloads', export, icon: LucideIcons.download, wide: true)],
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 8), child: Text('${when(r['start'] as int)}, ${many(l.length, 'item')}', style: sans(13.5, c: context.t.dim))),
        if (l.length > 8) Padding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 4), child: Field(hint: 'Kind, ID or contents', icon: LucideIcons.search, onChanged: (v) => setState(() => find = v.trim().toLowerCase()))),
        for (final i in shown) RecordedLine(i, key: ValueKey(i['id']), () => context.go(RecordedPage(i['id'] as int))),
        if (l.isEmpty) const Empty(LucideIcons.nfc, 'Nothing was recorded', 'Start a recording and hold tags or cards to the back of the phone.')
        else if (shown.isEmpty) const Empty(LucideIcons.searchX, 'Nothing found', 'Try part of an ID or of what it says.'),
      ],
    );
  }
}

/// Everything about one recorded thing.
class RecordedPage extends StatefulWidget {
  const RecordedPage(this.id, {super.key});
  final int id;
  @override
  State<RecordedPage> createState() => _RecordedPageState();
}

class _RecordedPageState extends State<RecordedPage> {
  Rec? r;
  bool gone = false;
  @override
  void initState() { super.initState(); load(); }
  Future<void> load() async { try { final v = await Phone.row('nfc.item', {'id': widget.id}); if (mounted) setState(() => r = v); } on PlatformException { if (mounted) setState(() => gone = true); } }

  @override
  Widget build(BuildContext context) {
    final r = this.r, t = context.t;
    if (r == null) return Page(title: 'Recorded', children: [if (gone) const Empty(LucideIcons.nfc, 'This record is gone', 'It was deleted, or it was older than 3 months.')]);
    final d = Rec.from(jsonDecode(r['data'] as String) as Map), n = r['n'] as int;
    return Page(
      title: 'Recorded', actions: [const LabTime(), Tap(LucideIcons.trash2, 'Delete', () async {
        if (!await sure(context, 'Delete this record?', 'A tag you saved to the library stays there.', 'Delete')) return;
        await Phone.ask('nfc.itemdrop', {'id': widget.id});
        if (context.mounted) Navigator.pop(context);
      })],
      children: [
        ...switch (r['how']) {
          'asked' => [
            Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 6), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('A reader asked this phone', style: sans(21, w: 600, c: t.ink)), Text('${d['far']}, ${when(r['at'] as int)}', style: sans(14, c: t.dim))])),
            const Head('It asked for'),
            for (final (i, a) in (d['asked'] as List? ?? const []).indexed) Line(icon: LucideIcons.box, title: '${(d['names'] as List?)?.elementAtOrNull(i) ?? 'Something unknown'}', sub: '$a'),
            const Note('Android passes on only readers that first ask for a readable tag (D2760000850101). Payment and door readers ask for other names and aren’t seen here.'),
          ],
          'typed' => typedCard(context, d, r['at'] as int, widget.id),
          _ => tagRead(context, d, r['run'] as int?, r['at'] as int, item: widget.id, go: (to) => to()),
        },
        const Head('In this recording'),
        Facts([('Recording', r['rec_name'] as String?), ('First', when(r['first'] as int)), if (n > 1) ('Last', when(r['at'] as int)), if (r['how'] != 'asked') ('Held there', n == 1 ? 'Once' : '$n times')]),
        if (d['private'] == true && n > 1) const Note('Cards of this kind are counted together, because Backchatter never reads what tells them apart.'),
      ],
    );
  }
}

/// A number that a USB reader typed.
List<Widget> typedCard(BuildContext context, Rec d, int at, int item) => [
  Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 6), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text('${d['kind']}', style: sans(21, w: 600, c: context.t.ink)), Text(when(at), style: sans(13, c: context.t.dim)),
    if (d['about'] != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text('${d['about']}', style: sans(14.5, c: context.t.ink))),
  ])),
  Facts([('Ten digits', d['ten'] as String?), ('Facility code', d['facility'] as String?), ('Card number', d['card'] as String?), ('Maker code', d['maker'] as String?), ('Bytes', d['uid'] as String?)]),
  Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 0), child: Wrap(children: [Btn('Save to library', () async {
    final name = await askText(context, 'Name this card', 'What it opens, or whose it is', 'Save');
    if (name == null || !context.mounted) return;
    if (await attempt(context, () => Phone.ask('nfc.keep', {'item': item, 'name': name})) && context.mounted) context.say('Saved to your library');
  }, icon: LucideIcons.library)])),
];
