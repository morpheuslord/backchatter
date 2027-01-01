import 'dart:async';

import 'iso.dart';
import 'lab.dart';
import 'phone.dart';
import 'previews.dart';
import 'ui.dart';
import 'words.dart';

/// Icon, name, and the short word on the drawing.
(IconData, String, String) _job(String? j) => switch (j) {
  'keyboard' => (LucideIcons.keyboard, 'Keyboard', 'KEYS'), 'mouse' => (LucideIcons.mouse, 'Mouse', 'MOUSE'), 'input' => (LucideIcons.gamepad2, 'Buttons', 'KEYS?'), 'disk' => (LucideIcons.hardDrive, 'Storage', 'DISK'),
  'network' => (LucideIcons.ethernetPort, 'Network card', 'NET'), 'audio' => (LucideIcons.headphones, 'Sound', 'SOUND'), 'serial' => (LucideIcons.cable, 'Serial port', 'SERIAL'), 'camera' => (LucideIcons.camera, 'Camera', 'VIDEO'),
  'photo' => (LucideIcons.image, 'Photos and files', 'FILES'), 'printer' => (LucideIcons.printer, 'Printer', 'PRINT'), 'hub' => (LucideIcons.network, 'Hub', 'HUB'), 'card' => (LucideIcons.creditCard, 'Smart card', 'CARD'),
  'radio' => (LucideIcons.radio, 'Radio', 'RADIO'), 'debug' => (LucideIcons.bug, 'Debugging', 'DEBUG'), 'update' => (LucideIcons.download, 'Firmware update', 'UPDATE'), _ => (LucideIcons.circleQuestionMark, 'Something else', 'OTHER'),
};

class UsbPage extends StatelessWidget {
  const UsbPage({super.key});
  @override
  Widget build(BuildContext context) => LabGate(title: 'USB-C', why: 'See what a stick, cable or adapter says it is.', build: (chip) => _Usb(chip));
}

class _Usb extends StatefulWidget {
  const _Usb(this.chip);
  final Widget chip;
  @override
  State<_Usb> createState() => _UsbState();
}

class _UsbState extends State<_Usb> {
  Rec? s;
  int tab = 0;
  Timer? _tick;
  StreamSubscription? _sub;
  @override
  void initState() {
    super.initState();
    look();
    _tick = Timer.periodic(const Duration(seconds: 3), (_) => look());
    _sub = Phone.it.said.stream.listen((m) { if (m['new'] == 'usb') look(); });
  }
  @override
  void dispose() { _tick?.cancel(); _sub?.cancel(); super.dispose(); }
  Future<void> look() async { try { final r = await Phone.row('usb.look'); if (mounted) setState(() => s = r); } catch (_) {} }

  @override
  Widget build(BuildContext context) {
    final l = recs(s?['devices']);
    return Page(
      title: 'USB-C', actions: [widget.chip], tabs: Tabs([('Device', l.isEmpty ? null : l.length), ('Power and data', null)], tab, (i) => setState(() => tab = i)),
      children: s == null ? const [] : tab == 1 ? power(Rec.from(s!['power'] as Map)) : [
        if (l.isEmpty) const Empty(LucideIcons.usb, 'Nothing is plugged in', 'Plug a stick, cable or adapter into the phone. What it says it is shows up here. A charger or a cable that only carries power says nothing.'),
        for (final d in l) ...device(d),
        const Note('This page hasn’t been tried with real USB devices yet. Android can take a keyboard the moment it is plugged in, so keep unknown sticks away from a phone you need.'),
      ],
    );
  }

  List<Widget> device(Rec d) {
    final t = context.t, jobs = recs(d['jobs']), state = d['state'] as String?, also = d['also'] as String?;
    final odd = switch (also) { 'a keyboard' => 'keyboard', 'a network card' => 'network', 'an input device' => 'input', _ => null };
    return [
      Semantics(image: true, label: 'The device, with one block for each thing it does', child: SizedBox(height: 190, width: double.infinity, child: CustomPaint(painter: DevicePainter(t, [for (final j in jobs) (_job(j['job'] as String?).$3, j['job'] == odd ? state : null)])))),
      Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 10), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(d['name'] as String? ?? 'It gives no name', style: sans(20, w: 600, c: t.ink)), Text(d['maker'] == null ? 'It names no maker' : 'It names ${d['maker']} as its maker', style: sans(14, c: t.dim)),
      ])),
      if (also != null) Note('It looks like a stick or a cable, and also claims to be $also. ${odd == 'network' ? 'This phone’s traffic could go through it.' : 'It could type commands by itself.'} Pull it out.', state: state, icon: LucideIcons.triangleAlert),
      if (also == null && jobs.any((j) => j['job'] == 'keyboard')) Note('It can type. That is normal for a keyboard${jobs.length > 1 ? ', a dock or a security key' : ''}. If you plugged in something else, pull it out.', icon: LucideIcons.keyboard),
      if (d['typing'] == true) const Note('Android already accepted it as a keyboard.', state: 'wait', icon: LucideIcons.circleAlert),
      if (d['board'] == true) const Note('This is the serial chip on the aux board.', icon: LucideIcons.circuitBoard),
      const SizedBox(height: 6),
      for (final j in jobs) Line(lead: Icon(_job(j['job'] as String?).$1, size: 20, color: j['job'] == odd ? t.state(state!) : t.ink), title: _job(j['job'] as String?).$2, sub: j['words'] as String?, lines: 2),
      if (jobs.isEmpty) const Line(icon: LucideIcons.circleQuestionMark, title: 'It doesn’t say what it does'),
      const Head('Its own words'),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10), decoration: BoxDecoration(color: t.p1, borderRadius: BorderRadius.circular(8)),
        child: Column(children: [
          for (final (a, b, c, bad) in [('USB', d['version'] as String? ?? '?', 'Version', false), ('ID', '${d['vid']}:${d['pid']}', 'Maker and product', false), for (final (i, p) in recs(d['parts']).indexed) ('Part ${i + 1}', p['hex'] as String, p['job'] == null ? 'Helper part' : _job(p['job'] as String).$2, p['job'] != null && p['job'] == odd)])
            Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Row(children: [SizedBox(width: 62, child: Text(a, style: mono(13.5, c: t.dim))), Expanded(child: Text(b, style: mono(13.5, c: bad ? t.state(state!) : t.ink))), Flexible(child: Text(c, textAlign: TextAlign.right, style: sans(13, c: bad ? t.state(state!) : t.ink)))])),
        ]),
      )),
      const SizedBox(height: 12),
    ];
  }

  List<Widget> power(Rec p) {
    final from = p['from'], on = from != 'none', uses = (p['uses'] as List? ?? const []).cast<String>(), ma = p['ma'] as int?, mv = p['mv'] as int?;
    return [
      Line(lines: 2, icon: on ? LucideIcons.batteryCharging : LucideIcons.battery, title: on ? 'Powered by ${switch (from) { 'charger' => 'a charger', 'usb' => 'a computer or a slow charger', 'wireless' => 'a wireless charger', _ => 'a dock' }}' : 'Running on the battery', sub: p['level'] == null ? null : '${p['level']}%${p['charging'] == true ? ', charging' : ''}'),
      Facts([
        (p['charging'] == true ? 'Into the battery' : 'Out of the battery', ma == null ? null : '$ma mA'), ('Battery voltage', mv == null ? null : '${(mv / 1000).toStringAsFixed(2)} V'),
        ('Battery power', ma == null || mv == null ? null : '${(ma * mv / 1e6).toStringAsFixed(1)} W'), ('Temperature', p['temp'] == null ? null : '${p['temp']} °C'),
      ]),
      const Head('Who can read the phone over USB'),
      Line(icon: p['debug'] == true ? LucideIcons.circleAlert : LucideIcons.circleCheck, title: p['debug'] == true ? 'USB debugging is on' : 'USB debugging is off', subColor: p['debug'] == true ? context.t.stop : null, lines: 2,
        sub: p['debug'] == true ? 'A computer you approved can read and change this phone. Turn it off in Developer options.' : 'Computers can’t send commands to this phone', onTap: p['debug'] == true ? () => Phone.ask('settings', 'android.settings.APPLICATION_DEVELOPMENT_SETTINGS') : null),
      if (p['wireless'] == true) Line(icon: LucideIcons.circleAlert, title: 'Wireless debugging is on', sub: 'The same, over Wi-Fi', subColor: context.t.stop, onTap: () => Phone.ask('settings', 'android.settings.APPLICATION_DEVELOPMENT_SETTINGS')),
      if (p['known'] != true) const Line(icon: LucideIcons.circleQuestionMark, title: 'Data over the cable', sub: 'Android doesn’t say on this phone')
      else Line(icon: LucideIcons.usb, lines: 2, title: p['computer'] != true ? 'No computer is connected' : uses.isEmpty ? 'A computer is connected, and only charges' : 'A computer is connected', sub: p['computer'] == true && uses.isNotEmpty ? 'It may use: ${uses.join(', ')}' : 'Nothing is shared over the cable'),
      Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 0), child: Text('Checked ${hms(DateTime.now().millisecondsSinceEpoch)}. Android measures at the battery, so the charger itself gives more than this.', style: sans(13, c: context.t.dim))),
    ];
  }
}
