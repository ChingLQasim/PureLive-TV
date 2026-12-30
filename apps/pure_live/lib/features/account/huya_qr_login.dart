import 'dart:async';
import 'dart:developer';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:live_core/live_core.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pure_live/features/account/account_services.dart';
import 'package:pure_live/features/account/account_state.dart';
import 'package:pure_live/i18n/i18n.dart';
import 'package:pure_live/routes/app_navigator.dart';
import 'package:pure_live/routes/route_path.dart';
import 'package:pure_live/shared/rooms/room_texts.dart';
import 'package:pure_live/shared/settings/settings_content_navigation.dart';

/// Phase of the Huya pure HTTP QR login flow.
enum HuyaQrPhase {
  /// Fetching a new QR code.
  loading,

  /// Showing the QR code, waiting for scan.
  waiting,

  /// Scanned; confirm sign-in on the phone.
  scanned,

  /// Confirmed; persisting the cookie.
  verifying,

  /// Signed in and stored.
  done,

  /// Expired or cancelled; refresh to get a new code.
  expired,

  /// Stopped by an error ([HuyaQrLogin.errorKey]).
  failed,
}

/// Pure HTTP QR login controller for Huya (`udblgn.huya.com`).
final class HuyaQrLogin extends ChangeNotifier {
  /// Creates the flow; `complete` persists the cookie and returns null or an
  /// error translation key.
  new({
    required this._api,
    required this._complete,
    required this._notice,
    this.interval = const Duration(milliseconds: 2500),
    this.maxFailures = 3,
  });

  final HuyaQrApi _api;
  final Future<String?> Function(String cookie) _complete;
  final void Function(String key) _notice;

  /// Delay between status polls.
  final Duration interval;

  /// Consecutive poll failures before stopping.
  final int maxFailures;

  HuyaQrPhase _phase = HuyaQrPhase.loading;
  Uint8List? _imageBytes;
  String? _qrId;
  String _sessionCookie = '';
  String _errorKey = 'qr_load_failed';
  Timer? _timer;
  int _generation = 0;
  int _failures = 0;
  bool _closed = false;

  /// Current phase.
  HuyaQrPhase get phase => _phase;

  /// Raw PNG bytes of the active QR code.
  Uint8List? get imageBytes => _imageBytes;

  /// Error translation key when [phase] is [HuyaQrPhase.failed].
  String get errorKey => _errorKey;

  void _set(HuyaQrPhase phase) {
    if (_closed) return;
    _phase = phase;
    notifyListeners();
  }

  /// Requests a new QR code and begins polling.
  Future<void> load() async {
    if (_closed) return;
    final generation = ++_generation;
    _timer?.cancel();
    _failures = 0;
    _qrId = null;
    _sessionCookie = '';
    _imageBytes = null;
    _set(HuyaQrPhase.loading);
    try {
      final code = await _api.qrCode();
      if (_closed || generation != _generation) return;
      _qrId = code.qrId;
      _sessionCookie = code.sessionCookie;
      _imageBytes = code.imageBytes;
      _set(HuyaQrPhase.waiting);
      _schedule(generation);
    } on Object catch (error, stack) {
      if (_closed || generation != _generation) return;
      log('Huya QR code failed', name: 'AccountPage', error: error, stackTrace: stack);
      _fail('qr_load_failed');
    }
  }

  void _schedule(int generation) {
    _timer?.cancel();
    final factor = _failures <= 0 ? 1 : (_failures + 1).clamp(2, 4);
    _timer = Timer(interval * factor, () => unawaited(_poll(generation)));
  }

  Future<void> _poll(int generation) async {
    final qrId = _qrId;
    if (_closed || generation != _generation || qrId == null) return;
    try {
      final answer = await _api.qrPoll(qrId: qrId, sessionCookie: _sessionCookie);
      if (_closed || generation != _generation) return;
      _failures = 0;
      switch (answer.state) {
        case HuyaQrState.waiting:
          if (_phase != HuyaQrPhase.waiting) _set(HuyaQrPhase.waiting);
          _schedule(generation);
        case HuyaQrState.scanned:
          if (_phase != HuyaQrPhase.scanned) _set(HuyaQrPhase.scanned);
          _schedule(generation);
        case HuyaQrState.expired:
          _qrId = null;
          _set(HuyaQrPhase.expired);
        case HuyaQrState.confirmed:
          _qrId = null;
          _set(HuyaQrPhase.verifying);
          String? refused;
          try {
            refused = await _complete(answer.cookie ?? '');
          } on Object catch (error, stack) {
            log('Huya QR login completion failed', name: 'AccountPage', error: error, stackTrace: stack);
            refused = secretSaveFailedKey;
          }
          if (_closed || generation != _generation) return;
          if (refused == null) {
            _set(HuyaQrPhase.done);
          } else {
            _fail(refused, notify: false);
          }
      }
    } on ApiChanged catch (error) {
      if (_closed || generation != _generation) return;
      log('Huya QR poll changed: $error', name: 'AccountPage');
      _fail('qr_poll_failed');
    } on Object catch (error) {
      if (_closed || generation != _generation) return;
      log('Huya QR poll failed: $error', name: 'AccountPage');
      _failures++;
      if (_failures == 1) _notice('qr_poll_failed');
      if (_failures >= maxFailures) {
        _fail('qr_poll_failed', notify: false);
      } else {
        _schedule(generation);
      }
    }
  }

  void _fail(String key, {bool notify = true}) {
    _timer?.cancel();
    _qrId = null;
    _errorKey = key;
    _set(HuyaQrPhase.failed);
    if (notify) _notice(key);
  }

  @override
  void dispose() {
    _closed = true;
    _generation++;
    _timer?.cancel();
    super.dispose();
  }
}

/// Pure TV-friendly QR login page for Huya (no WebView needed).
class HuyaQrLoginView extends ConsumerStatefulWidget {
  /// Creates the page.
  const new({this.onBack, super.key});

  /// Returns to the settings overview when embedded.
  final VoidCallback? onBack;

  @override
  ConsumerState<HuyaQrLoginView> createState() => _HuyaQrLoginViewState();
}

class _HuyaQrLoginViewState extends ConsumerState<HuyaQrLoginView> {
  late final AccountActions _actions = ref.read(accountActionsProvider);
  late final HuyaQrLogin _login = HuyaQrLogin(
    api: ref.read(huyaQrApiProvider),
    complete: _complete,
    notice: (key) => AppNavigator.toast(i18n(key)),
  );

  @override
  void initState() {
    super.initState();
    unawaited(_login.load());
  }

  @override
  void dispose() {
    _login.dispose();
    super.dispose();
  }

  Future<String?> _complete(String cookie) async {
    final value = cleanPastedCookie(cookie);
    if (value.isEmpty) return 'qr_cookie_missing';
    await _actions.save(SiteIds.huya, value);
    final uid = HuyaApi.viewerUidFromCookie(value);
    AppNavigator.toast(
      uid == null ? i18n('cookie_saved_local') : i18n('account_status_huya_uid', args: {'uid': '$uid'}),
    );
    if (mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).maybePop(true);
      });
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final name = platformName(SiteIds.huya);
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: settingsPageAppBar(
        context,
        title: i18n('account_qr_login_title', args: {'name': name}),
        onBack: widget.onBack,
      ),
      body: ListView(
        key: const ValueKey('huya-qr-scroll-view'),
        padding: const EdgeInsets.fromLTRB(AppSpacing.md, AppSpacing.lg, AppSpacing.md, AppSpacing.xxl),
        children: [
          ReadableContent(
            child: ListenableBuilder(
              listenable: _login,
              builder: (context, _) => _HuyaQrCard(login: _login, size: 220),
            ),
          ),
          const SizedBox(height: 16),
          Center(
            child: ListenableBuilder(
              listenable: _login,
              builder: (context, _) => _HuyaQrMessage(login: _login, name: name),
            ),
          ),
          const SizedBox(height: 20),
          Center(
            child: FilledButton.tonalIcon(
              key: const ValueKey('huya-qr-refresh-button'),
              onPressed: () => unawaited(_login.load()),
              icon: const Icon(AppIcons.qrCardRefresh, size: 18),
              label: Text(i18n('refresh_qr')),
            ),
          ),
          const SizedBox(height: 24),
          Text(
            i18n('account_qr_cannot_scan'),
            textAlign: TextAlign.center,
            style: context.textStyles.t12.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          Center(
            child: TextButton.icon(
              key: const ValueKey('huya-qr-paste-cookie'),
              onPressed: () => unawaited(
                openSettingsDestination<void>(
                  context,
                  RoutePath.kSettingsAccount,
                  arguments: SiteIds.huya,
                  replace: true,
                ),
              ),
              icon: const Icon(AppIcons.pasteText, size: 18),
              label: Text(i18n('account_paste_cookie')),
            ),
          ),
        ],
      ),
    );
  }
}

class _HuyaQrCard extends StatelessWidget {
  const new({required this.login, required this.size});

  final HuyaQrLogin login;
  final double size;

  @override
  Widget build(BuildContext context) {
    final retry = login.phase == HuyaQrPhase.failed;
    return QrCodeCard(
      key: const ValueKey('huya-qr-card'),
      imageBytes: login.imageBytes,
      size: size,
      status: switch (login.phase) {
        HuyaQrPhase.loading => QrCodeStatus.loading,
        HuyaQrPhase.waiting => QrCodeStatus.ready,
        HuyaQrPhase.scanned => QrCodeStatus.scanned,
        HuyaQrPhase.expired => QrCodeStatus.expired,
        HuyaQrPhase.failed => QrCodeStatus.failed,
        HuyaQrPhase.verifying => QrCodeStatus.working,
        HuyaQrPhase.done => QrCodeStatus.done,
      },
      message: switch (login.phase) {
        HuyaQrPhase.loading => i18n('qr_loading'),
        HuyaQrPhase.waiting => null,
        HuyaQrPhase.scanned => i18n('qr_scanned'),
        HuyaQrPhase.expired => i18n('qr_expired'),
        HuyaQrPhase.failed => i18n(login.errorKey == 'qr_load_failed' ? 'qr_load_failed' : 'account_qr_stopped'),
        HuyaQrPhase.verifying => i18n('account_verifying'),
        HuyaQrPhase.done => i18n('account_login_verified'),
      },
      actionLabel: i18n(retry ? 'retry' : 'refresh_qr'),
      actionKey: ValueKey(retry ? 'huya-qr-retry' : 'huya-qr-refresh'),
      onAction: () => unawaited(login.load()),
    );
  }
}

class _HuyaQrMessage extends StatelessWidget {
  const new({required this.login, required this.name});

  final HuyaQrLogin login;
  final String name;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final phase = login.phase;
    final scanned = phase == HuyaQrPhase.scanned;
    final text = switch (phase) {
      HuyaQrPhase.loading => i18n('qr_loading'),
      HuyaQrPhase.waiting => i18n('account_qr_waiting_scan', args: {'name': name}),
      HuyaQrPhase.scanned => i18n('qr_scanned_confirm'),
      HuyaQrPhase.expired => i18n('qr_expired_hint'),
      HuyaQrPhase.failed => i18n(login.errorKey),
      HuyaQrPhase.verifying => i18n('account_verifying'),
      HuyaQrPhase.done => i18n('account_login_verified'),
    };
    final color = scanned ? scheme.primary : scheme.onSurfaceVariant;
    return Container(
      key: const ValueKey('huya-qr-message'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: scanned ? scheme.primary.withValues(alpha: 0.1) : null,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(scanned ? AppIcons.qrScanned : AppIcons.qrCode, size: 18, color: color),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              text,
              style: context.textStyles.t13.copyWith(
                color: color,
                fontWeight: scanned ? FontWeight.w600 : FontWeight.w400,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
