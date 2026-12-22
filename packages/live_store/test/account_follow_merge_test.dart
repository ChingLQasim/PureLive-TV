import 'package:live_core/live_core.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  test('mergeAccountFollows merges non-destructively and cleans provenance on removal', () async {
    final store = await memoryStore(now: () => DateTime.utc(2026, 12, 21));
    addTearDown(store.close);

    final manualLocal = LiveRoom(platform: SiteIds.huya, roomId: '100', nick: '本地虎牙', liveStatus: LiveStatus.offline);
    final existingDouyu = LiveRoom(
      platform: SiteIds.douyu,
      roomId: '200',
      nick: '旧昵称',
      title: '旧标题',
      liveStatus: LiveStatus.offline,
    );
    await store.follows.add(manualLocal);
    await store.follows.add(existingDouyu);
    final tag = (await store.tags.add('常看'))!;
    await store.tags.setTagsOf(existingDouyu, [tag.id]);

    final merge = await store.follows.mergeAccountFollows(SiteIds.douyu, [
      LiveRoom(platform: SiteIds.douyu, roomId: '200', nick: '新昵称', title: '开播中', liveStatus: LiveStatus.live),
      LiveRoom(platform: SiteIds.douyu, roomId: '300', nick: '新增斗鱼', liveStatus: LiveStatus.offline),
      LiveRoom(platform: SiteIds.bilibili, roomId: '400', nick: '跨平台忽略', liveStatus: LiveStatus.live),
    ]);

    expect(merge.added, 1);
    expect(merge.updated, 1);
    expect(merge.total, 2);

    final all = await store.follows.all();
    expect(all.map((r) => r.identityKey), [manualLocal.identityKey, existingDouyu.identityKey, 'douyu:300']);
    expect(all[1].nick, '新昵称');
    expect(all[1].liveStatus, LiveStatus.live);
    expect(await store.tags.assignments(), containsPair(existingDouyu.identityKey, [tag.id]));
    expect(await store.follows.accountSyncedIdentities(platform: SiteIds.douyu), {'douyu:200', 'douyu:300'});
    expect(await store.follows.accountSyncedIdentities(platform: SiteIds.bilibili), isEmpty);

    await store.follows.remove(all[2]);
    expect(await store.follows.accountSyncedIdentities(platform: SiteIds.douyu), {'douyu:200'});

    await store.follows.replaceAll([manualLocal]);
    expect(await store.follows.accountSyncedIdentities(), isEmpty);
  });
}
