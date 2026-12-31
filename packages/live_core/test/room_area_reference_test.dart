import 'package:live_core/live_core.dart';
import 'package:test/test.dart';

class _Site extends LiveSite {
  new(this.id, {required this.room, this.catalog = const []});
  @override
  final String id;
  @override
  String get name => id;
  final LiveRoom room;
  final List<LiveCategory> catalog;
  int catalogCalls = 0;
  int detailCalls = 0;
  bool failFirstCatalog = false;
  @override
  Future<List<LiveCategory>> getCategories(int page, int pageSize) async {
    catalogCalls++;
    if (failFirstCatalog && catalogCalls == 1) throw StateError('temporary catalog failure');
    return catalog;
  }

  @override
  Future<LiveRoom> getRoomDetail({required String roomId}) async {
    detailCalls++;
    return room;
  }
}

void main() {
  const actual = LiveArea(platform: 'twitch', areaId: '509658', shortName: 'just-chatting', areaName: 'Just Chatting');
  test('a full reference survives JSON and retires on a new broadcast or incompatible name', () {
    const bilibiliArea = LiveArea(platform: 'bilibili', areaId: '101', shortName: 'lol', areaName: 'League of Legends');
    final old = LiveRoom(
      platform: 'bilibili',
      roomId: 'creator',
      broadcastId: 'old',
      liveStatus: LiveStatus.live,
      area: 'League of Legends',
      areaId: '101',
      areaReference: bilibiliArea,
    );
    final restored = LiveRoom.fromJson(old.toJson());
    expect(restored.areaReference!.areaId, '101');
    expect(restored.areaReference!.shortName, 'lol');
    final changed = old.mergeFrom(
      LiveRoom(platform: 'bilibili', roomId: 'creator', broadcastId: 'new', liveStatus: LiveStatus.live),
    );
    expect(changed.areaReference, isNull);
    expect(changed.areaId, isNull);
    final renamed = old.mergeFrom(LiveRoom(platform: 'bilibili', roomId: 'creator', area: 'Another game'));
    expect(renamed.areaReference, isNull);
    expect(renamed.areaId, isNull);
    expect(old.copyWith(clearAreaReference: true).areaReference, isNull);
    expect(old.copyWith(area: 'Another game').areaReference, isNull);
    final unrelated = LiveRoom(platform: 'bilibili', roomId: 'creator', broadcastId: 'new').fillFromDetail(old);
    expect(unrelated.areaReference, isNull);
    expect(unrelated.areaId, isNull);
  });
  test('a new target retires an old label and future JSON keys do not erase routing', () {
    final old = LiveRoom(
      platform: 'twitch',
      roomId: 'creator',
      area: 'Just Chatting',
      areaId: 'just-chatting',
      areaReference: actual,
    );
    final changed = old.mergeFrom(LiveRoom(platform: 'twitch', roomId: 'creator', areaId: 'another-game'));
    expect(changed.area, isNull);
    expect(changed.areaReference, isNull);
    expect(changed.areaId, 'another-game');
    final copied = old.copyWith(areaId: 'another-game');
    expect(copied.area, isNull);
    expect(copied.areaReference, isNull);
    final json = old.toJson();
    (json['areaReference']! as Map<String, Object?>)['futureField'] = {'version': 2};
    final restored = LiveRoom.fromJson(json);
    expect(restored.areaReference!.toJson(), actual.toJson());
    for (final value in ['https://example.com/id', 'bad\nkey', 'x' * 257]) {
      expect(LiveRoom.fromJson({'platform': 'twitch', 'roomId': 'creator', 'areaId': value}).areaId, isNull);
    }
  });
  test('browsing metadata preserves its type and slug without becoming a stored real area', () {
    final room = LiveRoom(platform: 'twitch', roomId: 'creator', areaReference: actual, areaId: 'just-chatting');
    const filter = LiveArea(
      platform: 'twitch',
      areaType: 'popular',
      areaId: '509658',
      shortName: 'just-chatting',
      areaName: 'Current filter',
    );
    final observed = room.copyWith(browseContext: filter);
    expect(observed.areaReference!.toJson(), room.areaReference!.toJson());
    expect(observed.areaId, 'just-chatting');
    expect(observed.browseContext!.areaType, 'popular');
    expect(observed.browseContext!.shortName, 'just-chatting');
    expect(observed.toJson().containsKey('browseContext'), isFalse);
    expect(observed.toJson().containsKey('areaReference'), isTrue);
  });
  test('retained numeric platforms resolve directly without network calls', () async {
    for (final id in [SiteIds.douyu, SiteIds.huya]) {
      final room = LiveRoom(platform: id, roomId: '123', areaId: '456', area: 'Game');
      final site = _Site(id, room: room);
      final target = await resolveRoomAreaReference(site: site, room: room);
      expect(target!.areaId, '456', reason: id);
      expect(site.catalogCalls, 0);
      expect(site.detailCalls, 0);
    }
  });
  test('bilibili requires parent areaType and looks up catalog when missing or empty', () async {
    const full = LiveArea(platform: SiteIds.bilibili, areaType: '2', areaId: '86', areaName: '英雄联盟', typeName: '网游');
    final withRef = LiveRoom(platform: SiteIds.bilibili, roomId: '123', areaId: '86', areaReference: full);
    final directSite = _Site(SiteIds.bilibili, room: withRef);
    final direct = await resolveRoomAreaReference(site: directSite, room: withRef);
    expect(direct!.areaId, '86');
    expect(direct.areaType, '2');
    expect(directSite.catalogCalls, 0);

    final withoutParent = LiveRoom(
      platform: SiteIds.bilibili,
      roomId: '123',
      areaId: '86',
      area: '英雄联盟',
      areaReference: const LiveArea(platform: SiteIds.bilibili, areaId: '86', areaName: '英雄联盟'),
    );
    final lookupSite = _Site(
      SiteIds.bilibili,
      room: withoutParent,
      catalog: [
        LiveCategory(id: '2', name: '网游', children: const [full]),
      ],
    );
    final resolved = await resolveRoomAreaReference(site: lookupSite, room: withoutParent);
    expect(resolved!.areaId, '86');
    expect(resolved.areaType, '2');
    expect(lookupSite.catalogCalls, 1);

    // Distinct parent_area_id values stay separate during Bilibili deduplication.
    const dupA = LiveArea(platform: SiteIds.bilibili, areaType: '2', areaId: '86', areaName: '同名分区');
    const dupB = LiveArea(platform: SiteIds.bilibili, areaType: '3', areaId: '86', areaName: '同名分区');
    final dupRoom = LiveRoom(platform: SiteIds.bilibili, roomId: '124', areaId: '86', area: '同名分区');
    final dupSite = _Site(
      SiteIds.bilibili,
      room: dupRoom,
      catalog: [
        LiveCategory(id: '2', name: 'A', children: const [dupA]),
        LiveCategory(id: '3', name: 'B', children: const [dupB]),
      ],
    );
    expect(await resolveRoomAreaReference(site: dupSite, room: dupRoom), isNull);

    // Non-negative numeric areaType ('0') is accepted; negative or non-numeric is rejected.
    const zeroType = LiveArea(platform: SiteIds.bilibili, areaType: '0', areaId: '86', areaName: 'Zero');
    final zeroRoom = LiveRoom(platform: SiteIds.bilibili, roomId: '125', areaId: '86', areaReference: zeroType);
    final zeroSite = _Site(SiteIds.bilibili, room: zeroRoom);
    expect((await resolveRoomAreaReference(site: zeroSite, room: zeroRoom))?.areaType, '0');
    for (final invalid in ['-1', 'abc']) {
      final badRef = LiveArea(platform: SiteIds.bilibili, areaType: invalid, areaId: '86', areaName: 'Bad');
      final badRoom = LiveRoom(platform: SiteIds.bilibili, roomId: '126', areaId: '86', areaReference: badRef);
      final badSite = _Site(SiteIds.bilibili, room: badRoom);
      expect(
        await resolveRoomAreaReference(site: badSite, room: badRoom),
        isNull,
        reason: invalid,
      );
    }
  });
  test('a failed catalog is retryable and resolves by matching area name', () async {
    const page = LiveArea(platform: SiteIds.douyin, areaId: '777,1', areaName: 'Known name');
    final room = LiveRoom(platform: SiteIds.douyin, roomId: 'creator', area: 'Known name');
    final site = _Site(
      SiteIds.douyin,
      room: room,
      catalog: [
        LiveCategory(id: 'group', name: 'Group', children: const [page]),
      ],
    )..failFirstCatalog = true;
    await expectLater(resolveRoomAreaReference(site: site, room: room), throwsStateError);
    final target = await resolveRoomAreaReference(site: site, room: room);
    expect(target!.areaId, '777,1');
    expect(site.catalogCalls, 2);
  });
  test('same-name different targets are unavailable instead of selecting the first', () async {
    final room = LiveRoom(platform: SiteIds.douyin, roomId: 'creator', area: 'Duplicate');
    final site = _Site(
      SiteIds.douyin,
      room: room,
      catalog: [
        LiveCategory(
          id: 'group',
          name: 'Group',
          children: const [
            LiveArea(platform: SiteIds.douyin, areaId: '1,1', areaName: 'Duplicate'),
            LiveArea(platform: SiteIds.douyin, areaId: '2,1', areaName: 'Duplicate'),
          ],
        ),
      ],
    );
    expect(await resolveRoomAreaReference(site: site, room: room), isNull);
  });
}
