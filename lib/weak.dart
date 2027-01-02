import 'phone.dart';

/// What is weak about how a Wi-Fi network protects itself: a word for the list, and why it matters. Only from what the network itself announces.
/// [bad] means that it needs the owner's eye.
List<({String name, String says, bool bad})> weak(Rec n) {
  final s = '${n['security']}'.toLowerCase();
  return [
    if (s == 'open') (name: 'open', says: 'Anyone nearby can read what an app or website doesn’t encrypt itself.', bad: true),
    if (s == 'wep') (name: 'WEP', says: 'Broken since 2001. Anyone nearby can work out the key from the traffic.', bad: true),
    if (s == 'wpa') (name: 'old WPA', says: 'The first WPA, replaced in 2004. Switch the router to WPA2 or WPA3.', bad: true),
    if (n['tkip'] == true) (name: 'TKIP', says: 'Still allows the old TKIP encryption, which has known holes. Set the router to AES only.', bad: true),
    if (n['wps'] == true) (name: 'WPS', says: 'Joining with WPS is on. On some routers its short PIN can be guessed. Turn it off if nobody uses it.', bad: true),
    if (n['pmf'] == 'none') (name: 'no frame protection', says: 'Anyone nearby can throw devices off this network, because its management frames aren’t protected (PMF). Common with WPA2.', bad: false),
  ];
}
