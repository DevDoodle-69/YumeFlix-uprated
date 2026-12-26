import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/providers/device_info_provider.dart';
import 'package:yumeflix/features/player/domain/network_buffer.dart';
import 'package:yumeflix/features/player/domain/playback_recovery.dart';

void main() {
  group('reopen backoff (buffering crash chain)', () {
    test('first recovery is quick, later ones back off and cap', () {
      expect(reopenBackoffFor(0), const Duration(milliseconds: 400));
      expect(reopenBackoffFor(1), const Duration(milliseconds: 400));
      expect(reopenBackoffFor(2), const Duration(milliseconds: 800));
      expect(reopenBackoffFor(3), const Duration(milliseconds: 1600));
      expect(reopenBackoffFor(4), const Duration(milliseconds: 3200));
      expect(reopenBackoffFor(5), const Duration(milliseconds: 4000));
      expect(reopenBackoffFor(50), const Duration(milliseconds: 4000));
    });

    test('incident ceiling bounds every chained ladder', () {
      expect(kMaxConsecutiveRecoveries, 8);
    });
  });

  group('tier memory caps', () {
    test('a big choice cannot reserve a low-RAM TV to death', () {
      expect(maxNetworkBufferMb(DeviceTier.low), 128);
      expect(maxNetworkBufferMb(DeviceTier.standard), 256);
      expect(maxNetworkBufferMb(DeviceTier.high), 1024);
      expect(resolveNetworkBufferMb(512, DeviceTier.low), 128);
      expect(resolveNetworkBufferMb(512, DeviceTier.standard), 256);
      expect(resolveNetworkBufferMb(512, DeviceTier.high), 512);
      // Defaults unchanged.
      expect(resolveNetworkBufferMb(null, DeviceTier.low), 128);
      expect(resolveNetworkBufferMb(null, DeviceTier.standard), 256);
      expect(resolveNetworkBufferMb(null, DeviceTier.high), 512);
    });
  });
}
