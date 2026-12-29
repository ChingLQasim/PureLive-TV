import 'dart:async';
import 'dart:collection';
import 'dart:developer';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:live_core/live_core.dart';
import 'package:live_store/live_store.dart';
import 'package:pure_live/app/network.dart';
import 'package:pure_live/app/services.dart';
import 'package:pure_live/features/favorite/favorite_refresh_scope.dart';
import 'package:pure_live/features/favorite/favorite_rules.dart';
import 'package:pure_live/features/favorite/follow_refresher.dart';
import 'package:pure_live/features/favorite/live_alert_watch.dart';
import 'package:pure_live/features/favorite/live_alerts.dart';
import 'package:pure_live/shared/account_follow_sync.dart';
import 'package:pure_live/shared/navigation/home_menu.dart';

/// Follows state kept for the app session.
final Provider<FavoriteController> favoriteControllerProvider = Provider((ref) {
  final services = ref.watch(appServicesProvider);
  final controller = FavoriteController(
    store: services.store,
    refresher: FollowRefresher(sites: services.sites),
    followsReady: services.followsReady,
    networkChanges: ref.watch(networkChangesProvider),
    accountSync: ref.watch(accountFollowSyncProvider),
  );
  ref.onDispose(controller.dispose);
  return controller..start();
});

/// What the follows page shows and how it refreshes (3.x
/// `FavoriteController` and `favorite_startup_policy.dart`).
///
/// The follows, tags and their assignments come from the store and are
/// watched, so a follow added or a room updated anywhere shows here. A
/// refresh writes the fresh details back through `FollowStore.update`
/// (merge, not replace), all of a pass at once so cards do not reshuffle
/// as single requests finish (3.x).
///
/// Refreshes: every follow once at start, after the identity migration
/// (3.x verified on launch); the visible platform and tag on pull, on the
/// refresh button and when the follows tab is selected again; every follow
/// on the `autoRefreshFavorite` timer (silently) and when the app returns
/// from the background (`refreshFavoriteOnResume`, at most every 15 s).
///
/// "开播提醒" ([liveAlerts], O01.1; V01.1 L2, L5): every pass's rooms go to
/// it; the passes the user starts and watches (the start check, pull,
/// selecting follows again, the room switcher's button) only record what
/// is live. With "关注自动刷新" off and the alerts on, a timer checks only
/// the follows the alerts cover, every [liveAlertCheckInterval].
final class FavoriteController extends ChangeNotifier {
  /// Creates the controller; [postLiveAlert] posts "开播提醒" (null: none on
  /// this platform), whose own checks run every [liveAlertCheckInterval].
  new({
    required this.store,
    required this.refresher,
    Future<void>? followsReady,
    DateTime Function()? now,
    LiveAlertPoster? postLiveAlert,
    this.liveAlertCheckInterval = LiveAlerts.checkInterval,
    this.liveAlertBackground,
    this._networkChanges,
    this.accountSync,
    this.accountSyncInterval = const Duration(minutes: 3),
    this.manualAccountSyncCooldown = const Duration(seconds: 10),
    this.accountSyncTimeout = const Duration(seconds: 10),
  }) : _followsReady = followsReady ?? Future<void>.value(),
       _now = now ?? DateTime.now,
       liveAlerts = postLiveAlert == null ? null : LiveAlerts(settings: store.settings, post: postLiveAlert, now: now);

  /// Default freshness window for soft refreshes on tab entry or return.
  static const Duration defaultStaleAfter = Duration(seconds: 30);

  /// Storage and settings.
  final LiveStore store;

  /// Runs the requests.
  final FollowRefresher refresher;

  /// Optional platform account follow sync service invoked before refreshes.
  final AccountFollowSyncService? accountSync;

  /// Per-platform cooldown for soft/automatic account follow syncs.
  final Duration accountSyncInterval;

  /// Per-platform debounce window for manual account follow syncs.
  final Duration manualAccountSyncCooldown;

  /// Timeout per platform during automatic/linked account follow sync.
  final Duration accountSyncTimeout;

  /// "开播提醒"; null where nothing can be posted.
  final LiveAlerts? liveAlerts;

  /// How often "开播提醒" checks the follows it covers while "关注自动刷新"
  /// is off ([LiveAlerts.checkInterval]; shorter in tests).
  final Duration liveAlertCheckInterval;

  /// The background check's side (O01.2; Android): null where there is
  /// none.
  final LiveAlertBackground? liveAlertBackground;

  final Future<void> _followsReady;
  final DateTime Function() _now;
  final Stream<NetworkKind>? _networkChanges;
  final List<StreamSubscription<Object?>> _subscriptions = [];
  final Map<String, DateTime> _lastVerifiedAt = {};
  final Map<String, DateTime> _lastAccountSyncAt = {};
  final Map<String, Future<AccountFollowSyncOutcome>> _inFlightAccountSync = {};
  int _accountSyncDepth = 0;
  bool _passRefreshing = false;
  bool _wasOffline = false;
  Timer? _autoRefresh;
  bool _disposed = false;

  /// The follows, in the user's order; empty until [loaded].
  List<LiveRoom> rooms = const [];

  /// The tags, in the user's order.
  List<StoreTag> tags = const [];

  /// Local named query/tag classifications; disabled/missing selections stay empty.
  List<FollowRefreshView> views = const [];

  /// Selected custom classification, mutually exclusive with the legacy tag chip.
  String? viewId;
  Completer<void>? _categoryStop;

  /// Tag ids of each room, by identity key.
  Map<String, List<String>> assignments = const {};

  /// Local projection preferences; changing these never refreshes membership.
  RoomListPreferencesSnapshot listPreferences = const RoomListPreferencesSnapshot();
  Map<String, int> _followDates = const {};
  Map<String, Duration> _watchDurations = const {};
  StreamSubscription<Map<String, Duration>>? _sortJournal;
  int _sortEpoch = 0;

  /// The order shared with the TV follows shell.
  RoomListOrder get listOrder => listPreferences.orderFor(RoomListSurface.favorites);

  /// Whether the follows have been read once.
  bool loaded = false;

  /// The tab shown.
  FollowGroup group = FollowGroup.live;

  /// The platform shown ([allPlatforms] for all).
  String platform = allPlatforms;

  /// The tag shown ([allTags] for all).
  String tagId = allTags;

  /// The first check of every follow is running: cards show "verifying"
  /// (3.x `isVerifyingFavorites`).
  bool verifying = false;

  /// A refresh or linked account follow sync is running.
  bool get refreshing => _passRefreshing || _accountSyncDepth > 0;

  /// Progress of a visible refresh (0..1); null when none is shown.
  final ValueNotifier<double?> progress = ValueNotifier(null);

  /// Bumped to ask the page to show a tab (the empty state's "show offline").
  final ValueNotifier<FollowGroup?> requestedGroup = ValueNotifier(null);

  /// When the last refresh of every follow ended.
  DateTime? lastFullRefreshAt;

  /// Requests that failed in the last pass.
  int lastFailed = 0;

  Future<FollowRefreshOutcome>? _running;
  int _exactRequests = 0;
  final Set<Completer<void>> _disposeWaiters = {};
  Set<String> _runningKeys = const {};
  Map<String, Set<Object>> _runningTickets = const {};
  List<RoomLiveOpenRule> _liveOpenRules = const [];
  final Set<Future<void>> _verifiedWork = {};

  /// Waits for verified observation persistence, without waiting for navigation.
  Future<void> verifiedObservationsSettled() async {
    while (_verifiedWork.isNotEmpty) {
      await Future.wait(_verifiedWork.toList());
    }
  }

  String get _ruleSignature => [
    for (final r in _liveOpenRules)
      if (r.enabled) '${r.id}@${r.revision}',
  ].join('|');
  bool get _watchesLive => _liveOpenRules.any((r) => r.enabled);
  ({List<LiveRoom> rooms, Map<String, List<RoomLiveOpenTicket>> tickets, String revision}) _withLiveOpenTargets(
    List<LiveRoom> base, {
    bool appendMissing = true,
  }) {
    final targets = {for (final room in base) room.identityKey: room};
    final tickets = <String, List<RoomLiveOpenTicket>>{};
    if (_watchesLive) {
      final knownTags = tags.map((t) => t.id).toSet();
      for (final rule in _liveOpenRules.where((r) => r.enabled)) {
        final matched = rule.room != null
            ? [rule.room!]
            : [
                for (final room in (appendMissing ? rooms : base))
                  if (knownTags.contains(rule.tagId) && (assignments[room.identityKey]?.contains(rule.tagId) ?? false))
                    room,
              ];
        for (final room in matched) {
          if (!appendMissing && !targets.containsKey(room.identityKey)) continue;
          targets.putIfAbsent(room.identityKey, () => room);
          tickets.putIfAbsent(room.identityKey, () => []).add(RoomLiveOpenTicket(rule.id, rule.revision));
        }
      }
    }
    final targetRevision =
        tickets.entries
            .map((entry) => '${entry.key}:${entry.value.map((ticket) => '${ticket.id}@${ticket.revision}').join(',')}')
            .toList()
          ..sort();
    return (
      rooms: targets.values.toList(),
      tickets: tickets,
      revision: _watchesLive ? '$_ruleSignature;${targetRevision.join(';')}' : '',
    );
  }

  void _liveOpenTargetsChanged() {
    if (_disposed || !loaded || !_watchesLive) return;
    if (store.settings.get(Settings.refreshFavoriteOnStart)) {
      unawaited(refreshAll(visible: false, alert: false));
    } else {
      // Disabling the new full startup check must not disable explicit live rules.
      unawaited(_enqueue(const [], full: false, visible: false, bypassCooldown: false, alert: false));
    }
  }

  void _verified(LiveRoom room, DateTime at, Map<String, List<RoomLiveOpenTicket>> tickets) {
    final wanted = tickets[room.identityKey];
    if (_disposed || !_watchesLive || wanted == null || wanted.isEmpty) return;
    final work = store.roomLiveOpen.observeVerified(room, at, wanted).catchError(_logError);
    _verifiedWork.add(work);
    unawaited(
      work.then<void>((_) {
        _verifiedWork.remove(work);
      }),
    );
  }

  final Completer<List<LiveRoom>> _firstLoad = Completer();

  /// Starts watching the store and the home signals and checks every follow.
  void start() {
    _subscriptions
      ..add(
        store.roomLiveOpen.watch().listen((rules) {
          final before = _ruleSignature;
          _liveOpenRules = rules;
          if (before != _ruleSignature) _liveOpenTargetsChanged();
        }, onError: _logError),
      )
      ..add(
        store.follows.watchAll().listen((value) {
          rooms = value;
          final currentKeys = {for (final room in value) room.identityKey};
          _lastVerifiedAt.removeWhere((key, _) => !currentKeys.contains(key));
          _restartSortMetrics();
          loaded = true;
          if (!_firstLoad.isCompleted) _firstLoad.complete(value);
          _notify();
        }, onError: _followsFailed),
      )
      ..add(
        store.tags.watchAll().listen((value) {
          if (listEquals(tags, value)) return;
          final changed = !setEquals(tags.map((tag) => tag.id).toSet(), value.map((tag) => tag.id).toSet());
          tags = value;
          if (changed) _liveOpenTargetsChanged();
          if (tagId != allTags && tagId != untaggedTag && !value.any((tag) => tag.id == tagId)) tagId = allTags;
          _notify();
        }, onError: _logError),
      )
      ..add(
        store.tags.watchAssignments().listen((value) {
          final changed =
              assignments.length != value.length ||
              assignments.entries.any((entry) => !listEquals(entry.value, value[entry.key]));
          if (!changed) return;
          assignments = value;
          if (changed) _liveOpenTargetsChanged();
          _notify();
        }, onError: _logError),
      )
      ..add(store.followRefresh.watch().listen(_viewsChanged, onError: _logError))
      ..add(
        store.roomListPreferences.watch().listen((value) {
          final before = listOrder;
          listPreferences = value;
          if (before != listOrder) _restartSortMetrics();
          _notify();
        }, onError: _logError),
      )
      ..add(store.settings.changes.listen(_settingChanged));
    if (_networkChanges != null) {
      _subscriptions.add(_networkChanges.listen(_onNetworkChanged, onError: _logError));
    }
    HomeSignals.favoritesReselected.addListener(_reselected);
    HomeSignals.resumedAfterBackground.addListener(_resumed);
    _scheduleAutoRefresh();
    _firstCheck = _verifyAll();
    _track(_syncBackground());
  }

  /// The order of live and replay follows, from the settings.
  FollowOrder get order => FollowOrder(
    preferRealOnline: store.settings.get(Settings.preferRealOnlineCounts),
    realOnlinePlatforms: store.settings.get(Settings.realOnlinePlatforms).toSet(),
    tags: tags,
  );

  /// The platform tabs.
  List<String> get platforms => platformsForCategory(group, platform, tagId: tagId, viewId: viewId);

  /// Platform tabs for an explicit shell context; All and the current choice
  /// survive zero-count hiding, so a display toggle never switches sources.
  List<String> platformsForCategory(
    FollowGroup group,
    String current, {
    String tagId = allTags,
    String? viewId,
    List<String>? platformOrder,
  }) {
    final all = platformTabs(rooms, platformOrder ?? store.settings.get(Settings.hotAreasList));
    if (!listPreferences.hideEmptyFavoritePlatforms) return all;
    return [
      for (final id in all)
        if (id == allPlatforms ||
            id == current ||
            roomsForCategory(group, id, tagId: tagId, viewId: viewId, ordered: false).isNotEmpty)
          id,
    ];
  }

  /// The follows of [group] on [forPlatform] with the selected tag.
  List<LiveRoom> roomsFor(FollowGroup group, String forPlatform) =>
      roomsForCategory(group, forPlatform, tagId: tagId, viewId: viewId);

  /// One explicit category context, also used by the TV's independent tabs.
  List<LiveRoom> roomsForCategory(
    FollowGroup group,
    String forPlatform, {
    String tagId = allTags,
    String? viewId,
    bool ordered = true,
  }) {
    final base = roomsOf(
      rooms,
      group: group,
      platform: forPlatform,
      tagId: viewId == null ? tagId : allTags,
      assignments: assignments,
      order: order,
      sortLegacy: ordered && listOrder == RoomListOrder.legacy,
    );
    List<LiveRoom> project(List<LiveRoom> values) => !ordered
        ? values
        : sortRoomList(
            values,
            listOrder,
            followedAt: _followDates,
            watched: _watchDurations,
            tags: tags,
            assignments: assignments,
          );
    if (viewId == null) return project(base);
    final view = views.where((value) => value.id == viewId && value.enabled).firstOrNull;
    if (view == null) return const [];
    return project(
      resolveFollowRefreshContext(
            FollowRefreshContext(follows: base, tags: tags, assignments: assignments, views: views),
            FollowRefreshScope.view(view.id, view.revision),
          ) ??
          const [],
    );
  }

  void _restartSortMetrics() {
    final epoch = ++_sortEpoch;
    unawaited(_sortJournal?.cancel());
    _sortJournal = null;
    _followDates = const {};
    _watchDurations = const {};
    if (listOrder == RoomListOrder.followedAt) {
      unawaited(
        store.roomListPreferences
            .followedAt()
            .then((value) {
              if (_disposed || epoch != _sortEpoch) return;
              _followDates = value;
              _notify();
            })
            .catchError(_logError),
      );
    } else if (listOrder == RoomListOrder.watchedTime) {
      _sortJournal = store.watchJournal.watchClosedObservationDurations(List.of(rooms)).listen((value) {
        if (_disposed || epoch != _sortEpoch) return;
        _watchDurations = value;
        _notify();
      }, onError: _logError);
    }
  }

  /// An invalid selected definition stays empty instead of reverting to all.
  bool get selectedViewAvailable {
    if (viewId == null) return true;
    final view = views.where((value) => value.id == viewId && value.enabled).firstOrNull;
    return view != null &&
        followRefreshReferencesValid(
          FollowRefreshScope.view(view.id, view.revision),
          views,
          tags.map((tag) => tag.id).toSet(),
        );
  }

  /// Keeps a page snapshot tied to its actual category rather than a stale tab.
  String categoryStamp(String forPlatform) {
    final view = views.where((value) => value.id == viewId).firstOrNull;
    return '${group.name}|$forPlatform|$tagId|${viewId ?? ''}|${view?.revision ?? 0}|${view?.enabled ?? false}|${listOrder.name}';
  }

  void _viewsChanged(FollowRefreshSnapshot state) {
    final same =
        views.length == state.views.length &&
        List.generate(views.length, (i) => i).every((i) {
          final a = views[i];
          final b = state.views[i];
          return a.id == b.id &&
              a.revision == b.revision &&
              a.name == b.name &&
              a.enabled == b.enabled &&
              a.position == b.position &&
              a.query == b.query &&
              listEquals(a.tagIds, b.tagIds);
        });
    if (same) return;
    final previous = views.where((value) => value.id == viewId).firstOrNull;
    views = state.views;
    final current = views.where((value) => value.id == viewId).firstOrNull;
    if (viewId != null && (previous?.revision != current?.revision || previous?.enabled != current?.enabled)) {
      _categoryChanged();
    }
    _notify();
  }

  /// Selects a named category without turning a deleted one into the full list.
  void selectView(String? value) {
    if (viewId == value) return;
    viewId = value;
    tagId = allTags;
    _notify();
    _categoryChanged();
  }

  void _categoryChanged() {
    final previous = _categoryStop;
    if (previous != null && !previous.isCompleted) previous.complete();
    _categoryStop = null;
    if (_disposed || !loaded || !store.settings.get(Settings.refreshFavoriteOnCategoryChange)) return;
    final selected = roomsFor(group, platform);
    if (selected.isEmpty) return;
    final owner = _categoryStop = Completer<void>();
    unawaited(
      refreshExact(
        selected,
        bypassCooldown: false,
        cancelled: () => _disposed || _categoryStop != owner,
        whenCancelled: owner.future,
      ).whenComplete(() {
        if (identical(_categoryStop, owner)) _categoryStop = null;
        if (!owner.isCompleted) owner.complete();
      }),
    );
  }

  /// The tags offered for the shown tab and platform.
  List<StoreTag> get visibleTags => visibleTagSummary.tags;

  /// Counts and visible tag choices for the current status and platform.
  FollowTagSummary get visibleTagSummary =>
      tagSummaryOf(rooms, group: group, platform: platform, tags: tags, assignments: assignments);

  /// Shows [value]; the tag filter goes back to all (3.x).
  void selectGroup(FollowGroup value) {
    if (group == value) return;
    group = value;
    tagId = allTags;
    _notify();
    _categoryChanged();
  }

  /// Shows [value]; the tag filter goes back to all (3.x).
  void selectPlatform(String value) {
    if (platform == value) return;
    platform = value;
    tagId = allTags;
    _notify();
    _categoryChanged();
  }

  /// Filters by tag [value].
  void selectTag(String value) {
    if (tagId == value && viewId == null) return;
    tagId = value;
    viewId = null;
    _notify();
    _categoryChanged();
  }

  /// Asks the page to show [value].
  // A request to the page, not a property of the controller.
  // ignore: use_setters_to_change_properties
  void showGroup(FollowGroup value) => requestedGroup.value = value;

  /// When [identityKey] was last verified successfully, or null.
  DateTime? lastVerifiedAtFor(String identityKey) => _lastVerifiedAt[identityKey];

  /// Whether [identityKey] has not been verified within [staleAfter].
  bool isRoomStale(String identityKey, {Duration staleAfter = defaultStaleAfter}) {
    final at = _lastVerifiedAt[identityKey];
    return at == null || _now().difference(at) >= staleAfter;
  }

  Future<bool> _syncAccountFollows({
    required bool manual,
    String? platform,
    bool Function()? cancelled,
  }) async {
    final sync = accountSync;
    if (sync == null || _disposed || (cancelled?.call() ?? false)) return false;
    final signedIn = sync.signedInSupportedPlatforms();
    final filtered = platform == null || platform == allPlatforms
        ? signedIn
        : [
            for (final id in signedIn)
              if (id == platform) id,
          ];
    final window = manual ? manualAccountSyncCooldown : accountSyncInterval;
    final now = _now();
    final targets = [
      for (final id in filtered)
        if (window <= Duration.zero ||
            _lastAccountSyncAt[id] == null ||
            now.difference(_lastAccountSyncAt[id]!) >= window)
          id,
    ];
    if (targets.isEmpty) return false;
    _accountSyncDepth++;
    _notify();
    try {
      final outcomes = await Future.wait([
        for (final id in targets) _syncOneAccountPlatform(sync, id),
      ]);
      if (_disposed || (cancelled?.call() ?? false)) return false;
      return outcomes.any((outcome) => outcome != null && outcome.error == null && outcome.added > 0);
    } finally {
      _accountSyncDepth--;
      _notify();
    }
  }

  Future<AccountFollowSyncOutcome?> _syncOneAccountPlatform(AccountFollowSyncService sync, String platform) {
    final existing = _inFlightAccountSync[platform];
    if (existing != null) return existing.then<AccountFollowSyncOutcome?>((value) => value);
    late final Future<AccountFollowSyncOutcome> task;
    task = () async {
      try {
        return await sync.syncPlatform(platform).timeout(accountSyncTimeout);
      } on TimeoutException catch (error, stack) {
        log('Account follow sync timed out for $platform', name: 'FavoritePage', error: error, stackTrace: stack);
        return AccountFollowSyncOutcome(platform: platform, error: error);
      } on Object catch (error, stack) {
        log('Account follow sync failed for $platform', name: 'FavoritePage', error: error, stackTrace: stack);
        return AccountFollowSyncOutcome(platform: platform, error: error);
      } finally {
        if (!_disposed) _lastAccountSyncAt[platform] = _now();
        if (identical(_inFlightAccountSync[platform], task)) {
          final _ = _inFlightAccountSync.remove(platform);
        }
      }
    }();
    _inFlightAccountSync[platform] = task;
    return task.then<AccountFollowSyncOutcome?>((value) => value);
  }

  /// Refreshes follows that have not been verified within [staleAfter],
  /// covering all states (including offline) while respecting failure cooldown.
  Future<void> refreshIfStale({
    Duration staleAfter = defaultStaleAfter,
    String? platform,
    String? tagId,
    bool visible = true,
    bool ignoreReselectSetting = false,
  }) async {
    if (_disposed || !loaded) return;
    if (!ignoreReselectSetting && !store.settings.get(Settings.refreshFavoriteOnReselect)) return;
    final added = await _syncAccountFollows(platform: platform, manual: false);
    if (_disposed) return;
    final source = added ? await store.follows.all() : rooms;
    if (source.isEmpty) return;
    final known = {for (final tag in tags) tag.id};
    final candidates = [
      for (final room in source)
        if ((platform == null || onPlatform(room, platform)) &&
            (tagId == null || matchesRoomTag(room, tagId, assignments, knownTags: known)))
          room,
    ];
    final staleTargets = [
      for (final room in candidates)
        if (isRoomStale(room.identityKey, staleAfter: staleAfter)) room,
    ];
    if (staleTargets.isEmpty) return;
    final coversAll =
        (platform == null || platform == allPlatforms) &&
        (tagId == null || tagId == allTags) &&
        staleTargets.length == source.length;
    await _enqueue(staleTargets, full: coversAll, visible: visible, bypassCooldown: false, alert: false);
  }

  /// Refreshes the follows of the shown platform and tag, whatever their
  /// state (3.x pull to refresh, `_fullRefreshFilterRooms`).
  Future<void> refreshVisible({String? platform, String? tagId}) async {
    final shownPlatform = platform ?? this.platform;
    final shownTag = tagId ?? this.tagId;
    final added = await _syncAccountFollows(platform: shownPlatform, manual: true);
    if (_disposed) return;
    final source = added ? await store.follows.all() : rooms;
    final known = {for (final tag in tags) tag.id};
    final targets = [
      for (final room in source)
        if (onPlatform(room, shownPlatform) && matchesRoomTag(room, shownTag, assignments, knownTags: known)) room,
    ];
    await _enqueue(targets, full: false, visible: true, bypassCooldown: true, alert: false);
  }

  /// Exact identities only: no expired selection, history-only room, or appended automation target.
  Future<FollowRefreshOutcome> refreshExact(
    Iterable<LiveRoom> selected, {
    bool bypassCooldown = true,
    bool Function()? cancelled,
    Future<void>? whenCancelled,
    bool Function(String identity)? admit,
    Future<bool> Function()? canStart,
  }) async {
    final keys = selected.map((room) => room.identityKey).toSet();
    if (keys.isEmpty || _disposed) return const FollowRefreshOutcome();
    if (_exactRequests >= 8) return const FollowRefreshOutcome(busy: true);
    _exactRequests++;
    _notify();
    try {
      final result = await _enqueue(
        const [],
        full: false,
        visible: true,
        bypassCooldown: bypassCooldown,
        alert: false,
        appendLiveTargets: false,
        cancelled: cancelled,
        whenCancelled: whenCancelled,
        admit: admit,
        canStart: canStart,
        resolveTargets: () => actualFollowRefreshTargetsFromStore(store, keys),
      );
      return result.forKeys(keys);
    } on Object {
      return const FollowRefreshOutcome(persisted: false);
    } finally {
      _exactRequests--;
      _notify();
    }
  }

  /// Legacy full refresh retains its automation targets; cancellation belongs to this caller only.
  Future<void> refreshAll({
    bool visible = true,
    bool bypassCooldown = true,
    bool alert = true,
    bool Function()? cancelled,
    Future<void>? whenCancelled,
  }) async {
    final added = await _syncAccountFollows(manual: visible && bypassCooldown, cancelled: cancelled);
    if (_disposed || (cancelled?.call() ?? false)) return;
    final source = added ? await store.follows.all() : rooms;
    await _enqueue(
      source,
      full: true,
      visible: visible,
      bypassCooldown: bypassCooldown,
      alert: alert,
      cancelled: cancelled,
      whenCancelled: whenCancelled,
    );
  }

  /// The follows "开播提醒" covers ([liveAlertRooms]).
  List<LiveRoom> get liveAlertTargets => liveAlertRooms(
    rooms,
    chosen: store.settings.get(Settings.liveAlertTagIds),
    tags: tags,
    assignments: assignments,
    rooms: store.settings.get(Settings.liveAlertRoomKeys),
  );

  Set<String> _covered() => {for (final room in liveAlertTargets) room.identityKey};

  /// The first check of every follow (started by [start]; the splash page
  /// waits for it a little, 3.x).
  Future<void> get firstCheck => _firstCheck;
  Future<void> _firstCheck = Future.value();

  Future<void> _verifyAll() async {
    verifying = true;
    _notify();
    try {
      final first = await _firstLoad.future;
      await _followsReady;
      if (_disposed) return;
      if (!store.settings.get(Settings.refreshFavoriteOnStart)) {
        if (_watchesLive) await _enqueue(const [], full: false, visible: false, bypassCooldown: false, alert: false);
        return;
      }
      final added = await _syncAccountFollows(manual: false);
      if (_disposed) return;
      // Read again when the identity migration moved follows or account sync
      // inserted new rooms; otherwise the watched list is current.
      final all = added || first.any(LegacyRules.needsIdentityMigration) ? await store.follows.all() : rooms;
      if (_disposed) return;
      await _enqueue(all, full: true, visible: true, bypassCooldown: true, alert: false);
    } on Object catch (error, stack) {
      _logError(error, stack);
    } finally {
      verifying = false;
      _notify();
    }
  }

  /// Runs one pass after the one running; a pass of every follow already
  /// running covers the new request (3.x coalesced with the startup pass).
  Future<FollowRefreshOutcome> _enqueue(
    List<LiveRoom> targets, {
    required bool full,
    required bool visible,
    required bool bypassCooldown,
    required bool alert,
    bool appendLiveTargets = true,
    bool Function()? cancelled,
    Future<void>? whenCancelled,
    bool Function(String identity)? admit,
    Future<bool> Function()? canStart,
    Future<List<LiveRoom>> Function()? resolveTargets,
  }) async {
    const cancelledResult = FollowRefreshOutcome(cancelled: true, persisted: false);
    var signalled = false;
    final stop = whenCancelled?.then<FollowRefreshOutcome>(
      (_) {
        signalled = true;
        return cancelledResult;
      },
      onError: (Object _, StackTrace _) {
        signalled = true;
        return cancelledResult;
      },
    );
    bool stopped() => _disposed || signalled || (cancelled?.call() ?? false);
    Future<FollowRefreshOutcome> wait(Future<FollowRefreshOutcome> running) async {
      final closing = Completer<void>();
      _disposeWaiters.add(closing);
      try {
        return await Future.any([running, closing.future.then((_) => cancelledResult), ?stop]);
      } finally {
        _disposeWaiters.remove(closing);
        if (!closing.isCompleted) closing.complete();
      }
    }

    Future<({List<LiveRoom> rooms, Map<String, List<RoomLiveOpenTicket>> tickets, String revision})> prepare({
      bool refreshFull = false,
    }) async => _withLiveOpenTargets(
      resolveTargets == null ? (refreshFull && full ? rooms : targets) : await resolveTargets(),
      appendMissing: appendLiveTargets,
    );
    var prepared = await prepare();
    if (stopped()) return cancelledResult;
    if (prepared.rooms.isEmpty) return const FollowRefreshOutcome();
    while (true) {
      for (var running = _running; running != null; running = _running) {
        final coveredKeys = _runningKeys;
        final coveredTickets = _runningTickets;
        final previous = await wait(running);
        if (stopped()) return cancelledResult;
        prepared = await prepare(refreshFull: true);
        if (prepared.rooms.isEmpty) return const FollowRefreshOutcome();
        if (canStart != null && !await canStart()) return cancelledResult;
        if (stopped()) return cancelledResult;
        final covered = prepared.rooms.every(
          (room) =>
              coveredKeys.contains(room.identityKey) &&
              previous.attemptedKeys.contains(room.identityKey) &&
              (prepared.tickets[room.identityKey] ?? const <RoomLiveOpenTicket>[]).every(
                (ticket) => coveredTickets[room.identityKey]?.contains((ticket.id, ticket.revision)) ?? false,
              ),
        );
        if (covered && !previous.cancelled) return previous;
      }
      if (stopped()) return cancelledResult;
      if (canStart != null && !await canStart()) return cancelledResult;
      if (stopped()) return cancelledResult;
      // The asynchronous guard may have yielded admission to another request.
      if (_running != null) continue;
      final pass = _pass(
        prepared.rooms,
        full: full,
        visible: visible,
        bypassCooldown: bypassCooldown,
        alert: alert,
        tickets: prepared.tickets,
        cancelled: stopped,
        admit: admit,
      );
      _running = pass;
      _runningKeys = prepared.rooms.map((room) => room.identityKey).toSet();
      _runningTickets = {
        for (final entry in prepared.tickets.entries)
          entry.key: <Object>{for (final ticket in entry.value) (ticket.id, ticket.revision)},
      };
      try {
        return await pass;
      } finally {
        if (identical(_running, pass)) {
          _running = null;
          _runningKeys = const {};
          _runningTickets = const {};
        }
      }
    }
  }

  Future<FollowRefreshOutcome> _pass(
    List<LiveRoom> targets, {
    required bool full,
    required bool visible,
    required bool bypassCooldown,
    required bool alert,
    required Map<String, List<RoomLiveOpenTicket>> tickets,
    required bool Function() cancelled,
    bool Function(String identity)? admit,
  }) async {
    _passRefreshing = true;
    if (visible) progress.value = 0;
    _notify();
    FollowRefreshResult? result;
    try {
      result = await refresher.refresh(
        targets,
        concurrency: store.settings.get(Settings.maxConcurrentRefresh),
        bypassCooldown: bypassCooldown,
        cancelled: cancelled,
        admit: admit,
        onVerified: (room, at) {
          _lastVerifiedAt[room.identityKey] = at;
          _verified(room, at, tickets);
        },
        onProgress: visible ? (done, total) => progress.value = total == 0 ? 1 : done / total : null,
      );
      if (cancelled()) {
        return FollowRefreshOutcome(
          cancelled: true,
          persisted: false,
          attemptedKeys: result.rooms.map((room) => room.identityKey).toSet(),
          failedKeys: result.failedKeys,
        );
      }
      if (_backgroundOn) liveAlerts?.tracker.adopt((await liveAlertBackground?.file.read())?.states ?? const {});
      if (cancelled()) return const FollowRefreshOutcome(cancelled: true, persisted: false);
      liveAlerts?.observe(result.rooms, covered: _covered(), quiet: !alert);
      if (_backgroundOn) _track(_writeWatch());
      lastFailed = result.failed;
      if (result.rooms.isNotEmpty) await store.follows.update(result.rooms);
      final targetKeys = {for (final room in targets) room.identityKey};
      if (full ||
          (result.rooms.isNotEmpty &&
              rooms.isNotEmpty &&
              rooms.every((room) => targetKeys.contains(room.identityKey)))) {
        lastFullRefreshAt = _now();
      }
      return FollowRefreshOutcome(
        attemptedKeys: result.rooms.map((room) => room.identityKey).toSet(),
        failedKeys: result.failedKeys,
      );
    } on Object catch (error, stack) {
      _logError(error, stack);
      return FollowRefreshOutcome(
        persisted: false,
        attemptedKeys: result?.rooms.map((room) => room.identityKey).toSet() ?? const {},
        failedKeys: result?.failedKeys ?? const {},
      );
    } finally {
      _passRefreshing = false;
      if (!_disposed) progress.value = null;
      _notify();
    }
  }

  void _onNetworkChanged(NetworkKind kind) {
    if (kind == NetworkKind.none) {
      _wasOffline = true;
      return;
    }
    if (!_wasOffline && lastFailed == 0) return;
    final hadFailure = lastFailed > 0 || rooms.any((room) => room.isLiveStatusPending);
    _wasOffline = false;
    if (_disposed || !loaded || rooms.isEmpty || refreshing) return;
    if (hadFailure) {
      final targets = [
        for (final room in rooms)
          if (room.isLiveStatusPending || isRoomStale(room.identityKey)) room,
      ];
      if (targets.isEmpty) return;
      unawaited(
        _enqueue(targets, full: targets.length == rooms.length, visible: true, bypassCooldown: true, alert: false),
      );
      return;
    }
    unawaited(refreshIfStale());
  }

  void _reselected() {
    if (refreshing || !store.settings.get(Settings.refreshFavoriteOnReselect)) return;
    unawaited(refreshVisible());
  }

  void _resumed() {
    if (!store.settings.get(Settings.refreshFavoriteOnResume)) return;
    final last = lastFullRefreshAt;
    if (last != null && _now().difference(last) < HomeSignals.resumeRefreshAfter) return;
    unawaited(refreshAll());
  }

  void _settingChanged(Setting<Object> setting) {
    if (setting == Settings.autoRefreshFavorite ||
        setting == Settings.autoRefreshInterval ||
        setting == Settings.liveAlertEnabled) {
      if (setting == Settings.liveAlertEnabled && !(liveAlerts?.enabled ?? false)) liveAlerts?.tracker.forget();
      _scheduleAutoRefresh();
      if (setting == Settings.autoRefreshFavorite) _liveOpenTargetsChanged();
      _track(_syncBackground());
    } else if (setting == Settings.liveAlertBackground ||
        setting == Settings.liveAlertTagIds ||
        setting == Settings.liveAlertRoomKeys) {
      _track(_syncBackground());
    } else if (setting == Settings.preferRealOnlineCounts ||
        setting == Settings.realOnlinePlatforms ||
        setting == Settings.hotAreasList) {
      _notify();
    }
  }

  /// "关注自动刷新" checks every follow at its interval; without it, the
  /// alerts check only the follows they cover, every
  /// [liveAlertCheckInterval]; with neither nothing runs (V01.1 L2).
  void _scheduleAutoRefresh() {
    _autoRefresh?.cancel();
    _autoRefresh = null;
    if (store.settings.get(Settings.autoRefreshFavorite)) {
      final minutes = store.settings.get(Settings.autoRefreshInterval);
      _autoRefresh = Timer.periodic(
        Duration(minutes: minutes),
        (_) => unawaited(refreshAll(visible: false, bypassCooldown: false)),
      );
    } else if (liveAlerts?.enabled ?? false) {
      _autoRefresh = Timer.periodic(
        liveAlertCheckInterval,
        (_) => unawaited(_enqueue(liveAlertTargets, full: false, visible: false, bypassCooldown: false, alert: true)),
      );
    }
  }

  /// Whether the background check runs (O01.2): "开播提醒" and "后台也检查"
  /// on, where there is one.
  bool get _backgroundOn =>
      liveAlertBackground != null && (liveAlerts?.enabled ?? false) && store.settings.get(Settings.liveAlertBackground);

  final Set<Future<void>> _backgroundWork = {};

  void _track(Future<void> work) {
    _backgroundWork.add(work);
    unawaited(work.whenComplete(() => _backgroundWork.remove(work)));
  }

  /// Completes once every write of the background check's file started so
  /// far is done (tests: a write still under way would land after the test
  /// moved its clock on).
  @visibleForTesting
  Future<void> backgroundSettled() async {
    while (_backgroundWork.isNotEmpty) {
      await Future.wait(_backgroundWork.toList());
    }
  }

  /// Turns the background check on or off to match the settings; on, the
  /// shared file gets the covered follows now; off, it goes.
  Future<void> _syncBackground() async {
    final background = liveAlertBackground;
    if (background == null || _disposed) return;
    final on = _backgroundOn;
    try {
      await background.schedule(on: on);
      if (on) {
        await _firstLoad.future;
        await _writeWatch();
      } else {
        await background.file.clear();
      }
    } on Object catch (error, stack) {
      _logError(error, stack);
    }
  }

  /// Writes the covered follows, what is known of them and when the app
  /// checks next (its timer, give or take [LiveAlertBackground.grace]).
  Future<void> _writeWatch() async {
    final background = liveAlertBackground;
    final alerts = liveAlerts;
    if (background == null || alerts == null || _disposed || !_backgroundOn) return;
    // What the background check wrote meanwhile is newer: kept, not
    // overwritten by an older state of this app.
    try {
      alerts.tracker.adopt((await background.file.read())?.states ?? const {});
    } on Object catch (error, stack) {
      _logError(error, stack);
    }
    if (_disposed || !_backgroundOn) return;
    final targets = liveAlertTargets;
    final keys = {for (final room in targets) room.identityKey};
    final interval = store.settings.get(Settings.autoRefreshFavorite)
        ? Duration(minutes: store.settings.get(Settings.autoRefreshInterval))
        : liveAlertCheckInterval;
    try {
      await background.file.write(
        LiveAlertWatch(
          rooms: targets,
          names: {for (final room in targets) room.identityKey: background.nameOf(room)},
          states: {
            for (final MapEntry(:key, :value) in alerts.tracker.states.entries)
              if (keys.contains(key)) key: value,
          },
          texts: background.texts(),
          nextCheck: _now().add(interval + LiveAlertBackground.grace),
        ),
      );
    } on Object catch (error, stack) {
      _logError(error, stack);
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// The follows could not be read: show the empty page instead of the
  /// skeleton and let the start check end.
  void _followsFailed(Object error, StackTrace stack) {
    _logError(error, stack);
    loaded = true;
    if (!_firstLoad.isCompleted) _firstLoad.complete(rooms);
    _notify();
  }

  void _logError(Object error, [StackTrace? stack]) =>
      log('Follows failed', name: 'FavoritePage', error: error, stackTrace: stack);

  @override
  void dispose() {
    _disposed = true;
    _sortEpoch++;
    unawaited(_sortJournal?.cancel());
    final categoryStop = _categoryStop;
    if (categoryStop != null && !categoryStop.isCompleted) categoryStop.complete();
    for (final waiter in _disposeWaiters.toList()) {
      if (!waiter.isCompleted) waiter.complete();
    }
    _disposeWaiters.clear();
    _autoRefresh?.cancel();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    HomeSignals.favoritesReselected.removeListener(_reselected);
    HomeSignals.resumedAfterBackground.removeListener(_resumed);
    progress.dispose();
    requestedGroup.dispose();
    super.dispose();
  }
}
