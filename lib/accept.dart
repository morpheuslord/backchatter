import 'figures.dart';
import 'phone.dart';
import 'previews.dart';
import 'testcopy.dart';
import 'ui.dart';

/// What the "Readable apps" scan found: every installed app sorted into whether Backchatter
/// could read its traffic as it is, only with a test copy, won't at all, or is never a target.
List<Widget> acceptBody(BuildContext context, Rec d) {
  final apps = recs(d['apps']);
  if (apps.isEmpty) return const [];
  final t = context.t, counts = Rec.from(d['counts'] as Map? ?? const {});
  int c(String b) => counts[b] as int? ?? 0;
  // bucket, colour, heading, what it means.
  const order = [
    ('yes', 'read', 'Take your certificate as they are', 'Backchatter could read their traffic right away.'),
    ('copy', 'wait', 'Would with a test copy', 'They refuse your certificate now. A re-signed copy with other network settings accepts it. Tap one to make the copy.'),
    ('no', 'stop', 'Won’t, and why', 'They keep their own trust in native code, which a test copy can’t change.'),
    ('never', 'none', 'Never a target', 'Money, password and health apps are never read, and there’s no switch for it.'),
  ];
  return [
    Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
      child: SizedBox(height: 96, child: RepaintBoundary(child: CustomPaint(painter: Preview('accept', d, t, false), size: Size.infinite))),
    ),
    Totals([('As they are', '${c('yes')}'), ('With a copy', '${c('copy')}'), ('Won’t', '${c('no')}')]),
    for (final (bucket, state, title, tells) in order)
      if (apps.any((a) => a['bucket'] == bucket)) ...[
        Head(title, note: '${apps.where((a) => a['bucket'] == bucket).length}'),
        Note(tells),
        for (final a in apps.where((a) => a['bucket'] == bucket))
          Line(
            lead: AppIcon(a['pkg'] as String),
            title: (a['label'] as String?) ?? Phone.it.name(a['pkg'] as String),
            sub: a['reason'] as String, lines: 3, subColor: state == 'none' ? null : t.state(state),
            end: bucket == 'copy' ? Icon(LucideIcons.chevronRight, size: 18, color: t.dim) : null,
            onTap: bucket == 'copy' ? () => context.go(TestCopyPage(a['pkg'] as String)) : null,
          ),
      ],
    Note('Nothing is installed or changed. Each app is read from its own settings and the names of the files inside it, on this phone.'),
  ];
}
