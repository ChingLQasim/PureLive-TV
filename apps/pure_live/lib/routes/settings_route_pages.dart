import 'package:material_ui/material_ui.dart';
import 'package:pure_live/features/about/about_page.dart';
import 'package:pure_live/features/account/account_page.dart';
import 'package:pure_live/features/backup/backup_page.dart';
import 'package:pure_live/features/backup/log_page.dart';
import 'package:pure_live/features/hot_areas/hot_areas_page.dart';
import 'package:pure_live/features/live_play/local_interaction/local_interaction_settings_page.dart';
import 'package:pure_live/features/tags/tags_page.dart';
import 'package:pure_live/features/version/version_page.dart';
import 'package:pure_live/features/web_dav/web_dav_page.dart';
import 'package:pure_live/routes/route_args.dart';
import 'package:pure_live/routes/route_path.dart';

/// Builds retained standalone/embedded settings pages for Android TV.
Widget? buildSettingsRoutePage(RouteArgs route, {VoidCallback? onBack}) => switch (route.path) {
  RoutePath.kSettingsAccount ||
  RoutePath.kBiliBiliQRLogin ||
  RoutePath.kBiliBiliWebLogin ||
  RoutePath.kHuyaQRLogin ||
  RoutePath.kDouyinQRLogin ||
  RoutePath.kHuyaCookie ||
  RoutePath.kDouyuAccountCookie ||
  RoutePath.kDouyinCookie ||
  RoutePath.kDouyuCookie => AccountPage(route: route, onBack: onBack),
  RoutePath.kSettingsHotAreas => HotAreasPage(route: route),
  RoutePath.kSettingsTags => TagsPage(route: route),
  RoutePath.kLocalInteraction => LocalInteractionSettingsPage(route: route, onBack: onBack),
  RoutePath.kBackup => BackupPage(route: route, onBack: onBack),
  RoutePath.kLogs => LogPage(onBack: onBack),
  RoutePath.kWebDavPage => WebDavPage(route: route, onBack: onBack),
  RoutePath.kAbout => AboutPage(route: route, onBack: onBack),
  RoutePath.kVersionPage || RoutePath.kVersionHistory => VersionPage(route: route, onBack: onBack),
  _ => null,
};
