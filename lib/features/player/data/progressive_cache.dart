/// The progressive chunk cache: the app downloads the film itself, in
/// parallel, and libVLC reads it from localhost.
///
/// This is the 3.3.0 answer to "buffering is not working": instead of pausing
/// libVLC and hoping its opaque buffer fills (it does not, measurably, for
/// direct files), we own the bytes:
///
///  * Direct files: parallel ranged connections (adaptive count) download
///    4 MiB chunks into a disk cache — head and tail first (container header
///    + index), then sequentially ahead of the playhead, gap-fill behind.
///    A localhost range server serves libVLC at local speed, waiting briefly
///    for a chunk that is still in flight rather than erroring. Buffer-ahead
///    is real contiguous downloaded bytes converted to playable seconds.
///  * HLS VOD (3.3.2 hybrid): a master playlist's variant is chosen by
///    measured throughput (highest rung under 75% of it, so refill outruns
///    playback), then its media playlist segments are prefetched in-order
///    ahead of the playhead — 60-120 s read-ahead by tier, continuously
///    refilled as playback advances, max 3 parallel. Every segment is
///    downloaded as its exact bytes (EXT-X-BYTERANGE/MAP slices fetched
///    with Range and stored as the segment; duplicate URIs keyed by
///    playlist index, never collapsed), keys/maps proxied, timing tags
///    preserved verbatim, byte-range tags stripped from the rewritten
///    playlist because the cached file already is the slice. Only
///    complete segments are served (wait, never partial). Live playlists
///    and external-audio masters stay with libVLC; any parse/proxy
///    failure falls back to direct origin play.
///  * Servers that ignore Range get a single sequential download written
///    into the same chunk store. Servers that refuse everything fail the
///    session and the caller falls back to handing libVLC the origin URL —
///    there is always a fallback path to plain direct play.
///
/// Headers (cookies, referer, user-agent, authorization) are forwarded to
/// the origin and across redirects, dropping credentials on cross-host
/// redirects. The localhost server binds loopback only and serves one
/// unguessable token path for the life of the session. Cache lives in a
/// per-session temp directory, capped by tier with behind-playhead
/// eviction, and is deleted on dispose.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import '../../../core/network/http_defaults.dart';
import '../../../core/providers/device_info_provider.dart';
import '../domain/chunk_engine.dart';

/// How long the localhost server waits for an in-flight chunk before
/// answering with what it has (or 503). Long enough for a slow chunk,
/// short enough that libVLC retries instead of hanging forever.
const Duration kChunkServeWait = Duration(seconds: 20);

class ChunkCacheSession {
  ChunkCacheSession._({
    required this.kind,
    required this.tier,
    required this.label,
    required this.duration,
    required Directory dir,
    required String token,
    required Map<String, String> headers,
    required HttpClient Function() clientFactory,
  }) : _dir = dir,
       _token = token,
       _headers = headers,
       _clientFactory = clientFactory;

  final SourceKind kind;
  final DeviceTier tier;
  final String label;

  /// Title runtime when known (bitrate estimate + playhead mapping).
  final Duration? duration;

  final Directory _dir;
  final String _token;
  final Map<String, String> _headers;
  final HttpClient Function() _clientFactory;

  HttpServer? _server;
  Uri? _localUri;
  Uri? _upstream;
  bool _disposed = false;
  bool _failed = false;

  /// Direct-file state.
  int _totalBytes = 0;
  bool _rangeSupported = false;
  final Set<int> _have = <int>{};
  final Set<int> _inFlight = <int>{};
  final Map<int, int> _chunkAttempts = <int, int>{};
  int _playheadByte = 0;
  int? _urgentChunk;
  int _desiredConnections = 4;
  int _activeWorkers = 0;
  int _recentErrors = 0;

  /// HLS state: parsed segments/resources keyed by playlist index.
  List<HlsSegment> _hlsSegments = const <HlsSegment>[];
  List<HlsResource> _hlsResources = const <HlsResource>[];
  List<Duration> _hlsDurations = const <Duration>[];
  String _hlsPlaylist = '';
  int _playheadSegment = 0;
  Duration _playheadPosition = Duration.zero;
  int _hlsVariantBitrateBps = 0;
  final Set<int> _hlsHave = <int>{};
  final Set<int> _hlsInFlight = <int>{};
  final Set<int> _hlsResHave = <int>{};
  final Set<int> _hlsResInFlight = <int>{};
  final Map<int, int> _hlsAttempts = <int, int>{};
  final Map<int, int> _hlsSegmentBytes = <int, int>{};
  final Map<int, int> _hlsResourceBytes = <int, int>{};

  /// Throughput EMA, bits/second, and its sampling state.
  double? _throughputBps;
  int _bytesSinceSample = 0;
  DateTime _lastSampleAt = DateTime.now();
  int _downloadedBytes = 0;

  final List<Completer<void>> _waiters = <Completer<void>>[];

  Uri get localUri => _localUri!;
  bool get failed => _failed;
  bool get isHls => kind == SourceKind.hls;
  int get totalBytes => _totalBytes;
  int get downloadedBytes => _downloadedBytes;
  double? get throughputBps => _throughputBps;

  /// Estimated source bitrate, bits/second. Refined by real size once the
  /// probe knows it; HLS refines from downloaded segment bytes/durations.
  double get bitrateBps {
    if (isHls && _hlsVariantBitrateBps > 0) {
      return _hlsVariantBitrateBps.toDouble();
    }
    if (isHls && _hlsHave.isNotEmpty) {
      var bytes = 0;
      var seconds = 0.0;
      for (final i in _hlsHave) {
        if (i >= _hlsDurations.length) continue;
        bytes += _hlsSegmentBytes[i] ?? 0;
        seconds += _hlsDurations[i].inMilliseconds / 1000;
      }
      if (bytes > 0 && seconds > 0) return bytes * 8 / seconds;
    }
    return estimateBitrateBps(
      label: label,
      sizeBytes: _totalBytes > 0 ? _totalBytes : null,
      duration: duration,
    );
  }

  Playability get playability =>
      playabilityFor(throughputBps: _throughputBps, bitrateBps: bitrateBps);

  /// Real playable time ahead of the playhead: contiguous downloaded media,
  /// not a byte-counter estimate.
  Duration get ahead {
    if (isHls) {
      return hlsAheadDuration(
        durations: _hlsDurations,
        position: _playheadPosition,
        have: _hlsHave,
      );
    }
    return playableAhead(
      contiguousBytes: contiguousBytesFrom(
        fromByte: _playheadByte,
        have: _have,
        totalBytes: _totalBytes,
      ),
      bitrateBps: bitrateBps,
    );
  }

  /// Whether everything is downloaded (gate releases regardless of target).
  bool get complete {
    if (isHls) {
      return _hlsSegments.isNotEmpty && _hlsHave.length >= _hlsSegments.length;
    }
    return _totalBytes > 0 && _have.length >= chunkCountFor(_totalBytes);
  }

  /// Honest status line: "Loading chunks… 62% · 37s ahead · 8.2 MB/s".
  String statusLine({required Duration target}) {
    final a = ahead;
    final percent = target <= Duration.zero
        ? 100
        : (a.inMilliseconds * 100 ~/ target.inMilliseconds).clamp(0, 100);
    final mbps = _throughputBps == null
        ? ''
        : ' · ${(_throughputBps! / 8 / 1e6).toStringAsFixed(1)} MB/s';
    return 'Loading chunks… $percent% · ${a.inSeconds}s ahead$mbps';
  }

  /// Starts a session, or returns null when this source cannot be cached
  /// (master/live playlist, range+length both unknown, origin refusing) —
  /// the caller then plays the origin directly. Never throws.
  static Future<ChunkCacheSession?> start({
    required Uri upstream,
    required Map<String, String> headers,
    required SourceKind kind,
    required DeviceTier tier,
    required String label,
    Duration? duration,
    Duration startPosition = Duration.zero,
    double? throughputHintBps,
    int? maxHeight,
    Directory? cacheRoot,
    HttpClient Function()? clientFactory,
  }) async {
    if (!chunkEngineApplies(kind)) return null;
    try {
      final root = cacheRoot ?? await getTemporaryDirectory();
      final token = _randomToken();
      final dir = Directory('${root.path}/yumeflix_chunks_$token');
      await dir.create(recursive: true);
      final session = ChunkCacheSession._(
        kind: kind,
        tier: tier,
        label: label,
        duration: duration,
        dir: dir,
        token: token,
        headers: headers,
        clientFactory: clientFactory ?? HttpClient.new,
      );
      session._upstream = upstream;
      session._desiredConnections = kind == SourceKind.hls
          ? kHlsMaxConnections
          : baseConnectionsFor(tier);
      final ok = kind == SourceKind.hls
          ? await session._startHls(
              upstream,
              startPosition,
              throughputHintBps: throughputHintBps,
              maxHeight: maxHeight,
            )
          : await session._startDirect(upstream, startPosition);
      if (!ok) {
        await session.dispose();
        return null;
      }
      await session._startServer();
      if (session._localUri == null) {
        await session.dispose();
        return null;
      }
      session._spawnWorkers();
      return session;
    } on Object {
      return null;
    }
  }

  static String _randomToken() {
    final rng = math.Random.secure();
    return List<int>.generate(
      16,
      (_) => rng.nextInt(256),
    ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  // -------------------------------------------------------------------------
  // Origin fetching (headers + redirects)
  // -------------------------------------------------------------------------

  HttpClient _newClient() => _clientFactory()
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(seconds: 30)
    ..autoUncompress = false;

  /// GET with manual redirects. Headers are preserved across hops;
  /// credentials are dropped when the host changes.
  Future<({HttpClientResponse response, Uri finalUrl})> _get(
    HttpClient client,
    Uri url, {
    Map<String, String> extraHeaders = const <String, String>{},
  }) async {
    var current = url;
    for (var hop = 0; hop <= 5; hop++) {
      final req = await client.getUrl(current);
      req.followRedirects = false;
      _headers.forEach((name, value) {
        final lower = name.toLowerCase();
        if (lower == 'host' || lower == 'content-length') return;
        if (hop > 0 &&
            current.host != url.host &&
            (lower == 'cookie' || lower == 'authorization')) {
          return;
        }
        req.headers.set(name, value);
      });
      if (req.headers.value(HttpHeaders.userAgentHeader) == null) {
        req.headers.set(HttpHeaders.userAgentHeader, kDefaultBrowserUserAgent);
      }
      req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      extraHeaders.forEach(req.headers.set);
      final response = await req.close();
      final status = response.statusCode;
      if (status == 301 ||
          status == 302 ||
          status == 303 ||
          status == 307 ||
          status == 308) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>().catchError((Object _) {});
        if (location == null) return (response: response, finalUrl: current);
        current = current.resolve(location);
        continue;
      }
      return (response: response, finalUrl: current);
    }
    throw const HttpException('too many redirects');
  }

  // -------------------------------------------------------------------------
  // Direct files
  // -------------------------------------------------------------------------

  Future<bool> _startDirect(Uri upstream, Duration startPosition) async {
    final client = _newClient();
    try {
      // One-byte range probe: learns range support + total size without
      // becoming a download. The request playback itself will make, so a
      // pass means the real thing works, headers and all.
      final probe = await _get(
        client,
        upstream,
        extraHeaders: const <String, String>{'Range': 'bytes=0-0'},
      ).timeout(const Duration(seconds: 15));
      final response = probe.response;
      _upstream = probe.finalUrl;
      if (response.statusCode == 206) {
        final range = parseContentRange(
          response.headers.value(HttpHeaders.contentRangeHeader),
        );
        await response.drain<void>().catchError((Object _) {});
        if (range?.total == null || range!.total! <= 0) return false;
        _totalBytes = range.total!;
        _rangeSupported = true;
      } else if (response.statusCode == 200) {
        // Range ignored: sequential single-connection download into the
        // same chunk store, starting with this very response body.
        final length = response.contentLength;
        if (length <= 0) {
          await response.drain<void>().catchError((Object _) {});
          return false;
        }
        _totalBytes = length;
        _rangeSupported = false;
        _desiredConnections = 1;
        unawaited(_sequentialDownload(response));
      } else {
        await response.drain<void>().catchError((Object _) {});
        return false;
      }
    } on Object {
      return false;
    } finally {
      // The sequential path owns its response; closing the client would kill
      // it. Range mode closes: workers make their own clients so each
      // connection is independent (per-connection throttling is the point).
      if (_rangeSupported || _totalBytes == 0) client.close(force: true);
    }
    if (duration != null && duration! > Duration.zero) {
      _playheadByte = byteForPosition(
        position: startPosition,
        duration: duration!,
        totalBytes: _totalBytes,
      );
    }
    return _totalBytes > 0;
  }

  /// Range-ignoring server: one stream, written chunk by chunk as it fills.
  Future<void> _sequentialDownload(HttpClientResponse response) async {
    var chunk = 0;
    var buffer = BytesBuilder(copy: false);
    try {
      await for (final data in response) {
        if (_disposed) return;
        buffer.add(data);
        _noteBytes(data.length);
        while (buffer.length >= kChunkBytes) {
          final all = buffer.takeBytes();
          await _writeChunk(chunk, Uint8List.sublistView(all, 0, kChunkBytes));
          buffer = BytesBuilder(copy: false)
            ..add(Uint8List.sublistView(all, kChunkBytes));
          chunk++;
        }
      }
      if (buffer.length > 0) {
        await _writeChunk(chunk, buffer.takeBytes());
      }
    } on Object {
      _failed = _have.isEmpty;
      _notifyWaiters();
    }
  }

  File _chunkFile(int chunk) => File('${_dir.path}/chunk_$chunk.bin');
  File _segmentFile(int index) => File('${_dir.path}/seg_$index.bin');

  Future<void> _writeChunk(int chunk, List<int> bytes) async {
    final tmp = File('${_dir.path}/chunk_$chunk.part');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(_chunkFile(chunk).path);
    _have.add(chunk);
    _downloadedBytes += bytes.length;
    _evict();
    _notifyWaiters();
  }

  void _evict() {
    final plan = evictionPlan(
      have: _have,
      totalBytes: _totalBytes,
      playheadByte: _playheadByte,
      behindWindowBytes: behindWindowBytesFor(tier),
      capBytes: cacheCapBytesFor(tier),
    );
    for (final chunk in plan) {
      _have.remove(chunk);
      unawaited(
        _chunkFile(chunk).delete().catchError((Object _) => _chunkFile(chunk)),
      );
    }
  }

  ({int start, int end}) get _window {
    final total = chunkCountFor(_totalBytes);
    final capChunks = math.max(4, cacheCapBytesFor(tier) ~/ kChunkBytes);
    final behindChunks = math.max(1, behindWindowBytesFor(tier) ~/ kChunkBytes);
    final playheadChunk = total == 0
        ? 0
        : (_playheadByte ~/ kChunkBytes).clamp(0, total - 1);
    return (
      start: math.max(0, playheadChunk - behindChunks),
      end: math.min(total - 1, playheadChunk + capChunks),
    );
  }

  int? _nextChunk() {
    final urgent = _urgentChunk;
    if (urgent != null &&
        !_have.contains(urgent) &&
        !_inFlight.contains(urgent)) {
      return urgent;
    }
    final window = _window;
    final scheduled = scheduleChunks(
      totalBytes: _totalBytes,
      playheadByte: _playheadByte,
      have: _have,
      inFlight: _inFlight,
      windowStartChunk: window.start,
      windowEndChunk: window.end,
      limit: 8,
    );
    return scheduled.isEmpty ? null : scheduled.first;
  }

  void _spawnWorkers() {
    if (isHls) {
      while (_activeWorkers < _desiredConnections) {
        _activeWorkers++;
        unawaited(_hlsWorker());
      }
      return;
    }
    if (!_rangeSupported) return; // sequential stream already running
    while (_activeWorkers < _desiredConnections) {
      _activeWorkers++;
      unawaited(_directWorker());
    }
  }

  Future<void> _directWorker() async {
    final client = _newClient();
    try {
      while (!_disposed && !_failed) {
        if (_activeWorkers > _desiredConnections) return;
        final chunk = _nextChunk();
        if (chunk == null) {
          if (complete) return;
          await _waitForChange(const Duration(seconds: 2));
          continue;
        }
        _inFlight.add(chunk);
        try {
          await _downloadChunk(client, chunk);
          _chunkAttempts.remove(chunk);
          if (_recentErrors > 0) _recentErrors--;
        } on Object {
          _recentErrors++;
          final attempts = (_chunkAttempts[chunk] ?? 0) + 1;
          _chunkAttempts[chunk] = attempts;
          _desiredConnections = adaptConnections(
            current: _desiredConnections,
            throughputBeforeBps: null,
            throughputAfterBps: null,
            recentErrors: _recentErrors,
          );
          if (attempts >= 4) {
            // The playhead/head chunk refusing repeatedly is a dead source,
            // not a slow one. Fail the session; the player falls over.
            if (chunk == 0 || chunk == _playheadByte ~/ kChunkBytes) {
              _failed = true;
              _notifyWaiters();
              return;
            }
            _chunkAttempts.remove(chunk);
          }
          await Future<void>.delayed(Duration(milliseconds: 400 * attempts));
        } finally {
          _inFlight.remove(chunk);
          _notifyWaiters();
        }
      }
    } finally {
      _activeWorkers--;
      client.close(force: true);
    }
  }

  Future<void> _downloadChunk(HttpClient client, int chunk) async {
    final start = chunkStart(chunk);
    final end = chunkEndExclusive(chunk, _totalBytes) - 1;
    final result = await _get(
      client,
      _upstream!,
      extraHeaders: <String, String>{'Range': 'bytes=$start-$end'},
    ).timeout(const Duration(seconds: 20));
    final response = result.response;
    if (response.statusCode != 206) {
      await response.drain<void>().catchError((Object _) {});
      throw HttpException('chunk $chunk: HTTP ${response.statusCode}');
    }
    final builder = BytesBuilder(copy: false);
    await for (final data in response.timeout(const Duration(seconds: 30))) {
      if (_disposed) throw const HttpException('disposed');
      builder.add(data);
      _noteBytes(data.length);
      if (builder.length > (end - start + 1)) break;
    }
    final bytes = builder.takeBytes();
    final expected = end - start + 1;
    if (bytes.length < expected) {
      throw HttpException('chunk $chunk short: ${bytes.length}/$expected');
    }
    await _writeChunk(
      chunk,
      bytes.length == expected
          ? bytes
          : Uint8List.sublistView(bytes, 0, expected),
    );
    // Throughput is healthy and errors are not: try one more connection.
    // Per-connection-throttled CDNs reward this; unthrottled ones ignore it.
    if (_recentErrors == 0 &&
        _desiredConnections <
            math.min(kMaxConnections, baseConnectionsFor(tier) + 2)) {
      _desiredConnections++;
      _spawnWorkers();
    }
  }

  // -------------------------------------------------------------------------
  // HLS
  // -------------------------------------------------------------------------

  Future<bool> _startHls(
    Uri upstream,
    Duration startPosition, {
    double? throughputHintBps,
    int? maxHeight,
  }) async {
    final client = _newClient();
    try {
      var url = upstream;
      // Master -> chosen variant -> media playlist (one nested master
      // tolerated). Anything unparseable/live/external-audio refuses the
      // session and the caller plays the origin directly with libVLC
      // adaptive — fallback always exists.
      for (var hop = 0; hop < 3; hop++) {
        final result = await _get(
          client,
          url,
        ).timeout(const Duration(seconds: 15));
        final response = result.response;
        if (response.statusCode >= 400) {
          await response.drain<void>().catchError((Object _) {});
          return false;
        }
        final body = await response
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 15));
        final playlistUrl = result.finalUrl;
        if (isMasterPlaylist(body)) {
          final master = parseHlsMasterPlaylist(body, playlistUrl);
          if (master == null || master.hasExternalAudio) return false;
          final variant = selectHlsVariant(
            master.variants,
            throughputBps: throughputHintBps,
            maxHeight: maxHeight,
            labelHeight: heightFromLabel(label),
          );
          _hlsVariantBitrateBps = variant.bandwidthBps;
          url = variant.uri;
          continue;
        }
        final parsed = parseHlsMediaPlaylist(body, playlistUrl);
        // Live edge moves; never cache/rewrite it.
        if (parsed == null || !parsed.isVod) return false;
        _hlsSegments = parsed.segments;
        _hlsResources = parsed.resources;
        _hlsDurations = parsed.durations;
        _hlsPlaylist = rewriteHlsMediaPlaylist(
          content: body,
          playlistUrl: playlistUrl,
          parsed: parsed,
          localSegmentUrl: (i) => 'http://127.0.0.1:__PORT__/$_token/seg/$i',
          localResourceUrl: (i) => 'http://127.0.0.1:__PORT__/$_token/res/$i',
        );
        _playheadPosition = startPosition;
        _playheadSegment = hlsSegmentIndexAt(_hlsDurations, startPosition);
        return true;
      }
      return false;
    } on Object {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  int get _hlsCachedBytes =>
      _hlsSegmentBytes.values.fold(0, (a, b) => a + b) +
      _hlsResourceBytes.values.fold(0, (a, b) => a + b);

  File _resourceFile(int index) => File('${_dir.path}/res_$index.bin');

  /// Next unit of HLS work: a missing key/map first (nothing decodes
  /// without it), then the next in-order segment inside the read-ahead
  /// window. Returns ('res'|'seg', index) or null when the window is full.
  (String, int)? _nextHlsWork() {
    for (var i = 0; i < _hlsResources.length; i++) {
      if (!_hlsResHave.contains(i) && !_hlsResInFlight.contains(i)) {
        return ('res', i);
      }
    }
    final segment = nextHlsPrefetchSegment(
      durations: _hlsDurations,
      playheadSegment: _playheadSegment,
      have: _hlsHave,
      inFlight: _hlsInFlight,
      targetAhead: readAheadTargetFor(tier),
      cachedBytes: _hlsCachedBytes,
      capBytes: cacheCapBytesFor(tier),
    );
    return segment == null ? null : ('seg', segment);
  }

  Future<void> _hlsWorker() async {
    final client = _newClient();
    try {
      while (!_disposed && !_failed) {
        if (_activeWorkers > _desiredConnections) return;
        final work = _nextHlsWork();
        if (work == null) {
          if (complete) return;
          await _waitForChange(const Duration(seconds: 2));
          continue;
        }
        final (kind, index) = work;
        final inFlight = kind == 'res' ? _hlsResInFlight : _hlsInFlight;
        inFlight.add(index);
        try {
          if (kind == 'res') {
            await _downloadHlsResource(client, index);
          } else {
            await _downloadHlsSegment(client, index);
          }
          _hlsAttempts.remove(kind == 'res' ? -1 - index : index);
          if (_recentErrors > 0) _recentErrors--;
          // Healthy again: climb back toward the parallel limit.
          if (_recentErrors == 0 && _desiredConnections < kHlsMaxConnections) {
            _desiredConnections++;
            _spawnWorkers();
          }
        } on Object {
          _recentErrors++;
          if (_desiredConnections > 1) _desiredConnections--;
          final key = kind == 'res' ? -1 - index : index;
          final attempts = (_hlsAttempts[key] ?? 0) + 1;
          _hlsAttempts[key] = attempts;
          if (attempts >= 4) {
            // A key/map or the playhead segment refusing repeatedly is a
            // dead source, not a slow one: fail the session so the
            // player's failover/source-intelligence ladder judges it.
            // A far-ahead segment just stays missing; serving it waits
            // then 503s into the same ladder.
            if (kind == 'res' || index <= _playheadSegment) {
              _failed = true;
              _notifyWaiters();
              return;
            }
            _hlsAttempts.remove(key);
          }
          await Future<void>.delayed(Duration(milliseconds: 400 * attempts));
        } finally {
          inFlight.remove(index);
          _notifyWaiters();
        }
      }
    } finally {
      _activeWorkers--;
      client.close(force: true);
    }
  }

  /// Downloads [uri] (exact [range] slice when given) to [file] via a
  /// .part rename, so a served file is always complete. A server that
  /// ignores Range and returns the whole resource is sliced while
  /// streaming. Returns the stored byte count; throws on HTTP error,
  /// short read, or empty body.
  Future<int> _downloadExact(
    HttpClient client,
    Uri uri,
    HlsByteRange? range,
    File file,
  ) async {
    final result = await _get(
      client,
      uri,
      extraHeaders: range == null
          ? const <String, String>{}
          : <String, String>{
              'Range': 'bytes=${range.offset}-${range.endExclusive - 1}',
            },
    ).timeout(const Duration(seconds: 20));
    final response = result.response;
    if (response.statusCode >= 400) {
      await response.drain<void>().catchError((Object _) {});
      throw HttpException('HLS fetch HTTP ${response.statusCode}');
    }
    var skip = 0;
    int? take;
    if (range != null) {
      if (response.statusCode == 206) {
        final contentRange = parseContentRange(
          response.headers.value(HttpHeaders.contentRangeHeader),
        );
        if (contentRange != null &&
            (contentRange.start != range.offset ||
                contentRange.end != range.endExclusive - 1)) {
          await response.drain<void>().catchError((Object _) {});
          throw const HttpException('HLS range mismatch');
        }
        take = range.length;
      } else {
        // Range ignored: whole resource streaming in; slice it ourselves.
        skip = range.offset;
        take = range.length;
      }
    } else if (response.contentLength > 0) {
      take = response.contentLength;
    }
    final tmp = File('${file.path}.part');
    final sink = tmp.openWrite();
    var written = 0;
    try {
      await for (final data in response.timeout(const Duration(seconds: 30))) {
        if (_disposed) throw const HttpException('disposed');
        _noteBytes(data.length);
        var chunk = data;
        if (skip > 0) {
          if (chunk.length <= skip) {
            skip -= chunk.length;
            continue;
          }
          chunk = chunk.sublist(skip);
          skip = 0;
        }
        if (take != null && written + chunk.length > take) {
          chunk = chunk.sublist(0, take - written);
        }
        if (chunk.isNotEmpty) {
          sink.add(chunk);
          written += chunk.length;
        }
        if (take != null && written >= take) break;
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    if (written == 0 || (take != null && written < take)) {
      await tmp.delete().catchError((Object _) => tmp);
      throw HttpException('HLS short read $written/${take ?? -1}');
    }
    await tmp.rename(file.path);
    _downloadedBytes += written;
    return written;
  }

  Future<void> _downloadHlsSegment(HttpClient client, int index) async {
    final segment = _hlsSegments[index];
    final bytes = await _downloadExact(
      client,
      segment.uri,
      segment.byteRange,
      _segmentFile(index),
    );
    _hlsHave.add(index);
    _hlsSegmentBytes[index] = bytes;
    _evictHls();
    _notifyWaiters();
  }

  Future<void> _downloadHlsResource(HttpClient client, int index) async {
    final resource = _hlsResources[index];
    final bytes = await _downloadExact(
      client,
      resource.uri,
      resource.byteRange,
      _resourceFile(index),
    );
    _hlsResHave.add(index);
    _hlsResourceBytes[index] = bytes;
    _notifyWaiters();
  }

  void _evictHls() {
    // Keep ~30 s behind the playhead for back-seek; evict older, and
    // keep evicting oldest-behind while over the tier cap. Resources
    // (keys/maps) are tiny and pinned for the session.
    var segmentStart = Duration.zero;
    final starts = <Duration>[];
    for (final d in _hlsDurations) {
      starts.add(segmentStart);
      segmentStart += d;
    }
    final keepFromTime = _playheadPosition - const Duration(seconds: 30);
    final candidates = _hlsHave.where((i) => i < _playheadSegment).toList()
      ..sort();
    for (final i in candidates) {
      final end = starts[i] + _hlsDurations[i];
      if (end <= keepFromTime || _hlsCachedBytes > cacheCapBytesFor(tier)) {
        _hlsHave.remove(i);
        _hlsSegmentBytes.remove(i);
        unawaited(
          _segmentFile(i).delete().catchError((Object _) => _segmentFile(i)),
        );
      }
    }
  }

  // -------------------------------------------------------------------------
  // Localhost server
  // -------------------------------------------------------------------------

  Future<void> _startServer() async {
    try {
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    } on Object {
      return;
    }
    final port = _server!.port;
    if (isHls) {
      _hlsPlaylist = _hlsPlaylist.replaceAll('__PORT__', '$port');
      _localUri = Uri.parse('http://127.0.0.1:$port/$_token/playlist.m3u8');
    } else {
      final ext = _extensionOf(_upstream!);
      _localUri = Uri.parse('http://127.0.0.1:$port/$_token/media.$ext');
    }
    _server!.listen(
      (request) => unawaited(_handle(request)),
      onError: (Object _) {},
    );
  }

  String _extensionOf(Uri uri) {
    final path = uri.path.toLowerCase();
    final dot = path.lastIndexOf('.');
    if (dot > path.lastIndexOf('/')) {
      final ext = path.substring(dot + 1);
      if (RegExp(r'^[a-z0-9]{2,5}$').hasMatch(ext)) return ext;
    }
    return 'mp4';
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      final remote = request.connectionInfo?.remoteAddress;
      if (remote == null || !remote.isLoopback) {
        request.response.statusCode = HttpStatus.forbidden;
        await request.response.close();
        return;
      }
      final parts = request.uri.pathSegments;
      if (parts.length < 2 || parts[0] != _token) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      if (isHls && parts[1] == 'playlist.m3u8') {
        final bytes = utf8.encode(_hlsPlaylist);
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType(
            'application',
            'vnd.apple.mpegurl',
          )
          ..headers.contentLength = bytes.length
          ..add(bytes);
        await request.response.close();
        return;
      }
      if (isHls &&
          (parts[1] == 'seg' || parts[1] == 'res') &&
          parts.length >= 3) {
        final index = int.tryParse(parts[2]);
        final limit = parts[1] == 'seg'
            ? _hlsSegments.length
            : _hlsResources.length;
        if (index == null || index < 0 || index >= limit) {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
        }
        await _serveHls(request, parts[1], index);
        return;
      }
      if (!isHls) {
        await _serveDirect(request);
        return;
      }
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    } on Object {
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } on Object {
        // Client already gone; nothing to report to.
      }
    }
  }

  /// Serves a segment/resource only when complete on disk. A seek into
  /// un-downloaded territory fetches on demand and waits (bounded);
  /// partial bytes are never served — a truncated segment is exactly
  /// the timestamp chaos that made scenes race. Range is honoured
  /// within the stored exact slice.
  Future<void> _serveHls(HttpRequest request, String kind, int index) async {
    final have = kind == 'seg' ? _hlsHave : _hlsResHave;
    final inFlight = kind == 'seg' ? _hlsInFlight : _hlsResInFlight;
    final file = kind == 'seg' ? _segmentFile(index) : _resourceFile(index);
    if (!have.contains(index)) {
      if (!inFlight.contains(index)) {
        inFlight.add(index);
        final client = _newClient();
        unawaited(
          (kind == 'seg'
                  ? _downloadHlsSegment(client, index)
                  : _downloadHlsResource(client, index))
              .catchError((Object _) {})
              .whenComplete(() {
                inFlight.remove(index);
                client.close(force: true);
                _notifyWaiters();
              }),
        );
      }
      final deadline = DateTime.now().add(kChunkServeWait);
      while (!have.contains(index) &&
          !_disposed &&
          !_failed &&
          DateTime.now().isBefore(deadline)) {
        await _waitForChange(const Duration(milliseconds: 250));
      }
    }
    if (!have.contains(index) || !file.existsSync()) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
      return;
    }
    final length = file.lengthSync();
    final range = parseRangeHeader(
      request.headers.value(HttpHeaders.rangeHeader),
      length,
    );
    if (range != null) {
      request.response
        ..statusCode = HttpStatus.partialContent
        ..headers.contentLength = range.end - range.start + 1
        ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes ${range.start}-${range.end}/$length',
        );
      if (request.method != 'HEAD') {
        await request.response.addStream(
          file.openRead(range.start, range.end + 1),
        );
      }
    } else {
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentLength = length
        ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      if (request.method != 'HEAD') {
        await request.response.addStream(file.openRead());
      }
    }
    await request.response.close();
  }

  Future<void> _serveDirect(HttpRequest request) async {
    final range = parseRangeHeader(
      request.headers.value(HttpHeaders.rangeHeader),
      _totalBytes,
    );
    final start = range?.start ?? 0;
    final requestedEnd = range?.end ?? _totalBytes - 1;
    if (start >= _totalBytes) {
      request.response
        ..statusCode = HttpStatus.requestedRangeNotSatisfiable
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$_totalBytes');
      await request.response.close();
      return;
    }
    // Wait for the start chunk: a seek into un-downloaded territory
    // reprioritises that chunk and waits, instead of erroring at VLC.
    final startChunk = start ~/ kChunkBytes;
    if (!_have.contains(startChunk)) {
      _urgentChunk = startChunk;
      _notifyWaiters();
      final deadline = DateTime.now().add(kChunkServeWait);
      while (!_have.contains(startChunk) &&
          !_disposed &&
          !_failed &&
          DateTime.now().isBefore(deadline)) {
        await _waitForChange(const Duration(milliseconds: 200));
      }
      if (_urgentChunk == startChunk) _urgentChunk = null;
    }
    if (!_have.contains(startChunk)) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
      return;
    }
    // Serve the contiguous run we actually have, up to the requested end.
    // A shorter 206 is legal and VLC simply asks for the next range.
    final contiguous = contiguousBytesFrom(
      fromByte: start,
      have: _have,
      totalBytes: _totalBytes,
    );
    final serveEnd = math.min(requestedEnd, start + contiguous - 1);
    final length = serveEnd - start + 1;
    request.response
      ..statusCode = range == null ? HttpStatus.ok : HttpStatus.partialContent
      ..headers.contentLength = length
      ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..headers.contentType = _contentTypeOf(_upstream!);
    if (range != null) {
      request.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$serveEnd/$_totalBytes',
      );
    }
    if (request.method == 'HEAD') {
      await request.response.close();
      return;
    }
    var remaining = length;
    var offset = start;
    while (remaining > 0) {
      final chunk = offset ~/ kChunkBytes;
      final within = offset - chunkStart(chunk);
      final take = math.min(remaining, kChunkBytes - within);
      await request.response.addStream(
        _chunkFile(chunk).openRead(within, within + take),
      );
      offset += take;
      remaining -= take;
    }
    await request.response.close();
  }

  ContentType _contentTypeOf(Uri uri) {
    return switch (_extensionOf(uri)) {
      'mkv' => ContentType('video', 'x-matroska'),
      'webm' => ContentType('video', 'webm'),
      'ts' || 'm2ts' => ContentType('video', 'mp2t'),
      'avi' => ContentType('video', 'x-msvideo'),
      'mov' => ContentType('video', 'quicktime'),
      _ => ContentType('video', 'mp4'),
    };
  }

  // -------------------------------------------------------------------------
  // Playhead, gate, throughput, lifecycle
  // -------------------------------------------------------------------------

  /// Tells the cache where playback is (seek reprioritisation). Debounced by
  /// the caller; here it simply moves the window and wakes the workers.
  void setPlayhead(Duration position, Duration? mediaDuration) {
    if (isHls) {
      _playheadPosition = position;
      _playheadSegment = hlsSegmentIndexAt(_hlsDurations, position);
      _evictHls();
    } else if (mediaDuration != null && mediaDuration > Duration.zero) {
      _playheadByte = byteForPosition(
        position: position,
        duration: mediaDuration,
        totalBytes: _totalBytes,
      );
      _evict();
    }
    _notifyWaiters();
    _spawnWorkers();
  }

  /// Waits until [target] playable seconds are ahead, the download
  /// completes, the session fails, or [ceiling] passes. [onTick] fires
  /// ~4x/second for the status line. Returns true when the target was met.
  Future<bool> waitForGate({
    required Duration target,
    Duration ceiling = kChunkGateCeiling,
    void Function()? onTick,
  }) async {
    final deadline = DateTime.now().add(ceiling);
    while (!_disposed && !_failed) {
      if (ahead >= target || complete) return true;
      if (DateTime.now().isAfter(deadline)) return ahead >= target;
      onTick?.call();
      await _waitForChange(const Duration(milliseconds: 250));
    }
    return ahead >= target;
  }

  void _noteBytes(int bytes) {
    _bytesSinceSample += bytes;
    final now = DateTime.now();
    final elapsedMs = now.difference(_lastSampleAt).inMilliseconds;
    if (elapsedMs >= 500 && _bytesSinceSample > 0) {
      final instant = _bytesSinceSample * 8 / (elapsedMs / 1000);
      _throughputBps = _throughputBps == null
          ? instant
          : _throughputBps! * 0.6 + instant * 0.4;
      _bytesSinceSample = 0;
      _lastSampleAt = now;
    }
  }

  Future<void> _waitForChange(Duration timeout) {
    final completer = Completer<void>();
    _waiters.add(completer);
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _waiters.remove(completer);
      },
    );
  }

  void _notifyWaiters() {
    final waiters = List<Completer<void>>.of(_waiters);
    _waiters.clear();
    for (final w in waiters) {
      if (!w.isCompleted) w.complete();
    }
  }

  /// Stops workers + server and deletes the cache. Safe to call twice.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _notifyWaiters();
    try {
      await _server?.close(force: true);
    } on Object {
      // Already closed.
    }
    _server = null;
    try {
      if (_dir.existsSync()) await _dir.delete(recursive: true);
    } on Object {
      // Temp storage; the OS reclaims it eventually.
    }
  }
}
