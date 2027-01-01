/// Well-known advertising, analytics and tracking servers, by the company behind them.
/// The names come from those companies' own integration guides. It marks a contact, it never blocks one.
const _known = {
  'Google Ads': ['doubleclick.net', 'googlesyndication.com', 'googleadservices.com', 'googletagservices.com', 'admob.com', 'adservice.google.com', '2mdn.net'],
  'Google Analytics': ['google-analytics.com', 'googletagmanager.com', 'app-measurement.com', 'analytics.google.com', 'firebaselogging.googleapis.com', 'firebaselogging-pa.googleapis.com'],
  'Crashlytics': ['crashlytics.com', 'crashlyticsreports-pa.googleapis.com', 'firebase-settings.crashlytics.com'],
  'Meta': ['graph.facebook.com', 'connect.facebook.net', 'an.facebook.com', 'pixel.facebook.com', 'web.facebook.com'],
  'AppsFlyer': ['appsflyer.com', 'appsflyersdk.com', 'onelink.me'],
  'Adjust': ['adjust.com', 'adjust.io', 'adjust.world', 'adj.st'],
  'Branch': ['branch.io', 'app.link', 'bnc.lt'],
  'Kochava': ['kochava.com'],
  'Singular': ['singular.net'],
  'Amplitude': ['amplitude.com'],
  'Mixpanel': ['mixpanel.com', 'mxpnl.com'],
  'Segment': ['segment.io', 'segment.com'],
  'CleverTap': ['clevertap-prod.com', 'wzrkt.com', 'clevertap.com'],
  'MoEngage': ['moengage.com'],
  'WebEngage': ['webengage.com'],
  'Braze': ['braze.com', 'appboy.com', 'braze.eu'],
  'OneSignal': ['onesignal.com'],
  'Flurry': ['flurry.com'],
  'Unity Ads': ['unityads.unity3d.com', 'unity3dusercontent.com', 'iads.unity3d.com'],
  'AppLovin': ['applovin.com', 'applvn.com'],
  'ironSource': ['ironsrc.com', 'supersonicads.com', 'ironsrc.mobi'],
  'Vungle': ['vungle.com', 'liftoff.io'],
  'InMobi': ['inmobi.com', 'inmobicdn.net'],
  'Chartboost': ['chartboost.com'],
  'Digital Turbine': ['digitalturbine.com', 'inner-active.mobi', 'fyber.com'],
  'Mintegral': ['mintegral.com', 'mtgglobals.com', 'rayjump.com'],
  'Pangle': ['pangle.io', 'pangleglobal.com', 'pangolin-sdk-toutiao.com'],
  'TikTok Analytics': ['analytics.tiktok.com', 'analytics-sg.tiktok.com', 'business-api.tiktok.com'],
  'Amazon Ads': ['amazon-adsystem.com'],
  'Criteo': ['criteo.com', 'criteo.net'],
  'Taboola': ['taboola.com'],
  'Outbrain': ['outbrain.com'],
  'Xandr': ['adnxs.com'],
  'The Trade Desk': ['adsrvr.org'],
  'PubMatic': ['pubmatic.com'],
  'Magnite': ['rubiconproject.com', 'spotxchange.com'],
  'OpenX': ['openx.net'],
  'Index Exchange': ['casalemedia.com', 'indexww.com'],
  'Smaato': ['smaato.net'],
  'Moloco': ['moloco.com', 'adsmoloco.com'],
  'BidMachine': ['bidmachine.io'],
  'Moat': ['moatads.com'],
  'DoubleVerify': ['doubleverify.com'],
  'Integral Ad Science': ['adsafeprotected.com'],
  'comScore': ['scorecardresearch.com'],
  'Nielsen': ['imrworldwide.com'],
  'Hotjar': ['hotjar.com', 'hotjar.io'],
  'Microsoft Clarity': ['clarity.ms'],
  'FullStory': ['fullstory.com'],
  'New Relic': ['nr-data.net', 'newrelic.com'],
  'Sentry': ['sentry.io'],
  'Bugsnag': ['bugsnag.com'],
  'Datadog': ['browser-intake-datadoghq.com'],
  'Adobe': ['demdex.net', 'omtrdc.net', 'everesttech.net', 'adobedtm.com'],
  'Oracle': ['bluekai.com'],
  'LiveRamp': ['rlcdn.com'],
  'X Ads': ['ads-twitter.com', 'ads-api.twitter.com', 'analytics.twitter.com'],
  'Pinterest': ['ct.pinterest.com'],
  'Snap': ['tr.snapchat.com', 'sc-static.net'],
  'LinkedIn Ads': ['ads.linkedin.com', 'px.ads.linkedin.com'],
  'Yandex Metrica': ['appmetrica.yandex.net', 'mc.yandex.ru', 'appmetrica.yandex.ru'],
  'Microsoft Ads': ['bat.bing.com', 'adsdk.microsoft.com'],
  'Pushwoosh': ['pushwoosh.com'],
  'Airship': ['urbanairship.com'],
  'Countly': ['count.ly'],
  'Leanplum': ['leanplum.com'],
  'Tapjoy': ['tapjoy.com', 'tapjoyads.com'],
  'AdColony': ['adcolony.com'],
};

final Map<String, String> _of = {for (final e in _known.entries) for (final d in e.value) d: e.key};

List<String> get trackerNames => _of.keys.toList();

/// The tracking company behind a server name, or null.
String? tracker(String? host) {
  if (host == null) return null;
  var h = host.toLowerCase();
  while (true) {
    final c = _of[h];
    if (c != null) return c;
    final i = h.indexOf('.');
    if (i < 0) return null;
    h = h.substring(i + 1);
  }
}
