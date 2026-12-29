import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:live_core/live_core.dart';
import 'package:live_net/live_net.dart';
import 'package:live_store/live_store.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pure_live/app/network.dart';
import 'package:pure_live/app/services.dart';
import 'package:pure_live/features/favorite/favorite_controller.dart';
import 'package:pure_live/features/favorite/favorite_rules.dart';
import 'package:pure_live/features/favorite/follow_refresher.dart';
import 'package:pure_live/routes/route_args.dart';
import 'package:pure_live/routes/route_observer.dart';
import 'package:pure_live/routes/route_path.dart';
import 'package:pure_live/shared/account_follow_sync.dart';
import 'package:pure_live/shared/rooms/room_feed.dart';
import 'package:pure_live/tv/home/tv_home_page.dart';
import 'package:pure_live/tv/pages/tv_area_rooms_page.dart';
import 'package:pure_live/tv/pages/tv_favorites_pane.dart';
import 'package:pure_live/tv/pages/tv_popular_pane.dart';
import 'package:pure_live/tv/room/tv_live_play_page.dart';
import 'package:pure_live/tv/tv_navigation.dart';
import 'package:pure_live/tv/tv_theme.dart';
import 'package:pure_live/tv/widgets/tv_nav_item.dart';
import 'package:pure_live/tv/widgets/tv_room_card.dart';

import '../features/live_play/live_play_support.dart';
import '../support.dart';

final class _Site extends LiveSite implements LiveSiteAccountFollows {
  new(this.rooms);

  @override
  String get id => SiteIds.bilibili;

  @override
  String get name => '哔哩哔哩';

  final Map<String, LiveRoom> rooms;
  final List<String> requested = [];
  List<LiveRoom> accountFollows = const [];
  int accountFollowCalls = 0;
  int areaCalls = 0;
  List<LiveRoom> areaRooms = const [];

  @override
  Future<List<LiveRoom>> getAccountFollows() async {
    accountFollowCalls++;
    return accountFollows;
  }

  @override
  Future<LiveRoom> getRoomDetail({required String roomId}) async {
    requested.add(roomId);
    return rooms[roomId]!;
  }

  @override
  Future<List<LiveRoom>> getRecommendRooms({int page = 1, int pageSize = 30}) async =>
      page == 1 ? rooms.values.toList() : const [];

  @override
  Future<List<LiveRoom>> getCategoryRooms(LiveArea category, {int page = 1, int pageSize = 30}) async {
    if (page == 1) areaCalls++;
    return page == 1 ? areaRooms : const [];
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualities({required LiveRoom detail}) async => const [
    LivePlayQuality(quality: '原画', id: 10000),
  ];

  @override
  Future<List<String>> getPlayUrls({required LiveRoom detail, required LivePlayQuality quality}) async => const [
    'http://127.0.0.1/live.flv',
  ];
}

LiveRoom _room(String id, {LiveStatus status = LiveStatus.offline, String title = '直播'}) =>
    LiveRoom(platform: SiteIds.bilibili, roomId: id, nick: '主播$id', title: '$title$id', liveStatus: status);

Widget _shell(Widget home, {List<NavigatorObserver> observers = const []}) {
  final scheme = ColorScheme.fromSeed(seedColor: LiveTheme.brandBlue, brightness: Brightness.dark);
  return MaterialApp(
    theme: ThemeData(colorScheme: scheme),
    navigatorObservers: observers,
    home: TvTheme(palette: TvPalette.of(scheme), child: home),
  );
}

void main() {
  setUpAll(loadStrings);

  testWidgets('TvHomePage refreshes stale follows on tab switch, Right entry, and page pop but not popup pop', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1280, 720)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    var now = DateTime.utc(2026, 12, 29);
    final site = _Site({'1': _room('1', status: LiveStatus.live), '2': _room('2')});
    final sites = SiteRegistry({SiteIds.bilibili: () => site});
    late FavoriteController controller;
    final services = (await tester.runAsync(() async {
      final s = await testServices(now: () => now);
      await s.store.meta.set(TvHomePage.noticeKey, '1');
      await s.store.follows.add(site.rooms['1']!);
      await s.store.follows.add(site.rooms['2']!);
      controller = FavoriteController(
        store: s.store,
        refresher: FollowRefresher(sites: sites, now: () => now),
        now: () => now,
      )..start();
      await controller.firstCheck;
      return s;
    }))!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
      await tester.runAsync(services.close);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appServicesProvider.overrideWithValue(services),
          sitesProvider.overrideWithValue(sites),
          favoriteControllerProvider.overrideWith((ref) {
            ref.onDispose(controller.dispose);
            return controller;
          }),
        ],
        child: _shell(const TvHomePage(), observers: [liveRouteObserver]),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    site.requested.clear();

    // Switch away to popular and back within 30s -> zero follow requests.
    await tester.tap(find.byKey(const ValueKey('tv-menu-popular')));
    await tester.pumpAndSettle();
    now = now.add(const Duration(seconds: 10));
    await tester.tap(find.byKey(const ValueKey('tv-menu-favorites')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(site.requested, isEmpty);

    // Advance past 30s and streamer 2 goes live; switch popular -> favorites -> refreshes automatically.
    await tester.tap(find.byKey(const ValueKey('tv-menu-popular')));
    await tester.pumpAndSettle();
    now = now.add(const Duration(seconds: 31));
    site.rooms['2'] = _room('2', status: LiveStatus.live, title: '已开播');
    await tester.tap(find.byKey(const ValueKey('tv-menu-favorites')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    expect(site.requested.toSet(), {'1', '2'});
    expect(find.byType(TvRoomCard), findsNWidgets(2));
    site.requested.clear();

    // PopupRoute pop does not refresh even when stale.
    now = now.add(const Duration(seconds: 40));
    final homeContext = tester.element(find.byType(TvHomePage));
    showDialog<void>(
      context: homeContext,
      builder: (_) => const AlertDialog(title: Text('popup')),
    );
    await tester.pumpAndSettle();
    Navigator.of(homeContext).pop();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(site.requested, isEmpty);

    // PageRoute pop back to favorites DOES refresh when stale.
    Navigator.of(homeContext).push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('child'))));
    await tester.pumpAndSettle();
    Navigator.of(homeContext).pop();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    expect(site.requested.toSet(), {'1', '2'});
    site.requested.clear();

    // Right arrow on the focused favorites rail item refreshes when stale.
    now = now.add(const Duration(seconds: 40));
    tester.widget<TvNavItem>(find.byKey(const ValueKey('tv-menu-favorites'))).focusNode!.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    expect(site.requested.toSet(), {'1', '2'});
  });

  testWidgets('TvLivePlayPage side room list refreshes stale follows and shows newly live streamer', (tester) async {
    tester.view
      ..physicalSize = const Size(1280, 720)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    var now = DateTime.utc(2026, 12, 29);
    final site = _Site({'1': _room('1', status: LiveStatus.live), '2': _room('2')});
    final sites = SiteRegistry({SiteIds.bilibili: () => site});
    late FavoriteController controller;
    final services = (await tester.runAsync(() async {
      final s = await testServices(now: () => now);
      await s.store.follows.add(site.rooms['1']!);
      await s.store.follows.add(site.rooms['2']!);
      controller = FavoriteController(
        store: s.store,
        refresher: FollowRefresher(sites: sites, now: () => now),
        now: () => now,
      )..start();
      await controller.firstCheck;
      return s;
    }))!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
      await tester.runAsync(services.close);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appServicesProvider.overrideWithValue(services),
          sitesProvider.overrideWithValue(sites),
          playbackSessionFactoryProvider.overrideWithValue(({config}) => fakeSession(FakeEngine())),
          favoriteControllerProvider.overrideWith((ref) {
            ref.onDispose(controller.dispose);
            return controller;
          }),
        ],
        child: _shell(
          TvLivePlayPage(
            route: RouteArgs(
              RoutePath.kLivePlay,
              arguments: TvRoomArgs(
                room: site.rooms['1']!,
                playlist: [site.rooms['1']!],
                followSource: const TvFollowPlaylistSource(
                  group: FollowGroup.live,
                  platform: allPlatforms,
                  tagId: allTags,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    site.requested.clear();

    // Advance past 30s and streamer 2 goes live. Open side panel with Left arrow.
    now = now.add(const Duration(seconds: 40));
    site.rooms['2'] = _room('2', status: LiveStatus.live, title: '刚开播');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tv-room-panel')), findsOneWidget);
    expect(site.requested.toSet(), {'1', '2'});
    expect(find.byKey(const ValueKey('tv-room-list-1')), findsOneWidget);
    expect(find.text('刚开播2'), findsOneWidget);
    // Current room stays active (not interrupted).
    expect(tester.state<TvLivePlayPageState>(find.byType(TvLivePlayPage)).controller!.room.roomId, '1');
  });

  test('RoomFeed refreshIfStale enforces 3-minute TTL', () async {
    var now = DateTime.utc(2026, 12, 29);
    var calls = 0;
    final feed = RoomFeed(
      platform: SiteIds.bilibili,
      source: _CountedSource(() async {
        calls++;
        return RoomChunk([_room('$calls', status: LiveStatus.live)], hasMore: false);
      }),
      visible: (_) => true,
      now: () => now,
    );
    addTearDown(feed.dispose);

    await feed.open(count: 10);
    expect(calls, 1);

    now = now.add(const Duration(minutes: 2));
    await feed.refreshIfStale(count: 10);
    expect(calls, 1);

    now = now.add(const Duration(minutes: 2));
    await feed.refreshIfStale(count: 10);
    expect(calls, 2);
  });

  testWidgets('TvAreaRoomsPage exposes refresh button that reloads the feed', (tester) async {
    tester.view
      ..physicalSize = const Size(1280, 720)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final site = _Site({})..areaRooms = [_room('10', status: LiveStatus.live, title: '旧标题')];
    final services = (await tester.runAsync(testServices))!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(services.close);
    });
    const area = LiveArea(platform: SiteIds.bilibili, areaType: '0', areaId: '1', areaName: '测试分区');

    await tester.pumpWidget(
      ProviderScope(
        overrides: [appServicesProvider.overrideWithValue(services)],
        child: _shell(
          TvAreaRoomsPage(route: RouteArgs(RoutePath.kAreaRooms, arguments: [site, area])),
          observers: [liveRouteObserver],
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    expect(site.areaCalls, 1);
    expect(find.text('旧标题10'), findsOneWidget);

    site.areaRooms = [_room('10', status: LiveStatus.live, title: '新标题')];
    await tester.tap(find.byKey(const ValueKey('tv-area-refresh')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    expect(site.areaCalls, 2);
    expect(find.text('新标题10'), findsOneWidget);
  });

  testWidgets('TvFeedGrid automatically retries offline error when network recovers', (tester) async {
    tester.view
      ..physicalSize = const Size(1280, 720)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final network = StreamController<NetworkKind>.broadcast();
    addTearDown(network.close);
    final services = (await tester.runAsync(testServices))!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(services.close);
    });

    var attempt = 0;
    final feed = RoomFeed(
      platform: SiteIds.bilibili,
      source: _CountedSource(() async {
        attempt++;
        if (attempt == 1) throw const Offline();
        return RoomChunk([_room('77', status: LiveStatus.live, title: '已恢复')], hasMore: false);
      }),
      visible: (_) => true,
    );
    addTearDown(feed.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appServicesProvider.overrideWithValue(services),
          networkChangesProvider.overrideWithValue(network.stream),
        ],
        child: _shell(
          Scaffold(
            body: TvFeedGrid(feed: feed, gridKey: GlobalKey()),
          ),
        ),
      ),
    );
    await tester.runAsync(() => feed.open(count: tvPageSize));
    await tester.pumpAndSettle();
    expect(attempt, 1);
    expect(feed.error, isA<Offline>());

    network.add(NetworkKind.other);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    expect(attempt, 2);
    expect(find.text('已恢复77'), findsOneWidget);
  });

  testWidgets('TvFavoritesPane empty state offers Refresh that syncs account follows', (tester) async {
    tester.view
      ..physicalSize = const Size(1280, 720)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final site = _Site({'88': _room('88', status: LiveStatus.live, title: '同步主播')})
      ..accountFollows = [_room('88', status: LiveStatus.live, title: '同步主播')];
    final sites = SiteRegistry({SiteIds.bilibili: () => site});
    late FavoriteController controller;
    final services = (await tester.runAsync(() async {
      final s = await testServices();
      await s.store.secrets.setCookie(SiteIds.bilibili, 'SESSDATA=ok');
      await s.store.settings.set(Settings.refreshFavoriteOnStart, false);
      controller = FavoriteController(
        store: s.store,
        refresher: FollowRefresher(sites: sites),
        accountSync: AccountFollowSyncService(store: s.store, sites: sites),
      )..start();
      await controller.firstCheck;
      return s;
    }))!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
      await tester.runAsync(services.close);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appServicesProvider.overrideWithValue(services),
          sitesProvider.overrideWithValue(sites),
          favoriteControllerProvider.overrideWith((ref) {
            ref.onDispose(controller.dispose);
            return controller;
          }),
        ],
        child: _shell(const Scaffold(body: TvFavoritesPane())),
      ),
    );
    await tester.pumpAndSettle();

    final refreshButton = find.byKey(const ValueKey('tv-status-action-0'));
    expect(refreshButton, findsOneWidget);
    expect(find.text('刷新'), findsOneWidget);
    await tester.tap(refreshButton);
    for (var i = 0; i < 20 && (controller.refreshing || find.text('同步主播88').evaluate().isEmpty); i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    }
    await tester.pump();
    expect(site.accountFollowCalls, 1);
    expect(site.requested, ['88']);
    expect(find.text('同步主播88'), findsOneWidget);
  });
}

final class _CountedSource implements RoomSource {
  new(this._loader);

  final Future<RoomChunk> Function() _loader;

  @override
  Future<RoomChunk> next(CancelToken cancel) => _loader();

  @override
  RoomSource restart() => this;
}
