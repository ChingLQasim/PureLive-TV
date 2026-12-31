import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:developer';
import 'dart:typed_data';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:live_core/live_core.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pure_live/features/account/account_services.dart';
import 'package:pure_live/features/account/account_state.dart';
import 'package:pure_live/features/account/bilibili_web_login.dart' show cookieHeader;
import 'package:pure_live/features/account/platform_web_login.dart';
import 'package:pure_live/i18n/i18n.dart';
import 'package:pure_live/routes/app_navigator.dart';
import 'package:pure_live/routes/route_path.dart';
import 'package:pure_live/shared/in_app_web.dart';
import 'package:pure_live/shared/rooms/room_texts.dart';
import 'package:pure_live/shared/settings/settings_content_navigation.dart';

/// Phase of the Douyin pure QR login flow.
enum DouyinQrPhase {
  /// Loading Douyin's standalone login page and extracting the QR code.
  loading,

  /// Showing the QR code, waiting for scan.
  waiting,

  /// Scanned; confirm sign-in on the phone.
  scanned,

  /// Confirmed; verifying and saving the cookie.
  verifying,

  /// Signed in and stored.
  done,

  /// Expired or refused; reload to get a fresh code.
  expired,

  /// Stopped by an error or unavailable WebView.
  failed,
}

/// Decodes a raw base64 PNG or `data:image/...;base64,...` string into bytes.
Uint8List? decodeQrDataUri(String? raw) {
  final text = raw?.trim() ?? '';
  if (text.isEmpty) return null;
  final marker = text.indexOf(';base64,');
  final payload = marker >= 0 ? text.substring(marker + 8) : text;
  if (payload.isEmpty) return null;
  try {
    final bytes = base64Decode(payload.replaceAll(RegExp(r'\s+'), ''));
    return bytes.isEmpty ? null : bytes;
  } on FormatException {
    return null;
  }
}

/// Parses a structured event emitted by [douyinQrBridgeScript].
({DouyinQrPhase? phase, Uint8List? imageBytes, String? qrUrl}) parseDouyinBridgeEvent(Map<String, Object?> event) {
  final type = event['type']?.toString().trim() ?? '';
  final imageBytes = decodeQrDataUri(event['qrcode']?.toString());
  final rawUrl = event['url']?.toString().trim() ?? '';
  final qrUrl = rawUrl.isNotEmpty ? rawUrl : null;
  if (type == 'qrcode') {
    return (
      phase: (imageBytes != null || qrUrl != null) ? DouyinQrPhase.waiting : null,
      imageBytes: imageBytes,
      qrUrl: qrUrl,
    );
  }
  if (type == 'status') {
    final status = event['status']?.toString().trim().toLowerCase() ?? '';
    final phase = switch (status) {
      '1' || 'new' => DouyinQrPhase.waiting,
      '2' || 'scanned' => DouyinQrPhase.scanned,
      '3' || 'confirmed' => DouyinQrPhase.verifying,
      '4' || '5' || 'expired' || 'refused' => DouyinQrPhase.expired,
      _ => null,
    };
    return (phase: phase, imageBytes: imageBytes, qrUrl: qrUrl);
  }
  return (phase: null, imageBytes: imageBytes, qrUrl: qrUrl);
}

/// Injected at document start on Douyin's standalone `/login_page`.
/// Hooks `fetch` and `XMLHttpRequest` for `/passport/web/get_qrcode` and
/// `/passport/web/check_qrconnect`, plus a light DOM fallback, and forwards
/// extracted QR images and status updates to `douyinQrBridge`.
const String douyinQrBridgeScript = '''
(function () {
  if (window.__pureLiveDouyinBridge) return;
  window.__pureLiveDouyinBridge = true;
  var lastQr = '';
  var lastStatus = '';

  function send(payload) {
    try {
      if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
        window.flutter_inappwebview.callHandler('douyinQrBridge', payload);
      }
    } catch (e) {}
  }

  function handleJson(url, text) {
    if (!url || !text) return;
    try {
      var isQr = url.indexOf('/passport/web/get_qrcode') >= 0;
      var isCheck = url.indexOf('/passport/web/check_qrconnect') >= 0;
      if (!isQr && !isCheck) return;
      var root = JSON.parse(text);
      var data = (root && root.data) || {};
      if (isQr && (data.qrcode || data.qrcode_index_url)) {
        lastQr = data.qrcode || data.qrcode_index_url || '';
        send({ type: 'qrcode', qrcode: data.qrcode || '', url: data.qrcode_index_url || '' });
      } else if (isCheck && data.status !== undefined && data.status !== null) {
        var st = String(data.status);
        lastStatus = st;
        send({
          type: 'status',
          status: st,
          qrcode: data.qrcode || '',
          url: data.qrcode_index_url || ''
        });
      }
    } catch (e) {}
  }

  if (window.fetch) {
    var origFetch = window.fetch;
    window.fetch = function () {
      var args = arguments;
      var url = '';
      try {
        url = typeof args[0] === 'string' ? args[0] : (args[0] && args[0].url) || '';
      } catch (e) {}
      return origFetch.apply(this, args).then(function (resp) {
        try {
          if (url && (url.indexOf('/passport/web/get_qrcode') >= 0 || url.indexOf('/passport/web/check_qrconnect') >= 0)) {
            resp.clone().text().then(function (txt) { handleJson(url, txt); }).catch(function () {});
          }
        } catch (e) {}
        return resp;
      });
    };
  }

  if (window.XMLHttpRequest) {
    var origOpen = XMLHttpRequest.prototype.open;
    var origSend = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.open = function (method, url) {
      this.__plUrl = url || '';
      return origOpen.apply(this, arguments);
    };
    XMLHttpRequest.prototype.send = function () {
      var self = this;
      if (self.__plUrl && (self.__plUrl.indexOf('/passport/web/get_qrcode') >= 0 || self.__plUrl.indexOf('/passport/web/check_qrconnect') >= 0)) {
        self.addEventListener('load', function () {
          try { handleJson(self.__plUrl, self.responseText); } catch (e) {}
        });
      }
      return origSend.apply(this, arguments);
    };
  }

  setInterval(function () {
    try {
      var imgs = document.querySelectorAll('img[src^="data:image/png;base64,"]');
      for (var i = 0; i < imgs.length; i++) {
        var src = imgs[i].getAttribute('src') || '';
        if (src.length > 500 && src !== lastQr) {
          lastQr = src;
          send({ type: 'qrcode', qrcode: src, url: '' });
          break;
        }
      }
      var bodyText = (document.body && document.body.innerText) || '';
      if (bodyText.indexOf('已过期') >= 0 || bodyText.indexOf('二维码失效') >= 0) {
        if (lastStatus !== 'expired') { lastStatus = 'expired'; send({ type: 'status', status: 'expired' }); }
      } else if (bodyText.indexOf('正在登录') >= 0) {
        if (lastStatus !== 'confirmed') { lastStatus = 'confirmed'; send({ type: 'status', status: 'confirmed' }); }
      } else if (bodyText.indexOf('上进行确认') >= 0 || bodyText.indexOf('已扫码') >= 0) {
        if (lastStatus !== 'scanned') { lastStatus = 'scanned'; send({ type: 'status', status: 'scanned' }); }
      }
    } catch (e) {}
  }, 800);
})();
''';

/// TV-friendly pure QR login view for Douyin.
///
/// Hosts Douyin's official standalone `/login_page` inside a background
/// `InAppWebView` (keeping `sdk-glue.js` + `accountSDK` intact so ByteDance
/// issues QR codes without `error_code: 4031`) while presenting an opaque
/// native TV QR card overlay matching Bilibili and Huya. A "显示原登录网页"
/// fallback remains available if captcha or SMS verification is required.
class DouyinQrLoginView extends ConsumerStatefulWidget {
  /// Creates the page.
  const new({this.onBack, super.key});

  /// Returns to the settings overview when embedded.
  final VoidCallback? onBack;

  @override
  ConsumerState<DouyinQrLoginView> createState() => _DouyinQrLoginViewState();
}

class _DouyinQrLoginViewState extends ConsumerState<DouyinQrLoginView> {
  static final Uri _loginUri = Uri.https('www.douyin.com', '/login_page', {'service': 'https://live.douyin.com'});
  static final List<Uri> _cookieDomains = [
    Uri.https('live.douyin.com'),
    Uri.https('www.douyin.com'),
    Uri.https('sso.douyin.com'),
  ];

  late final AccountActions _actions = ref.read(accountActionsProvider);
  late final Future<void> _cleared = InAppWeb.available ? clearWebCookies(_cookieDomains) : Future<void>.value();
  InAppWebViewController? _web;
  Timer? _poll;
  DouyinQrPhase _phase = InAppWeb.available ? DouyinQrPhase.loading : DouyinQrPhase.failed;
  Uint8List? _qrBytes;
  String? _qrUrl;
  bool _showWeb = false;
  bool _checkingCookie = false;
  bool _done = false;
  String? _lastRejectedCookie;
  String _errorKey = InAppWeb.available ? 'qr_load_failed' : 'account_bilibili_web_unavailable';

  @override
  void initState() {
    super.initState();
    if (InAppWeb.available) {
      unawaited(
        _cleared.whenComplete(() {
          if (!mounted || _done) return;
          _poll = Timer.periodic(const Duration(milliseconds: 1500), (_) => unawaited(_checkCookies(manual: false)));
        }),
      );
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  void _onBridgeEvent(List<Object?> args) {
    if (_done || !mounted || args.isEmpty) return;
    final raw = args.first;
    if (raw is! Map) return;
    final event = parseDouyinBridgeEvent({for (final entry in raw.entries) entry.key.toString(): entry.value});
    final nextBytes = event.imageBytes ?? _qrBytes;
    final nextUrl = event.qrUrl ?? _qrUrl;
    var nextPhase = event.phase ?? _phase;
    if (event.imageBytes != null && (nextPhase == DouyinQrPhase.loading || nextPhase == DouyinQrPhase.expired)) {
      nextPhase = DouyinQrPhase.waiting;
    }
    setState(() {
      _qrBytes = nextBytes;
      _qrUrl = nextUrl;
      if (_phase != DouyinQrPhase.done && _phase != DouyinQrPhase.verifying) {
        _phase = nextPhase;
      }
    });
    if (event.phase == DouyinQrPhase.verifying) {
      unawaited(_checkCookies(manual: false));
    }
  }

  Future<void> _fit() async {
    try {
      await _web?.evaluateJavascript(source: desktopFitScript);
    } on Object catch (error) {
      log('Fitting Douyin login page failed: $error', name: 'AccountPage');
    }
  }

  Future<void> _reload() async {
    if (!InAppWeb.available || _done) return;
    setState(() {
      _phase = DouyinQrPhase.loading;
      _qrBytes = null;
      _qrUrl = null;
      _errorKey = 'qr_load_failed';
    });
    try {
      final controller = _web;
      if (controller == null) return;
      await controller.loadUrl(urlRequest: URLRequest(url: WebUri.uri(_loginUri)));
    } on Object catch (error) {
      log('Reloading Douyin login page failed: $error', name: 'AccountPage');
      if (mounted) {
        setState(() {
          _phase = DouyinQrPhase.failed;
          _errorKey = 'qr_load_failed';
        });
      }
    }
  }

  Future<void> _checkCookies({required bool manual}) async {
    if (_done || _checkingCookie || !InAppWeb.available) return;
    _checkingCookie = true;
    try {
      await _cleared;
      if (_done || !mounted) return;
      final cookies = await readWebCookies(_cookieDomains);
      if (_done || !mounted) return;
      final names = cookies.map((c) => c.name);
      final signedIn = names.contains('sessionid') || names.contains('sessionid_ss');
      if (!manual && !signedIn) return;
      if (cookies.isEmpty) {
        AppNavigator.toast(i18n('account_web_login_none', args: {'name': platformName(SiteIds.douyin)}));
        return;
      }
      final header = cookieHeader(cookies);
      if (!manual && header == _lastRejectedCookie) return;
      if (mounted) setState(() => _phase = DouyinQrPhase.verifying);
      AccountCheck result;
      try {
        final identity = await ref.read(accountVerifierProvider)(SiteIds.douyin, header);
        result = AccountVerified(identity.name, uid: identity.uid);
      } on Object catch (error) {
        result = accountCheckFailure(error);
      }
      if (_done || !mounted) return;
      if (result is AccountRejected) {
        _lastRejectedCookie = header;
        if (manual) {
          AppNavigator.toast(i18n('account_cookie_rejected'));
        }
        setState(() => _phase = (_qrBytes != null || _qrUrl != null) ? DouyinQrPhase.waiting : DouyinQrPhase.loading);
        return;
      }
      try {
        await _actions.save(SiteIds.douyin, header);
      } on Object catch (error, stack) {
        log('Saving Douyin login failed', name: 'AccountPage', error: error, stackTrace: stack);
        if (mounted) {
          setState(() {
            _phase = DouyinQrPhase.failed;
            _errorKey = secretSaveFailedKey;
          });
        }
        return;
      }
      _done = true;
      _poll?.cancel();
      if (mounted) setState(() => _phase = DouyinQrPhase.done);
      AppNavigator.toast(switch (result) {
        AccountVerified(:final name) =>
          name.trim().isEmpty ? i18n('cookie_saved_local') : i18n('account_saved_signed_in', args: {'name': name}),
        _ => i18n('account_saved_unverified'),
      });
      if (mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) Navigator.of(context).maybePop(true);
        });
      }
    } finally {
      _checkingCookie = false;
    }
  }

  Widget _buildQrOverlay(BuildContext context, String name) {
    final scheme = Theme.of(context).colorScheme;
    final retry = _phase == DouyinQrPhase.failed;
    final scanned = _phase == DouyinQrPhase.scanned;
    final statusText = switch (_phase) {
      DouyinQrPhase.loading => i18n('qr_loading'),
      DouyinQrPhase.waiting => i18n('account_qr_waiting_scan', args: {'name': name}),
      DouyinQrPhase.scanned => i18n('qr_scanned_confirm'),
      DouyinQrPhase.verifying => i18n('account_verifying'),
      DouyinQrPhase.done => i18n('account_login_verified'),
      DouyinQrPhase.expired => i18n('qr_expired_hint'),
      DouyinQrPhase.failed => i18n(_errorKey),
    };
    final msgColor = scanned ? scheme.primary : scheme.onSurfaceVariant;
    return ColoredBox(
      color: scheme.surface,
      child: ListView(
        key: const ValueKey('douyin-qr-scroll-view'),
        padding: const EdgeInsets.fromLTRB(AppSpacing.md, AppSpacing.lg, AppSpacing.md, AppSpacing.xxl),
        children: [
          ReadableContent(
            child: QrCodeCard(
              key: const ValueKey('douyin-qr-card'),
              data: _qrUrl,
              imageBytes: _qrBytes,
              size: 220,
              status: switch (_phase) {
                DouyinQrPhase.loading => QrCodeStatus.loading,
                DouyinQrPhase.waiting => QrCodeStatus.ready,
                DouyinQrPhase.scanned => QrCodeStatus.scanned,
                DouyinQrPhase.verifying => QrCodeStatus.working,
                DouyinQrPhase.done => QrCodeStatus.done,
                DouyinQrPhase.expired => QrCodeStatus.expired,
                DouyinQrPhase.failed => QrCodeStatus.failed,
              },
              message: switch (_phase) {
                DouyinQrPhase.loading => i18n('qr_loading'),
                DouyinQrPhase.waiting => null,
                DouyinQrPhase.scanned => i18n('qr_scanned'),
                DouyinQrPhase.verifying => i18n('account_verifying'),
                DouyinQrPhase.done => i18n('account_login_verified'),
                DouyinQrPhase.expired => i18n('qr_expired'),
                DouyinQrPhase.failed => i18n(_errorKey == 'qr_load_failed' ? 'qr_load_failed' : 'account_qr_stopped'),
              },
              actionLabel: InAppWeb.available ? i18n(retry ? 'retry' : 'refresh_qr') : null,
              actionKey: ValueKey(retry ? 'douyin-qr-retry' : 'douyin-qr-refresh'),
              onAction: InAppWeb.available ? () => unawaited(_reload()) : null,
            ),
          ),
          const SizedBox(height: 16),
          Center(
            child: Container(
              key: const ValueKey('douyin-qr-message'),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: scanned ? scheme.primary.withValues(alpha: 0.1) : null,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(scanned ? AppIcons.qrScanned : AppIcons.qrCode, size: 18, color: msgColor),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      statusText,
                      style: context.textStyles.t13.copyWith(
                        color: msgColor,
                        fontWeight: scanned ? FontWeight.w600 : FontWeight.w400,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (InAppWeb.available) ...[
            const SizedBox(height: 20),
            Center(
              child: FilledButton.tonalIcon(
                key: const ValueKey('douyin-qr-refresh-button'),
                onPressed: () => unawaited(_reload()),
                icon: const Icon(AppIcons.qrCardRefresh, size: 18),
                label: Text(i18n('refresh_qr')),
              ),
            ),
          ],
          const SizedBox(height: 24),
          Text(
            i18n('account_qr_cannot_scan'),
            textAlign: TextAlign.center,
            style: context.textStyles.t12.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              if (InAppWeb.available)
                TextButton.icon(
                  key: const ValueKey('douyin-qr-show-web'),
                  onPressed: () => setState(() => _showWeb = true),
                  icon: const Icon(AppIcons.webLogin, size: 18),
                  label: Text(i18n('account_qr_show_web')),
                ),
              TextButton.icon(
                key: const ValueKey('douyin-qr-paste-cookie'),
                onPressed: () => unawaited(
                  openSettingsDestination<void>(
                    context,
                    RoutePath.kSettingsAccount,
                    arguments: SiteIds.douyin,
                    replace: true,
                  ),
                ),
                icon: const Icon(AppIcons.pasteText, size: 18),
                label: Text(i18n('account_paste_cookie')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final name = platformName(SiteIds.douyin);
    return Scaffold(
      appBar: settingsPageAppBar(
        context,
        title: i18n('account_qr_login_title', args: {'name': name}),
        onBack: widget.onBack,
        actions: [
          if (_showWeb) ...[
            TextButton(
              key: const ValueKey('douyin-qr-back-to-qr'),
              onPressed: () => setState(() => _showWeb = false),
              child: Text(i18n('account_qr_back_to_qr')),
            ),
            TextButton(
              key: const ValueKey('douyin-web-login-done'),
              onPressed: () => unawaited(_checkCookies(manual: true)),
              child: Text(i18n('account_web_login_done')),
            ),
          ],
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (InAppWeb.available)
            ExcludeFocus(
              excluding: !_showWeb,
              child: FutureBuilder<void>(
                future: _cleared,
                builder: (context, snapshot) => snapshot.connectionState != ConnectionState.done
                    ? const SizedBox.shrink()
                    : InAppWebView(
                        initialUrlRequest: URLRequest(url: WebUri.uri(_loginUri)),
                        initialSettings: inAppWebViewSettings(desktopSite: true),
                        initialUserScripts: UnmodifiableListView([
                          UserScript(
                            source: douyinQrBridgeScript,
                            injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
                          ),
                        ]),
                        onWebViewCreated: (controller) {
                          _web = controller;
                          controller.addJavaScriptHandler(
                            handlerName: 'douyinQrBridge',
                            callback: (List<dynamic> args) {
                              _onBridgeEvent(args);
                              return null;
                            },
                          );
                        },
                        shouldOverrideUrlLoading: (controller, action) async => isWebPage(action.request.url?.uriValue)
                            ? NavigationActionPolicy.ALLOW
                            : NavigationActionPolicy.CANCEL,
                        onReceivedServerTrustAuthRequest: (controller, challenge) async =>
                            ServerTrustAuthResponse(action: ServerTrustAuthResponseAction.CANCEL),
                        onLoadStop: (controller, url) {
                          unawaited(_fit());
                          unawaited(_checkCookies(manual: false));
                        },
                        onUpdateVisitedHistory: (controller, url, isReload) => unawaited(_checkCookies(manual: false)),
                        onReceivedError: (controller, request, error) {
                          if ((request.isForMainFrame ?? false) && mounted && _qrBytes == null && _qrUrl == null) {
                            setState(() {
                              _phase = DouyinQrPhase.failed;
                              _errorKey = 'qr_load_failed';
                            });
                          }
                        },
                      ),
              ),
            ),
          if (!_showWeb) _buildQrOverlay(context, name),
        ],
      ),
    );
  }
}
