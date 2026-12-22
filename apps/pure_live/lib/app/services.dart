import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:live_core/live_core.dart';
import 'package:live_danmaku/live_danmaku.dart';
import 'package:live_media/live_media.dart';
import 'package:live_net/live_net.dart';
import 'package:live_player/live_player.dart';
import 'package:live_store/live_store.dart';
import 'package:pure_live/app/app_log.dart';
import 'package:pure_live/app/launch_args.dart';

/// Everything the pages use, made once at start.
final class AppServices {
  /// Creates the services.
  new({
    required this.store,
    required this.cipher,
    required this.http,
    required this.proxy,
    required this.cookies,
    required this.sites,
    required this.danmaku,
    required this.launch,
    required this.dataRoot,
    required this.followsReady,
    required this.mediaOpener,
  });

  /// Storage and settings.
  final LiveStore store;

  /// The platform cipher of the secrets.
  final SecretCipher cipher;

  /// The HTTP client of the adapters.
  final LiveHttp http;

  /// The app proxy rules.
  final ProxyPolicy proxy;

  /// The user's cookies.
  final CookieVault cookies;

  /// The platforms.
  final SiteRegistry sites;

  /// The danmaku connections per platform.
  final DanmakuRegistry danmaku;

  /// Launch arguments.
  final LaunchArgs launch;

  /// The data folder.
  final Directory dataRoot;

  /// Completes when 3.x's per-broadcast follows have moved to their streamer.
  final Future<void> followsReady;

  /// The stream opener every player shares.
  final MediaOpener mediaOpener;

  /// Creates a new playback session.
  PlaybackSession newPlaybackSession({MpvEngineConfig? config}) => PlaybackSession(
    engine: () =>
        MpvEngine.create(config: config, onBufferingSnapshot: (line) => AppLog.instance.info('playback', line)),
    opener: mediaOpener,
  );

  /// Releases the store and the HTTP client.
  Future<void> close() async {
    await mediaOpener.close();
    http.close();
    await store.close();
  }
}

/// The services; `main` overrides it with the started ones.
final Provider<AppServices> appServicesProvider = Provider<AppServices>(
  (ref) => throw StateError('AppServices are created in main() and passed as an override'),
);

/// Storage and settings.
final Provider<LiveStore> storeProvider = Provider((ref) => ref.watch(appServicesProvider).store);

/// The platforms.
final Provider<SiteRegistry> sitesProvider = Provider((ref) => ref.watch(appServicesProvider).sites);

/// The danmaku connections.
final Provider<DanmakuRegistry> danmakuProvider = Provider((ref) => ref.watch(appServicesProvider).danmaku);

/// Makes playback sessions.
final Provider<PlaybackSession Function({MpvEngineConfig? config})> playbackSessionFactoryProvider = Provider(
  (ref) => ref.watch(appServicesProvider).newPlaybackSession,
);

/// The value of a setting, updated when it changes.
final StreamProviderFamily<Object, Setting<Object>> settingProvider = StreamProvider.family<Object, Setting<Object>>((
  ref,
  setting,
) {
  final settings = ref.watch(appServicesProvider).store.settings;
  return settings.watch(setting);
});

/// Reads `setting` in a widget and rebuilds when it changes.
T watchSetting<T extends Object>(WidgetRef ref, Setting<T> setting) {
  final value = ref.watch(settingProvider(setting)).value;
  return value is T ? value : ref.read(appServicesProvider).store.settings.get(setting);
}
