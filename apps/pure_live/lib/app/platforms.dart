import 'dart:async';

import 'package:live_core/live_core.dart';
import 'package:live_danmaku/live_danmaku.dart';
import 'package:live_net/live_net.dart';
import 'package:live_store/live_store.dart';
import 'package:pure_live/shared/danmaku/connection_health.dart';
import 'package:pure_live/shared/danmaku/managed_connection.dart';

/// The app proxy settings as live_net's [ProxyPolicy] (3.x
/// `buildProxyDirective` over `enableAppProxy`, `appProxyHost`,
/// `appProxyPort`). Read at every request and handshake, so a change needs
/// no new client (3.x rebuilt dio).
final class SettingsProxyPolicy implements ProxyPolicy {
  /// Creates the policy over [settings].
  new(this.settings);

  /// The settings.
  final SettingsStore settings;

  @override
  ProxyRoute routeFor(String site, Uri url) => proxyRouteFrom(
    enabled: settings.get(Settings.enableAppProxy),
    host: settings.get(Settings.appProxyHost),
    port: settings.get(Settings.appProxyPort),
  );
}

/// The playback proxy settings as live_net's [ProxyPolicy] (3.x
/// `PlaybackProxyPolicy` over `enableProxy`, `proxyHost`, `proxyPort`; F.0a):
/// the route of the live room's video streams (mpv's `http-proxy`, the
/// playback relay's upstream requests). Separate from the app proxy
/// ([SettingsProxyPolicy]) as in 3.x: switched off, streams go direct even
/// when the app proxy is on. Recording keeps the app proxy (3.x routed its
/// relays through `enableAppProxy`). Read at every request.
final class PlaybackProxyPolicy implements ProxyPolicy {
  /// Creates the policy over [settings].
  new(this.settings);

  /// The settings.
  final SettingsStore settings;

  @override
  ProxyRoute routeFor(String site, Uri url) => proxyRouteFrom(
    enabled: settings.get(Settings.enableProxy),
    host: settings.get(Settings.proxyHost),
    port: settings.get(Settings.proxyPort),
  );
}

/// The sealed cookies as live_net's [CookieVault] (M9: `cookieFor` and
/// `cookieChanges` of the secret store).
final class StoreCookieVault implements CookieVault {
  /// Creates the vault over [secrets].
  new(this.secrets);

  /// The secrets.
  final SecretStore secrets;

  @override
  String? cookieFor(String site) => secrets.cookieFor(site);

  @override
  Stream<String> get changes => secrets.cookieChanges;
}

/// Douyu's renewable login (3.x kept LTP0, DID and the save time next to
/// the cookie).
final class StoreDouyuLogin implements DouyuLoginStore {
  /// Creates the login over [store].
  new(this.store);

  /// The store.
  final LiveStore store;

  @override
  String? get longTermKey => store.secrets.read(SecretRefs.douyuLtp0);

  @override
  String? get deviceId => store.secrets.read(SecretRefs.douyuDid);

  @override
  DateTime? get savedAt {
    final seconds = store.settings.get(Settings.douyuCookieSavedAt);
    return seconds <= 0 ? null : DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);
  }

  @override
  Future<void> saveRenewed(String cookie, DateTime renewedAt) async {
    await store.secrets.setCookie(SiteIds.douyu, cookie);
    await store.settings.set(Settings.douyuCookieSavedAt, renewedAt.millisecondsSinceEpoch ~/ 1000);
  }
}

/// The video codecs the player decodes, as stream lines name them (UPGRADES
/// 8-8, E06.2 c4): the app's libmpv carries FFmpeg's H.264 and HEVC
/// decoders and dav1d for AV1, and falls back to software when the
/// hardware cannot (`hwdec-software-fallback`), so all three play.
const Set<String> engineVideoCodecs = {'avc', 'hevc', 'av1'};

/// What the platform adapters share.
final class PlatformDeps {
  /// Creates the dependencies.
  new({
    required this.http,
    required this.proxy,
    required this.cookies,
    required this.store,
    this.videoCodecs = _engineVideoCodecs,
  });

  static Set<String> _engineVideoCodecs() => engineVideoCodecs;

  /// The HTTP client of every adapter (per-platform proxy routes inside).
  final LiveHttp http;

  /// The proxy rules (sockets of the danmaku connections).
  final ProxyPolicy proxy;

  /// The user's cookies.
  final CookieVault cookies;

  /// Storage (settings read at each request).
  final LiveStore store;

  /// The video codecs the player decodes ([engineVideoCodecs]).
  final Set<String> Function() videoCodecs;
}

/// The four retained TV platforms, each built on first use and then kept
/// (M3 `SiteRegistry`).
SiteRegistry buildSiteRegistry(PlatformDeps deps) {
  final http = deps.http;
  final cookies = deps.cookies;
  final settings = deps.store.settings;
  // The sites take a two-way switch (H.264 or HEVC): on exactly when the
  // setting asks for H.264 itself. 自动, H.265, AV1, VP9 and VP8 turn it
  // off, so Bilibili (`codec=0,1,2`) and Douyu (`hevc=1`) offer every codec
  // and the player orders them.
  bool preferH264() => settings.get(Settings.preferredVideoCodec) == VideoCodecs.h264;
  return SiteRegistry({
    SiteIds.bilibili: () => BilibiliSite(
      http,
      cookies: cookies,
      storedUid: () => settings.get(Settings.bilibiliUid),
      preferRaw: () => settings.get(Settings.bilibiliPreferRaw),
      additionalCodecs: () => !preferH264(),
    ),
    SiteIds.douyu: () => DouyuSite(
      http,
      cookies: cookies,
      login: StoreDouyuLogin(deps.store),
      forceRenewal: () => settings.get(Settings.douyuForceRenew),
      additionalCodecs: () => !preferH264(),
    ),
    SiteIds.huya: () => HuyaSite(http, cookies: cookies, preferH264: preferH264),
    SiteIds.douyin: () => DouyinSite(http, cookies: cookies, preferH264: preferH264),
  });
}

/// The danmaku connections for the four retained TV platforms.
DanmakuRegistry buildDanmakuRegistry(PlatformDeps deps, SiteRegistry sites) {
  final http = deps.http;
  final proxy = deps.proxy;
  final settings = deps.store.settings;
  final generic = danmakuHandshake();
  // Only the platforms on dart:io's handshake take the plain one (Q03.1).
  SocketConnector? connector(String site) => genericDanmakuHandshakeSites.contains(site) ? generic : null;
  final hub = DanmakuConnectionHub();
  final registry = DanmakuRegistry(
    {
      SiteIds.bilibili: () => BilibiliDanmakuConnection(proxy: proxy, connector: connector(SiteIds.bilibili)),
      SiteIds.douyu: () => DouyuDanmakuConnection(proxy: proxy, connector: connector(SiteIds.douyu)),
      SiteIds.huya: () => HuyaDanmakuConnection(proxy: proxy, connector: connector(SiteIds.huya)),
      // The room's DouyinDanmakuArgs carry `refresh` (B-5), set by DouyinSite.
      SiteIds.douyin: () => DouyinDanmakuConnection(http: http, proxy: proxy, connector: connector(SiteIds.douyin)),
    },
    decorate: (platform, factory) =>
        ManagedDanmakuConnection(platform: platform, factory: factory, settings: settings, hub: hub),
  );
  attachDanmakuConnectionHub(registry, hub);
  return registry;
}

/// UPGRADES B-2: send the danmaku handshake's User-Agent without dart:io's
/// `Dart/<version> (dart:io)` prefix. Off until verified on an Android
/// phone (3.x saw a custom direct client stall the handshake there); build
/// with `--dart-define=PURE_LIVE_PLAIN_WS_UA=true` to try it.
const bool plainDanmakuUserAgent = bool.fromEnvironment('PURE_LIVE_PLAIN_WS_UA');

/// The platforms whose danmaku sockets shake hands through dart:io and so
/// take [danmakuHandshake].
const Set<String> genericDanmakuHandshakeSites = {SiteIds.bilibili, SiteIds.douyu, SiteIds.huya, SiteIds.douyin};

/// The handshake of the danmaku sockets that use dart:io: null (the
/// default) unless [plainDanmakuUserAgent] is on; only for
/// [genericDanmakuHandshakeSites].
SocketConnector? danmakuHandshake({bool plain = plainDanmakuUserAgent}) => plain
    ? (endpoint, {required headers, required protocols, required route, required connectTimeout}) => connectIoSocket(
        endpoint,
        headers: headers,
        protocols: protocols,
        route: route,
        connectTimeout: connectTimeout,
        plainUserAgent: true,
      )
    : null;

/// Moves 3.x's per-broadcast follows to the streamer (M9
/// `IdentityMigration`; Douyin room_id → web_rid): Douyin re-reads the room
/// by its long room id. A failure keeps the room as it is and is retried on
/// the next start.
RoomIdentityResolver identityResolver(SiteRegistry sites) => (room) async {
  switch (room.platform) {
    case SiteIds.douyin:
      return await (sites.of(SiteIds.douyin) as DouyinSite).getRoomDetailForRefresh(roomId: room.roomId);
  }
  return null;
};
