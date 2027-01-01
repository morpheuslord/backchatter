import 'dart:async';

import 'package:flutter/services.dart';

import 'captures.dart';
import 'phone.dart';
import 'ui.dart';
import 'words.dart';

/// A Lab tool: closed until a fingerprint opens the Lab, and closed again when its 15 minutes or the screen end.
class LabGate extends StatefulWidget {
  const LabGate({super.key, required this.title, required this.why, required this.build});
  final String title, why;
  /// Gets the button that shows the time left and closes the Lab.
  final Widget Function(Widget chip) build;
  @override
  State<LabGate> createState() => _LabGateState();
}

class _LabGateState extends State<LabGate> with WidgetsBindingObserver {
  int? until;
  Timer? _tick;
  int get left => (until ?? 0) - DateTime.now().millisecondsSinceEpoch;

  @override
  void initState() { super.initState(); WidgetsBinding.instance.addObserver(this); ask(); _tick = Timer.periodic(const Duration(seconds: 3), (_) => ask()); }
  @override
  void dispose() { _tick?.cancel(); WidgetsBinding.instance.removeObserver(this); super.dispose(); }
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) { if (s == AppLifecycleState.resumed) ask(); }

  Future<void> ask([String? what]) async {
    if (what == null && until == 0) return;
    try {
      final ms = await Phone.ask<int>('lab', what) ?? 0;
      if (mounted) setState(() => until = ms == 0 ? 0 : DateTime.now().millisecondsSinceEpoch + ms);
    } on PlatformException catch (e) {
      if (mounted) { setState(() => until = 0); if (what != null) context.say(e.message ?? 'The Lab didn’t open'); }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (until == null) return Page(title: widget.title, children: const []);
    if (until == 0) return Page(title: widget.title, children: [Empty(LucideIcons.fingerprintPattern, 'The Lab is locked', '${widget.why} Your fingerprint opens it for 15 minutes, or until the screen goes off.', action: 'Open the Lab', onAction: () => ask('open'))]);
    return widget.build(Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: SizedBox(height: 44, child: Semantics(
        button: true, label: 'Lock the Lab',
        child: Material(
          color: Colors.transparent, clipBehavior: Clip.antiAlias, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: BorderSide(color: context.t.p3)),
          child: InkWell(onTap: () => ask('close'), child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(LucideIcons.lock, size: 15, color: context.t.ink), const SizedBox(width: 7), Ticking(builder: (_, now) => Text(clock((until ?? 0) - now < 0 ? 0 : (until ?? 0) - now), style: mono(13.5, c: context.t.ink))),
          ]))),
        ),
      )),
    ));
  }
}

/// What's needed to ask the phone for something and say why it didn't work.
Future<bool> attempt(BuildContext context, Future<void> Function() work) async {
  try { await work(); return true; } on PlatformException catch (e) { if (context.mounted) context.say(e.code == 'cant' ? e.message! : 'It didn’t work: ${e.message ?? 'no reason given'}'); return false; }
}
