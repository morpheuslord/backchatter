part of 'board.dart';

/// Why a device's traffic stays closed. The phone sends the short name.
String _closed(Object? why, Rec d) => switch (why) {
  'none' => 'No handshake in this capture. It was already on the network. Capture again while it joins.',
  'half' => 'Its handshake isn’t complete. Capture again while it joins.',
  'wrong' => 'Its handshake doesn’t fit this password.',
  'unsure' => 'With TKIP, only frames after the handshake show whether the password fits. There are none that can be opened here.',
  'other' => 'It used another password or key.',
  'early' => '${many(d['early'] as int, 'frame')} came before the key was known.',
  'group' => 'No key for broadcasts. It comes in message 3 of a handshake.',
  'bad' => '${many(d['bad'] as int, 'frame')} didn’t fit its key. ${d['bad'] == 1 ? 'It' : 'They'} may be damaged, or a new handshake was missed.',
  'cut' => '${many(d['cut'] as int, 'frame')} cut short. What is missing is needed to check ${d['cut'] == 1 ? 'it' : 'them'}.',
  'wpa3' => 'It joined with WPA3, which makes a new secret each time. The password can’t open it.',
  'owe' => 'It made a new secret when it joined. No password can open it.',
  'enterprise' => 'It signed in with an account, not with the shared password.',
  'fast' => 'It joined with fast roaming, which this app can’t open yet.',
  'cipher' => 'It uses a newer encryption, which this app can’t open yet.',
  _ => '',
};

/// The devices that agreed on keys, and how much of that was heard. [live] also lists the messages.
List<Widget> _shakes(BuildContext context, Object? state, {bool live = false}) {
  final s = Rec.from(state as Map? ?? const {}), t = context.t, l = recs(s['devices']), news = recs(s['news']);
  return [
    const Head('Handshakes'),
    _say(context, 'Four messages in which a device and the network agree on keys.${l.isNotEmpty ? '' : live ? ' None yet. They come when a device joins, so turn Wi-Fi off and on again on your own device.' : ' None in this capture.'}', top: 0),
    for (final d in l) _shake(context, d, t, live),
    if ((s['short'] as int? ?? 0) > 0) Note('${many(s['short'] as int, 'message')} cut short on the way, and not used.', state: 'wait', icon: LucideIcons.scissors),
    if (live) for (final m in news.take(6)) Line(
      icon: m['up'] == true ? LucideIcons.arrowUp : LucideIcons.arrowDown, title: switch (m['n']) { 5 => 'New key for broadcasts', 6 => 'New broadcast key confirmed', _ => 'Message ${m['n']} of 4' },
      sub: '${m['up'] == true ? 'From' : 'To'} ${m['address']}${m['cut'] == true ? ', cut short' : ''}', end: Text(hms(m['at'] as int), style: mono(13, c: t.dim)),
    ),
  ];
}

Widget _shake(BuildContext context, Rec d, Tones t, bool live) {
  final got = (d['got'] as List).cast<int>(), ready = d['ready'] == true, how = d['how'];
  final (text, color, icon) = how != null ? (_closed(how, d), t.wait, LucideIcons.circleAlert) : ready ? (got.contains(3) ? 'Complete. The password opens its traffic.' : 'Enough for its own traffic. Broadcasts need message 3.', t.ok, LucideIcons.check) : d['cut'] == true ? ('A message was cut short', t.wait, LucideIcons.circleAlert) : (live ? 'Not enough yet' : 'Not enough to open its traffic', t.dim, LucideIcons.hourglass);
  return Padding(padding: const EdgeInsets.fromLTRB(16, 9, 16, 9), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Wrap(spacing: 12, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
      Text('${d['address']}', style: mono(14, c: t.ink)),
      Semantics(label: 'Heard ${got.where((n) => n < 5).join(', ')} of 4', excludeSemantics: true, child: Row(mainAxisSize: MainAxisSize.min, spacing: 4, children: [
        for (var n = 1; n < 5; n++) Container(width: 24, height: 22, alignment: Alignment.center, decoration: BoxDecoration(color: got.contains(n) ? t.ink : null, border: Border.all(color: got.contains(n) ? t.ink : t.p3), borderRadius: BorderRadius.circular(4)), child: Text('$n', textScaler: TextScaler.noScaling, style: mono(12, c: got.contains(n) ? t.bg : t.dim))),
      ])),
    ]),
    const SizedBox(height: 4),
    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Padding(padding: const EdgeInsets.only(top: 2, right: 5), child: Icon(icon, size: 13, color: color)), Expanded(child: Text(text, style: sans(13, c: color)))]),
  ]));
}

/// A saved capture of frames. One of a Wi-Fi network can be opened with its password.
class PcapPage extends StatelessWidget {
  const PcapPage(this.f, {super.key});
  final Rec f;
  @override
  Widget build(BuildContext context) => LabGate(title: 'Capture', why: 'Shows what the board captured.', build: (chip) => _Pcap(f, chip));
}

class _Pcap extends StatefulWidget {
  const _Pcap(this.f, this.chip);
  final Rec f;
  final Widget chip;
  @override
  State<_Pcap> createState() => _PcapState();
}

class _PcapState extends State<_Pcap> {
  // Gone when the page or the Lab closes.
  final key = TextEditingController(), net = TextEditingController();
  Rec? m, r;
  String? failed;
  bool busy = false, seen = false, all = false;
  String get name => widget.f['name'] as String;

  @override
  void initState() { super.initState(); look(); }
  @override
  void dispose() { key.dispose(); net.dispose(); super.dispose(); }

  Future<void> look() async {
    try { final x = await Phone.row('board.wifi.look', name); if (mounted) setState(() => m = x); } on PlatformException catch (e) { if (mounted) setState(() => failed = e.message ?? 'The phone couldn’t read it'); }
  }
  Future<void> decrypt({bool keep = false}) async {
    FocusScope.of(context).unfocus();
    setState(() => busy = true);
    await attempt(context, () async { final x = await Phone.row('board.wifi.open', {'name': name, 'key': key.text, 'ssid': net.text, 'keep': keep}); if (mounted) setState(() { r = x; all = false; }); });
    if (mounted) setState(() => busy = false);
    if (!keep) return;
    await Bench.it.load();
    if (mounted && r?['file'] != null) context.say('Kept with your captures');
  }
  Future<void> act(String what, [String? said]) async {
    if (!await attempt(context, () => Phone.ask(what, name)) || !mounted) return;
    if (said != null) context.say(said);
    if (what == 'board.delete') { Navigator.pop(context); await Bench.it.load(); }
  }

  @override
  Widget build(BuildContext context) {
    final m = this.m, f = widget.f, wifi = m?['link'] == 'wifi' && m?['confirmed'] == true, kind = m?['kind'], opened = m?['link'] == 'opened';
    final can = wifi && (m!['frames'] as int) > 0 && const {'psk', 'mixed', 'wep', 'open'}.contains(kind);
    return Page(
      title: opened ? 'Decrypted capture' : 'Capture', actions: [widget.chip],
      bottom: can ? [Btn(kind == 'open' ? 'Show what is inside' : 'Decrypt', busy ? null : decrypt, icon: kind == 'open' ? LucideIcons.eye : LucideIcons.lockOpen, wide: true, busy: busy)] : null,
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 8), child: Text(name, style: sans(15.5, w: 600, c: context.t.ink))),
        Facts([
          ('Size', size(f['size'] as num)), ('Made', when(f['at'] as int)),
          if (m != null) ...[
            ('Frames', '${m['frames']}${m['cut'] as int > 0 ? ', ${m['cut']} cut short' : ''}'),
            if (wifi) ...[('Network', m['ssid'] as String? ?? 'Name not heard'), ('Address', m['net'] as String?), ('Protection', switch (kind) { 'open' => 'None', 'wep' => 'WEP, easy to break', 'mixed' => 'WPA2 and WPA3', 'wpa3' => 'WPA3', 'owe' => 'Encrypted, no password', 'enterprise' => 'Company login', _ => 'WPA or WPA2 password' }), ('With data', '${m['data']} frames, ${m['closed']} encrypted')],
          ],
          ('Opens in', 'Wireshark'),
        ]),
        if (failed != null) Note(failed!, state: 'stop'),
        if (m == null && failed == null) const Padding(padding: EdgeInsets.all(24), child: Center(child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)))),
        if (m?['link'] == 'wifi' && m?['confirmed'] == false) const Note('Only a capture of one network that you confirmed can be decrypted. To get one, find the network and choose “Capture it”.', icon: LucideIcons.lock),
        if (opened) ...[const Note('This file holds traffic that was encrypted in the air. Anyone who has the file can read it.', state: 'wait', icon: LucideIcons.lockOpen), ..._inside(recs(m!['inside']), m['over'] == true)],
        if (wifi) ...[
          ..._ask(kind),
          if (r != null) ..._result(r!),
          if (const {'psk', 'mixed', 'wpa3', 'owe', 'enterprise'}.contains(kind)) ..._shakes(context, m!['shakes']),
        ],
        const Head('The file'),
        Line(icon: LucideIcons.download, title: 'Save to Downloads', sub: opened ? 'Other apps can read it there' : null, lines: 2, onTap: () => act('board.save', 'Saved to Downloads')),
        Line(icon: LucideIcons.share2, title: 'Share', sub: 'Puts a copy in Downloads first', onTap: () => act('board.share')),
        Line(icon: LucideIcons.trash2, title: 'Delete', onTap: () => act('board.delete', 'Deleted')),
      ],
    );
  }

  List<Widget> _ask(Object? kind) {
    if (kind == 'open') return const [Note('This network has no encryption. Anyone nearby can read what isn’t protected in another way.', state: 'wait', icon: LucideIcons.lockOpen)];
    if (!const {'psk', 'mixed', 'wep'}.contains(kind)) return [const Head('Decrypt'), Note(switch (kind) { 'wpa3' => 'WPA3 makes a new secret for every connection, so the password can’t open a capture.', 'owe' => 'This network has no password. Each connection makes its own secret, which isn’t in the capture.', _ => 'Everyone signs in with an account here, so there is no shared password that opens a capture.' }, icon: LucideIcons.lock)];
    final wep = kind == 'wep';
    return [
      const Head('Decrypt'),
      if (m!['ssid'] == null && !wep) _label(context, 'Network name', Field(controller: net, hint: 'The network hides it', data: true)),
      _label(context, wep ? 'WEP key' : 'Wi-Fi password', Row(spacing: 4, children: [
        Expanded(child: Field(controller: key, hint: wep ? '5 or 13 characters, or hex digits' : 'The one you join with', data: true, hide: !seen, onSubmit: (_) => decrypt())),
        Tap(seen ? LucideIcons.eyeOff : LucideIcons.eye, seen ? 'Hide' : 'Show', () => setState(() => seen = !seen)),
      ])),
      _say(context, 'It stays on this page, is never saved, and is forgotten when you leave.'),
    ];
  }

  List<Widget> _result(Rec r) {
    final n = r['opened'] as int, of = r['sealed'] as int, cut = r['cut'] as int, l = recs(r['devices']), wep = r['kind'] == 'wep', open = r['kind'] == 'open', why = {for (final d in l) if (d['address'] != null && (d['sealed'] as int) > 0) d['why']};
    final (text, state) = switch (r) {
      _ when open => ('${many(r['plain'] as int, 'frame')} with data. None had to be decrypted.', null),
      {'wrong': true} => (wep ? 'This key doesn’t fit. It opened none of ${many(of, 'encrypted frame')}.' : 'This password doesn’t fit. Every usable handshake in this capture was made with another one. Check capital letters too.', 'stop'),
      _ when n > 0 => ('$n of ${many(of, 'encrypted frame')} decrypted.', 'ok'),
      _ when of == 0 => ('${r['fits'] == true ? 'The password is right, but there' : 'There'} are no encrypted frames with data in this capture.', 'wait'),
      {'fits': true} => ('The password is right, but no frame could be opened. The reasons are below.', 'wait'),
      _ when cut == of => ('Every encrypted frame was cut short, so none can be checked and opened.', 'wait'),
      _ when why.every(const {'none', 'half'}.contains) => ('No usable handshake, so the password can’t be tried. Start a new capture, then turn Wi-Fi off and on again on your device.', 'wait'),
      _ => ('No frame could be opened. The reasons are below.', 'wait'),
    };
    return [
      const SizedBox(height: 8),
      if (!open) Totals([('Decrypted', '$n'), ('Still closed', '${of - n}'), ('Cut short', '$cut')]),
      Note(text, state: state, icon: switch (state) { 'ok' => LucideIcons.circleCheck, 'stop' => LucideIcons.circleX, 'wait' => LucideIcons.circleAlert, _ => LucideIcons.info }),
      if (n > 0 || open) ..._inside(recs(r['inside']), r['over'] == true),
      if (r['wrong'] != true && l.any((d) => (d['sealed'] as int) > 0)) ...[
        const Head('By device'),
        for (final d in l) if ((d['sealed'] as int) > 0) Line(
          icon: d['address'] == null ? LucideIcons.radioTower : LucideIcons.laptop, title: d['address'] as String? ?? 'Broadcasts to everyone', data: d['address'] != null, lines: 3,
          sub: d['why'] == null ? 'All decrypted' : _closed(d['why'], d), subIcon: d['why'] == null ? LucideIcons.check : LucideIcons.circleAlert, subColor: d['why'] == null ? context.t.ok : context.t.wait, end: Text('${d['opened']}/${d['sealed']}', style: mono(13, c: context.t.dim)),
        ),
      ],
      if (n > 0) ...[
        if (r['file'] != null) Line(icon: LucideIcons.circleCheck, title: r['file'] as String, lines: 2, sub: r['full'] == true ? 'Reached the limit of 64 MB, so the end is missing' : 'Kept with your captures. Tap to open it.', onTap: () { final f = Bench.it.files.where((f) => f['name'] == r['file']).firstOrNull; if (f != null) context.go(PcapPage(f)); })
        else Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 4), child: Row(children: [Btn('Keep a decrypted file', busy ? null : () => decrypt(keep: true), icon: LucideIcons.fileDown, kind: Kind.outline, wide: true)])),
      ],
    ];
  }

  List<Widget> _inside(List<Rec> l, bool over) => [
    Head('What is inside', note: l.isEmpty ? null : '${l.length}${over ? ' or more' : ''}'),
    if (l.isEmpty) _say(context, 'No names, servers or plain web requests. The rest is for Wireshark.', top: 0),
    for (final x in l.take(all ? l.length : 20)) Line(
      icon: switch (x['kind']) { 'dns' => LucideIcons.search, 'tls' => LucideIcons.lock, 'http' => LucideIcons.globe, _ => LucideIcons.server }, title: '${x['text']}', data: true, lines: 2,
      sub: [
        switch (x['kind']) { 'dns' => 'Name that was looked up${x['more'] == null ? '' : ': ${x['more']}'}', 'tls' => 'Server of an HTTPS connection', 'http' => 'Plain web request', _ => 'Server, ${x['more']}' },
        if ((x['n'] as int) > 1) '${x['n']} times', x['closed'] == true ? 'decrypted' : 'was not encrypted',
      ].join(', '), subIcon: x['closed'] == true ? LucideIcons.lockOpen : null,
    ),
    if (l.length > 20 && !all) Line(icon: LucideIcons.chevronDown, title: 'Show all ${l.length}', end: const SizedBox(), onTap: () => setState(() => all = true)),
  ];
}
