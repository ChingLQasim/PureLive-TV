import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:live_core/live_core.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pure_live/app/services.dart';
import 'package:pure_live/features/account/account_services.dart';
import 'package:pure_live/features/account/huya_qr_login.dart';
import 'package:pure_live/routes/app_navigator.dart';

import '../../support.dart';

final Uint8List _valid1x1Png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

final class _FakeHuyaQrApi implements HuyaQrApi {
  new({this.onPoll});

  final Future<({HuyaQrState state, String? cookie})> Function(String qrId, String sessionCookie)? onPoll;
  int pollCount = 0;

  @override
  Future<({String qrId, String sessionCookie, Uint8List imageBytes})> qrCode() =>
      Future.value((qrId: 'qr-1', sessionCookie: 'web_qrlogin_confirm_id=s1', imageBytes: _valid1x1Png));

  @override
  Future<({HuyaQrState state, String? cookie})> qrPoll({required String qrId, required String sessionCookie}) {
    pollCount++;
    return onPoll?.call(qrId, sessionCookie) ?? Future.value((state: HuyaQrState.waiting, cookie: null));
  }
}

void main() {
  test('HuyaQrLogin transitions loading -> waiting -> scanned -> done', () async {
    final states = [
      (state: HuyaQrState.scanned, cookie: null),
      (state: HuyaQrState.confirmed, cookie: 'udb_biztoken=bt; yyuid=12345'),
    ];
    var idx = 0;
    String? saved;
    final api = _FakeHuyaQrApi(onPoll: (_, _) async => states[idx++]);
    final notices = <String>[];
    final controller = HuyaQrLogin(
      api: api,
      complete: (cookie) async {
        saved = cookie;
        return null;
      },
      notice: notices.add,
      interval: const Duration(milliseconds: 20),
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.phase, HuyaQrPhase.waiting);
    expect(controller.imageBytes, _valid1x1Png);

    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(controller.phase, HuyaQrPhase.done);
    expect(saved, 'udb_biztoken=bt; yyuid=12345');
    expect(notices, isEmpty);
  });

  test('HuyaQrLogin marks expired and stops polling', () async {
    final api = _FakeHuyaQrApi(onPoll: (_, _) async => (state: HuyaQrState.expired, cookie: null));
    final controller = HuyaQrLogin(
      api: api,
      complete: (_) async => null,
      notice: (_) {},
      interval: const Duration(milliseconds: 20),
    );
    addTearDown(controller.dispose);

    await controller.load();
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(controller.phase, HuyaQrPhase.expired);
    final pollsAtExpiry = api.pollCount;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(api.pollCount, pollsAtExpiry);
  });

  test('HuyaQrLogin fails after maxFailures consecutive poll errors', () async {
    final notices = <String>[];
    final api = _FakeHuyaQrApi(onPoll: (_, _) async => throw StateError('network down'));
    final controller = HuyaQrLogin(
      api: api,
      complete: (_) async => null,
      notice: notices.add,
      interval: const Duration(milliseconds: 10),
      maxFailures: 2,
    );
    addTearDown(controller.dispose);

    await controller.load();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(controller.phase, HuyaQrPhase.failed);
    expect(controller.errorKey, 'qr_poll_failed');
    expect(notices, ['qr_poll_failed']);
  });

  testWidgets('HuyaQrLoginView renders pure QR card with PNG image bytes', (tester) async {
    final services = (await tester.runAsync(testServices))!;
    addTearDown(() => tester.runAsync(services.close));
    final strings = (await tester.runAsync(loadStrings))!;
    final previousToast = AppNavigator.toast;
    AppNavigator.toast = (_) {};
    addTearDown(() => AppNavigator.toast = previousToast);

    final api = _FakeHuyaQrApi();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appServicesProvider.overrideWithValue(services), huyaQrApiProvider.overrideWithValue(api)],
        child: LiveUiScope(
          config: LiveUiConfig(strings: strings.ui),
          child: const MaterialApp(home: HuyaQrLoginView()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byKey(const ValueKey('huya-qr-card')), findsOneWidget);
    expect(find.byKey(const ValueKey('qr-code-image')), findsOneWidget);
    expect(find.text('请使用虎牙手机客户端扫码登录'), findsOneWidget);
    expect(find.byKey(const ValueKey('huya-qr-refresh-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('huya-qr-paste-cookie')), findsOneWidget);
  });
}
