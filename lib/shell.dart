import 'dart:async';

import 'lab.dart';
import 'phone.dart';
import 'ui.dart';

class ShellPage extends StatelessWidget {
  const ShellPage({super.key});
  @override
  Widget build(BuildContext context) => LabGate(title: 'Shell', why: 'A command line that can’t reach your data.', build: (chip) => _Shell(chip));
}

/// One command and what came back.
class _Ran {
  _Ran(this.folder, this.line);
  final String folder, line;
  final out = StringBuffer();
  String? end;
}

class _Shell extends StatefulWidget {
  const _Shell(this.chip);
  final Widget chip;
  @override
  State<_Shell> createState() => _ShellState();
}

/// Commands, and the word on their button. Each works for a user without any rights.
const _ready = {'ls': 'ls /system', 'getprop': 'getprop | head -60', 'df': 'df -h', 'id': 'id', 'ps': 'ps -A', 'uname': 'uname -a', 'cpu': 'head -30 /proc/cpuinfo', 'memory': 'head -5 /proc/meminfo', 'tools': 'ls /system/bin'};

class _ShellState extends State<_Shell> {
  final type = TextEditingController(), scroll = ScrollController(), ran = <_Ran>[], past = <String>[];
  String folder = '/';
  int back = 0;
  bool busy = false;
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _sub = Phone.it.said.stream.listen((m) { if (m['new'] == 'shell' && ran.isNotEmpty && mounted) { setState(() => ran.last.out.write(m['out'])); down(); } });
  }
  // Leaving the page or the Lab ends the command, and what it printed is forgotten.
  @override
  void dispose() { _sub?.cancel(); if (busy) Phone.ask('shell.stop'); type.dispose(); scroll.dispose(); super.dispose(); }

  void down() => WidgetsBinding.instance.addPostFrameCallback((_) { if (scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent); });

  Future<void> run(String line) async {
    line = line.trim();
    if (line.isEmpty || busy) return;
    type.clear();
    if (line == 'clear') return setState(ran.clear);
    final r = _Ran(folder, line);
    setState(() { busy = true; ran.add(r); if (ran.length > 30) ran.removeAt(0); past..remove(line)..add(line); if (past.length > 50) past.removeAt(0); back = 0; });
    down();
    final ok = await attempt(context, () async {
      final a = await Phone.row('shell.run', {'line': line, 'folder': folder}) ?? const {};
      // The last of the output comes a moment after the answer.
      await Future.delayed(const Duration(milliseconds: 60));
      folder = a['folder'] as String? ?? folder;
      r.end = a['exit'] == null ? switch (a['why']) { 'much' => 'Stopped. It printed more than fits here.', 'long' => 'Stopped after 10 minutes.', 'lab' => 'Stopped with the Lab.', 'stopped' => 'Stopped.', _ => 'Android ended it.' } : a['exit'] == 0 ? null : 'Ended with error ${a['exit']}';
    });
    if (!ok) r.end = 'It didn’t run.';
    if (mounted) { setState(() => busy = false); down(); }
  }

  void older() {
    if (past.isEmpty) return;
    back = back % past.length + 1;
    final s = past[past.length - back];
    type.value = TextEditingValue(text: s, selection: TextSelection.collapsed(offset: s.length));
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    return Page(
      title: 'Shell', actions: [widget.chip], scroll: scroll,
      bottom: [Expanded(child: Column(mainAxisSize: MainAxisSize.min, children: [
        Chips<String>({for (final k in _ready.keys) k: k, if (ran.isNotEmpty) 'clear': 'clear'}, '', (k) => run(_ready[k] ?? k), pad: 0), const SizedBox(height: 6),
        Row(spacing: 8, children: [
          Expanded(child: Field(controller: type, hint: 'Type a command', data: true, onSubmit: run)),
          Tap(LucideIcons.history, 'Earlier command', past.isEmpty ? null : older),
          busy ? Btn('Stop', () => Phone.ask('shell.stop'), icon: LucideIcons.square, kind: Kind.stop) : Btn('Run', () => run(type.text)),
        ]),
      ]))],
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 14), child: Text('A sealed command line. It runs as a user of its own, without internet, root, or a view of your files, other apps or what Backchatter recorded. Commands such as ping and ip don’t work in here.', style: sans(14, c: t.dim))),
        for (final r in ran) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 14), child: SelectionArea(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text.rich(TextSpan(children: [TextSpan(text: '${r.folder} ', style: mono(13.5, c: t.dim)), TextSpan(text: '\$ ${r.line}', style: mono(13.5, w: 600, c: t.ink))])),
          if (r.out.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(_tail(r.out.toString()), style: mono(13, c: t.ink))),
          if (r.end != null) Padding(padding: const EdgeInsets.only(top: 3), child: Text(r.end!, style: sans(13, c: t.stop))),
        ]))),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: busy ? Align(alignment: Alignment.centerLeft, child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: t.dim))) : Text('$folder \$', style: mono(13.5, c: t.dim))),
      ],
    );
  }

  /// Long answers would make the screen slow, so it shows the end of them.
  static String _tail(String s) {
    s = s.trimRight();
    if (s.length <= 24000) return s;
    final cut = s.length - 24000;
    return 'The first ${cut ~/ 1000 + 1} thousand characters are left out.\n${s.substring(cut)}';
  }
}
