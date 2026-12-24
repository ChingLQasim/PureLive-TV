import 'dart:convert';
import 'dart:typed_data';

import 'package:live_core/live_core.dart';
import 'package:live_net/live_net.dart';
import 'package:test/test.dart';

final class _FakeHttp implements LiveHttp {
  new(this.handler);

  final Future<LiveResponse> Function(LiveRequest request) handler;
  final List<LiveRequest> requests = [];

  @override
  Future<LiveResponse> send(LiveRequest request) {
    requests.add(request);
    return handler(request);
  }

  @override
  Future<LiveStreamedResponse> open(LiveRequest request) => throw UnimplementedError();

  @override
  void close() {}
}

LiveResponse _jsonResponse(Uri url, Map<String, Object?> body, {int status = 200, List<String>? setCookie}) =>
    LiveResponse(status: status, bytes: utf8.encode(jsonEncode(body)), url: url, headers: {'set-cookie': ?setCookie});

void main() {
  group('HuyaApi QR login', () {
    test('qrId parses returnCode 0 and rejects errors', () {
      expect(
        HuyaApi.qrId(
          jsonEncode({
            'returnCode': 0,
            'data': {'qrId': 'abc123'},
          }),
        ),
        'abc123',
      );
      expect(() => HuyaApi.qrId(jsonEncode({'returnCode': 101, 'data': null})), throwsA(isA<ApiChanged>()));
      expect(
        () => HuyaApi.qrId(jsonEncode({'returnCode': 0, 'data': <String, Object?>{}})),
        throwsA(isA<ApiChanged>()),
      );
    });

    test('qrPoll maps all stages and filters domainUrlList to https huya.com hosts', () {
      for (final stage in [0, 4]) {
        final parsed = HuyaApi.qrPoll(
          jsonEncode({
            'returnCode': 0,
            'data': {'stage': stage},
          }),
        );
        expect(parsed.state, HuyaQrState.waiting);
      }
      expect(
        HuyaApi.qrPoll(
          jsonEncode({
            'returnCode': 0,
            'data': {'stage': 1},
          }),
        ).state,
        HuyaQrState.scanned,
      );
      for (final stage in [5, 6, 7, 8]) {
        expect(
          HuyaApi.qrPoll(
            jsonEncode({
              'returnCode': 0,
              'data': {'stage': stage},
            }),
          ).state,
          HuyaQrState.expired,
        );
      }
      final confirmed = HuyaApi.qrPoll(
        jsonEncode({
          'returnCode': 0,
          'data': {
            'stage': 2,
            'uid': 12345678,
            'biztoken': 'tok-xyz',
            'domainUrlList': [
              'https://www.huya.com/setCookie?t=1',
              'https://sub.huya.com/x',
              'http://www.huya.com/insecure',
              'https://evil.example/steal',
            ],
          },
        }),
      );
      expect(confirmed.state, HuyaQrState.confirmed);
      expect(confirmed.uid, '12345678');
      expect(confirmed.biztoken, 'tok-xyz');
      expect(confirmed.domainUrls.map((u) => u.toString()), [
        'https://www.huya.com/setCookie?t=1',
        'https://sub.huya.com/x',
      ]);
      expect(
        () => HuyaApi.qrPoll(
          jsonEncode({
            'returnCode': 0,
            'data': {'stage': 99, 'biztoken': 'secret-tok', 'domainUrlList': ['https://www.huya.com/?ticket=secret-1']},
          }),
        ),
        throwsA(
          isA<ApiChanged>().having(
            (e) => e.toString(),
            'message',
            allOf(isNot(contains('secret-tok')), isNot(contains('secret-1'))),
          ),
        ),
      );
      expect(
        () => HuyaApi.qrId(
          jsonEncode({
            'returnCode': 0,
            'data': {'token': 'secret-qrid-body'},
          }),
        ),
        throwsA(isA<ApiChanged>().having((e) => e.toString(), 'message', isNot(contains('secret-qrid-body')))),
      );
      for (final raw in [
        '{"data":{"biztoken":"secret-trunc-tok"',
        '["secret-array-tok"]',
      ]) {
        expect(
          () => HuyaApi.qrPoll(raw),
          throwsA(
            isA<ApiChanged>().having(
              (e) => e.toString(),
              'message',
              allOf(isNot(contains('secret-trunc-tok')), isNot(contains('secret-array-tok'))),
            ),
          ),
        );
      }
      for (final raw in [
        '{"data":{"qrId":"secret-trunc-qr"',
        '["secret-array-qr"]',
      ]) {
        expect(
          () => HuyaApi.qrId(raw),
          throwsA(
            isA<ApiChanged>().having(
              (e) => e.toString(),
              'message',
              allOf(isNot(contains('secret-trunc-qr')), isNot(contains('secret-array-qr'))),
            ),
          ),
        );
      }
    });

    test('mergeSetCookies honors deleted/empty/Max-Age=0/past Expires and blocks fallback resurrection', () {
      final now = DateTime.utc(2026, 12, 24);
      final removed = HuyaApi.mergeSetCookies(
        [
          'udb_biztoken=deleted; Max-Age=0; Path=/',
          'a=gone; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Path=/',
        ],
        existing: 'a=1; b=2; udb_biztoken=old',
        fallbackUid: '9988',
        fallbackBiztoken: 'should-not-resurrect',
        now: now,
      );
      expect(removed, 'b=2; yyuid=9988');
    });

    test('hasAuthCookie recognizes auth credentials and rejects uid/tracking-only cookies', () {
      for (final name in ['udb_biztoken', 'udb_passdata', 'udb_oar', 'hy_token', 'skey']) {
        expect(HuyaApi.hasAuthCookie('$name=val-1'), isTrue, reason: name);
      }
      expect(HuyaApi.hasAuthCookie('yyuid=42001'), isFalse);
      expect(HuyaApi.hasAuthCookie('web_qrlogin_confirm_id=sid-1; yyuid=42001'), isFalse);
      expect(HuyaApi.hasAuthCookie('udb_biztoken=deleted; yyuid=42001'), isFalse);
      expect(HuyaApi.hasAuthCookie('udb_biztoken=; yyuid=42001'), isFalse);
    });

    test('mergeSetCookies ignores deleted/empty pairs and applies fallbacks only when absent', () {
      final merged = HuyaApi.mergeSetCookies(
        ['udb_biztoken=fresh; Domain=.huya.com; Path=/', 'bad=deleted; Path=/', 'empty=; Path=/'],
        existing: 'a=1; b=2',
        fallbackUid: '9988',
        fallbackBiztoken: 'should-not-override',
      );
      expect(merged, 'a=1; b=2; udb_biztoken=fresh; yyuid=9988');
    });
  });

  group('HuyaSite QR login', () {
    test('qrCode fetches qrId, session cookie and PNG bytes', () async {
      final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      final http = _FakeHttp((request) async {
        if (request.url.path == '/qrLgn/getQrId') {
          return _jsonResponse(
            request.url,
            {
              'returnCode': 0,
              'data': {'qrId': 'qr-001'},
            },
            setCookie: ['web_qrlogin_confirm_id=sid-1; Domain=huya.com; Path=/'],
          );
        }
        if (request.url.path == '/qrLgn/getQrImg') {
          expect(request.url.queryParameters['k'], 'qr-001');
          expect(request.headers['cookie'], 'web_qrlogin_confirm_id=sid-1');
          return LiveResponse(status: 200, bytes: png, url: request.url);
        }
        throw StateError('unexpected ${request.url}');
      });
      final site = HuyaSite(http, now: () => DateTime.fromMillisecondsSinceEpoch(1700000000000));
      final code = await site.qrCode();
      expect(code.qrId, 'qr-001');
      expect(code.sessionCookie, 'web_qrlogin_confirm_id=sid-1');
      expect(code.imageBytes, png);
    });

    test('qrPoll merges tryQrLogin, domainUrlList and fallback cookies on confirm', () async {
      final http = _FakeHttp((request) async {
        if (request.url.path == '/qrLgn/tryQrLogin') {
          expect(request.headers['cookie'], 'web_qrlogin_confirm_id=sid-1');
          return _jsonResponse(
            request.url,
            {
              'returnCode': 0,
              'data': {
                'stage': 2,
                'uid': 42001,
                'domainUrlList': ['https://www.huya.com/setCookie?k=1'],
              },
            },
            setCookie: ['udb_biztoken=bt-1; Domain=.huya.com; Path=/'],
          );
        }
        if (request.url.host == 'www.huya.com') {
          return LiveResponse(
            status: 200,
            bytes: const [],
            url: request.url,
            headers: const {
              'set-cookie': ['yyuid=42001; Domain=.huya.com; Path=/'],
            },
          );
        }
        throw StateError('unexpected ${request.url}');
      });
      final site = HuyaSite(http, now: () => DateTime.fromMillisecondsSinceEpoch(1700000000000));
      final result = await site.qrPoll(qrId: 'qr-001', sessionCookie: 'web_qrlogin_confirm_id=sid-1');
      expect(result.state, HuyaQrState.confirmed);
      expect(result.cookie, 'udb_biztoken=bt-1; yyuid=42001');
    });

    test('qrPoll throws ApiChanged when confirmed yields no cookies', () async {
      final http = _FakeHttp(
        (request) async => _jsonResponse(request.url, {
          'returnCode': 0,
          'data': {'stage': 2},
        }),
      );
      final site = HuyaSite(http);
      expect(
        () => site.qrPoll(qrId: 'qr-empty', sessionCookie: 'web_qrlogin_confirm_id=sid-1'),
        throwsA(isA<ApiChanged>()),
      );
    });

    test('qrPoll throws ApiChanged when confirmed only carries uid without auth credentials', () async {
      final http = _FakeHttp(
        (request) async => _jsonResponse(request.url, {
          'returnCode': 0,
          'data': {'stage': 2, 'uid': 42001},
        }),
      );
      final site = HuyaSite(http);
      expect(
        () => site.qrPoll(qrId: 'qr-uid-only', sessionCookie: 'web_qrlogin_confirm_id=sid-1'),
        throwsA(isA<ApiChanged>()),
      );
    });

    test('qrPoll follows bounded https huya.com redirects without auto-follow and merges 302 cookies', () async {
      final seenUrls = <String>[];
      final http = _FakeHttp((request) async {
        seenUrls.add(request.url.toString());
        if (request.url.path == '/qrLgn/tryQrLogin') {
          return _jsonResponse(request.url, {
            'returnCode': 0,
            'data': {
              'stage': 2,
              'domainUrlList': [
                'https://www.huya.com/hop1',
                'https://www.huya.com/evil-hop',
                'https://www.huya.com/http-hop',
              ],
            },
          });
        }
        expect(request.followRedirects, isFalse, reason: '${request.url}');
        return switch (request.url.toString()) {
          'https://www.huya.com/hop1' => LiveResponse(
            status: 302,
            bytes: const [],
            url: request.url,
            headers: const {
              'location': ['https://i.huya.com/done'],
              'set-cookie': ['udb_passdata=p1; Domain=.huya.com; Path=/'],
            },
          ),
          'https://i.huya.com/done' => LiveResponse(
            status: 200,
            bytes: const [],
            url: request.url,
            headers: const {
              'set-cookie': ['yyuid=42001; Domain=.huya.com; Path=/'],
            },
          ),
          'https://www.huya.com/evil-hop' => LiveResponse(
            status: 302,
            bytes: const [],
            url: request.url,
            headers: const {
              'location': ['https://evil.example/steal'],
            },
          ),
          'https://www.huya.com/http-hop' => LiveResponse(
            status: 302,
            bytes: const [],
            url: request.url,
            headers: const {
              'location': ['http://i.huya.com/plain'],
            },
          ),
          _ => throw StateError('unexpected ${request.url}'),
        };
      });
      final site = HuyaSite(http);
      final result = await site.qrPoll(qrId: 'qr-redir', sessionCookie: 'web_qrlogin_confirm_id=sid-1');
      expect(result.state, HuyaQrState.confirmed);
      expect(result.cookie, 'udb_passdata=p1; yyuid=42001');
      expect(seenUrls, isNot(contains('https://evil.example/steal')));
      expect(seenUrls, isNot(contains('http://i.huya.com/plain')));
    });

    test('qrPoll respects Domain/Path cookie scope across redirects and rejects foreign domains', () async {
      final seenHeaders = <String, String?>{};
      final http = _FakeHttp((request) async {
        seenHeaders[request.url.toString()] = request.headers['cookie'];
        if (request.url.path == '/qrLgn/tryQrLogin') {
          return _jsonResponse(
            request.url,
            {
              'returnCode': 0,
              'data': {
                'stage': 2,
                'domainUrlList': ['https://www.huya.com/hop1'],
              },
            },
            setCookie: const ['udb_host_only=from-udblgn; Path=/'],
          );
        }
        return switch (request.url.toString()) {
          'https://www.huya.com/hop1' => LiveResponse(
            status: 302,
            bytes: const [],
            url: request.url,
            headers: const {
              'location': ['https://i.huya.com/b'],
              'set-cookie': [
                'www_secret=only-www; Path=/',
                'path_secret=only-a; Domain=.huya.com; Path=/a',
                'foreign=bad; Domain=evil.example; Path=/',
                'udb_passdata=p1; Domain=.huya.com; Path=/',
              ],
            },
          ),
          'https://i.huya.com/b' => LiveResponse(
            status: 200,
            bytes: const [],
            url: request.url,
            headers: const {
              'set-cookie': ['yyuid=42001; Domain=.huya.com; Path=/'],
            },
          ),
          _ => throw StateError('unexpected ${request.url}'),
        };
      });
      final site = HuyaSite(http);
      final result = await site.qrPoll(qrId: 'qr-scope', sessionCookie: 'web_qrlogin_confirm_id=sid-1');
      expect(result.state, HuyaQrState.confirmed);
      expect(seenHeaders['https://www.huya.com/hop1'], isNull);
      expect(seenHeaders['https://i.huya.com/b'], 'udb_passdata=p1');
      expect(result.cookie, 'www_secret=only-www; udb_passdata=p1; yyuid=42001');
      expect(result.cookie, isNot(contains('path_secret')));
      expect(result.cookie, isNot(contains('foreign')));
      expect(result.cookie, isNot(contains('udb_host_only')));
    });

    test('qrPoll shares a single timeout budget across the token exchange', () async {
      var now = DateTime.utc(2026, 12, 24);
      final seenTimeouts = <String, Duration>{};
      final http = _FakeHttp((request) async {
        seenTimeouts[request.url.toString()] = request.timeout;
        if (request.url.path == '/qrLgn/tryQrLogin') {
          return _jsonResponse(
            request.url,
            {
              'returnCode': 0,
              'data': {
                'stage': 2,
                'domainUrlList': [
                  'https://www.huya.com/h1',
                  'https://www.huya.com/second-url',
                ],
              },
            },
            setCookie: const ['udb_biztoken=bt-1; Domain=.huya.com; Path=/'],
          );
        }
        if (request.url.path == '/h1') {
          now = now.add(const Duration(seconds: 12));
          return LiveResponse(
            status: 302,
            bytes: const [],
            url: request.url,
            headers: const {
              'location': ['https://www.huya.com/h2'],
            },
          );
        }
        if (request.url.path == '/h2') {
          now = now.add(const Duration(seconds: 9));
          return LiveResponse(
            status: 302,
            bytes: const [],
            url: request.url,
            headers: const {
              'location': ['https://www.huya.com/h3'],
            },
          );
        }
        throw StateError('should not send ${request.url}');
      });
      final site = HuyaSite(http, now: () => now);
      final result = await site.qrPoll(qrId: 'qr-timeout', sessionCookie: 'web_qrlogin_confirm_id=sid-1');
      expect(result.state, HuyaQrState.confirmed);
      expect(seenTimeouts['https://www.huya.com/h1'], const Duration(seconds: 20));
      expect(seenTimeouts['https://www.huya.com/h2'], const Duration(seconds: 8));
      expect(seenTimeouts.containsKey('https://www.huya.com/h3'), isFalse);
      expect(seenTimeouts.containsKey('https://www.huya.com/second-url'), isFalse);
    });

    test('qrPoll honors cookie deletion across redirects and blocks fallback resurrection', () async {
      final seenHeaders = <String, String?>{};
      final httpDeleteHop = _FakeHttp((request) async {
        seenHeaders[request.url.toString()] = request.headers['cookie'];
        if (request.url.path == '/qrLgn/tryQrLogin') {
          return _jsonResponse(request.url, {
            'returnCode': 0,
            'data': {
              'stage': 2,
              'domainUrlList': ['https://www.huya.com/d1'],
            },
          });
        }
        return switch (request.url.toString()) {
          'https://www.huya.com/d1' => LiveResponse(
            status: 302,
            bytes: const [],
            url: request.url,
            headers: const {
              'location': ['https://www.huya.com/d2'],
              'set-cookie': ['udb_passdata=p1; Domain=.huya.com; Path=/'],
            },
          ),
          'https://www.huya.com/d2' => LiveResponse(
            status: 302,
            bytes: const [],
            url: request.url,
            headers: const {
              'location': ['https://www.huya.com/d3'],
              'set-cookie': ['udb_passdata=deleted; Max-Age=0; Domain=.huya.com; Path=/'],
            },
          ),
          'https://www.huya.com/d3' => LiveResponse(status: 200, bytes: const [], url: request.url),
          _ => throw StateError('unexpected ${request.url}'),
        };
      });
      await expectLater(
        () => HuyaSite(httpDeleteHop).qrPoll(qrId: 'qr-del', sessionCookie: 'web_qrlogin_confirm_id=sid-1'),
        throwsA(isA<ApiChanged>()),
      );
      expect(seenHeaders['https://www.huya.com/d2'], 'udb_passdata=p1');
      expect(seenHeaders['https://www.huya.com/d3'], isNull);

      final httpNoResurrect = _FakeHttp((request) async {
        if (request.url.path == '/qrLgn/tryQrLogin') {
          return _jsonResponse(
            request.url,
            {
              'returnCode': 0,
              'data': {
                'stage': 2,
                'biztoken': 'bt-1',
                'domainUrlList': ['https://www.huya.com/revoke'],
              },
            },
            setCookie: const ['udb_biztoken=bt-1; Domain=.huya.com; Path=/'],
          );
        }
        return LiveResponse(
          status: 200,
          bytes: const [],
          url: request.url,
          headers: const {
            'set-cookie': ['udb_biztoken=deleted; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Domain=.huya.com; Path=/'],
          },
        );
      });
      await expectLater(
        () => HuyaSite(
          httpNoResurrect,
          now: () => DateTime.utc(2026, 12, 24),
        ).qrPoll(qrId: 'qr-revoke', sessionCookie: 'web_qrlogin_confirm_id=sid-1'),
        throwsA(isA<ApiChanged>()),
      );
    });
  });
}
