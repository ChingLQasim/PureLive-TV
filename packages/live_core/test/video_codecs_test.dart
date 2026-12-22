import 'package:live_core/src/video_codecs.dart';
import 'package:test/test.dart';

void main() {
  group('VideoCodecs', () {
    test('of reads the setting names and the model names', () {
      expect(VideoCodecs.of('h264'), 'avc');
      expect(VideoCodecs.of('avc'), 'avc');
      expect(VideoCodecs.of('h265'), 'hevc');
      expect(VideoCodecs.of('hevc'), 'hevc');
      expect(VideoCodecs.of('av1'), 'av1');
      expect(VideoCodecs.of('vp9'), 'vp9');
      expect(VideoCodecs.of('vp8'), 'vp8');
      expect(VideoCodecs.of('auto'), isNull);
      expect(VideoCodecs.of('unknown'), isNull);
    });

    test('normalize folds case and separators, and rejects unknown names', () {
      expect(VideoCodecs.normalize('H.265'), 'hevc');
      expect(VideoCodecs.normalize(' h264 '), 'avc');
      expect(VideoCodecs.normalize('AV01'), 'av1');
      expect(VideoCodecs.normalize('VP09'), 'vp9');
      expect(VideoCodecs.normalize('avc1'), 'avc');
      expect(VideoCodecs.normalize(''), isNull);
      expect(VideoCodecs.normalize(null), isNull);
      expect(VideoCodecs.normalize('h266'), isNull);
    });

    test('matches keeps auto, ignores unknown lines, and compares real codecs', () {
      expect(VideoCodecs.matches('hevc', VideoCodecs.auto), isTrue);
      expect(VideoCodecs.matches(null, VideoCodecs.auto), isTrue);
      expect(VideoCodecs.matches('h265', VideoCodecs.h265), isTrue);
      expect(VideoCodecs.matches('H.265', VideoCodecs.h265), isTrue);
      expect(VideoCodecs.matches('h264', VideoCodecs.h265), isFalse);
      expect(VideoCodecs.matches(null, VideoCodecs.h264), isFalse);
      expect(VideoCodecs.matches('unknown', VideoCodecs.av1), isFalse);
    });

    test('knownOther only moves known codecs other than the preference', () {
      expect(VideoCodecs.knownOther('h264', VideoCodecs.auto), isFalse);
      expect(VideoCodecs.knownOther(null, VideoCodecs.h264), isFalse);
      expect(VideoCodecs.knownOther('unknown', VideoCodecs.h264), isFalse);
      expect(VideoCodecs.knownOther('hevc', VideoCodecs.h264), isTrue);
      expect(VideoCodecs.knownOther('av1', VideoCodecs.h265), isTrue);
      expect(VideoCodecs.knownOther('avc', VideoCodecs.h264), isFalse);
    });
  });
}
