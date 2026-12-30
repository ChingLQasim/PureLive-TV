import 'dart:convert';

import 'package:live_core/live_core.dart';
import 'package:live_net/live_net.dart';
import 'package:test/test.dart';

final class _FakeCookieVault implements CookieVault {
  new(this._cookies);

  final Map<String, String> _cookies;

  @override
  String? cookieFor(String site) => _cookies[site];

  @override
  Stream<String> get changes => const Stream.empty();
}

final class _StubHttp implements LiveHttp {
  new(this._handler);

  final LiveResponse Function(LiveRequest request) _handler;
  final List<LiveRequest> requests = [];

  @override
  Future<LiveResponse> send(LiveRequest request) async {
    requests.add(request);
    return _handler(request);
  }

  @override
  Future<LiveStreamedResponse> open(LiveRequest request) async => throw UnimplementedError();

  @override
  void close() {}
}

LiveResponse _json(LiveRequest request, Object body, {int status = 200}) => LiveResponse(
  url: request.url,
  status: status,
  headers: const {
    'content-type': ['application/json'],
  },
  bytes: utf8.encode(jsonEncode(body)),
);

void main() {
  group('BilibiliApi.accountFollows & BilibiliSite.getAccountFollows', () {
    test('parses live, carousel, and offline entries and skips roomid 0', () {
      final body = jsonEncode({
        'code': 0,
        'message': '0',
        'data': {
          'count': 4,
          'list': [
            {
              'roomid': 1001,
              'uid': 2001,
              'uname': '主播A',
              'title': 'Live &amp; Fun',
              'face': '//i0.hdslb.com/bfs/face/a.jpg',
              'room_cover': '//i0.hdslb.com/bfs/live/a.jpg',
              'area_name': '网游',
              'area_id': 10,
              'live_status': 1,
            },
            {'roomid': 0, 'uid': 2002, 'uname': '无房间', 'live_status': 0},
            {'roomid': 1003, 'uid': 2003, 'uname': '主播C', 'title': 'Carousel', 'live_status': 2},
            {'roomid': 1004, 'uid': 2004, 'uname': '主播D', 'title': 'Offline', 'live_status': 0},
          ],
        },
      });
      final parsed = BilibiliApi.accountFollows(body);
      expect(parsed.totalCount, 4);
      expect(parsed.rawCount, 4);
      expect(parsed.rooms, hasLength(3));
      expect(parsed.rooms[0].roomId, '1001');
      expect(parsed.rooms[0].userId, '2001');
      expect(parsed.rooms[0].title, 'Live & Fun');
      expect(parsed.rooms[0].liveStatus, LiveStatus.live);
      expect(parsed.rooms[0].avatar, 'https://i0.hdslb.com/bfs/face/a.jpg');
      expect(parsed.rooms[0].cover, 'https://i0.hdslb.com/bfs/live/a.jpg@400w.jpg');
      expect(parsed.rooms[1].liveStatus, LiveStatus.carousel);
      expect(parsed.rooms[2].liveStatus, LiveStatus.offline);
    });

    test('throws NeedsLogin when cookie is missing or server returns -101', () async {
      final noCookieSite = BilibiliSite(_StubHttp((r) => _json(r, const {})));
      await expectLater(noCookieSite.getAccountFollows(), throwsA(isA<NeedsLogin>()));

      final expiredSite = BilibiliSite(
        _StubHttp((request) {
          if (request.url.path == '/x/frontend/finger/spi') {
            return _json(request, {
              'code': 0,
              'data': {'b_3': 'b3', 'b_4': 'b4'},
            });
          }
          return _json(request, {'code': -101, 'message': '账号未登录'});
        }),
        cookies: _FakeCookieVault(const {SiteIds.bilibili: 'SESSDATA=expired; buvid3=b3'}),
      );
      await expectLater(expiredSite.getAccountFollows(), throwsA(isA<NeedsLogin>()));
    });

    test('paginates across pages and deduplicates rooms', () async {
      final http = _StubHttp((request) {
        final page = int.parse(request.url.queryParameters['page'] ?? '1');
        if (page == 1) {
          return _json(request, {
            'code': 0,
            'data': {
              'count': 31,
              'list': [
                for (var i = 1; i <= 29; i++) {'roomid': i, 'uid': i + 1000, 'uname': 'U$i', 'live_status': 0},
              ],
            },
          });
        }
        return _json(request, {
          'code': 0,
          'data': {
            'count': 31,
            'list': [
              {'roomid': 29, 'uid': 1029, 'uname': 'U29', 'live_status': 0},
              {'roomid': 30, 'uid': 1030, 'uname': 'U30', 'live_status': 1},
            ],
          },
        });
      });
      final site = BilibiliSite(http, cookies: _FakeCookieVault(const {SiteIds.bilibili: 'SESSDATA=ok; buvid3=b3'}));
      final rooms = await site.getAccountFollows();
      expect(rooms, hasLength(30));
      expect(rooms.last.roomId, '30');
      expect(rooms.last.liveStatus, LiveStatus.live);
      expect(http.requests, hasLength(2));
    });
  });

  group('DouyuApi.accountFollows & DouyuSite.getAccountFollows', () {
    test('parses live, replay, and offline rows and maps auth errors to NeedsLogin', () {
      final body = jsonEncode({
        'error': 0,
        'data': {
          'total': 3,
          'pageCount': 1,
          'list': [
            {
              'room_id': 12345,
              'room_name': 'Douyu &amp; Live',
              'nickname': '鱼主播A',
              'avatar_small': 'https://apic.douyucdn.cn/upload/avatar/a_small.jpg',
              'room_src': 'https://rpic.douyucdn.cn/live-cover/a/dy1',
              'game_name': '英雄联盟',
              'show_status': 1,
              'videoLoop': 0,
              'online': 5678,
              'show_time': 1700000000,
            },
            {'room_id': 22222, 'room_name': '轮播房间', 'nickname': '鱼主播B', 'show_status': 1, 'videoLoop': 1},
            {'room_id': 33333, 'room_name': '未开播', 'nickname': '鱼主播C', 'show_status': 2, 'videoLoop': 0},
          ],
        },
      });
      final parsed = DouyuApi.accountFollows(body);
      expect(parsed.total, 3);
      expect(parsed.pageCount, 1);
      expect(parsed.rooms, hasLength(3));
      expect(parsed.rooms[0].title, 'Douyu & Live');
      expect(parsed.rooms[0].liveStatus, LiveStatus.live);
      expect(parsed.rooms[0].watching, '5678');
      expect(parsed.rooms[0].startedAt, isNotNull);
      expect(parsed.rooms[1].liveStatus, LiveStatus.replay);
      expect(parsed.rooms[2].liveStatus, LiveStatus.offline);

      final expired = jsonEncode({'code': -1, 'error': -1, 'msg': '用户未登陆或token已过期'});
      expect(() => DouyuApi.accountFollows(expired), throwsA(isA<NeedsLogin>()));
    });

    test('throws NeedsLogin without cookie and stops when a page repeats existing rooms', () async {
      final noCookieSite = DouyuSite(_StubHttp((r) => _json(r, const {})));
      await expectLater(noCookieSite.getAccountFollows(), throwsA(isA<NeedsLogin>()));

      final http = _StubHttp(
        (request) => _json(request, {
          'error': 0,
          'data': {
            'total': 100,
            'pageCount': 5,
            'list': [
              {'room_id': 999, 'room_name': 'Repeated', 'nickname': 'A', 'show_status': 1},
            ],
          },
        }),
      );
      final site = DouyuSite(http, cookies: _FakeCookieVault(const {SiteIds.douyu: 'acf_auth=ok; dy_did=d1'}));
      final rooms = await site.getAccountFollows();
      expect(rooms, hasLength(1));
      expect(http.requests, hasLength(2));
    });

    test('strips LTP0, adds device ids, and rejects tokenless cookies', () async {
      for (final bad in ['dy_did=d1', 'LTP0=secret; dy_did=d1', 'dy_auth=']) {
        final http = _StubHttp(
          (request) => _json(request, const {
            'error': 0,
            'data': {'list': <Object?>[]},
          }),
        );
        final site = DouyuSite(http, cookies: _FakeCookieVault({SiteIds.douyu: bad}));
        await expectLater(site.getAccountFollows(), throwsA(isA<NeedsLogin>()), reason: bad);
        expect(http.requests, isEmpty, reason: bad);
      }

      final http = _StubHttp(
        (request) => _json(request, const {
          'error': 0,
          'data': {'total': 0, 'pageCount': 1, 'list': <Object?>[]},
        }),
      );
      final ltp0Site = DouyuSite(
        http,
        cookies: _FakeCookieVault(const {SiteIds.douyu: 'LTP0=secret; acf_auth=ok; dy_did=d1'}),
      );
      await ltp0Site.getAccountFollows();
      expect(http.requests.single.headers['cookie'], 'dy_did=d1; acf_did=d1; acf_auth=ok');

      final noDidHttp = _StubHttp(
        (request) => _json(request, const {
          'error': 0,
          'data': {'total': 0, 'pageCount': 1, 'list': <Object?>[]},
        }),
      );
      final noDidSite = DouyuSite(noDidHttp, cookies: _FakeCookieVault(const {SiteIds.douyu: 'acf_auth=ok'}));
      await noDidSite.getAccountFollows();
      final sent = noDidHttp.requests.single.headers['cookie']!;
      expect(sent, contains('dy_did='));
      expect(sent, contains('acf_did='));
      expect(sent, endsWith('acf_auth=ok'));
    });
  });

  group('HuyaApi.accountFollowsResponse & HuyaSite.getAccountFollows', () {
    List<int> huyaFollowResponse({
      required int code,
      String message = '',
      int total = 0,
      int pageSize = 20,
      int pageIndex = 0,
      List<void Function(TarsWriter writer)> items = const [],
    }) {
      final rsp = WupPacket.structParam(
        (w) => w
          ..writeString(0, message)
          ..writeList<void Function(TarsWriter)>(1, items, (lw, build) => lw.writeStruct(0, build))
          ..writeInt(2, total)
          ..writeInt(3, pageSize)
          ..writeInt(4, pageIndex),
      );
      return WupPacket(
        servant: 'huyauserui',
        function: 'getUserSubscribeToInfoList',
        requestId: pageIndex + 1,
        params: {'': WupPacket.intParam(code), 'tRsp': rsp},
      ).encode();
    }

    LiveResponse wupResponse(LiveRequest request, List<int> bytes, {int status = 200}) => LiveResponse(
      url: request.url,
      status: status,
      headers: const {
        'content-type': ['application/x-wup'],
      },
      bytes: bytes,
    );

    test('parses live, replay, offline entries, skips roomId 0, and maps error codes', () {
      final bytes = huyaFollowResponse(
        code: 0,
        total: 4,
        items: [
          (w) => w
            ..writeInt(0, 10001)
            ..writeString(2, '虎牙主播A')
            ..writeString(4, '//huyaimg.msstatic.com/avatar/a.jpg')
            ..writeInt(5, 666111)
            ..writeInt(9, 1)
            ..writeInt(10, 1)
            ..writeString(11, '英雄联盟')
            ..writeString(12, '开播标题')
            ..writeString(13, 'https://live-cover.msstatic.com/a.jpg')
            ..writeInt(14, 12345)
            ..writeInt(15, 1700000000),
          (w) => w
            ..writeInt(0, 10002)
            ..writeString(2, '视频号')
            ..writeInt(5, 0)
            ..writeInt(9, 0),
          (w) => w
            ..writeInt(0, 10003)
            ..writeString(2, '重播主播')
            ..writeInt(5, 666222)
            ..writeInt(9, 2),
          (w) => w
            ..writeInt(0, 10004)
            ..writeString(2, '下播主播')
            ..writeInt(5, 666333)
            ..writeInt(9, 0),
        ],
      );
      final parsed = HuyaApi.accountFollowsResponse(bytes);
      expect(parsed.total, 4);
      expect(parsed.rawCount, 4);
      expect(parsed.pageSize, 20);
      expect(parsed.pageIndex, 0);
      expect(parsed.rooms, hasLength(3));
      expect(parsed.rooms[0].roomId, '666111');
      expect(parsed.rooms[0].userId, '10001');
      expect(parsed.rooms[0].nick, '虎牙主播A');
      expect(parsed.rooms[0].avatar, 'https://huyaimg.msstatic.com/avatar/a.jpg');
      expect(parsed.rooms[0].area, '英雄联盟');
      expect(parsed.rooms[0].areaId, '1');
      expect(parsed.rooms[0].title, '开播标题');
      expect(parsed.rooms[0].liveStatus, LiveStatus.live);
      expect(parsed.rooms[0].popularity, '12345');
      expect(parsed.rooms[0].startedAt, isNotNull);
      expect(parsed.rooms[0].link, 'https://www.huya.com/666111');
      expect(parsed.rooms[1].liveStatus, LiveStatus.replay);
      expect(parsed.rooms[2].liveStatus, LiveStatus.offline);

      expect(() => HuyaApi.accountFollowsResponse(huyaFollowResponse(code: 905)), throwsA(isA<NeedsLogin>()));
      expect(() => HuyaApi.accountFollowsResponse(huyaFollowResponse(code: -101)), throwsA(isA<RateLimited>()));
    });

    test('validates cookie fields, encodes baseinfo/request, and paginates with deduplication', () async {
      final noCookie = HuyaSite(_StubHttp((r) => wupResponse(r, const [])));
      await expectLater(noCookie.getAccountFollows(), throwsA(isA<NeedsLogin>()));

      final noAuth = HuyaSite(
        _StubHttp((r) => wupResponse(r, const [])),
        cookies: _FakeCookieVault(const {SiteIds.huya: 'yyuid=12345'}),
      );
      await expectLater(noAuth.getAccountFollows(), throwsA(isA<NeedsLogin>()));

      final noUid = HuyaSite(
        _StubHttp((r) => wupResponse(r, const [])),
        cookies: _FakeCookieVault(const {SiteIds.huya: 'udb_biztoken=token-1'}),
      );
      await expectLater(noUid.getAccountFollows(), throwsA(isA<NeedsLogin>()));

      final http = _StubHttp((request) {
        final packet = WupPacket.decode(request.body!);
        expect(packet.servant, 'huyauserui');
        expect(packet.function, 'getUserSubscribeToInfoList');
        final req = packet.struct('tReq')!;
        final page = req.integer(1)!;
        final userId = req.struct(0)!;
        expect(userId.integer(0), 888999);
        expect(userId.string(1), 'guid-abc');
        final baseInfo = request.url.queryParameters['baseinfo'];
        expect(baseInfo, isNotNull);
        final decodedBase = TarsStruct.decode(base64.decode(baseInfo!));
        expect(decodedBase.integer(0), 888999);
        expect(decodedBase.string(1), 'guid-abc');

        if (page == 0) {
          return wupResponse(
            request,
            huyaFollowResponse(
              code: 0,
              total: 3,
              pageSize: 2,
              items: [
                (w) => w
                  ..writeInt(0, 1)
                  ..writeString(2, 'U1')
                  ..writeInt(5, 1001)
                  ..writeInt(9, 1),
                (w) => w
                  ..writeInt(0, 2)
                  ..writeString(2, 'U2')
                  ..writeInt(5, 1002)
                  ..writeInt(9, 0),
              ],
            ),
          );
        }
        return wupResponse(
          request,
          huyaFollowResponse(
            code: 0,
            total: 3,
            pageSize: 2,
            pageIndex: 1,
            items: [
              (w) => w
                ..writeInt(0, 2)
                ..writeString(2, 'U2')
                ..writeInt(5, 1002)
                ..writeInt(9, 0),
              (w) => w
                ..writeInt(0, 3)
                ..writeString(2, 'U3')
                ..writeInt(5, 1003)
                ..writeInt(9, 1),
            ],
          ),
        );
      });
      final site = HuyaSite(
        http,
        cookies: _FakeCookieVault(const {SiteIds.huya: 'udb_uid=888999; udb_biztoken=bt-1; guid=guid-abc'}),
      );
      final rooms = await site.getAccountFollows();
      expect(rooms.map((r) => r.roomId).toList(), ['1001', '1002', '1003']);
      expect(http.requests, hasLength(2));

      // yyuid fallback works when udb_uid is absent.
      final yyuidHttp = _StubHttp((request) {
        final req = WupPacket.decode(request.body!).struct('tReq')!;
        expect(req.struct(0)!.integer(0), 777666);
        return wupResponse(request, huyaFollowResponse(code: 0));
      });
      final yyuidSite = HuyaSite(
        yyuidHttp,
        cookies: _FakeCookieVault(const {SiteIds.huya: 'yyuid=777666; udb_biztoken=bt-2'}),
      );
      expect(await yyuidSite.getAccountFollows(), isEmpty);
    });

    test('continues paginating past pages containing only video accounts (iRoomId 0)', () async {
      final midHttp = _StubHttp((request) {
        final page = WupPacket.decode(request.body!).struct('tReq')!.integer(1)!;
        final items = switch (page) {
          0 => <void Function(TarsWriter)>[
            (w) => w
              ..writeInt(0, 1)
              ..writeString(2, 'U1')
              ..writeInt(5, 1001)
              ..writeInt(9, 1),
            (w) => w
              ..writeInt(0, 2)
              ..writeString(2, 'U2')
              ..writeInt(5, 1002)
              ..writeInt(9, 0),
          ],
          1 => <void Function(TarsWriter)>[
            (w) => w
              ..writeInt(0, 3)
              ..writeString(2, 'V1')
              ..writeInt(5, 0)
              ..writeInt(9, 0),
            (w) => w
              ..writeInt(0, 4)
              ..writeString(2, 'V2')
              ..writeInt(5, 0)
              ..writeInt(9, 0),
          ],
          _ => <void Function(TarsWriter)>[
            (w) => w
              ..writeInt(0, 5)
              ..writeString(2, 'U3')
              ..writeInt(5, 1003)
              ..writeInt(9, 1),
          ],
        };
        return wupResponse(request, huyaFollowResponse(code: 0, total: 5, pageSize: 2, pageIndex: page, items: items));
      });
      final midSite = HuyaSite(
        midHttp,
        cookies: _FakeCookieVault(const {SiteIds.huya: 'udb_uid=888999; udb_biztoken=bt-1; guid=guid-abc'}),
      );
      final midRooms = await midSite.getAccountFollows();
      expect(midHttp.requests, hasLength(3));
      expect(midRooms.map((r) => r.roomId).toList(), ['1001', '1002', '1003']);

      // Also handles first page full of video accounts and total == 0 full page.
      final firstHttp = _StubHttp((request) {
        final page = WupPacket.decode(request.body!).struct('tReq')!.integer(1)!;
        final items = page == 0
            ? <void Function(TarsWriter)>[
                (w) => w
                  ..writeInt(0, 1)
                  ..writeString(2, 'V1')
                  ..writeInt(5, 0)
                  ..writeInt(9, 0),
                (w) => w
                  ..writeInt(0, 2)
                  ..writeString(2, 'V2')
                  ..writeInt(5, 0)
                  ..writeInt(9, 0),
              ]
            : <void Function(TarsWriter)>[
                (w) => w
                  ..writeInt(0, 3)
                  ..writeString(2, 'U9')
                  ..writeInt(5, 1009)
                  ..writeInt(9, 1),
              ];
        return wupResponse(request, huyaFollowResponse(code: 0, pageSize: 2, pageIndex: page, items: items));
      });
      final firstSite = HuyaSite(
        firstHttp,
        cookies: _FakeCookieVault(const {SiteIds.huya: 'udb_uid=888999; udb_biztoken=bt-1; guid=guid-abc'}),
      );
      final firstRooms = await firstSite.getAccountFollows();
      expect(firstHttp.requests, hasLength(2));
      expect(firstRooms.map((r) => r.roomId).toList(), ['1009']);

      // Stops on repeated non-empty live page even when server reports a large total.
      final repeatHttp = _StubHttp(
        (request) => wupResponse(
          request,
          huyaFollowResponse(
            code: 0,
            total: 99,
            pageSize: 2,
            items: [
              (w) => w
                ..writeInt(0, 1)
                ..writeString(2, 'U1')
                ..writeInt(5, 1001)
                ..writeInt(9, 1),
            ],
          ),
        ),
      );
      final repeatSite = HuyaSite(
        repeatHttp,
        cookies: _FakeCookieVault(const {SiteIds.huya: 'udb_uid=888999; udb_biztoken=bt-1; guid=guid-abc'}),
      );
      expect((await repeatSite.getAccountFollows()).map((r) => r.roomId).toList(), ['1001']);
      expect(repeatHttp.requests, hasLength(2));

      // Stops via rawSeen >= total when pageSize is 0.
      final zeroPageSizeHttp = _StubHttp(
        (request) => wupResponse(
          request,
          huyaFollowResponse(
            code: 0,
            total: 2,
            pageSize: 0,
            items: [
              (w) => w
                ..writeInt(0, 1)
                ..writeString(2, 'U1')
                ..writeInt(5, 1001)
                ..writeInt(9, 1),
              (w) => w
                ..writeInt(0, 2)
                ..writeString(2, 'U2')
                ..writeInt(5, 1002)
                ..writeInt(9, 0),
            ],
          ),
        ),
      );
      final zeroPageSizeSite = HuyaSite(
        zeroPageSizeHttp,
        cookies: _FakeCookieVault(const {SiteIds.huya: 'udb_uid=888999; udb_biztoken=bt-1; guid=guid-abc'}),
      );
      expect((await zeroPageSizeSite.getAccountFollows()).map((r) => r.roomId).toList(), ['1001', '1002']);
      expect(zeroPageSizeHttp.requests, hasLength(1));
    });
  });

  group('DouyinApi.accountFollows & DouyinSite.getAccountFollows', () {
    test('prefers permanent web_rid, parses status/area, and throws NeedsLogin on 20003', () {
      final body = jsonEncode({
        'status_code': 0,
        'extra': {'follow_session_id': 123456, 'has_more': true},
        'data': [
          {
            'web_rid': '998877',
            'data': {
              'id_str': '7400000000000000001',
              'status': 2,
              'title': '抖音直播间',
              'owner': {
                'id_str': '5001',
                'nickname': '抖主播A',
                'avatar_thumb': {
                  'url_list': ['https://p3.douyinpic.com/a.jpg'],
                },
              },
              'cover': {
                'url_list': ['https://p3.douyinpic.com/cover.jpg'],
              },
            },
          },
          {
            'room': {
              'id_str': '7400000000000000002',
              'status': 4,
              'title': '已下播',
              'owner': {'id_str': '5002', 'web_rid': '445566', 'nickname': '抖主播B'},
            },
          },
        ],
      });
      final parsed = DouyinApi.accountFollows(body);
      expect(parsed.followSessionId, '123456');
      expect(parsed.hasMore, isTrue);
      expect(parsed.rawCount, 2);
      expect(parsed.rooms, hasLength(2));
      expect(parsed.rooms[0].roomId, '998877');
      expect(parsed.rooms[0].userId, '5001');
      expect(parsed.rooms[0].liveStatus, LiveStatus.live);
      expect(parsed.rooms[0].area, isEmpty);
      expect(parsed.rooms[0].link, 'https://live.douyin.com/998877');
      expect(parsed.rooms[1].roomId, '445566');
      expect(parsed.rooms[1].liveStatus, LiveStatus.offline);

      final unauth = jsonEncode({
        'status_code': 20003,
        'data': {'message': "User doesn't login"},
      });
      expect(() => DouyinApi.accountFollows(unauth), throwsA(isA<NeedsLogin>()));
    });

    test('paginates follow_top despite overlap with web/feed/follow and tolerates follow_top errors', () async {
      final noCookie = DouyinSite(_StubHttp((r) => _json(r, const {})));
      await expectLater(noCookie.getAccountFollows(), throwsA(isA<NeedsLogin>()));

      final expired = DouyinSite(
        _StubHttp(
          (r) => _json(r, {
            'status_code': 20003,
            'data': {'message': "User doesn't login"},
          }),
        ),
        cookies: _FakeCookieVault(const {SiteIds.douyin: 'sessionid=expired'}),
      );
      await expectLater(expired.getAccountFollows(), throwsA(isA<NeedsLogin>()));

      final http = _StubHttp((request) {
        if (request.url.path == '/webcast/web/feed/follow/') {
          return _json(request, {
            'status_code': 0,
            'data': [
              {
                'web_rid': '101',
                'data': {
                  'id_str': '9001',
                  'status': 2,
                  'title': 'R101',
                  'owner': {'id_str': '1', 'nickname': 'A101'},
                },
              },
            ],
          });
        }
        final cursor = request.url.queryParameters['follow_session_id'];
        if (cursor == '0') {
          // Completely overlaps with web/feed/follow/, yet must continue to next cursor.
          return _json(request, {
            'status_code': 0,
            'extra': {'follow_session_id': 2001, 'has_more': true},
            'data': [
              {
                'web_rid': '101',
                'data': {
                  'id_str': '9001',
                  'status': 2,
                  'title': 'R101',
                  'owner': {'id_str': '1', 'nickname': 'A101'},
                },
              },
            ],
          });
        }
        return _json(request, {
          'status_code': 0,
          'extra': {'follow_session_id': 2002, 'has_more': false},
          'data': [
            {
              'web_rid': '202',
              'data': {
                'id_str': '9002',
                'status': 2,
                'title': 'R202',
                'owner': {'id_str': '2', 'nickname': 'A202'},
              },
            },
          ],
        });
      });
      final site = DouyinSite(http, cookies: _FakeCookieVault(const {SiteIds.douyin: 'sessionid=ok'}));
      final rooms = await site.getAccountFollows();
      expect(rooms.map((r) => r.roomId).toList(), ['101', '202']);
      expect(http.requests.map((r) => r.url.path).toList(), [
        '/webcast/web/feed/follow/',
        '/webcast/feed/follow_top/',
        '/webcast/feed/follow_top/',
      ]);

      // follow_top error degrades gracefully to web/feed/follow results.
      final partialHttp = _StubHttp((request) {
        if (request.url.path == '/webcast/web/feed/follow/') {
          return _json(request, {
            'status_code': 0,
            'data': [
              {
                'web_rid': '303',
                'data': {
                  'id_str': '9003',
                  'status': 2,
                  'title': 'R303',
                  'owner': {'id_str': '3', 'nickname': 'A303'},
                },
              },
            ],
          });
        }
        return _json(request, {
          'status_code': 50000,
          'data': {'message': 'server error'},
        });
      });
      final partialSite = DouyinSite(partialHttp, cookies: _FakeCookieVault(const {SiteIds.douyin: 'sessionid=ok'}));
      final partialRooms = await partialSite.getAccountFollows();
      expect(partialRooms.map((r) => r.roomId).toList(), ['303']);
    });
  });
}
