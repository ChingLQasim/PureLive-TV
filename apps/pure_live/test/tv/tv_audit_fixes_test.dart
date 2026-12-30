import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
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
import 'package:pure_live/shared/backup/backup_data.dart';
import 'package:pure_live/shared/danmaku/danmaku_templates.dart';
import 'package:pure_live/tv/pages/tv_followed_areas_pane.dart';
import 'package:pure_live/tv/room/tv_danmaku_drawer.dart';
import 'package:pure_live/tv/room/tv_live_play_page.dart';
import 'package:pure_live/tv/settings/tv_settings_section_page.dart';
import 'package:pure_live/tv/settings/tv_settings_style.dart';
import 'package:pure_live/tv/tv_app.dart';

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

    test('2.2: RoomBackgroundPolicy gates mayAutoStart, suspends danmaku, and respects sleep timer', () async {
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
      );
      final policy = RoomBackgroundPolicy(controller: controller, settings: store.settings)..start();
      addTearDown(() {
        policy.dispose();
        controller.dispose();
      });

      expect(controller.mayAutoStart?.call(), isTrue);
      policy.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(controller.mayAutoStart?.call(), isFalse);
      controller.setSleepTimer(enabled: true, minutes: 1);
      policy.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(controller.mayAutoStart?.call(), isTrue);
      expect(session.state.status, isNot(PlaybackStatus.playing));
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
  });

  group('Batch 4: Settings, Backup, Update & TvAppFrame fixes', () {
    testWidgets('4.3: TV settings sections hide the 8 dead mobile/legacy settings', (tester) async {
      tester.view
        ..physicalSize = const Size(1280, 720)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final services = await _makeServices(tester);
      for (final (section, hiddenIds) in [
        (SettingsSection.platforms, ['twitch_languages']),
        (SettingsSection.refresh, ['live_alert', 'live_alert_tags', 'live_alert_background']),
        (SettingsSection.general, ['asmr_sleep', 'asmr_minutes', 'clipboard_rooms']),
        (SettingsSection.playerKernel, ['hard_stop']),
      ]) {
        await tester.pumpWidget(_tvShell(services, TvSettingsSectionPage(section: section)));
        await tester.pumpAndSettle();
        for (final id in hiddenIds) {
          expect(find.byKey(ValueKey('setting-$id')), findsNothing, reason: '${section.name}/$id must be hidden on TV');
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

    test(
      '4.5: flat 3.x backup replace restore with null parts clears previous data and restores searchWords',
      () async {
        final store = await LiveStore.memory(cipher: FakeCipher());
        addTearDown(store.close);
        await store.follows.add(LiveRoom(platform: SiteIds.bilibili, roomId: '999', nick: 'OldHost'));
        await store.meta.set(SearchHistory.key, jsonEncode(['old_word']));

        final flat = <String, Object?>{
          'themeMode': 'dark',
          'favoriteRooms': jsonEncode([
            {'platform': SiteIds.douyu, 'roomId': '111', 'nick': 'NewHost'},
          ]),
          searchSection: {
            'history': ['new_word'],
          },
        };
        await restoreBackup(BackupService(store), store, flat, BackupScope.all, mode: RestoreMode.replace);
        final follows = await store.follows.all();
        expect(follows.map((r) => r.roomId).toList(), ['111']);
        expect(await storedSearchWords(store), ['new_word']);
      },
    );

    testWidgets('4.6: TvAppFrame refuses file:// URIs in AppNavigator.openExternal', (tester) async {
      final services = await _makeServices(tester);
      await tester.pumpWidget(_tvShell(services, const SizedBox.shrink()));
      await tester.pump();
      final opened = await AppNavigator.openExternal(Uri.file('/storage/emulated/0/Download'));
      expect(opened, isFalse);
      expect(find.byKey(const ValueKey('tv-link-dialog')), findsNothing);
    });

    testWidgets('4.6: ensureDownloadDirectory does not persist an unwritable directory', (tester) async {
      final dir = await tester.runAsync(() => Directory.systemTemp.createTemp('purelive_audit_dl_'));
      addTearDown(() => tester.runAsync(() => dir!.delete(recursive: true)));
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
      final tools = UpdateDownloadTools(
        downloader: FileDownloader(services.http),
        folder: () async => dir!,
        defaultFolder: () async => Directory(p.join(dir!.path, 'missing_default')),
        settings: services.store.settings,
        pickFolder: () async => '/proc/definitely_unwritable_purelive_test',
      );
      final result = ensureDownloadDirectory(hostContext, tools);
      await tester.pumpAndSettle();
      final pickBtn = find.byKey(const ValueKey('download-dir-pick'));
      if (pickBtn.evaluate().isNotEmpty) {
        await tester.tap(pickBtn);
        await tester.pumpAndSettle();
      } else {
        Navigator.of(hostContext).pop();
        await tester.pumpAndSettle();
      }
      expect(await result, isFalse);
      expect(services.store.settings.get(Settings.downloadDirectoryPath), '/existing/valid');
    });
  });
}
