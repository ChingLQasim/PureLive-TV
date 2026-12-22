import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:live_core/live_core.dart';
import 'package:live_media/live_media.dart';
import 'package:live_net/live_net.dart';
import 'package:live_player/live_player.dart';
import 'package:live_store/live_store.dart';
import 'package:pure_live/app/app_log.dart';
import 'package:pure_live/app/data_root.dart';
import 'package:pure_live/app/launch_args.dart';
import 'package:pure_live/app/platforms.dart';
import 'package:pure_live/app/protocol_notices.dart';
import 'package:pure_live/app/services.dart';
import 'package:pure_live/app/startup.dart';
import 'package:pure_live/app/ui_mode.dart';
import 'package:pure_live/platform/secret_cipher.dart';

/// Keeps decoded covers and avatars bounded apart from the HTTP cache.
void configureDecodedImageCache({required bool desktop, int? totalMemoryBytes}) {
  final budget = decodedImageBudget(desktop: desktop, totalMemoryBytes: totalMemoryBytes);
  final cache = PaintingBinding.instance.imageCache
    ..maximumSize = budget.count
    ..maximumSizeBytes = budget.bytes;
  assert(cache.maximumSize > 0, 'image cache disabled');
}

/// Devices with more memory than this get the larger budget.
const int largeImageBudgetAbove = 4 * 1024 * 1024 * 1024;

/// Decoded image cache budget.
({int count, int bytes}) decodedImageBudget({required bool desktop, int? totalMemoryBytes}) {
  const mebibyte = 1024 * 1024;
  if (desktop) return (count: 240, bytes: 72 * mebibyte);
  if (totalMemoryBytes == null || totalMemoryBytes <= largeImageBudgetAbove) return (count: 160, bytes: 48 * mebibyte);
  return (count: 320, bytes: 128 * mebibyte);
}

/// The Android device's memory, read once at start (null: unknown).
int? deviceMemoryBytes;

/// Whether liquid glass blurs what is behind it.
bool liquidGlassBlurs({required bool android, int? totalMemoryBytes}) =>
    !android || (totalMemoryBytes != null && totalMemoryBytes > largeImageBudgetAbove);

/// The device's memory from Linux's `MemTotal` in [path].
int? readTotalMemoryBytes({String path = '/proc/meminfo'}) {
  try {
    for (final line in File(path).readAsLinesSync()) {
      final match = RegExp(r'^MemTotal:\s+(\d+)\s*kB', caseSensitive: false).firstMatch(line);
      if (match != null) return int.parse(match.group(1)!) * 1024;
    }
  } on Object {
    // Unreadable: the small budget.
  }
  return null;
}

/// The `meta` key of the last 3.x import's summary.
const String legacyLastImportKey = 'legacy.lastImport';

/// The app log's tag of the 3.x import.
const String legacyLogTag = 'legacy';

/// Imports 3.x's settings box into [store] (read-only, recorded in ledgers).
Future<void> importLegacyData(
  LiveStore store, {
  required Future<List<String>> Function() hiveFiles,
  Future<LegacyImportReport> Function(LiveStore store, List<String> files) importHive = LegacyMigration.importHiveFiles,
  AppLog? appLog,
  DateTime Function() now = DateTime.now,
}) async {
  final logs = appLog ?? AppLog.instance;
  LegacyImportReport? report;
  try {
    final files = await hiveFiles();
    report = await importHive(store, files);
    log('3.x import: $report', name: 'AppBootstrap');
    await LegacyReloginNotice.record(store.meta, report);
  } on Object catch (error, stack) {
    log('3.x import failed', name: 'AppBootstrap', error: error, stackTrace: stack);
    logs.warning(legacyLogTag, '3.x import failed', error);
  }

  final settingsRead = report != null && report.read;
  if (settingsRead) {
    logs.add(report.hasProblems ? LogLevel.warning : LogLevel.info, legacyLogTag, '3.x import: ${report.summary()}');
    try {
      await store.meta.set(
        legacyLastImportKey,
        jsonEncode({
          'time': now().toIso8601String(),
          'settings': {
            'sources': report.importedSources,
            'before': report.alreadyImported,
            'failed': report.failedSources.length,
            'follows': report.follows,
            'history': report.history,
            'unreadable': report.skipped.length,
            'signInsNotStored': report.skippedSecrets.length,
          },
        }),
      );
    } on Object catch (error) {
      logs.warning(legacyLogTag, '3.x import summary not stored', error);
    }
  }

  try {
    final cleared = await LegacyMigration.clearPlaceholdersOnce(store);
    if (cleared != null && cleared > 0) {
      logs.info(legacyLogTag, '3.x stand-in names cleared from $cleared rooms');
    }
  } on Object catch (error) {
    logs.warning(legacyLogTag, '3.x stand-in names not cleared', error);
  }
}

/// The first line of an exported log from the stored [summary].
String? legacyImportHeader(String? summary) {
  if (summary == null || summary.isEmpty) return null;
  try {
    final json = jsonDecode(summary);
    if (json is! Map) return null;
    final time = DateTime.tryParse('${json['time']}')?.toLocal();
    final stamp = time == null ? '?' : time.toIso8601String().substring(0, 16).replaceFirst('T', ' ');
    String counts(Object? part, List<(String, String)> names) {
      if (part is! Map) return '';
      return [for (final (key, label) in names) '$label ${part[key] ?? 0}'].join(', ');
    }

    final parts = [
      if (json['settings'] case final Map<Object?, Object?> settings)
        counts(settings, const [
          ('sources', 'sources'),
          ('follows', 'follows'),
          ('history', 'history'),
          ('unreadable', 'unreadable'),
          ('signInsNotStored', 'sign-ins not stored'),
          ('failed', 'failed'),
        ]),
    ];
    return '3.x import ($stamp): ${parts.join('; ')}';
  } on FormatException {
    return null;
  }
}

/// Android TV app bootstrap.
abstract final class AppBootstrap {
  /// Starts the services for [args].
  static Future<AppServices> start(List<String> args) async {
    final timing = StartupTiming.current;
    WidgetsFlutterBinding.ensureInitialized();
    registerProtocolNotices();
    timing
      ?..step('binding')
      ..askProcess();
    deviceMemoryBytes = Platform.isAndroid ? readTotalMemoryBytes() : null;
    configureDecodedImageCache(desktop: false, totalMemoryBytes: deviceMemoryBytes);
    timing?.step('imageCache');
    await TvDevice.detect();
    timing?.step('tvDetect');
    final launch = LaunchArgs.parse(args);
    final dataRoot = await resolveDataRoot();
    final cipher = platformSecretCipher(dataRoot);
    timing?.step('dataRoot');
    final store = await LiveStore.open(dataRoot, cipher: cipher, shared: true);
    timing?.step('store');

    AppLog.instance.header = () async => legacyImportHeader(await store.meta.get(legacyLastImportKey));
    if (launch.isPrimary) {
      await importLegacyData(store, hiveFiles: legacyHiveFiles);
    }
    timing?.step('legacy');
    final services = wire(store: store, cipher: cipher, launch: launch, dataRoot: dataRoot);
    timing?.step('wire');
    return services;
  }

  /// Builds the services over an open [store].
  static AppServices wire({
    required LiveStore store,
    required SecretCipher cipher,
    required LaunchArgs launch,
    required Directory dataRoot,
    LiveHttp? http,
    bool background = true,
  }) {
    final proxy = SettingsProxyPolicy(store.settings);
    final client =
        http ?? LoggingHttp(IoLiveHttp(proxy: proxy), onFailure: (summary) => AppLog.instance.warning('http', summary));
    final cookies = StoreCookieVault(store.secrets);
    final settings = store.settings;
    final deps = PlatformDeps(http: client, proxy: proxy, cookies: cookies, store: store);
    final sites = buildSiteRegistry(deps);
    final danmaku = buildDanmakuRegistry(deps, sites);
    final followsReady = background && launch.isPrimary ? _moveFollows(store, sites) : Future<void>.value();
    if (background) {
      unawaited(_warmUp(sites));
    }
    return AppServices(
      store: store,
      cipher: cipher,
      http: client,
      proxy: proxy,
      cookies: cookies,
      sites: sites,
      danmaku: danmaku,
      launch: launch,
      dataRoot: dataRoot,
      followsReady: followsReady,
      mediaOpener: MediaOpener(proxy: PlaybackProxyPolicy(settings), engine: mpvEngineProfile()),
    );
  }

  static Future<void> _moveFollows(LiveStore store, SiteRegistry sites) async {
    try {
      final moved = await IdentityMigration.run(store, identityResolver(sites));
      if (moved > 0) log('Moved $moved follows to their streamer', name: 'AppBootstrap');
    } on Object catch (error, stack) {
      log('Identity migration failed', name: 'AppBootstrap', error: error, stackTrace: stack);
    }
  }

  static Future<void> _warmUp(SiteRegistry sites) async {
    try {
      await (sites.of(SiteIds.huya) as HuyaSite).loadPlayUserAgent();
    } on Object {
      // The built-in HYSDK User-Agent stays.
    }
  }
}
