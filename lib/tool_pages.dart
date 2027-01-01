import 'board.dart';
import 'nfc.dart';
import 'phone.dart';
import 'shell.dart';
import 'tools.dart';
import 'ui.dart';
import 'usb.dart';

const lab = [
  Tool('nfc', LucideIcons.nfc, 'NFC', 'Reads, keeps and writes tags', mode: Mode.open, lab: true),
  Tool('aux', LucideIcons.circuitBoard, 'Aux board', 'ESP32-P4 Nano on USB-C', mode: Mode.open, lab: true),
  Tool('usb', LucideIcons.usb, 'USB-C', 'What a plugged-in device says it is', mode: Mode.open, lab: true),
  Tool('shell', LucideIcons.terminal, 'Shell', 'A command line inside this app', mode: Mode.open, lab: true),
];
String labWord(String id) => toolOf(id).tells;

/// Tools with a page of their own. The others open on [RunPage].
Widget? pageOf(Tool t) => switch (t.id) {
  'nfc' => const NfcPage(), 'aux' => const BoardPage(), 'usb' => const UsbPage(), 'shell' => const ShellPage(),
  _ => null,
};

/// What a run found, under the headline.
List<Widget> bodyOf(BuildContext context, String id, Rec d) => const [];
