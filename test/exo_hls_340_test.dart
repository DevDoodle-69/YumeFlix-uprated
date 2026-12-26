import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/features/player/domain/chunk_engine.dart';
import 'package:yumeflix/features/player/domain/exo_routing.dart';

void main() {
  group('3.4.3 SkyStream backend routing', () {
    bool applies(
      String url, {
      bool live = false,
      bool torrent = false,
      bool clearKey = false,
      bool exoFallback = false,
    }) {
      return exoEngineApplies(
        kind: classifySource(url, isLive: live),
        uri: Uri.parse(url),
        isTorrent: torrent,
        hasClearKey: clearKey,
        exoFallback: exoFallback,
      );
    }

    test('primary attempts always play on libVLC (SkyStream player)', () {
      expect(
        applies('https://cdn.example.com/show/ep1/playlist.m3u8'),
        isFalse,
      );
      expect(
        applies('https://cdn.example.com/live/channel.m3u8', live: true),
        isFalse,
      );
      expect(applies('https://cdn.example.com/movie.mkv'), isFalse);
    });

    test('ExoPlayer only retries HLS as fallback', () {
      expect(
        applies(
          'https://cdn.example.com/show/ep1/playlist.m3u8',
          exoFallback: true,
        ),
        isTrue,
      );
      expect(
        applies(
          'https://cdn.example.com/live/channel.m3u8',
          live: true,
          exoFallback: true,
        ),
        isTrue,
      );
      expect(
        applies('https://cdn.example.com/movie.mp4', exoFallback: true),
        isFalse,
      );
      expect(
        applies('https://cdn.example.com/manifest.mpd', exoFallback: true),
        isFalse,
      );
    });

    test('torrent and ClearKey never go to ExoPlayer', () {
      expect(
        applies(
          'https://cdn.example.com/x.m3u8',
          torrent: true,
          exoFallback: true,
        ),
        isFalse,
      );
      expect(
        applies(
          'https://cdn.example.com/x.m3u8',
          clearKey: true,
          exoFallback: true,
        ),
        isFalse,
      );
    });

    test('marker option is stable for the Android plugin', () {
      expect(kExoEngineOption, ':yumeflix-engine=exoplayer');
    });
  });
}
