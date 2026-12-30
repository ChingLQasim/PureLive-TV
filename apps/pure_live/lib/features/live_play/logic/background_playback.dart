import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:live_player/live_player.dart';
import 'package:live_store/live_store.dart';
import 'package:pure_live/features/live_play/logic/room_controller.dart';
import 'package:pure_live/shared/audio/audio_focus.dart';

/// Lean TV-only lifecycle pause/resume policy (no audio_service / PiP).
final class RoomBackgroundPolicy with WidgetsBindingObserver {
  /// Creates the policy for [controller].
  new({required this.controller, required this.settings, this.audioFocus, this.onLifecycleChanged});

  /// The live room controller.
  final LiveRoomController controller;

  /// App settings.
  final SettingsStore settings;

  /// Optional audio focus coordinator owning pause-until-interruption-ends state.
  final RoomAudioFocus? audioFocus;

  /// Optional callback fired on lifecycle transitions (e.g. to sync auto-switch).
  final VoidCallback? onLifecycleChanged;

  bool _started = false;
  bool _foreground = true;
  bool _away = false;
  bool _pausedByBackground = false;
  bool _suspendedDanmaku = false;

  /// Whether the app is currently in the foreground.
  bool get isForeground => _foreground;

  bool _mayAutoStart() => _foreground;

  /// Starts observing app lifecycle changes.
  void start() {
    if (_started) return;
    _started = true;
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    _away = !_foreground;
    controller.mayAutoStart = _mayAutoStart;
    WidgetsBinding.instance.addObserver(this);
  }

  /// Stops observing lifecycle changes.
  void dispose() {
    if (!_started) return;
    _started = false;
    if (identical(controller.mayAutoStart, _mayAutoStart)) {
      controller.mayAutoStart = null;
    }
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_started) return;
    _foreground = state == AppLifecycleState.resumed;
    onLifecycleChanged?.call();
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      if (_away) return;
      _away = true;
      if (!controller.interruptionHeld && !controller.isDisposed) {
        _suspendedDanmaku = true;
        unawaited(controller.setDanmakuSuspended(suspended: true));
        final status = controller.session.state.status;
        final active =
            status == PlaybackStatus.opening || status == PlaybackStatus.buffering || status == PlaybackStatus.playing;
        if (controller.stage == RoomStage.playing && active) {
          _pausedByBackground = true;
          unawaited(controller.session.pause());
        }
      }
    } else if (state == AppLifecycleState.resumed) {
      _away = false;
      if (_suspendedDanmaku) {
        _suspendedDanmaku = false;
        if (!controller.isDisposed && !controller.interruptionHeld) {
          unawaited(controller.setDanmakuSuspended(suspended: false));
        }
      }
      final shouldStart = controller.takeStartWhenBack();
      final pausedByBg = _pausedByBackground;
      _pausedByBackground = false;
      if (controller.isDisposed || controller.sleepTimerFinished || controller.interruptionHeld) {
        return;
      }
      if (shouldStart) {
        unawaited(controller.load());
      } else if (pausedByBg &&
          controller.stage == RoomStage.playing &&
          controller.session.state.status == PlaybackStatus.paused &&
          !(audioFocus?.pausedUntilInterruptionEnds ?? false)) {
        unawaited(controller.session.resume());
      }
    }
  }
}
