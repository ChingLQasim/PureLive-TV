import 'package:live_core/live_core.dart';
import 'package:live_danmaku/live_danmaku.dart';
import 'package:live_net/live_net.dart';

/// Builds a platform adapter on [http]; [proxy] is for the sockets some
/// adapters open themselves (niconico seats, FC2 controls).
typedef SiteFactory = LiveSite Function(LiveHttp http, ProxyPolicy proxy);

/// Builds a danmaku connection; [site] is the room's adapter (niconico's
/// connection needs it).
typedef DanmakuFactory = DanmakuConnection Function(LiveHttp http, ProxyPolicy proxy, LiveSite site);

/// The anonymous adapters of the 4 retained TV platforms.
Map<String, SiteFactory> siteFactories({CookieVault? cookies}) {
  final vault = cookies ?? MemoryCookieVault();
  return {
    SiteIds.bilibili: (http, _) => BilibiliSite(http, cookies: vault),
    SiteIds.douyu: (http, _) => DouyuSite(http, cookies: vault),
    SiteIds.huya: (http, _) => HuyaSite(http, cookies: vault),
    SiteIds.douyin: (http, _) => DouyinSite(http, cookies: vault),
  };
}

/// The danmaku connections of the 4 retained TV platforms.
final Map<String, DanmakuFactory> danmakuFactories = {
  SiteIds.bilibili: (_, proxy, _) => BilibiliDanmakuConnection(proxy: proxy),
  SiteIds.douyu: (_, proxy, _) => DouyuDanmakuConnection(proxy: proxy),
  SiteIds.huya: (_, proxy, _) => HuyaDanmakuConnection(proxy: proxy),
  SiteIds.douyin: (http, proxy, _) => DouyinDanmakuConnection(http: http, proxy: proxy),
};

/// The proxy rules of a patrol: domestic platforms always direct, overseas
/// ones through [overseasProxy] when given (`FixedProxyPolicy(perSite: …)`).
FixedProxyPolicy patrolProxyPolicy({required Iterable<String> overseas, ProxyRoute? overseasProxy}) => FixedProxyPolicy(
  perSite: {
    if (overseasProxy != null)
      for (final site in overseas) site: overseasProxy,
  },
);

/// `host:port` as a proxy route; throws [FormatException] otherwise.
HttpProxyRoute parseProxy(String value) {
  final text = normalizeProxyHost(value);
  final colon = text.lastIndexOf(':');
  if (colon <= 0 || colon == text.length - 1) throw FormatException('Expected host:port', value);
  var host = text.substring(0, colon);
  if (host.startsWith('[') && host.endsWith(']')) host = host.substring(1, host.length - 1);
  final port = int.tryParse(text.substring(colon + 1));
  if (port == null || !isValidProxyPort(port) || host.isEmpty) throw FormatException('Expected host:port', value);
  return HttpProxyRoute(host, port);
}
