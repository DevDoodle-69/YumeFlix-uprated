import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/features/player/domain/playback_recovery.dart';

void main() {
  group('pictureVerdictFor (3.0.8 black-screen fix)', () {
    PictureVerdict verdict({
      bool statsAvailable = true,
      bool hasVideoTrack = true,
      Duration advancingFor = Duration.zero,
      int displayed = 0,
      bool softwareRetryUsed = false,
    }) => pictureVerdictFor(
      statsAvailable: statsAvailable,
      hasVideoTrack: hasVideoTrack,
      advancingFor: advancingFor,
      displayed: displayed,
      softwareRetryUsed: softwareRetryUsed,
    );

    test('displayed pictures confirm immediately', () {
      expect(verdict(displayed: 1), PictureVerdict.confirmed);
    });

    test('advancing clock alone never confirms before the absent window', () {
      // The device failure: timeline advancing, zero pictures. Position
      // must not be treated as a first frame.
      expect(
        verdict(advancingFor: const Duration(seconds: 4)),
        PictureVerdict.waiting,
      );
    });

    test('zero displayed past the window retries in software once', () {
      expect(
        verdict(advancingFor: kPictureAbsentAfter),
        PictureVerdict.absentSoftwareRetry,
      );
    });

    test('second absence goes to failover, not another software retry', () {
      expect(
        verdict(
          advancingFor: const Duration(seconds: 30),
          softwareRetryUsed: true,
        ),
        PictureVerdict.absentFailover,
      );
    });

    test('audio-only media confirms without a picture', () {
      expect(
        verdict(hasVideoTrack: false, advancingFor: const Duration(seconds: 2)),
        PictureVerdict.confirmed,
      );
      expect(verdict(hasVideoTrack: false), PictureVerdict.waiting);
    });

    test('backend without counters falls back after the confirm wait', () {
      expect(
        verdict(
          statsAvailable: false,
          advancingFor: const Duration(seconds: 5),
        ),
        PictureVerdict.waiting,
      );
      expect(
        verdict(
          statsAvailable: false,
          advancingFor: kPictureFallbackConfirmAfter,
        ),
        PictureVerdict.confirmed,
      );
    });

    test('buffering time does not convict: advancing clock is the measure', () {
      // Wall time since open is irrelevant; only advancing time counts.
      expect(verdict(advancingFor: Duration.zero), PictureVerdict.waiting);
    });
  });
}
