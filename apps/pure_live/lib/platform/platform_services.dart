import 'dart:async';

import 'package:pure_live/platform/display_mode.dart';

/// The refresh-rate hint of Android (`pure_live/display_mode`), for
/// live_ui's `AdaptiveRefreshRateController`; the answer updates
/// [DisplayMode.info].
Future<void> applyHighRefreshRate({required bool high}) => DisplayMode.applyHighRefreshRate(high: high);
