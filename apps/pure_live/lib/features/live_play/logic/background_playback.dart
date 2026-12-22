import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:live_player/live_player.dart';
import 'package:live_store/live_store.dart';
import 'package:pure_live/features/live_play/logic/room_controller.dart';

/// Lean TV-only lifecycle pause/resume policy (no audio_service / PiP).
final class RoomBackgroundPolicy with WidgetsBindingObserver {
  /// Creates the policy for [controller].
  new({required this.controller, required this.settings});

  /// The live room controller.
  final LiveRoomController controller;

  /// App settings.
  final SettingsStore settings;

  bool _started = false;
  bool _pausedByBackground = false;

  /// Starts observing app lifecycle changes.
  void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
  }

  /// Stops observing lifecycle changes.
  void dispose() {
    if (!_started) return;
    _started = false;
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_started) return;
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      if (controller.stage == RoomStage.playing && controller.session.state.status != PlaybackStatus.paused) {
        _pausedByBackground = true;
        unawaited(controller.session.pause());
      }
    } else if (state == AppLifecycleState.resumed && _pausedByBackground) {
      _pausedByBackground = false;
      unawaited(controller.session.resume());
    }
  }
}
