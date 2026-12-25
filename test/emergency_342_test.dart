import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/core/providers/device_info_provider.dart';
import 'package:yumeflix/core/utils/stream_quality_sorter.dart';
import 'package:yumeflix/features/player/domain/chunk_engine.dart';
import 'package:yumeflix/features/player/domain/stream_resolver.dart';
import 'package:yumeflix/features/settings/presentation/player_settings_provider.dart';

StreamResult s(String url, String source) =>
    StreamResult(url: url, source: source, providerName: 'P');

void main() {
  group('3.4.2 sustainability ranking', () {
    test('HLS 1080 opens before huge 2160 direct', () {
      final sorted = sortStreamsByQuality([
        s('https://x/movie.mkv', '2160p · 29 GB'),
        s('https://x/a.m3u8', '1080p'),
        s('https://x/b.m3u8', '720p'),
      ], QualityPreference.q1080);
      expect(sorted.first.url, 'https://x/a.m3u8');
      expect(sorted.last.url, 'https://x/movie.mkv');
    });

    test('>4GB deprioritised even at 1080p; only option still plays', () {
      final sorted = sortStreamsByQuality([
        s('https://x/big.mkv', '1080p · 7.2 GB'),
        s('https://x/small.mkv', '720p · 900 MB'),
      ], QualityPreference.q1080);
      expect(sorted.first.url, 'https://x/small.mkv');
      final only = sortStreamsByQuality([
        s('https://x/big.mkv', '2160p · 29 GB'),
      ], QualityPreference.q1080);
      expect(only.single.url, 'https://x/big.mkv');
    });

    test('explicit 4K preference is honoured', () {
      final sorted = sortStreamsByQuality([
        s('https://x/a.m3u8', '1080p'),
        s('https://x/movie.mkv', '2160p · 29 GB'),
      ], QualityPreference.q4k);
      expect(sorted.first.url, 'https://x/movie.mkv');
    });
  });

  group('3.4.2 friendly link errors', () {
    test('timeout machinery never reaches the viewer', () {
      expect(
        friendlyStreamDetail('TimeoutException: Future not completed'),
        contains('took too long'),
      );
      expect(
        friendlyStreamDetail('Future not completed'),
        contains('took too long'),
      );
    });
    test('primary deadline is 20s', () {
      expect(kPrimaryLinksTimeout, const Duration(seconds: 20));
    });
  });

  group('3.4.2 chunk gate releases earlier', () {
    test('prebuffer targets and ceiling', () {
      expect(
        prebufferTargetFor(DeviceTier.standard),
        const Duration(seconds: 30),
      );
      expect(prebufferTargetFor(DeviceTier.low), const Duration(seconds: 20));
      expect(kChunkGateCeiling, const Duration(seconds: 15));
    });
  });
}
