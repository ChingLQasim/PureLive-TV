import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:live_store/live_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pure_live/app/app.dart';
import 'package:pure_live/app/app_log.dart';
import 'package:pure_live/app/bootstrap.dart';
import 'package:pure_live/app/fonts.dart';
import 'package:pure_live/app/frame_log.dart';
import 'package:pure_live/app/launch_failure.dart';
import 'package:pure_live/app/services.dart';
import 'package:pure_live/app/startup.dart';
import 'package:pure_live/i18n/i18n.dart';
import 'package:pure_live/platform/plugins.dart';

Future<void> main(List<String> args) async {
  StartupTiming.begin();
  FlutterError.onError = (details) => FlutterError.dumpErrorToConsole(details, forceReport: true);
  AppLog.instance.install();
  await _launch(args);
}

Future<void> _launch(List<String> args) async {
  final ready = await launchOrExplain(
    () => _prepare(args),
    show: runApp,
    retry: () => _launch(args),
    exportLog: _exportLog,
  );
  final timing = StartupTiming.current;
  if (ready == null) {
    timing?.abandon();
    return;
  }
  final (:services, :strings, :fonts) = ready;
  final showSplash = services.store.settings.get(Settings.showSplashPage);
  timing
    ?..splash = showSplash
    ..mark('runApp');
  runApp(
    ProviderScope(
      overrides: [
        appServicesProvider.overrideWithValue(services),
        fontLibraryProvider.overrideWithValue(fonts),
        ...pluginOverrides(),
      ],
      child: PureLiveApp(strings: strings),
    ),
  );
  if (timing != null) {
    unawaited(timing.appMounted(splash: showSplash));
  } else {
    unawaited(StartupTiming.notifyWindowAppMounted(splash: showSplash));
  }
  FrameLog.install();
  unawaited(
    WidgetsBinding.instance.waitUntilFirstFrameRasterized.then((_) {
      if (timing != null) {
        unawaited(timing.firstFrameRasterized());
      } else {
        unawaited(StartupTiming.notifyWindowFirstFrameRasterized());
      }
    }),
  );
}

Future<String?> _exportLog() async {
  final file = await AppLog.instance.export(await getTemporaryDirectory());
  return i18n('launch_failed_log_saved', args: {'path': file.path});
}

Future<({AppServices services, AppStrings strings, FontLibrary fonts})> _prepare(List<String> args) async {
  final services = await AppBootstrap.start(args);
  try {
    return await _finish(services);
  } on Object {
    try {
      await services.close();
    } on Object {
      // Already failing.
    }
    rethrow;
  }
}

Future<({AppServices services, AppStrings strings, FontLibrary fonts})> _finish(AppServices services) async {
  final timing = StartupTiming.current;
  installPluginHooks(services);
  final settings = services.store.settings;
  await AppLog.instance.attach(settings, directory: Directory(p.join(services.dataRoot.path, 'logs')));
  timing?.step('log');
  final language = AppLanguage.resolve(
    stored: settings.isSet(Settings.language) ? settings.get(Settings.language) : null,
    preferred: PlatformDispatcher.instance.locales,
  );
  final strings = await AppStrings.load(language, rootBundle);
  currentStrings = strings;
  timing?.step('strings');
  final fonts = FontLibrary(root: Directory(p.join(services.dataRoot.path, 'fonts')), http: services.http);
  await fonts.restore(settings);
  timing?.step('fonts');
  timing?.step('desktop');
  return (services: services, strings: strings, fonts: fonts);
}
