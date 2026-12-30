import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:live_core/live_core.dart';
import 'package:live_danmaku/live_danmaku.dart';
import 'package:live_player/live_player.dart';
import 'package:live_store/live_store.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:pure_live/app/downloads.dart';
import 'package:pure_live/app/services.dart';
import 'package:pure_live/features/account/bilibili_accounts.dart';
import 'package:pure_live/features/backup/file_browser.dart';
import 'package:pure_live/features/live_play/logic/background_playback.dart';
import 'package:pure_live/features/live_play/logic/room_controller.dart';
import 'package:pure_live/features/search/search_history.dart';
import 'package:pure_live/features/settings/settings_model.dart';
import 'package:pure_live/features/tags/tag_tile.dart';
import 'package:pure_live/features/version/update_download.dart';
import 'package:pure_live/i18n/i18n.dart';
import 'package:pure_live/routes/app_navigator.dart';
import 'package:pure_live/routes/route_args.dart';
import 'package:pure_live/routes/route_path.dart';
import 'package:pure_live/routes/tv_router.dart';
import 'package:pure_live/shared/backup/backup_data.dart';
import 'package:pure_live/shared/backup/backup_preview_dialog.dart';
import 'package:pure_live/shared/backup/sync_parts.dart';
import 'package:pure_live/shared/danmaku/danmaku_templates.dart';
import 'package:pure_live/tv/pages/tv_favorites_pane.dart';
import 'package:pure_live/tv/pages/tv_followed_areas_pane.dart';
import 'package:pure_live/tv/room/tv_danmaku_drawer.dart';
import 'package:pure_live/tv/room/tv_live_play_page.dart';
import 'package:pure_live/tv/settings/tv_settings_section_page.dart';
import 'package:pure_live/tv/settings/tv_settings_style.dart';
import 'package:pure_live/tv/tv_app.dart';
import 'package:pure_live/tv/widgets/tv_focus_region.dart';
import 'package:pure_live/tv/widgets/tv_focusable.dart';

import '../features/live_play/live_play_support.dart';
import '../support.dart';

Future<AppServices> _makeServices(WidgetTester tester) async {
  final services = await tester.runAsync(testServices);
  addTearDown(() => tester.runAsync(services!.close));
  return services!;
}

Widget _tvShell(AppServices services, Widget child, {List<dynamic> extraOverrides = const []}) => ProviderScope(
  overrides: [appServicesProvider.overrideWithValue(services), ...extraOverrides.cast()],
  child: LiveUiScope(
    config: LiveUiConfig(strings: currentStrings!.ui),
    child: MaterialApp(
      theme: const LiveTheme(primaryColor: LiveTheme.brandBlue).dark,
      home: TvAppFrame(
        child: Scaffold(body: TvSettingsStyle(child: child)),
      ),
    ),
  ),
);

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(key);
  await tester.pump();
  await tester.sendKeyUpEvent(key);
  await tester.pump();
}

void main() {
  setUpAll(loadStrings);

  group('Batch 2: TV playback & danmaku fixes', () {
    testWidgets('2.1: control bar focuses enabled danmaku button when qualities are empty', (tester) async {
      tester.view
        ..physicalSize = const Size(1280, 720)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final services = await _makeServices(tester);
      final room = liveRoom();
      final pending = Completer<LiveRoom>();
      final site = FakeSite(room)
        ..qualities = const []
        ..detailAnswer = () => pending.future;
      final engine = FakeEngine();
      final danmaku = FakeDanmaku();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appServicesProvider.overrideWithValue(services),
            sitesProvider.overrideWithValue(SiteRegistry({SiteIds.bilibili: () => site})),
            playbackSessionFactoryProvider.overrideWithValue(({config}) => fakeSession(engine)),
            danmakuProvider.overrideWithValue(DanmakuRegistry({SiteIds.bilibili: () => danmaku})),
          ],
          child: LiveUiScope(
            config: LiveUiConfig(strings: currentStrings!.ui),
            child: MaterialApp(
              theme: const LiveTheme(primaryColor: LiveTheme.brandBlue).dark,
              home: TvAppFrame(
                child: TvLivePlayPage(route: RouteArgs(RoutePath.kLivePlay, arguments: room)),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await _press(tester, LogicalKeyboardKey.select);
      await tester.pump(const Duration(milliseconds: 100));

      final danmakuBtn = find.byKey(const ValueKey('tv-room-danmaku'));
      expect(danmakuBtn, findsOneWidget);
      final focusNode = tester
          .widget<Focus>(find.descendant(of: danmakuBtn, matching: find.byType(Focus)).first)
          .focusNode!;
      expect(focusNode.hasPrimaryFocus, isTrue);

      pending.complete(room);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    test(
      '2.2: RoomBackgroundPolicy pauses active playback, respects sleep timer, and survives inactive start',
      () async {
        final store = await LiveStore.memory(cipher: FakeCipher());
        addTearDown(store.close);
        final room = liveRoom();
        final engine = FakeEngine();
        final session = fakeSession(engine);
        addTearDown(session.dispose);
        final danmaku = FakeDanmaku();
        final controller = LiveRoomController(
          room: room,
          site: FakeSite(room),
          session: session,
          danmaku: danmaku,
          danmakuSupported: true,
          store: store,
          minuteLength: const Duration(milliseconds: 50),
        );
        final policy = RoomBackgroundPolicy(controller: controller, settings: store.settings)..start();
        addTearDown(() {
          policy.dispose();
          controller.dispose();
        });

        await controller.start();
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(controller.stage, RoomStage.playing);
        expect(session.state.status, PlaybackStatus.playing);
        expect(danmaku.connects, hasLength(1));
        expect(controller.mayAutoStart?.call(), isTrue);

        // Case A: normal background pause + danmaku suspend -> foreground resume.
        policy.didChangeAppLifecycleState(AppLifecycleState.paused);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(controller.mayAutoStart?.call(), isFalse);
        expect(session.state.status, PlaybackStatus.paused);
        expect(danmaku.closes, greaterThanOrEqualTo(1));

        policy.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(controller.mayAutoStart?.call(), isTrue);
        expect(session.state.status, PlaybackStatus.playing);
        expect(danmaku.connects.length, greaterThanOrEqualTo(2));

        // Case B: sleep timer expires while in background -> stays paused on resume.
        policy.didChangeAppLifecycleState(AppLifecycleState.paused);
        controller.setSleepTimer(enabled: true, minutes: 1);
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(controller.sleepTimerFinished, isTrue);
        policy.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(session.state.status, PlaybackStatus.paused);
      },
    );

    testWidgets('2.2 / R4: RoomBackgroundPolicy started in inactive state still pauses when moved to background', (
      tester,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));

      final store = await tester.runAsync(() => LiveStore.memory(cipher: FakeCipher()));
      addTearDown(() => tester.runAsync(store!.close));
      final room = liveRoom();
      final engine = FakeEngine();
      final session = fakeSession(engine);
      addTearDown(() => tester.runAsync(session.dispose));
      final danmaku = FakeDanmaku();
      final controller = LiveRoomController(
        room: room,
        site: FakeSite(room),
        session: session,
        danmaku: danmaku,
        danmakuSupported: true,
        store: store!,
      );
      final policy = RoomBackgroundPolicy(controller: controller, settings: store.settings)..start();
      addTearDown(() {
        policy.dispose();
        controller.dispose();
      });

      await tester.runAsync(() async {
        await controller.start();
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      expect(session.state.status, PlaybackStatus.playing);
      expect(danmaku.connects, hasLength(1));

      policy.didChangeAppLifecycleState(AppLifecycleState.paused);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      expect(session.state.status, PlaybackStatus.paused);
      expect(danmaku.closes, greaterThanOrEqualTo(1));
    });

    test('2.3: disabling enableDanmakuDisplay closes danmaku even when enablePipDanmaku stays true', () async {
      final store = await LiveStore.memory(cipher: FakeCipher());
      addTearDown(store.close);
      await store.settings.set(Settings.enablePipDanmaku, true);
      await store.settings.set(Settings.enableDanmakuDisplay, true);

      final room = liveRoom();
      final engine = FakeEngine();
      final session = fakeSession(engine);
      addTearDown(session.dispose);
      final danmaku = FakeDanmaku();
      final controller = LiveRoomController(
        room: room,
        site: FakeSite(room),
        session: session,
        danmaku: danmaku,
        danmakuSupported: true,
        store: store,
      );
      addTearDown(controller.dispose);

      await controller.start();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(danmaku.connects, hasLength(1));

      await store.settings.set(Settings.enableDanmakuDisplay, false);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(danmaku.closes, greaterThanOrEqualTo(1));
      expect(controller.chatConnection, ChatConnection.idle);
    });

    testWidgets('2.3: TvDanmakuDrawerBody shows real connection state, managed sub-toggles, and custom template', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(1280, 720)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final services = await _makeServices(tester);
      await tester.runAsync(() async {
        await services.store.settings.set(Settings.danmakuOpacity, 0.35);
        await services.store.settings.set(Settings.danmakuConnectionManaged, true);
      });
      final room = liveRoom();
      final engine = FakeEngine();
      final session = fakeSession(engine);
      addTearDown(() => tester.runAsync(session.dispose));
      final danmaku = FakeDanmaku();
      final controller = LiveRoomController(
        room: room,
        site: FakeSite(room),
        session: session,
        danmaku: danmaku,
        danmakuSupported: true,
        store: services.store,
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _tvShell(
          services,
          SingleChildScrollView(child: TvDanmakuDrawerBody(controller: controller, scrollable: false)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(i18n('settings_custom_value')), findsOneWidget);
      expect(find.text(i18n('danmaku_connection_idle')), findsOneWidget);
      expect(find.text(i18n('danmaku_connected')), findsNothing);
      expect(find.byKey(const ValueKey('tv-setting-tv-danmaku-conn-retry')), findsOneWidget);
      expect(find.byKey(const ValueKey('tv-setting-tv-danmaku-conn-periodic')), findsOneWidget);
      expect(DanmakuTemplate.presetOf(DanmakuTemplate.of(services.store.settings)), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('Batch 3: TV shell & nested focus fixes', () {
    testWidgets('3.1: TagTile and BilibiliAccountsGroup expose sibling focusable action buttons on TV', (tester) async {
      tester.view
        ..physicalSize = const Size(1280, 720)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final services = await _makeServices(tester);
      await tester.pumpWidget(
        _tvShell(
          services,
          Column(
            children: [
              TagTile(
                tag: const StoreTag(id: 't1', name: '常看'),
                index: 1,
                rooms: 2,
                enabled: true,
                onOpen: () {},
                onPin: () {},
                onEdit: () {},
                onDelete: () {},
              ),
              BilibiliAccountsGroup(
                accounts: [
                  SavedAccount(uid: 1001, name: 'Acc1', cookie: 'SESSDATA=a', usedAt: DateTime.utc(2026)),
                  SavedAccount(uid: 1002, name: 'Acc2', cookie: 'SESSDATA=b', usedAt: DateTime.utc(2026)),
                ],
                isCurrent: (a) => a.uid == 1001,
                onSwitch: (_) {},
                onForget: (_) {},
                onAdd: () {},
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      final tagOpen = tester.getRect(find.byKey(const ValueKey('tag-open-t1')));
      final tagPin = tester.getRect(find.byKey(const ValueKey('tag-pin-t1')));
      final tagEdit = tester.getRect(find.byKey(const ValueKey('tag-edit-t1')));
      final tagDelete = tester.getRect(find.byKey(const ValueKey('tag-delete-t1')));
      expect(tagOpen.overlaps(tagPin), isFalse);
      expect(tagPin.overlaps(tagEdit), isFalse);
      expect(tagEdit.overlaps(tagDelete), isFalse);

      final accSwitch = tester.getRect(find.byKey(const ValueKey('bilibili-account-1002-switch')));
      final accForget = tester.getRect(find.byKey(const ValueKey('bilibili-account-1002-forget')));
      expect(accSwitch.overlaps(accForget), isFalse);
    });

    testWidgets('3.2: TvFollowedAreasPane ArrowRight reaches custom area button', (tester) async {
      tester.view
        ..physicalSize = const Size(1280, 720)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final services = await _makeServices(tester);
      await tester.runAsync(
        () => services.store.followAreas.add(
          const LiveArea(platform: SiteIds.bilibili, areaType: '2', areaId: '86', areaName: 'LOL'),
        ),
      );

      await tester.pumpWidget(_tvShell(services, const TvFollowedAreasPane()));
      await tester.pumpAndSettle();

      final allTab = find.byKey(const ValueKey('tv-tab-all'));
      tester.widget<Focus>(find.descendant(of: allTab, matching: find.byType(Focus)).first).focusNode!.requestFocus();
      await tester.pump();
      await _press(tester, LogicalKeyboardKey.arrowRight);
      await _press(tester, LogicalKeyboardKey.arrowRight);

      final customBtn = find.byKey(const ValueKey('tv-followed-custom-add'));
      final customNode = tester
          .widget<Focus>(find.descendant(of: customBtn, matching: find.byType(Focus)).first)
          .focusNode!;
      expect(customNode.hasPrimaryFocus, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
      testWidgets(
        '3.3 / R3: TvFocusRegion scrolls horizontally in ${direction.name} without scrolling outer vertical view',
        (tester) async {
          final vertical = ScrollController();
          final horizontal = ScrollController();
          addTearDown(() {
            vertical.dispose();
            horizontal.dispose();
          });
          await tester.pumpWidget(
            MaterialApp(
              home: Directionality(
                textDirection: direction,
                child: Scaffold(
                  body: SingleChildScrollView(
                    controller: vertical,
                    child: Column(
                      children: [
                        SizedBox(
                          height: 80,
                          width: 300,
                          child: SingleChildScrollView(
                            controller: horizontal,
                            scrollDirection: Axis.horizontal,
                            child: TvFocusRegion(
                              horizontal: true,
                              child: Row(
                                children: [
                                  for (var i = 0; i < 6; i++)
                                    Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 8),
                                      child: TvFocusable(
                                        key: ValueKey('h-item-$i'),
                                        onTap: () {},
                                        builder: (_, _) => const SizedBox(width: 120, height: 48),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 1200),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final first = find.byKey(const ValueKey('h-item-0'));
          tester
              .widget<Focus>(find.descendant(of: first, matching: find.byType(Focus)).first)
              .focusNode!
              .requestFocus();
          await tester.pump();
          expect(horizontal.offset, 0);

          final forward = direction == TextDirection.ltr ? LogicalKeyboardKey.arrowRight : LogicalKeyboardKey.arrowLeft;
          final backward = direction == TextDirection.ltr
              ? LogicalKeyboardKey.arrowLeft
              : LogicalKeyboardKey.arrowRight;

          for (var i = 0; i < 5; i++) {
            await _press(tester, forward);
          }
          expect(horizontal.offset, greaterThan(0));
          expect(vertical.offset, 0);

          for (var i = 0; i < 5; i++) {
            await _press(tester, backward);
          }
          expect(horizontal.offset, 8.0);
          expect(vertical.offset, 0);
        },
      );
    }

    testWidgets('3.4: TvFavoritesPane drawer close restores focus to trigger button', (tester) async {
      tester.view
        ..physicalSize = const Size(1280, 720)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final services = await _makeServices(tester);
      await tester.pumpWidget(_tvShell(services, const TvFavoritesPane()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final trigger = find.byKey(const ValueKey('tv-favorites-filter-drawer'));
      expect(trigger, findsOneWidget);
      await tester.tap(trigger);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('tv-favorites-drawer')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('tv-favorites-drawer-close')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('tv-favorites-drawer')), findsNothing);
      final triggerNode = tester
          .widget<Focus>(find.descendant(of: trigger, matching: find.byType(Focus)).first)
          .focusNode!;
      expect(triggerNode.hasPrimaryFocus, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('Batch 4: Settings, Backup, Update & TvAppFrame fixes', () {
    test('4.2: tvSettingsRootTitles covers every route in tvSharedPageRoutes', () {
      for (final path in tvSharedPageRoutes.keys) {
        expect(tvSettingsRootTitles.containsKey(path), isTrue, reason: 'missing TV root title for $path');
      }
    });

    testWidgets('4.3: TV settings sections hide the 8 dead mobile/legacy settings while showing active ones', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(1280, 720)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final services = await _makeServices(tester);
      for (final (section, hiddenIds, visibleId) in [
        (SettingsSection.platforms, ['twitch_languages'], 'platform_list'),
        (SettingsSection.refresh, ['live_alert', 'live_alert_tags', 'live_alert_background'], 'auto_refresh'),
        (SettingsSection.general, ['asmr_sleep', 'asmr_minutes', 'clipboard_rooms'], 'splash'),
        (SettingsSection.playerKernel, ['hard_stop'], 'hardware_decoding'),
      ]) {
        await tester.pumpWidget(_tvShell(services, TvSettingsSectionPage(section: section)));
        await tester.pumpAndSettle();
        expect(
          find.byKey(ValueKey('settings-entry-$visibleId')),
          findsOneWidget,
          reason: '${section.name}/$visibleId must remain visible on TV',
        );
        for (final id in hiddenIds) {
          expect(
            find.byKey(ValueKey('settings-entry-$id')),
            findsNothing,
            reason: '${section.name}/$id must be hidden on TV',
          );
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('4.4: showFileBrowser lists .json.gz backup files', (tester) async {
      final dir = await tester.runAsync(() => Directory.systemTemp.createTemp('purelive_audit_browser_'));
      addTearDown(() => tester.runAsync(() => dir!.delete(recursive: true)));
      final gz = File(p.join(dir!.path, 'PureLive-test.json.gz'));
      final other = File(p.join(dir.path, 'notes.md'));
      await tester.runAsync(() async {
        await gz.writeAsBytes(gzip.encode(utf8.encode('{}')));
        await other.writeAsString('ignore');
      });

      final services = await _makeServices(tester);
      late BuildContext hostContext;
      await tester.pumpWidget(
        _tvShell(
          services,
          Builder(
            builder: (ctx) {
              hostContext = ctx;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      unawaited(showFileBrowser(hostContext, initial: dir.path, pickFile: true));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      for (var i = 0; i < 10 && find.text('PureLive-test.json.gz').evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }

      expect(find.text('PureLive-test.json.gz'), findsOneWidget);
      expect(find.text('notes.md'), findsNothing);
    });

    testWidgets('4.5 / R1: restoreWithPreview on flat 3.x backup with Map keys clears previous data on replace', (
      tester,
    ) async {
      final services = await _makeServices(tester);
      final store = services.store;
      await tester.runAsync(() async {
        await store.follows.add(LiveRoom(platform: SiteIds.bilibili, roomId: '999', nick: 'OldHost'));
        await store.history.record(LiveRoom(platform: SiteIds.bilibili, roomId: '888', nick: 'OldHist'));
        await store.blockLists.add(BlockKind.keyword, 'old_shield');
        await store.meta.set(SearchHistory.key, jsonEncode(['old_word']));
      });

      final flat = <String, Object?>{
        'themeMode': 'dark',
        'favoriteRooms': jsonEncode([
          {'platform': SiteIds.douyu, 'roomId': '111', 'nick': 'NewHost'},
        ]),
        'custom_tags_data': <String, Object?>{},
        searchSection: {
          'history': ['new_word'],
        },
      };
      expect(syncPartsIn(flat), isEmpty);

      late BuildContext hostContext;
      await tester.pumpWidget(
        _tvShell(
          services,
          Builder(
            builder: (ctx) {
              hostContext = ctx;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      final result = restoreWithPreview(
        hostContext,
        service: BackupService(store),
        store: store,
        fileName: 'legacy-3x.json',
        scope: BackupScope.all,
        read: () async => flat,
        readFailedKey: 'recover_backup_failed',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('backup-restore-mode')),
          matching: find.text(i18n('backup_restore_mode_replace')),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('backup-restore-confirm')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('backup-replace-confirm')));
      await tester.pumpAndSettle();
      expect(await result, isTrue);

      final follows = await tester.runAsync(store.follows.all);
      final history = await tester.runAsync(store.history.all);
      final shields = await tester.runAsync(() => store.blockLists.list(BlockKind.keyword));
      final words = await tester.runAsync(() => storedSearchWords(store));
      expect(follows!.map((r) => r.roomId).toList(), ['111']);
      expect(history, isEmpty);
      expect(shields, isEmpty);
      expect(words, ['new_word']);
    });

    testWidgets('4.6: TvAppFrame allows only http/https URIs with non-empty host in AppNavigator.openExternal', (
      tester,
    ) async {
      final services = await _makeServices(tester);
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Scaffold(body: SizedBox.shrink()),
          ),
        ],
      );
      AppNavigator.router = router;
      addTearDown(() {
        AppNavigator.router = null;
        router.dispose();
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appServicesProvider.overrideWithValue(services)],
          child: LiveUiScope(
            config: LiveUiConfig(strings: currentStrings!.ui),
            child: MaterialApp.router(
              theme: const LiveTheme(primaryColor: LiveTheme.brandBlue).dark,
              routerConfig: router,
              builder: (_, child) => TvAppFrame(child: child!),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final rejected in [
        Uri.file('/storage/emulated/0/Download'),
        Uri.parse('content://media/external/file/1'),
        Uri.parse('javascript:alert(1)'),
        Uri.parse('http://'),
      ]) {
        expect(await AppNavigator.openExternal(rejected), isFalse, reason: '$rejected');
        expect(find.byKey(const ValueKey('tv-link-dialog')), findsNothing);
      }
      final opened = AppNavigator.openExternal(Uri.parse('https://example.com/release'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tv-link-dialog')), findsOneWidget);
      await _press(tester, LogicalKeyboardKey.escape);
      expect(await opened, isTrue);
    });

    testWidgets('4.6: ensureDownloadDirectory does not persist an unwritable directory', (tester) async {
      final dir = await tester.runAsync(() => Directory.systemTemp.createTemp('purelive_audit_dl_'));
      addTearDown(() => tester.runAsync(() => dir!.delete(recursive: true)));
      final regularFile = File(p.join(dir!.path, 'not_a_directory'));
      await tester.runAsync(() => regularFile.writeAsString('block'));
      final services = await _makeServices(tester);
      await tester.runAsync(() => services.store.settings.set(Settings.downloadDirectoryPath, '/existing/valid'));
      late BuildContext hostContext;
      await tester.pumpWidget(
        _tvShell(
          services,
          Builder(
            builder: (ctx) {
              hostContext = ctx;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      var pickCalled = false;
      final tools = UpdateDownloadTools(
        downloader: FileDownloader(services.http),
        folder: () async => dir,
        defaultFolder: () async => Directory(p.join(dir.path, 'missing_default')),
        settings: services.store.settings,
        pickFolder: () async {
          pickCalled = true;
          return regularFile.path;
        },
      );
      final result = ensureDownloadDirectory(hostContext, tools);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final pickBtn = find.byKey(const ValueKey('download-directory-pick'));
      expect(pickBtn, findsOneWidget);
      var done = false;
      bool? ok;
      unawaited(
        result.then((value) {
          ok = value;
          done = true;
        }),
      );
      await tester.tap(pickBtn);
      await tester.pump();
      for (var i = 0; i < 40 && !done; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump();
      }
      expect(pickCalled, isTrue);
      expect(done, isTrue);
      expect(ok, isFalse);
      expect(services.store.settings.get(Settings.downloadDirectoryPath), '/existing/valid');
    });
  });
}
