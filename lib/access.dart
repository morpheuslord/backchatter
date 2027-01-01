import 'captures.dart' show StepNumber;
import 'phone.dart';
import 'ui.dart';

/// Opens Android's usage access. Android refuses it at first to apps installed from a file, so the way around comes first.
Future<void> allowUsage(BuildContext context) async {
  if (Phone.it.usage) { await Phone.ask('settings', 'usage'); return; }
  await sheet(context, 'Allow usage access', (c) => [
    Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('Android blocks this at first, because you installed Backchatter from a file.', style: sans(14, c: c.t.dim))),
    Line(lead: const StepNumber(1), title: 'Try the switch once', sub: 'If it turns on, you’re done. If Android denies it, go to step 2.', lines: 2, end: Btn('Open', () => Phone.ask('settings', 'usage'), kind: Kind.outline)),
    Line(lead: const StepNumber(2), title: 'Allow restricted settings', sub: 'In app info, tap the three dots at the top right. They show this only after step 1.', lines: 3, end: Btn('App info', () => Phone.ask('settings', 'app:app.backchatter'), kind: Kind.outline)),
    Line(lead: const StepNumber(3), title: 'Turn the switch on', sub: 'It works now', end: Btn('Open', () => Phone.ask('settings', 'usage'), kind: Kind.outline)),
    const SizedBox(height: 12),
  ]);
}
