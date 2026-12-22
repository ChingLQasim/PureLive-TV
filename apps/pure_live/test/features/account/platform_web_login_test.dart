// K01.3: every platform with an account entry signs in on its own page in
// the app (Bilibili has its own pages); the sign-in cookies decide when the
// login is taken.
import 'package:flutter_test/flutter_test.dart';
import 'package:live_core/live_core.dart';
import 'package:pure_live/features/account/account_platforms.dart';
import 'package:pure_live/features/account/platform_web_login.dart';
import 'package:pure_live/shared/in_app_web.dart';

void main() {
  test('every account platform but Bilibili has an official sign-in page, over https', () {
    for (final platform in accountPlatforms) {
      if (platform.id == SiteIds.bilibili) {
        expect(platformWebLogins.containsKey(platform.id), isFalse, reason: 'its own QR and web pages');
        continue;
      }
      final login = platformWebLogins[platform.id];
      expect(login, isNotNull, reason: platform.id);
      expect(login!.page.scheme, 'https', reason: platform.id);
      expect(login.domains, isNotEmpty, reason: platform.id);
      final allowedRoots = {siteDomain(login.page.host)};
      for (final domain in login.domains) {
        expect(allowedRoots, contains(siteDomain(domain.host)), reason: '${platform.id}: ${domain.host}');
      }
    }
  });

  test("a sign-in cookie takes the login; a visitor's cookies do not", () {
    final douyu = platformWebLogins[SiteIds.douyu]!;
    expect(douyu.signedIn(['acf_did', 'dy_did']), isFalse);
    expect(douyu.signedIn(['acf_did', 'acf_auth']), isTrue);
    expect(platformWebLogins[SiteIds.douyin]!.signedIn(['ttwid', 'sessionid']), isTrue);
    expect(platformWebLogins[SiteIds.douyin]!.signedIn(['ttwid', '__ac_nonce']), isFalse);
    // The pages whose sign-in opens from their header's "登录".
    expect(
      [
        for (final MapEntry(:key, :value) in platformWebLogins.entries)
          if (value.tapSignIn) key,
      ],
      [SiteIds.huya, SiteIds.douyin],
    );
  });

  test("the cookies of a whole site are cleared, not only the sign-in host's", () {
    expect(siteDomain('passport.douyu.com'), 'douyu.com');
    expect(siteDomain('www.huya.com'), 'huya.com');
    expect(siteDomain('live.douyin.com'), 'douyin.com');
    expect(siteDomain('douyu.com'), 'douyu.com');
  });

  test('without an in-app browser there is no official sign-in (Linux, tests)', () {
    InAppWeb.available = false;
    expect(hasPlatformWebLogin(SiteIds.douyu), isFalse);
    InAppWeb.available = true;
    addTearDown(() => InAppWeb.available = false);
    expect(hasPlatformWebLogin(SiteIds.douyu), isTrue);
    expect(hasPlatformWebLogin(SiteIds.bilibili), isFalse);
    expect(hasPlatformWebLogin('acfun'), isFalse);
  });

  test('readWebCookies deduplicates cookies in domain priority order', () async {
    final douyu = platformWebLogins[SiteIds.douyu]!;
    final cookies = await readWebCookies(
      douyu.domains,
      readDomain: (url) async => switch (url.host) {
        'passport.douyu.com' => [(name: 'acf_auth', value: 'fresh'), (name: 'EmptyVal', value: '  ')],
        'www.douyu.com' => [(name: 'acf_auth', value: 'dup'), (name: 'dy_auth', value: 'deleted')],
        'm.douyu.com' => [(name: 'acf_auth', value: 'stale'), (name: 'acf_did', value: 'OK')],
        _ => const [],
      },
    );
    expect(cookies, [(name: 'acf_auth', value: 'fresh'), (name: 'acf_did', value: 'OK')]);
  });

  test('douyu uses desktop QR login page and inAppWebViewSettings disables hybrid composition', () {
    final douyu = platformWebLogins[SiteIds.douyu]!;
    expect(douyu.page.toString(), 'https://passport.douyu.com/member/login?lang=cn&type=login&client_id=1');
    expect(douyu.desktop, isTrue);
    expect(douyu.tapSignIn, isFalse);

    final mobile = inAppWebViewSettings(desktopSite: false);
    expect(mobile.useHybridComposition, isFalse);
    expect(mobile.userAgent, '');

    final desktop = inAppWebViewSettings(desktopSite: true);
    expect(desktop.useHybridComposition, isFalse);
    expect(desktop.userAgent, desktopUserAgent);
    expect(desktop.useShouldOverrideUrlLoading, isTrue);

    final custom = inAppWebViewSettings(desktopSite: true, userAgent: 'CustomUA/1.0');
    expect(custom.useHybridComposition, isFalse);
    expect(custom.userAgent, 'CustomUA/1.0');
  });
}
