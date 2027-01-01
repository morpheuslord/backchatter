import 'apps.dart';
import 'intercept.dart';
import 'phone.dart';
import 'previews.dart';
import 'tool_pages.dart';
import 'tools.dart';
import 'trackers.dart';
import 'traffic.dart' show ServerPage;
import 'ui.dart';
import 'words.dart';

const _help = [
  ('busy', 'Apps with the most contacts today'), ('apps', 'Every app you installed'), ('app <name>', 'What one app does'), ('who <host>', 'Who is behind a server, and which apps use it'),
  ('find <text>', 'Connections that match'), ('wifi', 'Networks from the last scan'), ('towers', 'Towers from the last look'), ('findings', 'What still needs you'),
  ('run <tool>', 'Start a tool, such as run wifi'), ('stop', 'Stop everything that runs'), ('decode <text>', 'Read Base64, hex or a token'), ('clear', 'Empty this page'),
];

/// Questions typed instead of tapped. It only reads what Backchatter already has, and runs its own tools.
class ConsolePage extends StatefulWidget {
  const ConsolePage({super.key});
  @override
  State<ConsolePage> createState() => _ConsolePageState();
}

class _ConsolePageState extends State<ConsolePage> {
  final c = TextEditingController(), scroll = ScrollController();
  final log = <(String, List<Widget>)>[];
  bool busy = false;
  @override
  void initState() { super.initState(); Kit.it.load(); }
  @override
  void dispose() { c.dispose(); scroll.dispose(); super.dispose(); }

  void fill(String s) { c.text = s; c.selection = TextSelection.collapsed(offset: s.length); }
  Future<void> go([String? typed]) async {
    final s = (typed ?? c.text).trim();
    if (s.isEmpty || busy && s != 'stop') return;
    c.clear();
    if (s == 'clear') return setState(log.clear);
    setState(() { busy = true; log.add((s, const [])); });
    _down();
    final i = log.length - 1;
    List<Widget> out;
    try { out = await answer(s); } catch (e) { out = [_say('That didn’t work', state: 'stop')]; }
    if (!mounted) return;
    setState(() { busy = false; if (i < log.length) log[i] = (s, out); });
    _down();
  }
  void _down() => WidgetsBinding.instance.addPostFrameCallback((_) { if (scroll.hasClients) scroll.animateTo(scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 160), curve: Curves.easeOut); });

  Widget _say(String s, {String? state}) => Padding(padding: const EdgeInsets.fromLTRB(28, 3, 16, 3), child: Text(s, style: mono(13.5, c: state == null ? context.t.dim : context.t.state(state))));
  /// One answer: words on the left, a figure on the right, and a bar between them for amounts.
  Widget _row(String a, {String b = '', String? state, double? part, VoidCallback? tap}) => InkWell(
    onTap: tap,
    child: ConstrainedBox(constraints: BoxConstraints(minHeight: tap == null ? 26 : 44), child: Padding(padding: const EdgeInsets.fromLTRB(28, 3, 16, 3), child: Row(children: [
      Expanded(flex: part == null ? 5 : 2, child: Text(a, maxLines: part == null ? 2 : 1, overflow: TextOverflow.ellipsis, style: mono(13.5, c: state == null ? context.t.ink : context.t.state(state)))),
      if (part != null) Expanded(flex: 2, child: Align(alignment: Alignment.centerLeft, child: FractionallySizedBox(widthFactor: part.clamp(.02, 1), child: Container(height: 11, color: state == null ? context.t.ink : context.t.state(state))))),
      if (b.isNotEmpty) Padding(padding: const EdgeInsets.only(left: 10), child: ConstrainedBox(constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .42), child: Text(b, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.right, style: mono(13.5, c: context.t.dim)))),
    ]))),
  );
  List<Widget> _some(List<Widget> l, int all) => [...l, if (all > l.length) _say('and ${all - l.length} more')];

  Future<List<Widget>> answer(String s) async {
    final cut = s.indexOf(' '), word = (cut < 0 ? s : s.substring(0, cut)).toLowerCase(), rest = cut < 0 ? '' : s.substring(cut + 1).trim(), q = rest.toLowerCase(), k = Kit.it;
    switch (word) {
      case 'help' || '?': return [for (final (a, b) in _help) _row(a, b: b)];
      case 'busy':
        final l = Phone.it.apps.where((a) => a.n > 0).toList()..sort((a, b) => b.n - a.n);
        if (l.isEmpty) return [_say('No contacts in the last 24 hours. Is watching on?')];
        return _some([for (final a in l.take(8)) _row(a.label, b: '${a.n}', part: a.n / l.first.n, state: a.trackers.isEmpty ? null : 'leak', tap: () => context.go(AppPage(a.pkg)))], l.length);
      case 'apps':
        final l = Phone.it.apps.where((a) => a.real && !a.system && !a.removed).toList()..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
        return [_say(many(l.length, 'app')), ..._some([for (final a in l.take(60)) _row(a.label, b: a.fromStore ? '${a.r['version'] ?? ''}' : 'not from a store', tap: () => context.go(AppPage(a.pkg)))], l.length)];
      case 'app':
        if (q.isEmpty) return [_say('Which app? Type app and part of its name.')];
        final l = Phone.it.apps.where((a) => a.label.toLowerCase().contains(q) || a.pkg.contains(q)).toList()..sort((a, b) => (a.label.toLowerCase() == q ? 0 : a.label.toLowerCase().startsWith(q) ? 1 : 2) - (b.label.toLowerCase() == q ? 0 : b.label.toLowerCase().startsWith(q) ? 1 : 2));
        if (l.isEmpty) return [_say('No app matches “$rest”')];
        final a = l.first, r = await Phone.row('app', a.pkg), sv = recs(r?['servers']), perms = recs(r?['permissions']).where((p) => p['granted'] == true).length;
        return [
          _row(a.label, b: a.removed ? 'uninstalled' : '${a.r['version'] ?? ''}', tap: () => context.go(AppPage(a.pkg))), _row('Contacts today', b: '${a.n}'), _row('Sent', b: size(a.up)), _row('Received', b: size(a.down)), _row('Permissions allowed', b: '$perms'),
          for (final x in sv.take(6)) _row('${x['host']}', b: '${x['n']}', state: tracker('${x['host']}') == null ? null : 'leak', tap: () => context.go(ServerPage('${x['host']}'))),
          if (l.length > 1) _say('Also: ${l.skip(1).take(4).map((a) => a.label).join(', ')}'),
        ];
      case 'who':
        if (q.isEmpty) return [_say('Which server? Type who and its name.')];
        final l = await Phone.rows('server', q), t = tracker(q);
        if (l.isEmpty && t == null) { final f = await _flows(q); return [_say('No app has contacted exactly $q'), ...f]; }
        return [
          _row(q, b: t == null ? 'not a known tracker' : '$t, tracker', state: t == null ? null : 'leak', tap: () => context.go(ServerPage(q))),
          for (final r in l.take(12)) _row(Phone.it.name('${r['pkg']}'), b: '${many(r['n'] as int, 'time')}, last ${when(r['last'] as int).toLowerCase()}', tap: () => context.go(AppPage('${r['pkg']}'))),
          if (l.isEmpty) _say('No app on this phone has contacted it'),
        ];
      case 'find': return q.isEmpty ? [_say('Find what? An app, a server or an address.')] : await _flows(q);
      case 'wifi':
        final l = recs(k.data('wifi')['nets']), r = k.last['wifi'];
        if (r == null) return [_say('No scan yet. Type run wifi.')];
        return [_say(ago(r['at'] as int)), ..._some([for (final n in l.take(20)) _row('${n['ssid']}'.isEmpty ? 'Hidden network' : '${n['ssid']}', b: '${n['security']}, ${n['level']} dBm', state: n['copy'] != null ? 'stop' : null)], l.length)];
      case 'towers' || 'cell':
        final l = recs(k.data('cell')['towers']), r = k.last['cell'];
        if (r == null) return [_say('Not looked yet. Type run cell.')];
        return [_say(ago(r['at'] as int)), for (final n in l) _row('${n['gen']} ${n['cell'] ?? 'no number'}${n['own'] == true ? ', in use' : ''}', b: (n['level'] as num) <= -140 ? '' : '${n['level']} dBm', state: n['odd'] == true ? 'stop' : null)];
      case 'findings':
        await k.load();
        final l = k.findings.where((f) => f['settled'] == null).toList();
        return l.isEmpty ? [_say('Nothing open')] : [for (final f in l) _row('${f['title']}', b: toolOf('${f['tool']}').name, state: '${f['state']}', tap: () => finding(context, f))];
      case 'run':
        final t = every.where((t) => q.isNotEmpty && (t.id == q || t.name.toLowerCase() == q)).firstOrNull ?? every.where((t) => q.isNotEmpty && t.name.toLowerCase().startsWith(q)).firstOrNull;
        if (t == null) return [_say('Run what? ${every.where((t) => t.mode == Mode.run || t.id == 'cell').map((t) => t.id).join(', ')}')];
        if (t.mode != Mode.run && t.id != 'cell') { openTool(context, t); return [_say('${t.name} has a page of its own')]; }
        if (k.busy.containsKey(t.id)) return [_say('${t.name} is running already')];
        setState(() { log.last = (s, [_say('Running ${t.name}${t.time.isEmpty ? '' : ', ${t.time}'}. Type stop to end it.')]); busy = false; });
        final r = await k.run(context, t.id);
        return r == null ? [_say('No result')] : [_row('${r['result']}', state: '${r['state']}' == 'none' ? null : '${r['state']}', tap: () => openTool(context, t))];
      case 'stop':
        final l = k.busy.keys.toList();
        for (final t in l) { await Phone.ask('stop', t); }
        return [_say(l.isEmpty ? 'Nothing is running' : 'Stopped ${l.map((t) => toolOf(t).name).join(', ')}')];
      case 'decode':
        if (rest.isEmpty) return [_say('Decode what? Paste the text after the word.')];
        final l = decode(rest);
        return l.isEmpty ? [_say('Not a form this knows')] : [for (final (n, v) in l) ...[_say(n), Padding(padding: const EdgeInsets.only(left: 12), child: Code(v))]];
      case _: return [_say('“$word” isn’t a command. Type help to see them all.')];
    }
  }

  Future<List<Widget>> _flows(String q) async {
    final l = await Phone.rows('flows', {'find': q, 'limit': 31});
    if (l.isEmpty) return [_say('No connection in the last 7 days matches “$q”')];
    return [for (final f in l.take(30)) _row('${hm(f['at'] as int)}  ${f['host'] ?? f['ip']}', b: '${f['label'] ?? Phone.it.name('${f['pkg'] ?? ''}')}', state: tracker('${f['host'] ?? ''}') == null ? null : 'leak', tap: () => context.go(ServerPage('${f['host'] ?? f['ip']}'))), if (l.length > 30) _say('and more')];
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    return Page(
      title: 'Console', scroll: scroll,
      actions: [if (log.isNotEmpty) Tap(LucideIcons.eraser, 'Clear', () => setState(log.clear))],
      bottom: [Expanded(child: Field(controller: c, data: true, hint: 'Type a command', onSubmit: (_) => go())), Btn('Go', go, icon: LucideIcons.cornerDownLeft)],
      children: [
        if (log.isEmpty) ...[say(context, 'Ask what Backchatter knows. Tap a command or type it.'), for (final (a, b) in _help) Line(title: a, sub: b, data: true, onTap: () => a.contains('<') ? fill('${a.split(' ').first} ') : go(a))],
        for (final (q, l) in log) ...[
          Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 4), child: Text('> $q', maxLines: 3, overflow: TextOverflow.ellipsis, style: mono(14, w: 600, c: t.ink))), ...l,
        ],
        if (log.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 14), child: Wrap(children: [Chips({for (final (a, _) in _help) a: a.split(' ').first}, '', (a) => a.contains('<') ? fill('${a.split(' ').first} ') : go(a))])),
      ],
    );
  }
}
