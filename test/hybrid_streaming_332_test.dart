import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/providers/device_info_provider.dart';
import 'package:yumeflix/features/player/data/progressive_cache.dart';
import 'package:yumeflix/features/player/domain/chunk_engine.dart';

void main() {
  group('3.3.2 HLS media playlist parsing', () {
    const base = 'https://cdn.example/v/index.m3u8';

    test('byte-range segments keep exact slices, duplicates stay distinct', () {
      const playlist =
          '#EXTM3U\n'
          '#EXT-X-TARGETDURATION:6\n'
          '#EXT-X-MAP:URI="init.mp4",BYTERANGE="100@0"\n'
          '#EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x1234\n'
          '#EXTINF:6.0,\n'
          '#EXT-X-BYTERANGE:1000@100\n'
          'movie.mp4\n'
          '#EXTINF:6.0,\n'
          '#EXT-X-BYTERANGE:1000\n'
          'movie.mp4\n'
          '#EXT-X-DISCONTINUITY\n'
          '#EXT-X-PROGRAM-DATE-TIME:2026-12-25T00:00:00Z\n'
          '#EXTINF:4.5,\n'
          '#EXT-X-BYTERANGE:500@2100\n'
          'movie.mp4\n'
          '#EXT-X-ENDLIST\n';
      final parsed = parseHlsMediaPlaylist(playlist, Uri.parse(base));
      expect(parsed, isNotNull);
      expect(parsed!.isVod, isTrue);
      expect(parsed.segments.length, 3);
      // Same URI three times, three different segments/slices.
      expect(parsed.segments[0].byteRange!.offset, 100);
      // Omitted offset continues from the previous segment's end.
      expect(parsed.segments[1].byteRange!.offset, 1100);
      expect(parsed.segments[2].byteRange!.offset, 2100);
      expect(parsed.resources.length, 2);
      expect(parsed.resources[0].kind, 'map');
      expect(parsed.resources[0].byteRange!.length, 100);
      expect(parsed.resources[1].kind, 'key');
    });

    test('rewrite strips byte-range tags, preserves timing verbatim', () {
      const playlist =
          '#EXTM3U\n'
          '#EXT-X-TARGETDURATION:6\n'
          '#EXT-X-MEDIA-SEQUENCE:0\n'
          '#EXT-X-MAP:URI="init.mp4",BYTERANGE="100@0"\n'
          '#EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x1234\n'
          '#EXTINF:6.0,\n'
          '#EXT-X-BYTERANGE:1000@100\n'
          'movie.mp4\n'
          '#EXT-X-DISCONTINUITY\n'
          '#EXT-X-PROGRAM-DATE-TIME:2026-12-25T00:00:00Z\n'
          '#EXTINF:6.0,\n'
          '#EXT-X-BYTERANGE:1000@1100\n'
          'movie.mp4\n'
          '#EXT-X-ENDLIST\n';
      final parsed = parseHlsMediaPlaylist(playlist, Uri.parse(base))!;
      final rewritten = rewriteHlsMediaPlaylist(
        content: playlist,
        playlistUrl: Uri.parse(base),
        parsed: parsed,
        localSegmentUrl: (i) => 'http://127.0.0.1:9/tok/seg/$i',
        localResourceUrl: (i) => 'http://127.0.0.1:9/tok/res/$i',
      );
      // Per-index segment URLs even though the URI repeats.
      expect(rewritten, contains('http://127.0.0.1:9/tok/seg/0'));
      expect(rewritten, contains('http://127.0.0.1:9/tok/seg/1'));
      expect(rewritten, isNot(contains('EXT-X-BYTERANGE')));
      expect(rewritten, isNot(contains('BYTERANGE=')));
      expect(rewritten, isNot(contains('movie.mp4')));
      // Timing/discontinuity/IV untouched.
      expect(rewritten, contains('#EXT-X-TARGETDURATION:6'));
      expect(rewritten, contains('#EXT-X-DISCONTINUITY'));
      expect(
        rewritten,
        contains('#EXT-X-PROGRAM-DATE-TIME:2026-12-25T00:00:00Z'),
      );
      expect(rewritten, contains('IV=0x1234'));
      expect(rewritten, contains('#EXTINF:6.0,'));
      expect(rewritten, contains('#EXT-X-ENDLIST'));
    });

    test('unparseable / live / missing EXTINF refused', () {
      expect(parseHlsMediaPlaylist('nope', Uri.parse(base)), isNull);
      expect(
        parseHlsMediaPlaylist(
          '#EXTM3U\nseg0.ts\n#EXT-X-ENDLIST\n',
          Uri.parse(base),
        ),
        isNull,
      );
      final live = parseHlsMediaPlaylist(
        '#EXTM3U\n#EXTINF:6.0,\nseg0.ts\n',
        Uri.parse(base),
      );
      expect(live!.isVod, isFalse);
    });
  });

  group('3.3.2 master variant selection', () {
    const master =
        '#EXTM3U\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\n'
        '360/index.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720\n'
        '720/index.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=1920x1080\n'
        '1080/index.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=15000000,RESOLUTION=3840x2160\n'
        '2160/index.m3u8\n';
    final parsed = parseHlsMasterPlaylist(
      master,
      Uri.parse('https://cdn.example/master.m3u8'),
    )!;

    test('throughput picks highest rung under 75% (refill outruns play)', () {
      // 10 Mbps measured -> 7.5 Mbps budget -> 1080p rung, not 2160p.
      final v = selectHlsVariant(parsed.variants, throughputBps: 10e6);
      expect(v.height, 1080);
      // 2 Mbps -> 1.5 budget -> 360p rung that can actually sustain.
      expect(selectHlsVariant(parsed.variants, throughputBps: 2e6).height, 360);
      // Huge throughput -> top rung.
      expect(
        selectHlsVariant(parsed.variants, throughputBps: 100e6).height,
        2160,
      );
    });

    test('maxHeight caps the ladder; unknown throughput is conservative', () {
      expect(
        selectHlsVariant(
          parsed.variants,
          throughputBps: 100e6,
          maxHeight: 720,
        ).height,
        720,
      );
      expect(selectHlsVariant(parsed.variants, labelHeight: 720).height, 720);
      // No measurement, no label: median rung, not the top.
      expect(selectHlsVariant(parsed.variants).height, 1080);
    });

    test('external audio rendition detected (fallback to VLC)', () {
      const withAudio =
          '#EXTM3U\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="en",URI="audio.m3u8"\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=2500000,AUDIO="a"\n'
          '720/index.m3u8\n';
      final m = parseHlsMasterPlaylist(
        withAudio,
        Uri.parse('https://cdn.example/master.m3u8'),
      )!;
      expect(m.hasExternalAudio, isTrue);
    });
  });

  group('3.3.2 read-ahead scheduling', () {
    final durations = List<Duration>.filled(40, const Duration(seconds: 6));

    test('targets 60/90/120 by tier, parallel capped at 3', () {
      expect(readAheadTargetFor(DeviceTier.low).inSeconds, 60);
      expect(readAheadTargetFor(DeviceTier.standard).inSeconds, 90);
      expect(readAheadTargetFor(DeviceTier.high).inSeconds, 120);
      expect(kHlsMaxConnections, 3);
    });

    test('fills in-order to target then idles; refills as playhead moves', () {
      int? next(Set<int> have, Set<int> inFlight, int playhead) =>
          nextHlsPrefetchSegment(
            durations: durations,
            playheadSegment: playhead,
            have: have,
            inFlight: inFlight,
            targetAhead: const Duration(seconds: 90),
            cachedBytes: 0,
            capBytes: 1 << 30,
          );
      expect(next(<int>{}, <int>{}, 0), 0);
      // 15 segments x 6s = 90s ahead: window full, idle.
      final have = <int>{for (var i = 0; i < 15; i++) i};
      expect(next(have, <int>{}, 0), isNull);
      // Playhead advanced 5 segments: refill from segment 15.
      expect(next(have, <int>{}, 5), 15);
      // Hole at playhead is fetched first regardless of cap.
      expect(
        nextHlsPrefetchSegment(
          durations: durations,
          playheadSegment: 20,
          have: have,
          inFlight: <int>{},
          targetAhead: const Duration(seconds: 90),
          cachedBytes: 1 << 30,
          capBytes: 1,
        ),
        20,
      );
    });

    test('ahead is contiguous playable time minus played part', () {
      final have = <int>{0, 1, 2, 4}; // hole at 3
      expect(
        hlsAheadDuration(
          durations: durations,
          position: const Duration(seconds: 3),
          have: have,
        ),
        const Duration(seconds: 15),
      );
      expect(
        hlsAheadDuration(
          durations: durations,
          position: const Duration(seconds: 20),
          have: have,
        ),
        Duration.zero,
      );
    });
  });

  group('3.3.2 HLS cache integration (local origin)', () {
    late HttpServer origin;
    late Directory tempRoot;
    // One underlying file, byte i = i % 251; segments are slices of it.
    final payload = Uint8List.fromList(
      List<int>.generate(300000, (i) => i % 251),
    );
    var segmentRangeRequests = 0;

    setUp(() async {
      segmentRangeRequests = 0;
      tempRoot = await Directory.systemTemp.createTemp('hls332_');
      origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      origin.listen((request) async {
        final path = request.uri.path;
        if (path == '/master.m3u8') {
          request.response.add(
            utf8.encode(
              '#EXTM3U\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\n'
              '360/index.m3u8\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=1920x1080\n'
              '1080/index.m3u8\n',
            ),
          );
        } else if (path.endsWith('/index.m3u8')) {
          final b = StringBuffer()
            ..writeln('#EXTM3U')
            ..writeln('#EXT-X-TARGETDURATION:6')
            ..writeln('#EXT-X-MAP:URI="/init.mp4",BYTERANGE="100@0"')
            ..writeln('#EXT-X-KEY:METHOD=AES-128,URI="/key.bin"');
          for (var i = 0; i < 20; i++) {
            b
              ..writeln('#EXTINF:6.0,')
              ..writeln('#EXT-X-BYTERANGE:10000@${100 + i * 10000}')
              ..writeln('/movie.mp4');
          }
          b.writeln('#EXT-X-ENDLIST');
          request.response.add(utf8.encode(b.toString()));
        } else if (path == '/key.bin') {
          request.response.add(Uint8List.fromList(List<int>.filled(16, 7)));
        } else {
          // /movie.mp4 and /init.mp4: honour Range exactly.
          final range = parseRangeHeader(
            request.headers.value(HttpHeaders.rangeHeader),
            payload.length,
          );
          if (range != null) {
            segmentRangeRequests++;
            request.response
              ..statusCode = HttpStatus.partialContent
              ..headers.set(
                HttpHeaders.contentRangeHeader,
                'bytes ${range.start}-${range.end}/${payload.length}',
              )
              ..headers.contentLength = range.end - range.start + 1
              ..add(Uint8List.sublistView(payload, range.start, range.end + 1));
          } else {
            request.response
              ..headers.contentLength = payload.length
              ..add(payload);
          }
        }
        await request.response.close();
      });
    });

    tearDown(() async {
      await origin.close(force: true);
      if (tempRoot.existsSync()) await tempRoot.delete(recursive: true);
    });

    Future<({int status, List<int> bytes})> fetch(
      Uri url, {
      String? range,
    }) async {
      final client = HttpClient();
      try {
        final req = await client.getUrl(url);
        if (range != null) req.headers.set('Range', range);
        final resp = await req.close();
        final builder = BytesBuilder(copy: false);
        await for (final chunk in resp) {
          builder.add(chunk);
        }
        return (status: resp.statusCode, bytes: builder.takeBytes());
      } finally {
        client.close(force: true);
      }
    }

    test(
      'master -> variant -> exact byte-range segments, read-ahead gate',
      () async {
        final session = await ChunkCacheSession.start(
          upstream: Uri.parse('http://127.0.0.1:${origin.port}/master.m3u8'),
          headers: const {},
          kind: SourceKind.hls,
          tier: DeviceTier.standard,
          label: '1080p',
          // 10 Mbps measured -> 1080p rung under the 75% budget.
          throughputHintBps: 10e6,
          cacheRoot: tempRoot,
        );
        expect(session, isNotNull);
        expect(session!.bitrateBps, 6000000);
        final reached = await session.waitForGate(
          target: const Duration(seconds: 60),
          ceiling: const Duration(seconds: 20),
        );
        expect(reached, isTrue);
        expect(
          session.ahead,
          greaterThanOrEqualTo(const Duration(seconds: 60)),
        );
        expect(segmentRangeRequests, greaterThan(5));

        // Rewritten playlist: local per-index segments, no byte-range tags.
        final playlist = await fetch(session.localUri);
        final text = utf8.decode(playlist.bytes);
        expect(text, contains('/seg/0'));
        expect(text, contains('/res/'));
        expect(text, isNot(contains('EXT-X-BYTERANGE')));
        expect(text, isNot(contains('movie.mp4')));

        // Segment 3 is exactly payload[30100..40100), not the whole file.
        final segUri = session.localUri.replace(
          pathSegments: <String>[
            session.localUri.pathSegments.first,
            'seg',
            '3',
          ],
        );
        final seg = await fetch(segUri);
        expect(seg.status, 200);
        expect(seg.bytes, payload.sublist(30100, 40100));
        // Range within the stored slice honoured.
        final slice = await fetch(segUri, range: 'bytes=10-19');
        expect(slice.status, 206);
        expect(slice.bytes, payload.sublist(30110, 30120));

        await session.dispose();
      },
    );
  });
}
