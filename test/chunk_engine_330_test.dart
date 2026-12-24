import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/providers/device_info_provider.dart';
import 'package:yumeflix/features/player/data/progressive_cache.dart';
import 'package:yumeflix/features/player/domain/chunk_engine.dart';

void main() {
  group('classifySource', () {
    test('direct files, opaque CDN paths, playlists, bypasses', () {
      expect(
        classifySource('https://cdn.example/movie.mkv?token=x', isLive: false),
        SourceKind.directFile,
      );
      expect(
        classifySource('https://cdn.example/download?id=9', isLive: false),
        SourceKind.directFile,
      );
      expect(
        classifySource('https://cdn.example/v/index.m3u8', isLive: false),
        SourceKind.hls,
      );
      expect(
        classifySource('https://cdn.example/v/manifest.mpd', isLive: false),
        SourceKind.dash,
      );
      expect(
        classifySource('https://cdn.example/live.m3u8', isLive: true),
        SourceKind.live,
      );
      expect(
        classifySource('magnet:?xt=urn:btih:x', isLive: false),
        SourceKind.torrent,
      );
      expect(
        classifySource('/storage/movie.mp4', isLive: false),
        SourceKind.localFile,
      );
      expect(
        classifySource('rtsp://cam/feed', isLive: false),
        SourceKind.other,
      );
    });
  });

  group('label parsing + bitrate', () {
    test('the device-video label: Gdshine 1080p x265 Bluray', () {
      const label = '[Gdshine][1080p][x265][Bluray]';
      expect(codecFromLabel(label), LabelCodec.hevc);
      expect(heightFromLabel(label), 1080);
      final bps = estimateBitrateBps(label: label);
      // 9 Mbps base * 0.62 hevc * 1.45 bluray ≈ 8.1 Mbps.
      expect(bps, greaterThan(7e6));
      expect(bps, lessThan(9.5e6));
      expect(preferHardwareDecodeFor(label: label), isTrue);
    });

    test('size + duration beats the model', () {
      final bps = estimateBitrateBps(
        label: '1080p 2.1 GB',
        duration: const Duration(minutes: 112),
      );
      expect(bps, closeTo(2.1 * 1024 * 1024 * 1024 * 8 / (112 * 60), 1e5));
    });

    test('heights from dimensions, words; sizes with commas', () {
      expect(heightFromLabel('1920x1080 WEB-DL'), 1080);
      expect(heightFromLabel('FHD'), 1080);
      expect(heightFromLabel('4K UHD'), 2160);
      expect(sizeFromLabel('1,4 GiB'), (1.4 * 1024 * 1024 * 1024).round());
      expect(sizeFromLabel('700 MB'), 700 * 1024 * 1024);
    });

    test('x264 720p does not force hardware; 1440p does', () {
      expect(preferHardwareDecodeFor(label: '720p x264'), isFalse);
      expect(preferHardwareDecodeFor(label: '1440p x264'), isTrue);
      expect(preferHardwareDecodeFor(label: '480p x265'), isFalse);
    });
  });

  group('playability + source intelligence', () {
    test('ratio bands', () {
      expect(
        playabilityFor(throughputBps: 13e6, bitrateBps: 10e6),
        Playability.sustainable,
      );
      expect(
        playabilityFor(throughputBps: 10e6, bitrateBps: 10e6),
        Playability.marginal,
      );
      expect(
        playabilityFor(throughputBps: 5e6, bitrateBps: 10e6),
        Playability.unsustainable,
      );
      expect(
        playabilityFor(throughputBps: null, bitrateBps: 10e6),
        Playability.unknown,
      );
    });

    SourceCandidateFacts facts(
      int i, {
      SourceKind kind = SourceKind.directFile,
      double bitrate = 10e6,
      double? throughput,
      bool tried = false,
    }) => SourceCandidateFacts(
      index: i,
      kind: kind,
      bitrateBps: bitrate,
      throughputBps: throughput,
      tried: tried,
    );

    test('unsustainable current switches to sustainable alternative', () {
      final current = facts(0, throughput: 4e6);
      expect(
        betterPlayableSource(
          current: current,
          candidates: [current, facts(1, throughput: 20e6)],
        ),
        1,
      );
    });

    test('sustainable current never switches', () {
      final current = facts(0, throughput: 20e6);
      expect(
        betterPlayableSource(
          current: current,
          candidates: [current, facts(1, throughput: 40e6)],
        ),
        isNull,
      );
    });

    test('unmeasured HLS beats unmeasured same-bitrate file', () {
      final current = facts(0, throughput: 4e6);
      expect(
        betterPlayableSource(
          current: current,
          candidates: [
            current,
            facts(1),
            facts(2, kind: SourceKind.hls, bitrate: 6e6),
          ],
        ),
        2,
      );
    });

    test('tried and torrent candidates are never chosen', () {
      final current = facts(0, throughput: 4e6);
      expect(
        betterPlayableSource(
          current: current,
          candidates: [
            current,
            facts(1, throughput: 30e6, tried: true),
            facts(2, kind: SourceKind.torrent, throughput: 30e6),
          ],
        ),
        isNull,
      );
    });

    test('marginal current only switches to clearly sustainable', () {
      final current = facts(0, throughput: 10e6);
      expect(
        betterPlayableSource(
          current: current,
          candidates: [current, facts(1, throughput: 11e6)],
        ),
        isNull,
      );
      expect(
        betterPlayableSource(
          current: current,
          candidates: [current, facts(1, throughput: 20e6)],
        ),
        1,
      );
    });

    test('rankPlayableFirst bands', () {
      final ranked = rankPlayableFirst([
        facts(0, throughput: 2e6), // unsustainable
        facts(1, throughput: 20e6), // sustainable
        facts(2, kind: SourceKind.hls), // unknown adaptive
        facts(3), // unknown file
        facts(4, throughput: 10e6), // marginal
      ]);
      expect(ranked, [1, 2, 3, 4, 0]);
    });
  });

  group('chunk scheduling', () {
    const total = kChunkBytes * 100;

    test('head, tail, playhead, then sequential ahead; dedup', () {
      final scheduled = scheduleChunks(
        totalBytes: total,
        playheadByte: kChunkBytes * 10,
        have: {10, 11},
        inFlight: {12},
        windowStartChunk: 0,
        windowEndChunk: 99,
        limit: 6,
      );
      expect(scheduled, [0, 99, 13, 14, 15, 16]);
    });

    test('window is backpressure; head/tail bypass it', () {
      final scheduled = scheduleChunks(
        totalBytes: total,
        playheadByte: kChunkBytes * 50,
        have: {},
        inFlight: {},
        windowStartChunk: 45,
        windowEndChunk: 60,
        limit: 64,
      );
      expect(scheduled.first, 0);
      expect(scheduled[1], 99);
      expect(scheduled.where((c) => c > 60 && c != 99), isEmpty);
      expect(scheduled.where((c) => c < 45 && c != 0), isEmpty);
    });

    test('contiguous ahead stops at the first hole', () {
      expect(
        contiguousBytesFrom(fromByte: 0, have: {0, 1, 3, 4}, totalBytes: total),
        kChunkBytes * 2,
      );
      expect(
        contiguousBytesFrom(
          fromByte: kChunkBytes,
          have: {0},
          totalBytes: total,
        ),
        0,
      );
    });

    test('playable seconds, not bytes', () {
      // 10 MB at 8 Mbps = 10 s.
      expect(
        playableAhead(contiguousBytes: 10 * 1000 * 1000, bitrateBps: 8e6),
        const Duration(seconds: 10),
      );
    });

    test('eviction: behind window out, head/tail pinned', () {
      final evict = evictionPlan(
        have: {0, 1, 2, 3, 50, 99},
        totalBytes: total,
        playheadByte: kChunkBytes * 50,
        behindWindowBytes: kChunkBytes * 4,
        capBytes: cacheCapBytesFor(DeviceTier.standard),
      );
      expect(evict, [1, 2, 3]);
    });

    test('connections adapt: errors back off, gains climb', () {
      expect(
        adaptConnections(
          current: 4,
          throughputBeforeBps: null,
          throughputAfterBps: null,
          recentErrors: 2,
        ),
        2,
      );
      expect(
        adaptConnections(
          current: 4,
          throughputBeforeBps: 10e6,
          throughputAfterBps: 13e6,
          recentErrors: 0,
        ),
        5,
      );
      expect(
        adaptConnections(
          current: 4,
          throughputBeforeBps: 10e6,
          throughputAfterBps: 7e6,
          recentErrors: 0,
        ),
        3,
      );
    });

    test('tier caps and targets', () {
      expect(
        prebufferTargetFor(DeviceTier.standard),
        const Duration(seconds: 60),
      );
      expect(
        rebufferTargetFor(DeviceTier.standard),
        lessThan(prebufferTargetFor(DeviceTier.standard)),
      );
      expect(
        cacheCapBytesFor(DeviceTier.low),
        lessThan(cacheCapBytesFor(DeviceTier.high)),
      );
      expect(baseConnectionsFor(DeviceTier.low), 3);
    });
  });

  group('range parsing', () {
    test('explicit, open, suffix, invalid', () {
      expect(parseRangeHeader('bytes=10-19', 100), (start: 10, end: 19));
      expect(parseRangeHeader('bytes=90-', 100), (start: 90, end: 99));
      expect(parseRangeHeader('bytes=-10', 100), (start: 90, end: 99));
      expect(parseRangeHeader('bytes=100-', 100), isNull);
      expect(parseRangeHeader('bytes=0-1,5-6', 100), isNull);
      expect(parseRangeHeader(null, 100), isNull);
      expect(parseContentRange('bytes 0-0/12345'), (
        start: 0,
        end: 0,
        total: 12345,
      ));
      expect(parseContentRange('bytes 0-0/*')!.total, isNull);
    });
  });

  group('frozen-frame guard', () {
    FrozenAction verdict({
      Duration window = const Duration(seconds: 3),
      int displayed = 0,
      Duration advance = const Duration(seconds: 3),
      int freezes = 0,
      bool flipUsed = false,
      bool expected = true,
    }) => frozenActionFor(
      window: window,
      displayedDelta: displayed,
      positionAdvance: advance,
      playbackExpected: expected,
      hasVideoTrack: true,
      freezeCount: freezes,
      decodeFlipUsed: flipUsed,
    );

    test('escalates hold -> decode flip -> failover', () {
      expect(verdict(), FrozenAction.pauseAndHold);
      expect(verdict(freezes: 1), FrozenAction.flipDecodePath);
      expect(verdict(freezes: 2, flipUsed: true), FrozenAction.failOver);
    });

    test('moving pictures, brief windows, pauses are not freezes', () {
      expect(verdict(displayed: 72), FrozenAction.none);
      expect(verdict(window: const Duration(seconds: 1)), FrozenAction.none);
      expect(verdict(expected: false), FrozenAction.none);
      expect(verdict(advance: Duration.zero), FrozenAction.none);
    });
  });

  group('HLS pure logic', () {
    const playlist =
        '#EXTM3U\n'
        '#EXT-X-TARGETDURATION:6\n'
        '#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n'
        '#EXTINF:6.0,\nseg0.ts\n'
        '#EXTINF:6.0,\nseg1.ts\n'
        '#EXTINF:4.5,\nhttps://other.example/seg2.ts\n'
        '#EXT-X-ENDLIST\n';

    test('vod/master/durations/index', () {
      expect(isVodPlaylist(playlist), isTrue);
      expect(isMasterPlaylist(playlist), isFalse);
      expect(hlsSegmentDurations(playlist).length, 3);
      expect(
        hlsSegmentIndexAt(
          hlsSegmentDurations(playlist),
          const Duration(seconds: 13),
        ),
        2,
      );
    });

    test('rewrite maps segments and keys to localhost', () {
      final rewritten = rewriteHlsPlaylist(
        content: playlist,
        playlistUrl: Uri.parse('https://cdn.example/v/index.m3u8'),
        localUrlFor: (uri) => 'http://127.0.0.1:9/tok/${uri.pathSegments.last}',
      );
      expect(rewritten, contains('URI="http://127.0.0.1:9/tok/key.bin"'));
      expect(rewritten, contains('http://127.0.0.1:9/tok/seg0.ts'));
      expect(rewritten, contains('http://127.0.0.1:9/tok/seg2.ts'));
      expect(rewritten, isNot(contains('other.example')));
    });
  });

  group('progressive cache integration (local origin)', () {
    late HttpServer origin;
    late Directory tempRoot;
    // 10 MiB deterministic payload: byte i = i % 251.
    final payload = Uint8List.fromList(
      List<int>.generate(10 * 1024 * 1024, (i) => i % 251),
    );
    var rangeRequests = 0;
    var sawCookie = false;

    Future<void> startOrigin({required bool honourRange}) async {
      origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      origin.listen((request) async {
        if (request.headers.value('cookie')?.contains('session=abc') ?? false) {
          sawCookie = true;
        }
        final range = parseRangeHeader(
          request.headers.value(HttpHeaders.rangeHeader),
          payload.length,
        );
        if (honourRange && range != null) {
          rangeRequests++;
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
            ..statusCode = HttpStatus.ok
            ..headers.contentLength = payload.length
            ..add(payload);
        }
        await request.response.close();
      });
    }

    setUp(() async {
      rangeRequests = 0;
      sawCookie = false;
      tempRoot = await Directory.systemTemp.createTemp('chunk_test_');
    });

    tearDown(() async {
      await origin.close(force: true);
      if (tempRoot.existsSync()) await tempRoot.delete(recursive: true);
    });

    Future<List<int>> fetch(Uri url, {String? range}) async {
      final client = HttpClient();
      try {
        final req = await client.getUrl(url);
        if (range != null) req.headers.set('Range', range);
        final resp = await req.close();
        final builder = BytesBuilder(copy: false);
        await for (final chunk in resp) {
          builder.add(chunk);
        }
        return builder.takeBytes();
      } finally {
        client.close(force: true);
      }
    }

    test(
      'parallel ranged download, localhost range serving, headers',
      () async {
        await startOrigin(honourRange: true);
        final session = await ChunkCacheSession.start(
          upstream: Uri.parse('http://127.0.0.1:${origin.port}/movie.mkv'),
          headers: const {'Cookie': 'session=abc', 'Referer': 'https://x/'},
          kind: SourceKind.directFile,
          tier: DeviceTier.standard,
          label: '1080p x265 Bluray',
          duration: const Duration(minutes: 100),
          cacheRoot: tempRoot,
        );
        expect(session, isNotNull);
        final reached = await session!.waitForGate(
          target: const Duration(seconds: 5),
          ceiling: const Duration(seconds: 20),
        );
        expect(reached, isTrue);
        expect(session.ahead, greaterThan(const Duration(seconds: 5)));
        expect(rangeRequests, greaterThan(2)); // parallel chunks, not one GET
        expect(sawCookie, isTrue);

        // Serve a mid-file range exactly.
        final bytes = await fetch(
          session.localUri,
          range: 'bytes=5000000-5000999',
        );
        expect(bytes.length, 1000);
        expect(bytes, payload.sublist(5000000, 5001000));

        // Suffix range (index at the tail).
        final tail = await fetch(session.localUri, range: 'bytes=-100');
        expect(tail, payload.sublist(payload.length - 100));

        await session.dispose();
        // Cache dir deleted on dispose.
        expect(
          tempRoot.listSync().where((e) => e.path.contains('yumeflix_chunks')),
          isEmpty,
        );
      },
    );

    test('range-ignoring server falls back to sequential download', () async {
      await startOrigin(honourRange: false);
      final session = await ChunkCacheSession.start(
        upstream: Uri.parse('http://127.0.0.1:${origin.port}/movie.mp4'),
        headers: const {},
        kind: SourceKind.directFile,
        tier: DeviceTier.standard,
        label: '720p',
        duration: const Duration(minutes: 90),
        cacheRoot: tempRoot,
      );
      expect(session, isNotNull);
      await session!.waitForGate(
        target: const Duration(seconds: 10),
        ceiling: const Duration(seconds: 20),
      );
      final bytes = await fetch(session.localUri, range: 'bytes=0-999');
      expect(bytes, payload.sublist(0, 1000));
      await session.dispose();
    });

    test('HLS VOD playlist rewritten, segments prefetched + served', () async {
      origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      origin.listen((request) async {
        if (request.uri.path.endsWith('.m3u8')) {
          const body =
              '#EXTM3U\n#EXT-X-TARGETDURATION:6\n'
              '#EXTINF:6.0,\nseg0.ts\n#EXTINF:6.0,\nseg1.ts\n'
              '#EXTINF:6.0,\nseg2.ts\n#EXT-X-ENDLIST\n';
          request.response
            ..headers.contentType = ContentType(
              'application',
              'vnd.apple.mpegurl',
            )
            ..add(utf8.encode(body));
        } else {
          final n = int.parse(
            RegExp(r'seg(\d)').firstMatch(request.uri.path)!.group(1)!,
          );
          request.response.add(List<int>.filled(10000, n));
        }
        await request.response.close();
      });
      final session = await ChunkCacheSession.start(
        upstream: Uri.parse('http://127.0.0.1:${origin.port}/v/index.m3u8'),
        headers: const {},
        kind: SourceKind.hls,
        tier: DeviceTier.standard,
        label: '1080p',
        cacheRoot: tempRoot,
      );
      expect(session, isNotNull);
      final playlist = utf8.decode(await fetch(session!.localUri));
      expect(playlist, contains('/seg/'));
      expect(playlist, isNot(contains('\nseg0.ts')));
      await session.waitForGate(
        target: const Duration(seconds: 12),
        ceiling: const Duration(seconds: 10),
      );
      expect(session.ahead, greaterThanOrEqualTo(const Duration(seconds: 12)));
      final segLine = playlist
          .split('\n')
          .firstWhere((l) => l.contains('/seg/'));
      final segBytes = await fetch(Uri.parse(segLine.trim()));
      expect(segBytes.length, 10000);
      await session.dispose();
    });

    test('master playlist refuses cache (VLC adaptive owns it)', () async {
      origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      origin.listen((request) async {
        request.response.add(
          utf8.encode(
            '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=5000000\n720/index.m3u8\n',
          ),
        );
        await request.response.close();
      });
      final session = await ChunkCacheSession.start(
        upstream: Uri.parse('http://127.0.0.1:${origin.port}/master.m3u8'),
        headers: const {},
        kind: SourceKind.hls,
        tier: DeviceTier.standard,
        label: '1080p',
        cacheRoot: tempRoot,
      );
      expect(session, isNull);
    });
  });
}
