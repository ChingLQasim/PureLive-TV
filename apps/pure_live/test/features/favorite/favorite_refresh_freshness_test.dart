import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:live_core/live_core.dart';
import 'package:live_store/live_store.dart';
import 'package:pure_live/app/network.dart';
import 'package:pure_live/features/favorite/favorite_controller.dart';
import 'package:pure_live/features/favorite/follow_refresher.dart';
import 'package:pure_live/features/live_play/logic/room_controller.dart';
import 'package:pure_live/shared/navigation/home_menu.dart';

import '../../support.dart';
import '../live_play/live_play_support.dart';

final class _RefreshSite extends LiveSite {
  new(this.id, this.rooms);

  @override
  final String id;

  @override
  String get name => id;

  final Map<String, LiveRoom> rooms;
  final Set<String> failIds = {};
  final List<String> requested = [];

  @override
  Future<LiveRoom> getRoomDetail({required String roomId}) async {
    requested.add(roomId);
    if (failIds.contains(roomId)) throw ApiChanged(id, 'temporary failure for $roomId');
    return rooms[roomId]!;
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
  });
}

extension on LiveRoom {
  LiveRoom withTitle(String value) => LiveRoom.fromJson({...toJson(), 'title': value});
}
