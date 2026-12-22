import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:live_store/live_store.dart';

/// Android TV-only edition: always uses the TV interface.
enum UiMode {
  /// Always TV.
  auto,

  /// Retained enum value for setting parser compatibility.
  phone,

  /// Always TV.
  tv;

  /// Parses [Settings.uiMode]; always treated as TV at runtime.
  static UiMode parse(String value) => tv;

  /// Always returns true in the TV-only edition.
  bool showsTv({required bool television}) => true;
}

/// Always reports television mode in the TV-only edition.
abstract final class TvDevice {
  static final _answer = ValueNotifier<bool?>(true);

  /// Change notifier retained for callers.
  static ValueListenable<bool?> get changes => _answer;

  /// Always true.
  static bool get isTelevision => true;

  /// Test hook.
  @visibleForTesting
  static bool? get debugTelevision => _answer.value;

  /// Test hook.
  @visibleForTesting
  static set debugTelevision(bool? value) => _answer.value = value ?? true;

  /// No-op returning true on TV-only edition.
  static Future<bool> detect({MethodChannel channel = const MethodChannel('pure_live/app')}) => Future.value(true);
}

/// Always true in the Android TV-only edition.
final Provider<bool> televisionDeviceProvider = Provider((ref) => true);

/// Always true in the Android TV-only edition.
bool showsTvInterface(SettingsStore settings, {required bool television}) => true;
