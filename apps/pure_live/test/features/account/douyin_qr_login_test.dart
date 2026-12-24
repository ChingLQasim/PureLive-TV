import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pure_live/app/services.dart';
import 'package:pure_live/features/account/account_page.dart';
import 'package:pure_live/features/account/douyin_qr_login.dart';
import 'package:pure_live/routes/app_navigator.dart';
import 'package:pure_live/routes/route_args.dart';
import 'package:pure_live/routes/route_path.dart';
import 'package:pure_live/routes/settings_route_pages.dart';
import 'package:pure_live/shared/in_app_web.dart';

import '../../support.dart';

const String _base64Png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

void main() {
  test('decodeQrDataUri supports raw base64 and data URI, rejects invalid', () {
    final expected = base64Decode(_base64Png);
    expect(decodeQrDataUri(_base64Png), expected);
    expect(decodeQrDataUri('data:image/png;base64,$_base64Png'), expected);
    expect(decodeQrDataUri(''), isNull);
    expect(decodeQrDataUri('not-valid-base64!!!'), isNull);
  });

  test('parseDouyinBridgeEvent maps qrcode and status payloads accurately', () {
    final qrEvent = parseDouyinBridgeEvent({
      'type': 'qrcode',
      'qrcode': 'data:image/png;base64,$_base64Png',
      'url': 'https://aweme.snssdk.com/qr/1',
    });
    expect(qrEvent.phase, DouyinQrPhase.waiting);
    expect(qrEvent.imageBytes, base64Decode(_base64Png));
    expect(qrEvent.qrUrl, 'https://aweme.snssdk.com/qr/1');

    expect(parseDouyinBridgeEvent({'type': 'status', 'status': '1'}).phase, DouyinQrPhase.waiting);
    expect(parseDouyinBridgeEvent({'type': 'status', 'status': 'new'}).phase, DouyinQrPhase.waiting);
    expect(parseDouyinBridgeEvent({'type': 'status', 'status': '2'}).phase, DouyinQrPhase.scanned);
    expect(parseDouyinBridgeEvent({'type': 'status', 'status': 'scanned'}).phase, DouyinQrPhase.scanned);
    expect(parseDouyinBridgeEvent({'type': 'status', 'status': '3'}).phase, DouyinQrPhase.verifying);
    expect(parseDouyinBridgeEvent({'type': 'status', 'status': 'confirmed'}).phase, DouyinQrPhase.verifying);
    expect(parseDouyinBridgeEvent({'type': 'status', 'status': '4'}).phase, DouyinQrPhase.expired);
    expect(parseDouyinBridgeEvent({'type': 'status', 'status': '5'}).phase, DouyinQrPhase.expired);
    expect(parseDouyinBridgeEvent({'type': 'status', 'status': 'expired'}).phase, DouyinQrPhase.expired);
    expect(parseDouyinBridgeEvent({'type': 'status', 'status': 'refused'}).phase, DouyinQrPhase.expired);
  });

  testWidgets('DouyinQrLoginView shows fallback cleanly when WebView is unavailable', (tester) async {
    InAppWeb.available = false;
    final services = (await tester.runAsync(testServices))!;
    addTearDown(() => tester.runAsync(services.close));
    final strings = (await tester.runAsync(loadStrings))!;
    final previousToast = AppNavigator.toast;
    AppNavigator.toast = (_) {};
    addTearDown(() => AppNavigator.toast = previousToast);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [appServicesProvider.overrideWithValue(services)],
        child: LiveUiScope(
          config: LiveUiConfig(strings: strings.ui),
          child: const MaterialApp(home: DouyinQrLoginView()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('douyin-qr-card')), findsOneWidget);
    expect(find.byKey(const ValueKey('qr-failed')), findsOneWidget);
    expect(find.byKey(const ValueKey('douyin-qr-paste-cookie')), findsOneWidget);
    expect(find.byKey(const ValueKey('douyin-qr-show-web')), findsNothing);
  });

  test('settings route builder registers Huya and Douyin QR routes with onBack', () {
    void onBack() {}
    for (final path in [RoutePath.kHuyaQRLogin, RoutePath.kDouyinQRLogin]) {
      final page = buildSettingsRoutePage(RouteArgs(path), onBack: onBack);
      expect(page, isA<AccountPage>(), reason: path);
      expect((page! as AccountPage).onBack, same(onBack), reason: path);
    }
  });
}
