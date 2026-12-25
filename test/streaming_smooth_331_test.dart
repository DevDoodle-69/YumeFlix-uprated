import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/features/player/domain/buffering_policy.dart';
import 'package:yumeflix/features/player/domain/chunk_engine.dart';

void main() {
  group('3.3.2 hybrid: direct-file chunks + correct HLS read-ahead', () {
    test('chunk engine applies to direct files and HLS VOD', () {
      expect(chunkEngineApplies(SourceKind.directFile), isTrue);
      // 3.3.1 bypassed HLS after racing; 3.3.2 fixes the proxy causes
      // (byte-range whole-file serving, duplicate-URI collapse) and
      // restores background preloading.
      expect(chunkEngineApplies(SourceKind.hls), isTrue);
      expect(chunkEngineApplies(SourceKind.live), isFalse);
      expect(chunkEngineApplies(SourceKind.dash), isFalse);
    });

    test('classify still recognises HLS for direct handling', () {
      expect(
        classifySource('https://cdn.example.com/v/index.m3u8', isLive: false),
        SourceKind.hls,
      );
    });
  });

  group('3.3.1 catch-up detector', () {
    test('racing position over 2s window is caught', () {
      expect(
        isCatchUpFastForward(
          positionAdvance: const Duration(seconds: 4),
          wallElapsed: const Duration(seconds: 2),
          speed: 1.0,
        ),
        isTrue,
      );
    });

    test('normal 1x advance is not caught', () {
      expect(
        isCatchUpFastForward(
          positionAdvance: const Duration(seconds: 2),
          wallElapsed: const Duration(seconds: 2),
          speed: 1.0,
        ),
        isFalse,
      );
    });

    test('deliberate speed above 1x is not caught', () {
      expect(
        isCatchUpFastForward(
          positionAdvance: const Duration(seconds: 4),
          wallElapsed: const Duration(seconds: 2),
          speed: 2.0,
        ),
        isFalse,
      );
    });
  });
}
