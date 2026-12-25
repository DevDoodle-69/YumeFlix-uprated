import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/features/player/domain/chunk_engine.dart';
import 'package:yumeflix/features/player/domain/exo_routing.dart';

void main() {
  group('3.4.0 ExoPlayer HLS routing', () {
    bool applies(String url, {bool live = false, bool torrent = false, bool clearKey = false}) {
      return exoEngineApplies(
        kind: classifySource(url, isLive: live),
        uri: Uri.parse(url),
        isTorrent: torrent,
        hasClearKey: clearKey,
      );
    }

    test('VOD HLS goes to ExoPlayer', () {
      expect(applies('https://cdn.example.com/show/ep1/playlist.m3u8'), isTrue);
      expect(applies('https://cdn.example.com/master.m3u8?token=abc'), isTrue);
    });

    test('live HLS goes to ExoPlayer despite live classification', () {
      expect(
        applies('https://cdn.example.com/live/channel.m3u8', live: true),
        isTrue,
      );
    });

    test('direct files stay on libVLC chunk cache', () {
      expect(applies('https://cdn.example.com/movie.mkv'), isFalse);
      expect(applies('https://cdn.example.com/movie.mp4'), isFalse);
      expect(applies('https://cdn.example.com/download?id=42'), isFalse);
    });

    test('DASH, torrent and ClearKey stay on libVLC', () {
      expect(applies('https://cdn.example.com/manifest.mpd'), isFalse);
      expect(
        applies('https://cdn.example.com/x.m3u8', torrent: true),
        isFalse,
      );
      expect(
        applies('https://cdn.example.com/x.m3u8', clearKey: true),
        isFalse,
      );
    });

    test('marker option is stable for the Android plugin', () {
      expect(kExoEngineOption, ':yumeflix-engine=exoplayer');
    });
  });
}
