import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/providers/device_info_provider.dart';
import 'package:yumeflix/features/player/domain/buffering_policy.dart';
import 'package:yumeflix/features/player/domain/network_buffer.dart';

void main() {
  group('3.4.3 SkyStream read-ahead sizing', () {
    test('about three minutes at 1080p bitrate', () {
      // 8 Mbit/s * 180 s / 8 = 180 MB, within standard tier cap.
      expect(
        skyStreamReadAheadMb(bitrateBps: 8000000, tier: DeviceTier.standard),
        inInclusiveRange(170, 190),
      );
    });
    test('one minute on mobile data', () {
      expect(
        skyStreamReadAheadMb(
          bitrateBps: 8000000,
          tier: DeviceTier.standard,
          mobileData: true,
        ),
        64, // 60 MB computed, floored at 64
      );
    });
    test('very high bitrate capped by tier memory', () {
      expect(
        skyStreamReadAheadMb(bitrateBps: 40000000, tier: DeviceTier.low),
        maxNetworkBufferMb(DeviceTier.low),
      );
      expect(
        skyStreamReadAheadMb(bitrateBps: 40000000, tier: DeviceTier.high),
        maxNetworkBufferMb(DeviceTier.high),
      );
    });
    test('unknown bitrate uses tier default', () {
      expect(skyStreamReadAheadMb(bitrateBps: null, tier: DeviceTier.low), 128);
      expect(
        skyStreamReadAheadMb(bitrateBps: 0, tier: DeviceTier.standard),
        256,
      );
    });
  });

  group('3.4.3 SkyStream start thresholds', () {
    test('starts after about a second, resumes after three', () {
      expect(kBufferForPlayback, const Duration(seconds: 1));
      expect(kBufferAfterRebuffer, const Duration(seconds: 3));
      expect(kBufferAfterRebuffer, greaterThan(kBufferForPlayback));
    });
    test('gate releases at threshold and never holds past ceiling', () {
      expect(
        bufferGateReleases(
          phase: BufferGatePhase.initial,
          ahead: const Duration(seconds: 1),
          waited: Duration.zero,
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
  });
}
