import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/features/player/domain/buffering_policy.dart';

void main() {
  group('buffer gate thresholds (3.4.3 SkyStream 1s start)', () {
    test('initial gate holds below 1s ahead, releases at it', () {
      expect(
        bufferGateReleases(
          phase: BufferGatePhase.initial,
          ahead: const Duration(milliseconds: 500),
          waited: const Duration(seconds: 3),
        ),
        isFalse,
      );
      expect(
        bufferGateReleases(
          phase: BufferGatePhase.initial,
          ahead: const Duration(seconds: 1),
          waited: const Duration(seconds: 3),
        ),
        isTrue,
      );
    });

    test('rebuffer threshold is higher than start (hysteresis)', () {
      expect(kBufferAfterRebuffer, greaterThan(kBufferForPlayback));
      // 2s ahead would start playback fresh, but not resume after stall.
      expect(
        bufferGateReleases(
          phase: BufferGatePhase.rebuffer,
          ahead: const Duration(seconds: 2),
          waited: const Duration(seconds: 3),
        ),
        isFalse,
      );
      expect(
        bufferGateReleases(
          phase: BufferGatePhase.rebuffer,
          ahead: const Duration(seconds: 3),
          waited: const Duration(seconds: 3),
        ),
        isTrue,
      );
    });

    test('ceiling releases a source too slow to ever reach threshold', () {
      expect(
        bufferGateReleases(
          phase: BufferGatePhase.initial,
          ahead: const Duration(seconds: 2),
          waited: kInitialBufferCeiling,
        ),
        isTrue,
      );
      expect(
        bufferGateReleases(
          phase: BufferGatePhase.rebuffer,
          ahead: Duration.zero,
          waited: kRebufferCeiling,
        ),
        isTrue,
      );
    });

    test('unknown ahead releases after grace, never holds forever', () {
      expect(
        bufferGateReleases(
          phase: BufferGatePhase.initial,
          ahead: null,
          waited: const Duration(seconds: 2),
        ),
        isFalse,
      );
      expect(
        bufferGateReleases(
          phase: BufferGatePhase.initial,
          ahead: null,
          waited: kUnknownBufferGrace,
        ),
        isTrue,
      );
    });

    test('near the end, everything-left-buffered releases', () {
      expect(
        bufferGateReleases(
          phase: BufferGatePhase.initial,
          ahead: const Duration(seconds: 4),
          waited: const Duration(seconds: 1),
          remaining: const Duration(seconds: 4),
        ),
        isTrue,
      );
    });

    test('percent is honest and clamped', () {
      expect(
        bufferGatePercent(
          phase: BufferGatePhase.initial,
          ahead: const Duration(milliseconds: 500),
        ),
        50,
      );
      expect(
        bufferGatePercent(phase: BufferGatePhase.initial, ahead: null),
        isNull,
      );
      expect(
        bufferGatePercent(
          phase: BufferGatePhase.rebuffer,
          ahead: const Duration(minutes: 2),
        ),
        100,
      );
    });
  });

  group('catch-up fast-forward detector', () {
    test('position racing ahead of wall time at 1x is caught', () {
      expect(
        isCatchUpFastForward(
          positionAdvance: const Duration(seconds: 8),
          wallElapsed: const Duration(seconds: 4),
          speed: 1.0,
        ),
        isTrue,
      );
    });

    test('normal playback and deliberate speed are not caught', () {
      expect(
        isCatchUpFastForward(
          positionAdvance: const Duration(seconds: 4),
          wallElapsed: const Duration(seconds: 4),
          speed: 1.0,
        ),
        isFalse,
      );
      expect(
        isCatchUpFastForward(
          positionAdvance: const Duration(seconds: 8),
          wallElapsed: const Duration(seconds: 4),
          speed: 2.0,
        ),
        isFalse,
      );
    });

    test('short windows prove nothing', () {
      expect(
        isCatchUpFastForward(
          positionAdvance: const Duration(seconds: 2),
          wallElapsed: const Duration(seconds: 1),
          speed: 1.0,
        ),
        isFalse,
      );
    });
  });

  group('buffer-health step-down', () {
    test('collapsing buffer on an old-enough attempt steps down', () {
      expect(
        bufferHealthWantsStepDown(
          ahead: const Duration(seconds: 2),
          attemptAge: const Duration(seconds: 40),
          isLive: false,
        ),
        isTrue,
      );
    });

    test('opening seconds, healthy buffer, live and unknown do not', () {
      expect(
        bufferHealthWantsStepDown(
          ahead: const Duration(seconds: 2),
          attemptAge: const Duration(seconds: 5),
          isLive: false,
        ),
        isFalse,
      );
      expect(
        bufferHealthWantsStepDown(
          ahead: const Duration(seconds: 30),
          attemptAge: const Duration(seconds: 40),
          isLive: false,
        ),
        isFalse,
      );
      expect(
        bufferHealthWantsStepDown(
          ahead: const Duration(seconds: 1),
          attemptAge: const Duration(seconds: 40),
          isLive: true,
        ),
        isFalse,
      );
      expect(
        bufferHealthWantsStepDown(
          ahead: null,
          attemptAge: const Duration(seconds: 40),
          isLive: false,
        ),
        isFalse,
      );
    });
  });
}
