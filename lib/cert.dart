import 'dart:math';

import 'package:flutter/services.dart';

import 'phone.dart';
import 'ui.dart';
import 'words.dart';

/// Backchatter’s own certificate: make it, install it, see whether it’s installed, and renew or remove it.
/// It isn’t tied to any app. Its key stays in this phone’s secure hardware and is never read.
class CertificatePage extends StatefulWidget {
  const CertificatePage({super.key});
  @override
  State<CertificatePage> createState() => _CertificatePageState();
}

class _CertificatePageState extends State<CertificatePage> with WidgetsBindingObserver {
  String? file;
  bool busy = false;

  @override
  void initState() { super.initState(); WidgetsBinding.instance.addObserver(this); Phone.it.glance(); }
  @override
  void dispose() { WidgetsBinding.instance.removeObserver(this); super.dispose(); }
  // Android’s install and settings screens open over this page, so read the new state on return.
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) { if (s == AppLifecycleState.resumed) Phone.it.glance(); }

  Future<void> run(String what, String ok) async {
    setState(() => busy = true);
    try { final f = await Phone.ask<String>(what); if (mounted) { setState(() => file = f); context.say(ok); } }
    on PlatformException catch (e) { if (mounted) context.say(e.message ?? 'That didn’t work'); }
    if (mounted) setState(() => busy = false);
    await Phone.it.glance();
  }

  Future<void> save() => run('caSave', 'Saved to Downloads');
  Future<void> openSettings() => Phone.ask('settings', 'android.settings.SECURITY_SETTINGS');

  Future<void> install() async {
    if (Phone.it.ca['made'] != true || file == null) { await save(); if (!mounted) return; }
    await openSettings();
  }

  Future<void> renew() async {
    if (!await sure(context, 'Renew the certificate?', 'A new certificate replaces the old one, which stops working at once. Install the new one, and remove the old one from Android’s settings.', 'Renew') || !mounted) return;
    await run('caRenew', 'A new certificate was saved to Downloads');
  }

  Future<void> remove() async {
    if (!await sure(context, 'Remove the certificate?', 'Its key is deleted, so the installed copy stops working at once. Remove it from Android’s settings too. Any running decryption stops.', 'Remove') || !mounted) return;
    setState(() => busy = true);
    try { await Phone.ask('caDelete'); } on PlatformException catch (e) { if (mounted) context.say(e.message ?? 'That didn’t work'); }
    if (mounted) { setState(() { busy = false; file = null; }); await openSettings(); }
    await Phone.it.glance();
  }

  Widget _box(List<Widget> l) => Container(decoration: BoxDecoration(border: Border.all(color: context.t.p3), borderRadius: BorderRadius.circular(8)), clipBehavior: Clip.antiAlias, child: Material(color: Colors.transparent, child: Column(children: l)));
  Widget _step(int n, bool done, String title, String text, Widget? act, {bool first = false}) => Container(
    constraints: const BoxConstraints(minHeight: 54), padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: first ? null : BoxDecoration(border: Border(top: BorderSide(color: context.t.line, width: .8))),
    child: Row(children: [
      SizedBox(width: 16, child: Center(child: done ? Icon(LucideIcons.check, size: 16, color: context.t.ok) : Text('$n', style: mono(13.5, c: context.t.dim)))), const SizedBox(width: 10),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: sans(14, w: 600, c: context.t.ink)), Text(text, style: sans(12.5, c: context.t.dim))])),
      if (act != null) Padding(padding: const EdgeInsets.only(left: 10), child: act),
    ]),
  );
  Widget _say(String s) => Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 8), child: Text(s, style: sans(13.5, c: context.t.dim)));

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: Phone.it, builder: (context, _) {
    final ca = Phone.it.ca;
    final made = ca['made'] == true, installed = ca['installed'] == true, until = ca['until'] as int?, sha = ca['sha'] as String?;
    final expired = made && until != null && until < DateTime.now().millisecondsSinceEpoch;
    final (note, state, icon) = !made
        ? ('Not set up yet. Create it, then install it so apps on this phone can accept it.', null, LucideIcons.badgeCheck)
        : expired
            ? ('The certificate expired on ${day(until)}. Renew it, then install the new one.', 'stop', LucideIcons.badgeX)
            : installed
                ? ('Installed. It works until ${day(until ?? 0)}.', 'ok', LucideIcons.badgeCheck)
                : ('Saved but not installed yet. Install it so apps can accept it.', 'wait', LucideIcons.badgeAlert);
    return Page(
      title: 'Backchatter certificate',
      refresh: Phone.it.glance,
      bottom: !made
          ? [Btn('Create and save', busy ? null : save, icon: LucideIcons.badgeCheck, kind: Kind.read, wide: true, busy: busy)]
          : expired
              ? [Btn('Renew the certificate', busy ? null : renew, icon: LucideIcons.refreshCw, kind: Kind.read, wide: true, busy: busy)]
              : installed
                  ? [Btn('Renew', busy ? null : renew, icon: LucideIcons.refreshCw, kind: Kind.outline, wide: true), Btn('Remove', busy ? null : remove, icon: LucideIcons.trash2, kind: Kind.stop, wide: true)]
                  : [Btn('Open Android settings to install', install, icon: LucideIcons.externalLink, kind: Kind.read, wide: true)],
      children: [
        Padding(padding: const EdgeInsets.only(top: 4), child: Note(note, state: state, icon: icon)),
        _say('This is your own certificate. When it’s installed and an app accepts added certificates, Backchatter can read that app’s encrypted traffic. Its key stays in this phone’s secure hardware and never leaves. It works for 7 days.'),
        if (made && installed && !expired) ...[
          const Head('Details'),
          Facts([
            if (sha != null) ('Fingerprint', sha),
            ('Key', 'Kept in this phone’s secure hardware'),
            ('Until', when(until ?? 0)),
          ]),
          const Padding(padding: EdgeInsets.only(left: 40), child: Note('Remove the certificate in Android’s settings when you finish, so apps can’t be read by it.')),
        ] else ...[
          const Head('Get it installed'),
          Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: _box([
            _step(1, made, 'Create it', sha == null ? 'Made when you save it' : 'SHA-256 ${sha.substring(0, min(11, sha.length))}…', null, first: true),
            _step(2, file != null, 'Save it to Downloads', file ?? 'A file that ends in .crt', Btn(file == null ? 'Save' : 'Again', busy ? null : save, kind: file == null ? Kind.solid : Kind.outline, busy: busy)),
            _step(3, installed, 'Install it', 'In Android’s settings, search for “CA certificate”, tap Install anyway, then pick the file', Btn('Settings', file == null && !made ? null : openSettings, kind: file == null ? Kind.outline : Kind.solid)),
          ])),
        ],
      ],
    );
  });
}
