import 'dart:async';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:live_core/live_core.dart';
import 'package:live_media/live_media.dart';
import 'package:test/test.dart';

import 'support/synthetic_flv.dart';

/// A Douyu-like line: issued now, `expire=300`, refreshed 45 s early.
LivePlayLine _line(int serial, {Duration refreshIn = const Duration(seconds: 255)}) {
  final issued = clock.now();
  return LivePlayLine(
    'https://cdn.test/live/$serial.flv?expire=300',
    format: StreamFormat.flv,
    lineId: 'hw',
    lease: PlayLease(
      refreshAt: issued.add(refreshIn),
      expiresAt: issued.add(refreshIn + const Duration(seconds: 45)),
      cutsConnection: true,
    ),
  );
}

final class _Run {
  new(
    FakeCdn cdn, {
    LineRenewer? renew,
    Future<FlvPacketSource> Function(LivePlayLine)? open,
    Duration refreshIn = const Duration(seconds: 255),
  }) {
    splicer = FlvSplicer(
      line: _line(0, refreshIn: refreshIn),
      open: open ?? cdn.open,
      renew: renew ?? (current) async => _line(++renewals, refreshIn: refreshIn),
      emit: output.add,
      onEvent: events.add,
    );
    done = splicer.run().then((_) => finished = true);
  }

  late final FlvSplicer splicer;
  late final Future<void> done;
  final output = OutputCheck();
  final events = <SpliceEvent>[];
  int renewals = 0;
  bool finished = false;

  List<SpliceSwitched> get switches => events.whereType<SpliceSwitched>().toList();
}

final class _DelayedFirstTag implements FlvPacketSource {
  new(this._inner, this._delay);

  final FlvPacketSource _inner;
  final Duration _delay;
  bool _headerSeen = false;
  bool _delayed = false;

  @override
  Future<Uint8List?> next() async {
    final tag = await _inner.next();
    if (tag == null) return null;
    if (!_headerSeen) {
      _headerSeen = true;
      return tag;
    }
    if (!_delayed) {
      _delayed = true;
      await Future<void>.delayed(_delay);
    }
    return tag;
  }

  @override
  Future<void> cancel() => _inner.cancel();
}

// Ported from archive v4 (packages/live_media/test/flv_splicer_test.dart);
// 3.x's flv_splice_relay_test covered the same main path.
void main() {
  test('splices each renewal at the first undelivered keyframe: one timeline, no gap, no repeat', () {
    fakeAsync((async) {
      final cdn = FakeCdn(flv: const SyntheticFlv(), cutAfter: const Duration(seconds: 300));
      final run = _Run(cdn);
      async.elapse(const Duration(seconds: 700));
      unawaited(run.splicer.cancel());
      async.flushMicrotasks();

      expect(run.switches, hasLength(2));
      expect(run.switches.every((event) => !event.shifted && !event.oldEnded), isTrue);
      expect(cdn.connections, hasLength(3));
      final out = run.output;
      expect(out.videoMonotonic, isTrue);
      expect(out.audioMonotonic, isTrue);
      expect(out.repeatedVideo, 0);
      expect(out.maxVideoGap, 40, reason: 'one frame interval across both switches');
      expect(out.scripts, 1, reason: 'script tags are not repeated after a switch');
      expect(out.videoConfigs, 1, reason: 'an unchanged configuration is not re-sent');
      expect(run.splicer.line.url, contains('/live/2.flv'));
    });
  });

  test('renews at once when the old connection ends early, skipping at most one GOP', () {
    fakeAsync((async) {
      final cdn = FakeCdn(flv: const SyntheticFlv(), cutAfter: const Duration(seconds: 30));
      final run = _Run(cdn, refreshIn: const Duration(hours: 1));
      async.elapse(const Duration(seconds: 45));
      unawaited(run.splicer.cancel());
      async.flushMicrotasks();

      expect(run.switches.single.oldEnded, isTrue);
      expect(run.output.videoMonotonic, isTrue);
      expect(run.output.repeatedVideo, 0);
      expect(run.output.maxVideoGap, lessThanOrEqualTo(1000 + 40));
    });
  });

  test('keeps the old connection when a renewal fails and retries before the cut', () {
    fakeAsync((async) {
      final cdn = FakeCdn(flv: const SyntheticFlv(), cutAfter: const Duration(seconds: 300))..failing.add(1);
      final run = _Run(cdn);
      async.elapse(const Duration(seconds: 290));
      unawaited(run.splicer.cancel());
      async.flushMicrotasks();

      expect(run.events.whereType<SpliceRenewFailed>(), hasLength(1));
      expect(run.switches, hasLength(1));
      expect(run.output.maxVideoGap, 40);
    });
  });

  test('ends the output when no successor can be opened after the old connection ends', () {
    fakeAsync((async) {
      final cdn = FakeCdn(flv: const SyntheticFlv(), cutAfter: const Duration(seconds: 300));
      final run = _Run(cdn, renew: (current) async => throw const NetworkFailure('douyu', 'offline'));
      async.elapse(const Duration(seconds: 320));

      expect(run.finished, isTrue);
      expect(run.switches, isEmpty);
      expect(run.events.last, isA<SpliceEnded>());
    });
  });

  test('clears a held old keyframe when an unaligned successor switches in so video does not freeze', () {
    fakeAsync((async) {
      final cdn = FakeCdn(flv: const SyntheticFlv(), cutAfter: const Duration(seconds: 300), timelineShift: -100000)
        ..shiftFrom = 1
        ..lagMs = 200;
      var opened = 0;
      final run = _Run(
        cdn,
        open: (line) async {
          final index = opened++;
          final source = await cdn.open(line);
          return index == 1 ? _DelayedFirstTag(source, const Duration(milliseconds: 250)) : source;
        },
      );
      async.elapse(const Duration(seconds: 270));
      unawaited(run.splicer.cancel());
      async.flushMicrotasks();

      expect(run.switches, hasLength(1));
      expect(run.switches.single.shifted, isTrue);
      expect(run.switches.single.oldEnded, isFalse);
      final out = run.output;
      expect(out.videoMonotonic, isTrue);
      expect(out.repeatedVideo, 0);
      expect(out.maxVideoGap, 40, reason: 'stale held keyframe must not advance _lastVideo past the new timeline');
      expect(out.video.last, greaterThanOrEqualTo(369000), reason: 'output must keep advancing after the switch');
    });
  });
}
