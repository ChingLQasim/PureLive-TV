import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:live_core/live_core.dart';
import 'package:live_store/live_store.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pure_live/app/fonts.dart';
import 'package:pure_live/app/image_cache.dart';
import 'package:pure_live/app/page_toasts.dart';
import 'package:pure_live/app/services.dart';
import 'package:pure_live/app/startup.dart';
import 'package:pure_live/app/system_bars.dart';
import 'package:pure_live/features/favorite/favorite_controller.dart';
import 'package:pure_live/features/favorite/favorite_refresh_schedule_manager.dart';
import 'package:pure_live/features/live_play/switch_room/room_switch_panel.dart';
import 'package:pure_live/features/splash/splash_page.dart';
import 'package:pure_live/i18n/i18n.dart';
import 'package:pure_live/platform/platform_services.dart';
import 'package:pure_live/routes/app_navigator.dart';
import 'package:pure_live/routes/route_observer.dart';
import 'package:pure_live/routes/route_path.dart';
import 'package:pure_live/routes/tv_router.dart';
import 'package:pure_live/shared/images.dart';
import 'package:pure_live/shared/rooms/foreground_live_open.dart';
import 'package:pure_live/shared/rooms/foreground_room_open.dart';
import 'package:pure_live/shared/rooms/foreground_room_scheduler.dart';
import 'package:pure_live/shared/rooms/playback_interruption.dart';
import 'package:pure_live/shared/rooms/room_navigation.dart';
import 'package:pure_live/tv/tv_app.dart';

/// Android TV-only PureLive application shell.
class PureLiveApp extends ConsumerStatefulWidget {
  /// Creates the app with the words loaded before the first frame.
  const new({required this.strings, this.router, this.bundle, super.key});

  /// The words of the starting language.
  final AppStrings strings;

  /// Optional test router override; null builds [buildTvRouter].
  final GoRouter? router;

  /// Where translations load from (tests); null is the root bundle.
  final AssetBundle? bundle;

  @override
  ConsumerState<PureLiveApp> createState() => _PureLiveAppState();
}

class _PureLiveAppState extends ConsumerState<PureLiveApp> with WidgetsBindingObserver {
  late final GoRouter _router = widget.router ?? _buildRouter();
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  final _refreshRate = AdaptiveRefreshRateController(applyHighRefreshRate);
  late AppStrings _strings = widget.strings;
  late final AppToaster _toaster = AppToaster(() => _messenger.currentState);
  VoidCallback? _stopPageToasts;
  late final FontLibrary _fonts;
  VoidCallback? _stopHomeWatch;
  ForegroundRoomScheduler? _roomScheduler;
  FavoriteRefreshScheduleManager? _followRefreshSchedules;
  ForegroundRoomOpener? _roomOpener;
  Future<void> Function(LiveRoom)? _roomOpenPort;
  ForegroundLiveOpen? _liveOpen;
  final Completer<void> _startupCancelled = Completer();

  bool get _foreground =>
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void _roomConditionsChanged() {
    _roomOpener?.conditionsChanged();
    _liveOpen?.conditionsChanged();
  }

  bool _mayOpenRoom() {
    if (!mounted || liveRouteObserver.openPopups.value != 0) return false;
    final current = liveRouteObserver.topPage.value?.name;
    if (current == null) return false;
    return const {
      RoutePath.kInitial,
      RoutePath.kLivePlay,
      RoutePath.kFavorite,
      RoutePath.kFavoriteAreas,
      RoutePath.kPopular,
      RoutePath.kAreas,
      RoutePath.kAreaRooms,
      RoutePath.kSearch,
      RoutePath.kHistory,
      RoutePath.kToolbox,
    }.contains(current);
  }

  @override
  void initState() {
    super.initState();
    currentStrings = _strings;
    AppNavigator.router = _router;
    _stopPageToasts = closeToastsOnNewPage(_router, () => _messenger.currentState);
    AppNavigator.toast = (message) => _toaster.show(AppToast(message));
    AppNavigator.showToast = _toaster.show;
    imageCacheEpoch.addListener(_imagesCleared);
    _fonts = ref.read(fontLibraryProvider)..addListener(_imagesCleared);
    WidgetsBinding.instance.addObserver(this);
    liveRouteObserver.topPage.addListener(_roomConditionsChanged);
    liveRouteObserver.openPopups.addListener(_roomConditionsChanged);
    RoomSwitchPanel.follows = FollowsRefresher(
      refresh: () async {
        final follows = ref.read(favoriteControllerProvider);
        await follows.refreshAll(visible: false, alert: false);
        return follows.lastFailed;
      },
      lastRefreshedAt: () => ref.read(favoriteControllerProvider).lastFullRefreshAt,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(appStartupProvider).start();
      _startRoomSchedules();
      _startFollowRefreshSchedules();
    });
    _stopHomeWatch = _watchHome(_router);
  }

  VoidCallback? _watchHome(GoRouter router) {
    final timing = StartupTiming.current;
    if (timing == null || timing.reported) return null;
    final delegate = router.routerDelegate;
    var done = false;
    void changed({bool drawn = false}) {
      if (done || delegate.currentConfiguration.uri.path != RoutePath.kInitial) return;
      done = true;
      delegate.removeListener(changed);
      unawaited(_homeShown(timing, drawn: drawn));
    }

    delegate.addListener(changed);
    WidgetsBinding.instance.addPostFrameCallback((_) => changed(drawn: true));
    return () {
      done = true;
      delegate.removeListener(changed);
    };
  }

  Future<void> _homeShown(StartupTiming timing, {required bool drawn}) async {
    if (!mounted) return;
    bool active() => mounted && _router.routerDelegate.currentConfiguration.uri.path == RoutePath.kInitial;
    await timing.contentAvailable();
    if (!drawn && !await timing.contentFrame(cancelled: _startupCancelled.future)) return;
    if (!active()) return;
    timing.mark('home');
    await timing.firstContent(tab: 'tv', content: 'home');
  }

  void _startFollowRefreshSchedules() {
    _followRefreshSchedules?.dispose();
    _followRefreshSchedules =
        FavoriteRefreshScheduleManager(
            store: ref.read(storeProvider),
            refresh: (rooms, {cancelled, whenCancelled, admit, canStart}) => ref
                .read(favoriteControllerProvider)
                .refreshExact(
                  rooms,
                  bypassCooldown: false,
                  cancelled: cancelled,
                  whenCancelled: whenCancelled,
                  admit: admit,
                  canStart: canStart,
                ),
          )
          ..start()
          ..setLifecycleState(WidgetsBinding.instance.lifecycleState);
  }

  void _startRoomSchedules() {
    unawaited(_liveOpen?.dispose());
    _roomScheduler?.dispose();
    unawaited(_roomOpener?.dispose());
    final store = ref.read(storeProvider).roomSchedules;
    final opener = _roomOpener = ForegroundRoomOpener(
      registry: PlaybackInterruptionRegistry.instance,
      currentPage: () => liveRouteObserver.topPageRoute,
      foreground: () => mounted && _foreground,
      canOpen: _mayOpenRoom,
      navigate: (room, {required replace, required appointment}) {
        if (!mounted || ref.read(sitesProvider).maybeOf(room.platform) == null) {
          throw StateError('Scheduled destination unavailable');
        }
        return navigateRoomWithRetirement(room, replace: replace, appointment: appointment);
      },
    );
    AppNavigator.foregroundRoomOpen = _roomOpenPort = (room) => opener.open(room, appointment: false);
    _roomScheduler =
        ForegroundRoomScheduler(
            schedules: store.watch(),
            claim: store.claimDue,
            releaseClaim: store.releaseClaim,
            failClaim: store.failClaim,
            completeClaim: store.completeClaim,
            canOpen: _mayOpenRoom,
            openRoom: opener.open,
            openClaimed: (task, at) =>
                opener.open(task.room, stillExpected: () => store.isCurrentClaim(task, at, DateTime.now())),
          )
          ..setForeground(value: _foreground)
          ..start();
    _liveOpen = ForegroundLiveOpen(
      store: ref.read(storeProvider),
      foreground: () => mounted && _foreground,
      canOpen: _mayOpenRoom,
      openRoom: (room, stillExpected) => opener.open(room, stillExpected: stillExpected),
    )..start();
  }

  @override
  void dispose() {
    _startupCancelled.complete();
    if (identical(AppNavigator.foregroundRoomOpen, _roomOpenPort)) AppNavigator.foregroundRoomOpen = null;
    unawaited(_liveOpen?.dispose());
    _roomScheduler?.dispose();
    _followRefreshSchedules?.dispose();
    unawaited(_roomOpener?.dispose());
    liveRouteObserver.topPage.removeListener(_roomConditionsChanged);
    liveRouteObserver.openPopups.removeListener(_roomConditionsChanged);
    WidgetsBinding.instance.removeObserver(this);
    _stopPageToasts?.call();
    _stopHomeWatch?.call();
    RoomSwitchPanel.follows = null;
    imageCacheEpoch.removeListener(_imagesCleared);
    _fonts.removeListener(_imagesCleared);
    AppNavigator.router = null;
    super.dispose();
  }

  void _imagesCleared() {
    if (mounted) setState(() {});
  }

  @override
  void didHaveMemoryPressure() => releaseImageMemory();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _followRefreshSchedules?.setLifecycleState(state);
    _roomScheduler?.setForeground(value: state == AppLifecycleState.resumed);
    _roomConditionsChanged();
  }

  GoRouter _buildRouter() {
    final location = splashInitialLocation(ref.read(appServicesProvider).store.settings);
    return buildTvRouter(initialLocation: location);
  }

  Future<void> _follow(AppLanguage language) async {
    if (language == _strings.language) return;
    final strings = await AppStrings.load(language, widget.bundle ?? rootBundle);
    if (!mounted) return;
    setState(() => _strings = currentStrings = strings);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      void rebuild(Element element) {
        element
          ..markNeedsBuild()
          ..visitChildren(rebuild);
      }

      (context as Element).visitChildren(rebuild);
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.read(appServicesProvider).store.settings;
    final stored = watchSetting(ref, Settings.language);
    final language = AppLanguage.resolve(
      stored: settings.isSet(Settings.language) ? stored : null,
      preferred: PlatformDispatcher.instance.locales,
    );
    if (language != _strings.language) unawaited(_follow(language));

    final dynamicTheme = watchSetting(ref, Settings.enableDynamicTheme);
    final seed = parseThemeColor(watchSetting(ref, Settings.themeColorSwitch));
    final pureBlack = watchSetting(ref, Settings.pureBlackTheme);
    final sizes = LiveFontSizes(
      bodySmall: watchSetting(ref, Settings.fontSizeBodySmall),
      bodyMedium: watchSetting(ref, Settings.fontSizeBodyMedium),
      bodyLarge: watchSetting(ref, Settings.fontSizeBodyLarge),
      titleMedium: watchSetting(ref, Settings.fontSizeTitleMedium),
      titleLarge: watchSetting(ref, Settings.fontSizeTitleLarge),
    );
    final fontFamily = resolveAppFontFamily(
      selectedName: watchSetting(ref, Settings.fontFamilyName),
      customFonts: _fonts.registered,
      isWindows: false,
    );
    final textScale = watchSetting(ref, Settings.textScaleFactor);
    final refreshMode = RefreshRateMode.values.asNameMap()[watchSetting(ref, Settings.refreshRateMode)];
    final uiConfig = LiveUiConfig(
      strings: _strings.ui,
      loadingStyle: watchSetting(ref, Settings.loadingStyle),
      loadingColor: parseThemeColorOrNull(watchSetting(ref, Settings.loadingStyleColorSwitch)),
      imageCacheManager: AppImageCache.manager,
      imageRequestFactory: AppImageCache.imageRequestFactory,
      imageHeaders: networkImageHeaders,
      imageCacheEpoch: imageCacheEpoch.value,
    );

    return LiveDynamicColorBuilder(
      builder: (lightDynamic, darkDynamic) {
        final useDynamic = dynamicTheme && lightDynamic != null && darkDynamic != null;
        final light = useDynamic
            ? LiveTheme(colorScheme: lightDynamic, fontSizes: sizes, fontFamily: fontFamily)
            : LiveTheme(
                primaryColor: seed,
                schemeVariant: DynamicSchemeVariant.fidelity,
                fontSizes: sizes,
                fontFamily: fontFamily,
              );
        final dark = useDynamic
            ? LiveTheme(colorScheme: darkDynamic, fontSizes: sizes, fontFamily: fontFamily, pureBlack: pureBlack)
            : LiveTheme(
                primaryColor: seed,
                schemeVariant: DynamicSchemeVariant.fidelity,
                fontSizes: sizes,
                fontFamily: fontFamily,
                pureBlack: pureBlack,
              );
        return MaterialApp.router(
          title: 'PureLive',
          onGenerateTitle: (_) => i18n('app_name'),
          debugShowCheckedModeBanner: false,
          scaffoldMessengerKey: _messenger,
          routerConfig: _router,
          scrollBehavior: const AppScrollBehavior(),
          theme: light.light,
          darkTheme: dark.dark,
          themeMode: ThemeMode.dark,
          locale: language.locale,
          supportedLocales: [for (final value in AppLanguage.values) value.locale],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder: (context, child) {
            Widget result = MaterialUiThemeBridge(child: WindowClassScope(child: child ?? const SizedBox.shrink()));
            if (Platform.isAndroid && refreshMode != null) {
              result = AdaptiveRefreshRateScope(controller: _refreshRate, mode: refreshMode, child: result);
            }
            return LiveUiScope(
              config: uiConfig,
              child: MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: AppTextScaler(MediaQuery.textScalerOf(context), textScale)),
                child: SystemBarsScope(child: TvAppFrame(child: result)),
              ),
            );
          },
        );
      },
    );
  }
}

/// Empties decoded image memory on system memory pressure.
void releaseImageMemory([ImageCache? cache]) {
  (cache ?? PaintingBinding.instance.imageCache)
    ..clear()
    ..clearLiveImages();
}

/// `AARRGGBB` or `#RRGGBB` as stored by the theme settings; brand blue when unreadable.
Color parseThemeColor(String hex) => parseThemeColorOrNull(hex) ?? LiveTheme.brandBlue;

/// [parseThemeColor], or null for an empty or unreadable value.
Color? parseThemeColorOrNull(String hex) {
  var digits = hex.trim().replaceFirst('#', '');
  if (digits.length == 6) digits = 'FF$digits';
  if (digits.length != 8) return null;
  final value = int.tryParse(digits, radix: 16);
  return value == null ? null : Color(value);
}

/// Scroll behaviour with rubber-band physics and no drag-scroll from mice.
class AppScrollBehavior extends MaterialScrollBehavior {
  /// Creates the behaviour.
  const new();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) => const PureLiveScrollPhysics();

  @override
  Widget buildOverscrollIndicator(BuildContext context, Widget child, ScrollableDetails details) => child;

  @override
  ScrollViewKeyboardDismissBehavior getKeyboardDismissBehavior(BuildContext context) =>
      ScrollViewKeyboardDismissBehavior.onDrag;

  @override
  Set<PointerDeviceKind> get dragDevices => const {
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.unknown,
  };
}
