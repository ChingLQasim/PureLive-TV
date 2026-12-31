import 'package:go_router/go_router.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pure_live/features/about/about_page.dart';
import 'package:pure_live/features/account/account_page.dart';
import 'package:pure_live/features/backup/backup_page.dart';
import 'package:pure_live/features/backup/log_page.dart';
import 'package:pure_live/features/live_play/local_interaction/local_interaction_settings_page.dart';
import 'package:pure_live/features/splash/splash_page.dart';
import 'package:pure_live/features/tags/tags_page.dart';
import 'package:pure_live/features/version/version_page.dart';
import 'package:pure_live/features/web_dav/web_dav_page.dart';
import 'package:pure_live/i18n/i18n.dart';
import 'package:pure_live/routes/route_args.dart';
import 'package:pure_live/routes/route_observer.dart';
import 'package:pure_live/routes/route_path.dart';
import 'package:pure_live/shared/rooms/follow_batch_page.dart';
import 'package:pure_live/shared/watch_history/watch_journal_page.dart';
import 'package:pure_live/tv/home/tv_home_page.dart';
import 'package:pure_live/tv/pages/tv_area_rooms_page.dart';
import 'package:pure_live/tv/pages/tv_search_page.dart';
import 'package:pure_live/tv/room/tv_live_play_page.dart';
import 'package:pure_live/tv/settings/tv_platform_settings_page.dart';
import 'package:pure_live/tv/settings/tv_settings_section_page.dart';
import 'package:pure_live/tv/settings/tv_settings_style.dart';

/// Builds a page for a route.
typedef PageBuilder = Widget Function(RouteArgs route);

/// Explicit route → i18n title-key map for every settings screen hosted
/// inside [TvSettingsScaffold].
const Map<String, String> tvSettingsRootTitles = {
  RoutePath.kSettingsAccount: 'account_title',
  RoutePath.kBiliBiliQRLogin: 'bilibili_login',
  RoutePath.kBiliBiliWebLogin: 'bilibili_login',
  RoutePath.kHuyaQRLogin: 'account_title',
  RoutePath.kDouyinQRLogin: 'account_title',
  RoutePath.kHuyaCookie: 'account_title',
  RoutePath.kDouyuAccountCookie: 'account_title',
  RoutePath.kDouyinCookie: 'account_title',
  RoutePath.kDouyuCookie: 'account_title',
  RoutePath.kSettingsTags: 'tag_management',
  RoutePath.kWebDavPage: 'webdav',
  RoutePath.kLocalInteraction: 'local_interaction_title',
  RoutePath.kBackup: 'backup_recover',
  RoutePath.kLogs: 'log_manage',
  RoutePath.kAbout: 'about',
  RoutePath.kVersionPage: 'check_update',
  RoutePath.kVersionHistory: 'version_history',
  RoutePath.kFollowBatch: 'follow_batch_title',
  RoutePath.kWatchJournal: 'watch_journal_title',
};

/// Native TV pages.
final Map<String, PageBuilder> tvPageRoutes = {
  RoutePath.kSplash: (route) => SplashPage(route: route),
  RoutePath.kLivePlay: (route) => TvLivePlayPage(route: route),
  RoutePath.kAreaRooms: (route) => TvAreaRoomsPage(route: route),
  RoutePath.kSearch: (route) => TvSearchPage(route: route),
  RoutePath.kSettingsHotAreas: (route) => TvPlatformSettingsPage(route: route),
};

/// Shared settings and auxiliary pages hosted inside TV settings chrome.
final Map<String, PageBuilder> tvSharedPageRoutes = {
  RoutePath.kSettingsAccount: (route) => AccountPage(route: route),
  RoutePath.kBiliBiliQRLogin: (route) => AccountPage(route: route),
  RoutePath.kBiliBiliWebLogin: (route) => AccountPage(route: route),
  RoutePath.kHuyaQRLogin: (route) => AccountPage(route: route),
  RoutePath.kDouyinQRLogin: (route) => AccountPage(route: route),
  RoutePath.kHuyaCookie: (route) => AccountPage(route: route),
  RoutePath.kDouyuAccountCookie: (route) => AccountPage(route: route),
  RoutePath.kDouyinCookie: (route) => AccountPage(route: route),
  RoutePath.kDouyuCookie: (route) => AccountPage(route: route),
  RoutePath.kSettingsTags: (route) => TagsPage(route: route),
  RoutePath.kWebDavPage: (route) => WebDavPage(route: route),
  RoutePath.kLocalInteraction: (route) => LocalInteractionSettingsPage(route: route),
  RoutePath.kBackup: (route) => BackupPage(route: route),
  RoutePath.kLogs: (route) => const LogPage(),
  RoutePath.kAbout: (route) => AboutPage(route: route),
  RoutePath.kVersionPage: (route) => VersionPage(route: route),
  RoutePath.kVersionHistory: (route) => VersionPage(route: route),
  RoutePath.kFollowBatch: (route) => const FollowBatchPage(),
  RoutePath.kWatchJournal: (route) => const WatchJournalPage(),
};

/// Standalone Android TV router.
GoRouter buildTvRouter({
  String initialLocation = RoutePath.kInitial,
  List<NavigatorObserver> observers = const [],
  GlobalKey<NavigatorState>? navigatorKey,
}) => GoRouter(
  navigatorKey: navigatorKey,
  initialLocation: initialLocation,
  observers: [liveRouteObserver, ...observers],
  routes: [
    GoRoute(
      path: RoutePath.kInitial,
      pageBuilder: (context, state) =>
          MaterialPage<Object?>(key: state.pageKey, name: RoutePath.kInitial, child: const TvHomePage()),
    ),
    for (final MapEntry(key: path, value: builder) in {...tvSharedPageRoutes, ...tvPageRoutes}.entries)
      GoRoute(
        path: path,
        pageBuilder: (context, state) {
          final rootTitleKey = tvSettingsRootTitles[path];
          return MaterialPage<Object?>(
            key: state.pageKey,
            name: path,
            arguments: state.extra,
            child: PureLiveRouteScrollScope(
              child: tvPageRoutes.containsKey(path)
                  ? builder(RouteArgs(path, arguments: state.extra))
                  : rootTitleKey != null
                  ? TvSettingsScaffold(
                      title: i18n(rootTitleKey),
                      pageKey: ValueKey('tv-settings-root-$path'),
                      contentHasHeader: true,
                      child: builder(RouteArgs(path, arguments: state.extra)),
                    )
                  : TvSettingsStyle(child: builder(RouteArgs(path, arguments: state.extra))),
            ),
          );
        },
      ),
  ],
);
