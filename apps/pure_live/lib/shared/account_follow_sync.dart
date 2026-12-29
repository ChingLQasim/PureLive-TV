import 'dart:developer';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:live_core/live_core.dart';
import 'package:live_store/live_store.dart';
import 'package:pure_live/app/services.dart';
import 'package:pure_live/i18n/i18n.dart';
import 'package:pure_live/routes/app_navigator.dart';

/// Result of syncing one platform account's followed live rooms.
final class AccountFollowSyncOutcome {
  /// Creates an outcome.
  const new({required this.platform, this.added = 0, this.updated = 0, this.total = 0, this.error});

  /// Platform id.
  final String platform;

  /// Number of newly inserted local follows.
  final int added;

  /// Number of existing local follows updated by the merge.
  final int updated;

  /// Total valid rooms returned by the platform.
  final int total;

  /// Error when the sync failed; null on success.
  final Object? error;
}

/// Syncs signed-in platform account follow lists into [FollowStore] without
/// removing existing local follows.
final class AccountFollowSyncService {
  /// Creates the sync service.
  const new({required this.store, required this.sites});

  /// Local store owning follows and cookies.
  final LiveStore store;

  /// Registered platform adapters.
  final SiteRegistry sites;

  /// Supported platform ids in sync order.
  static const List<String> supportedPlatforms = [SiteIds.douyu, SiteIds.bilibili, SiteIds.huya, SiteIds.douyin];

  /// Whether [platform]'s adapter supports fetching account follows.
  bool supports(String platform) => sites.maybeOf(platform) is LiveSiteAccountFollows;

  /// Supported platforms that currently have a saved login cookie.
  List<String> signedInSupportedPlatforms() => [
    for (final id in supportedPlatforms)
      if (supports(id) && (store.secrets.cookieFor(id)?.trim().isNotEmpty ?? false)) id,
  ];

  /// Fetches [platform]'s account follows and merges them into [FollowStore].
  Future<AccountFollowSyncOutcome> syncPlatform(String platform) async {
    final site = sites.maybeOf(platform);
    if (site == null || site is! LiveSiteAccountFollows) {
      return AccountFollowSyncOutcome(
        platform: platform,
        error: UnsupportedError('$platform does not support account follow sync'),
      );
    }
    try {
      final rooms = await (site as LiveSiteAccountFollows).getAccountFollows();
      final merged = await store.follows.mergeAccountFollows(platform, rooms);
      return AccountFollowSyncOutcome(
        platform: platform,
        added: merged.added,
        updated: merged.updated,
        total: merged.total,
      );
    } on Object catch (error, stack) {
      log('Account follow sync failed for $platform', name: 'AccountFollowSync', error: error, stackTrace: stack);
      return AccountFollowSyncOutcome(platform: platform, error: error);
    }
  }

  /// Syncs every signed-in supported platform; one failure never blocks others.
  Future<List<AccountFollowSyncOutcome>> syncAllSignedIn() async {
    final platforms = signedInSupportedPlatforms();
    return [for (final platform in platforms) await syncPlatform(platform)];
  }
}

/// Shared account-follow sync service provider.
final Provider<AccountFollowSyncService> accountFollowSyncProvider = Provider<AccountFollowSyncService>(
  (ref) => AccountFollowSyncService(store: ref.watch(storeProvider), sites: ref.watch(sitesProvider)),
);

/// Runs manual sync across signed-in supported platforms and reports via toast.
Future<void> syncAccountFollowsWithToast(AccountFollowSyncService sync, {void Function(String message)? notify}) async {
  final toast = notify ?? AppNavigator.toast;
  final platforms = sync.signedInSupportedPlatforms();
  if (platforms.isEmpty) {
    toast(i18n('follow_sync_no_account'));
    return;
  }
  final outcomes = [for (final platform in platforms) await sync.syncPlatform(platform)];
  var added = 0;
  var total = 0;
  var succeeded = 0;
  for (final outcome in outcomes) {
    if (outcome.error != null) continue;
    succeeded++;
    added += outcome.added;
    total += outcome.total;
  }
  if (succeeded == 0) {
    toast(i18n('follow_sync_failed'));
    return;
  }
  if (added > 0) {
    toast(i18n('follow_sync_done', args: {'added': '$added', 'total': '$total'}));
  } else {
    toast(i18n('follow_sync_up_to_date', args: {'total': '$total'}));
  }
}
