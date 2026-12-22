import 'package:flutter_test/flutter_test.dart';
import 'package:live_core/live_core.dart';
import 'package:live_store/live_store.dart';
import 'package:pure_live/features/account/account_services.dart';
import 'package:pure_live/shared/account_follow_sync.dart';

import '../support.dart';

final class _FakeAccountSite extends LiveSite implements LiveSiteAccountFollows {
  new(this.id, this.name, {this.rooms = const [], this.error});

  @override
  final String id;

  @override
  final String name;

  final List<LiveRoom> rooms;
  final Object? error;
  int calls = 0;

  @override
  Future<List<LiveRoom>> getAccountFollows() async {
    calls++;
    if (error != null) Error.throwWithStackTrace(error!, StackTrace.current);
    return rooms;
  }
}

void main() {
  setUpAll(loadStrings);

  test('syncAllSignedIn isolates failures and merges healthy platforms', () async {
    final store = await LiveStore.memory(cipher: FakeCipher());
    addTearDown(store.close);
    await store.secrets.setCookie(SiteIds.douyu, 'acf_auth=ok');
    await store.secrets.setCookie(SiteIds.bilibili, 'SESSDATA=ok');

    final douyu = _FakeAccountSite(
      SiteIds.douyu,
      '斗鱼',
      rooms: [LiveRoom(platform: SiteIds.douyu, roomId: '101', nick: '主播101', liveStatus: LiveStatus.live)],
    );
    final bilibili = _FakeAccountSite(SiteIds.bilibili, '哔哩哔哩', error: const NeedsLogin(SiteIds.bilibili, 'expired'));
    final sync = AccountFollowSyncService(
      store: store,
      sites: SiteRegistry({SiteIds.douyu: () => douyu, SiteIds.bilibili: () => bilibili}),
    );

    final outcomes = await sync.syncAllSignedIn();
    expect(outcomes, hasLength(2));
    expect(outcomes[0].added, 1);
    expect(outcomes[0].error, isNull);
    expect(outcomes[1].error, isA<NeedsLogin>());
    expect((await store.follows.all()).map((r) => r.identityKey), ['douyu:101']);
  });

  test('AccountActions triggers auto sync after saving Douyu or Bilibili cookies', () async {
    final store = await LiveStore.memory(cipher: FakeCipher());
    addTearDown(store.close);
    final douyu = _FakeAccountSite(
      SiteIds.douyu,
      '斗鱼',
      rooms: [LiveRoom(platform: SiteIds.douyu, roomId: '202', nick: '鱼主播', liveStatus: LiveStatus.live)],
    );
    final bilibili = _FakeAccountSite(
      SiteIds.bilibili,
      '哔哩哔哩',
      rooms: [LiveRoom(platform: SiteIds.bilibili, roomId: '303', nick: 'B主播', liveStatus: LiveStatus.offline)],
    );
    final sync = AccountFollowSyncService(
      store: store,
      sites: SiteRegistry({SiteIds.douyu: () => douyu, SiteIds.bilibili: () => bilibili}),
    );
    final notices = <String>[];
    final actions = AccountActions(store, followSync: sync, notify: notices.add);

    await actions.saveDouyu(cookie: 'acf_auth=new', ltp0: null, did: null);
    await actions.save(SiteIds.bilibili, 'SESSDATA=new');
    await pumpEventQueue();

    expect(douyu.calls, 1);
    expect(bilibili.calls, 1);
    expect((await store.follows.all()).map((r) => r.identityKey), containsAll(['douyu:202', 'bilibili:303']));
    expect(notices, hasLength(2));
  });
}
