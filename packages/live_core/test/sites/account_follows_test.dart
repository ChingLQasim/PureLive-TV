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
  });
}
