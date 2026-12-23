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
            'data': {'stage': 99},
          }),
        ),
        throwsA(isA<ApiChanged>()),
      );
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
  });
}
