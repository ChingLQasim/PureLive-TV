import 'package:flutter_test/flutter_test.dart';
import 'package:live_core/live_core.dart';
import 'package:live_danmaku/live_danmaku.dart';
import 'package:live_media/live_media.dart';
import 'package:live_net/live_net.dart';
import 'package:live_store/live_store.dart';
import 'package:pure_live/app/platforms.dart';
import 'package:pure_live/shared/danmaku/managed_connection.dart';

import 'support.dart';

// Production registries add the app policy; the native factory still has
// exactly the original protocol/configuration and is checked below.
DanmakuConnection _originalConnection(DanmakuRegistry registry, String platform) {
  final connection = registry.connectionFor(platform);
  if (connection is EmptyDanmakuConnection) return connection;
  expect(connection, isA<ManagedDanmakuConnection>());
  addTearDown(connection.close);
  final original = (connection as ManagedDanmakuConnection).factory();
  addTearDown(original.close);
  return original;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the four retained TV platforms are registered, adapters are kept', () async {
    final services = await testServices();
    addTearDown(services.close);
    expect(services.sites.ids, [SiteIds.bilibili, SiteIds.douyu, SiteIds.huya, SiteIds.douyin]);
    expect(identical(services.sites.of('BiliBili '), services.sites.of(SiteIds.bilibili)), isTrue);
  });

  test('danmaku: all four retained TV platforms have a connection', () async {
    final services = await testServices();
    addTearDown(services.close);
    final danmaku = services.danmaku;
    expect(danmaku.platforms, [SiteIds.bilibili, SiteIds.douyu, SiteIds.huya, SiteIds.douyin]);
    expect(_originalConnection(danmaku, SiteIds.bilibili), isA<BilibiliDanmakuConnection>());
    expect(_originalConnection(danmaku, SiteIds.douyu), isA<DouyuDanmakuConnection>());
    expect(_originalConnection(danmaku, SiteIds.huya), isA<HuyaDanmakuConnection>());
    expect(_originalConnection(danmaku, SiteIds.douyin), isA<DouyinDanmakuConnection>());
  });

  test('the proxy follows the app proxy settings at every request', () async {
    final services = await testServices();
    addTearDown(services.close);
    final settings = services.store.settings;
    final url = Uri.parse('https://example.com');
    expect(services.proxy.routeFor('bilibili', url), const DirectRoute());
    await settings.set(Settings.appProxyHost, '127.0.0.1');
    await settings.set(Settings.appProxyPort, 7890);
    expect(services.proxy.routeFor('bilibili', url), const DirectRoute(), reason: 'switch still off');
    await settings.set(Settings.enableAppProxy, true);
    expect(services.proxy.routeFor('bilibili', url), const HttpProxyRoute('127.0.0.1', 7890));
  });

  test("the live room's streams take the playback proxy, never the app proxy (3.x, F.0a)", () async {
    final services = await testServices();
    addTearDown(services.close);
    final settings = services.store.settings;
    final streams = services.mediaOpener.proxy;
    final url = Uri.parse('https://cdn.example.com/live.flv');
    expect(streams, isA<PlaybackProxyPolicy>());
    await settings.setAll({Settings.enableAppProxy: true, Settings.appProxyHost: '127.0.0.1'});
    expect(streams.routeFor('bilibili', url), const DirectRoute(), reason: 'playback proxy off: direct (3.x)');
    expect(engineProxyUrl(streams, 'bilibili', url), '');
    await settings.setAll({Settings.enableProxy: true, Settings.proxyHost: '10.0.0.2', Settings.proxyPort: 1080});
    expect(streams.routeFor('bilibili', url), const HttpProxyRoute('10.0.0.2', 1080));
    expect(engineProxyUrl(streams, 'bilibili', url), 'http://10.0.0.2:1080');
    expect(engineProxyUrl(streams, 'bilibili', url, private: true), '', reason: 'loopback inputs are never proxied');
    await settings.set(Settings.enableAppProxy, false);
    expect(streams.routeFor('douyu', url), const HttpProxyRoute('10.0.0.2', 1080));
    expect(services.proxy.routeFor('douyu', url), const DirectRoute(), reason: 'the app proxy stays its own');
  });

  test('cookies come from the sealed store and report changes', () async {
    final services = await testServices();
    addTearDown(services.close);
    final changes = services.cookies.changes.first;
    await services.store.secrets.setCookie('douyu', 'acf_uid=1');
    expect(await changes, 'douyu');
    expect(services.cookies.cookieFor('douyu'), 'acf_uid=1');
  });

  test("Douyu's login: LTP0, DID and the save time beside the cookie", () async {
    final services = await testServices();
    addTearDown(services.close);
    final login = StoreDouyuLogin(services.store);
    expect(login.savedAt, isNull);
    final at = DateTime.utc(2026, 10, 1, 12);
    await login.saveRenewed('dy_auth=x', at);
    expect(services.cookies.cookieFor('douyu'), 'dy_auth=x');
    expect(login.savedAt, at);
    await services.store.secrets.write(SecretRefs.douyuLtp0, 'ltp0');
    expect(login.longTermKey, 'ltp0');
  });

  test('the identity move leaves other platforms alone', () async {
    final services = await testServices();
    addTearDown(services.close);
    final resolve = identityResolver(services.sites);
    expect(await resolve(LiveRoom(platform: 'huya', roomId: '1')), isNull);
  });

  group('the plain danmaku handshake (UPGRADES B-2, Q03.1)', () {
    test('off by default; on, a connector for the dart:io sockets', () {
      expect(danmakuHandshake(), isNull);
      expect(danmakuHandshake(plain: true), isNotNull);
    });

    test('all four retained TV platforms take the generic dart:io handshake', () {
      expect(genericDanmakuHandshakeSites, hasLength(4));
      expect(
        genericDanmakuHandshakeSites,
        containsAll([SiteIds.bilibili, SiteIds.douyu, SiteIds.huya, SiteIds.douyin]),
      );
    });
  });
}
