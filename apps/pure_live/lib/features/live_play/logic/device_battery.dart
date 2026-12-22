import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The device battery level on Android via `pure_live/device_controls`.
abstract final class DeviceBattery {
  static const MethodChannel _channel = MethodChannel('pure_live/device_controls');

  /// The charge in percent, or null.
  static Future<int?> level() async {
    if (kIsWeb) return null;
    try {
      final value = await _channel.invokeMethod<int>('getBattery');
      return value == null || value < 0 || value > 100 ? null : value;
    } on Object {
      return null;
    }
  }
}
