import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:live_core/live_core.dart';
import 'package:live_store/live_store.dart';
import 'package:pure_live/app/network.dart';
import 'package:pure_live/features/favorite/favorite_controller.dart';
import 'package:pure_live/features/favorite/favorite_rules.dart';
import 'package:pure_live/features/favorite/follow_refresher.dart';
import 'package:pure_live/features/live_play/logic/room_controller.dart';
import 'package:pure_live/shared/account_follow_sync.dart';
import 'package:pure_live/shared/navigation/home_menu.dart';

import '../../support.dart';
import '../live_play/live_play_support.dart';

final class _RefreshSite extends LiveSite implements LiveSiteAccountFollows {
  new(this.id, this.rooms);

  @override
  final String id;

  @override
  String get name => id;

  final Map<String, LiveRoom> rooms;
  final Set<String> failIds = {};
  final List<String> requested = [];
  List<LiveRoom> accountFollows = const [];
  int accountFollowCalls = 0;
  Object? accountFollowError;
  Duration accountFollowDelay = Duration.zero;
  Completer<void>? accountFollowGate;

  @override
  Future<LiveRoom> getRoomDetail({required String roomId}) async {
    requested.add(roomId);
    if (failIds.contains(roomId)) throw ApiChanged(id, 'temporary failure for $roomId');
    return rooms[roomId]!;
  }

  @override
  Future<List<LiveRoom>> getAccountFollows() async {
    accountFollowCalls++;
    if (accountFollowDelay > Duration.zero) await Future<void>.delayed(accountFollowDelay);
    if (accountFollowGate != null) await accountFollowGate!.future;
    if (accountFollowError != null) Error.throwWithStackTrace(accountFollowError!, StackTrace.current);
    return accountFollows;
  }
}

LiveRoom _room(String id, {LiveStatus status = LiveStatus.offline, String title = '标题'}) =>
    LiveRoom(platform: SiteIds.bilibili, roomId: id, nick: '主播$id', title: '$title$id', liveStatus: status);

void main() {
  group('FavoriteController freshness and reconnect', () {
    test('refreshIfStale skips fresh rooms and requests only stale ones', () async {
      var now = DateTime.utc(2026, 12, 29);
      final site = _RefreshSite(SiteIds.bilibili, {'1': _room('1', status: LiveStatus.live), '2': _room('2')});
      final sites = SiteRegistry({SiteIds.bilibili: () => site});
      final services = await testServices(now: () => now);
      addTearDown(services.close);
      await services.store.follows.add(site.rooms['1']!);
      await services.store.follows.add(site.rooms['2']!);

      final controller = FavoriteController(
        store: services.store,
        refresher: FollowRefresher(sites: sites, now: () => now),
        now: () => now,
      )..start();
      addTearDown(controller.dispose);
      await controller.firstCheck;
      expect(site.requested.toSet(), {'1', '2'});
      site.requested.clear();

      // Within 30s: zero requests.
      now = now.add(const Duration(seconds: 29));
      await controller.refreshIfStale();
      expect(site.requested, isEmpty);

      // Refresh room 1 locally at t=29s; advance to t=31s: only room 2 is stale.
      await controller.refreshExact([site.rooms['1']!]);
      site.requested.clear();
      now = now.add(const Duration(seconds: 2));
      site.rooms['2'] = _room('2', status: LiveStatus.live, title: '开播');
      await controller.refreshIfStale();
      expect(site.requested, ['2']);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final updated = controller.rooms.firstWhere((r) => r.roomId == '2');
      expect(updated.isLiveNow, isTrue);
      expect(updated.title, '开播2');
    });

    test('refreshIfStale respects refreshFavoriteOnReselect while explicit reselect ignores TTL', () async {
      var now = DateTime.utc(2026, 12, 29);
      final site = _RefreshSite(SiteIds.bilibili, {'1': _room('1')});
      final sites = SiteRegistry({SiteIds.bilibili: () => site});
      final services = await testServices(now: () => now);
      addTearDown(services.close);
      await services.store.follows.add(site.rooms['1']!);

      final controller = FavoriteController(
        store: services.store,
        refresher: FollowRefresher(sites: sites, now: () => now),
        now: () => now,
      )..start();
      addTearDown(controller.dispose);
      await controller.firstCheck;
      site.requested.clear();

      // Explicit reselect within 30s still refreshes immediately and updates lastFullRefreshAt.
      now = now.add(const Duration(seconds: 5));
      HomeSignals.favoritesReselected.value++;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(site.requested, ['1']);
      expect(controller.lastFullRefreshAt, now);
      site.requested.clear();

      // Disabled setting skips refreshIfStale even after TTL expires.
      await services.store.settings.set(Settings.refreshFavoriteOnReselect, false);
      now = now.add(const Duration(minutes: 2));
      await controller.refreshIfStale();
      expect(site.requested, isEmpty);
    });

    test('refreshIfStale respects the 5-minute failure cooldown', () async {
      var now = DateTime.utc(2026, 12, 29);
      final site = _RefreshSite(SiteIds.bilibili, {'1': _room('1')})..failIds.add('1');
      final sites = SiteRegistry({SiteIds.bilibili: () => site});
      final services = await testServices(now: () => now);
      addTearDown(services.close);
      await services.store.follows.add(site.rooms['1']!);

      final controller = FavoriteController(
        store: services.store,
        refresher: FollowRefresher(sites: sites, now: () => now),
        now: () => now,
      )..start();
      addTearDown(controller.dispose);
      await controller.firstCheck;
      expect(controller.lastFailed, 1);
      site.requested.clear();

      // One minute later: still inside 5-minute cooldown, skipped.
      now = now.add(const Duration(minutes: 1));
      await controller.refreshIfStale();
      expect(site.requested, isEmpty);

      // Six minutes later: cooldown passed, retries and recovers.
      site.failIds.clear();
      now = now.add(const Duration(minutes: 5));
      await controller.refreshIfStale();
      expect(site.requested, ['1']);
      expect(controller.lastFailed, 0);
    });

    test('network recovery retries failed rooms and ignores healthy fresh state', () async {
      final now = DateTime.utc(2026, 12, 29);
      final network = StreamController<NetworkKind>.broadcast();
      addTearDown(network.close);
      final site = _RefreshSite(SiteIds.bilibili, {'1': _room('1')});
      final sites = SiteRegistry({SiteIds.bilibili: () => site});
      final services = await testServices(now: () => now);
      addTearDown(services.close);
      await services.store.follows.add(site.rooms['1']!);

      final controller = FavoriteController(
        store: services.store,
        refresher: FollowRefresher(sites: sites, now: () => now),
        now: () => now,
        networkChanges: network.stream,
      )..start();
      addTearDown(controller.dispose);
      await controller.firstCheck;
      site.requested.clear();

      // Fresh and healthy: offline -> other sends zero requests.
      network.add(NetworkKind.none);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      network.add(NetworkKind.other);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(site.requested, isEmpty);

      // Fail a refresh, then reconnect within cooldown: pending room is retried.
      site.failIds.add('1');
      await controller.refreshAll();
      expect(controller.lastFailed, 1);
      site.requested.clear();
      site.failIds.clear();
      site.rooms['1'] = _room('1', status: LiveStatus.live, title: '恢复后开播');

      network.add(NetworkKind.none);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      network.add(NetworkKind.other);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(site.requested, ['1']);
      expect(controller.rooms.single.isLiveNow, isTrue);
      expect(controller.rooms.single.title, '恢复后开播1');
    });

    test('LiveRoomController periodic refresh writes updated snapshot back to follows store', () async {
      final services = await testServices();
      addTearDown(services.close);
      final initial = liveRoom().withTitle('初始标题');
      await services.store.follows.add(initial);
      final site = FakeSite(initial);
      final controller = LiveRoomController(
        room: initial,
        site: site,
        session: fakeSession(FakeEngine()),
        danmaku: FakeDanmaku(),
        danmakuSupported: true,
        store: services.store,
      );
      addTearDown(controller.dispose);
      await controller.start();

      // Update room detail returned on periodic refresh while staying live.
      site.room = liveRoom().withTitle('新标题');
      await controller.refreshDetail();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final stored = await services.store.follows.all();
      expect(stored.single.title, '新标题');
    });

    test('refreshIfStale and refreshVisible sync from empty follows and refresh new rooms immediately', () async {
      final now = DateTime.utc(2026, 12, 29);
      final huyaRoom = LiveRoom(platform: SiteIds.huya, roomId: '99', nick: '虎主播', title: '旧标题');
      final site = _RefreshSite(
        SiteIds.huya,
        {'99': LiveRoom(platform: SiteIds.huya, roomId: '99', nick: '虎主播', title: '新开播', liveStatus: LiveStatus.live)},
      )..accountFollows = [huyaRoom];
      final sites = SiteRegistry({SiteIds.huya: () => site});
      final services = await testServices(now: () => now);
      addTearDown(services.close);
      await services.store.secrets.setCookie(SiteIds.huya, 'udb_uid=1; udb_biztoken=ok');
      await services.store.settings.set(Settings.refreshFavoriteOnStart, false);

      final controller = FavoriteController(
        store: services.store,
        refresher: FollowRefresher(sites: sites, now: () => now),
        accountSync: AccountFollowSyncService(store: services.store, sites: sites),
        now: () => now,
      )..start();
      addTearDown(controller.dispose);
      await controller.firstCheck;
      expect(controller.rooms, isEmpty);

      await controller.refreshIfStale();
      expect(site.accountFollowCalls, 1);
      expect(site.requested, ['99']);
      final stored = await services.store.follows.all();
      expect(stored.single.roomId, '99');
      expect(stored.single.isLiveNow, isTrue);
      expect(stored.single.title, '新开播');
    });

    test('linked account sync enforces soft/manual cooldowns, platform filter, and isolates failures', () async {
      var now = DateTime.utc(2026, 12, 29);
      final bili = _RefreshSite(SiteIds.bilibili, {'1': _room('1', status: LiveStatus.live)})
        ..accountFollows = [_room('1')];
      final huya = _RefreshSite(
        SiteIds.huya,
        {'2': LiveRoom(platform: SiteIds.huya, roomId: '2', nick: 'H2', title: 'H2', liveStatus: LiveStatus.live)},
      )..accountFollowError = const NeedsLogin(SiteIds.huya, 'expired');
      final sites = SiteRegistry({SiteIds.bilibili: () => bili, SiteIds.huya: () => huya});
      final services = await testServices(now: () => now);
      addTearDown(services.close);
      await services.store.secrets.setCookie(SiteIds.bilibili, 'SESSDATA=ok');
      await services.store.secrets.setCookie(SiteIds.huya, 'udb_uid=1; udb_biztoken=expired');
      await services.store.follows.add(LiveRoom(platform: SiteIds.huya, roomId: '2', nick: 'H2'));

      final controller = FavoriteController(
        store: services.store,
        refresher: FollowRefresher(sites: sites, now: () => now),
        accountSync: AccountFollowSyncService(store: services.store, sites: sites),
        now: () => now,
      )..start();
      addTearDown(controller.dispose);
      await controller.firstCheck;

      // Bilibili succeeded despite Huya failure, and local Huya room status was still refreshed.
      expect(bili.accountFollowCalls, 1);
      expect(huya.accountFollowCalls, 1);
      expect(bili.requested, ['1']);
      expect(huya.requested, ['2']);

      // Soft refresh within 3m skips account sync.
      now = now.add(const Duration(seconds: 60));
      await controller.refreshIfStale();
      expect(bili.accountFollowCalls, 1);
      expect(huya.accountFollowCalls, 1);

      // Manual refresh after 10s syncs only the requested platform.
      await controller.refreshVisible(platform: SiteIds.bilibili);
      expect(bili.accountFollowCalls, 2);
      expect(huya.accountFollowCalls, 1);

      // Repeated manual refresh within 10s is debounced.
      now = now.add(const Duration(seconds: 5));
      await controller.refreshVisible(platform: SiteIds.bilibili);
      expect(bili.accountFollowCalls, 2);
    });

    test('concurrent account sync calls coalesce into one in-flight request', () async {
      final now = DateTime.utc(2026, 12, 29);
      final gate = Completer<void>();
      final bili = _RefreshSite(SiteIds.bilibili, {'1': _room('1', status: LiveStatus.live)})
        ..accountFollows = [_room('1')]
        ..accountFollowGate = gate;
      final sites = SiteRegistry({SiteIds.bilibili: () => bili});
      final services = await testServices(now: () => now);
      addTearDown(services.close);
      await services.store.secrets.setCookie(SiteIds.bilibili, 'SESSDATA=ok');
      await services.store.settings.set(Settings.refreshFavoriteOnStart, false);

      final controller = FavoriteController(
        store: services.store,
        refresher: FollowRefresher(sites: sites, now: () => now),
        accountSync: AccountFollowSyncService(store: services.store, sites: sites),
        now: () => now,
      )..start();
      addTearDown(controller.dispose);
      await controller.firstCheck;

      final first = controller.refreshVisible(platform: allPlatforms);
      final second = controller.refreshVisible(platform: SiteIds.bilibili);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.refreshing, isTrue);
      expect(bili.accountFollowCalls, 1);
      gate.complete();
      await Future.wait([first, second]);
      expect(bili.accountFollowCalls, 1);
    });
  });
}

extension on LiveRoom {
  LiveRoom withTitle(String value) => LiveRoom.fromJson({...toJson(), 'title': value});
}
