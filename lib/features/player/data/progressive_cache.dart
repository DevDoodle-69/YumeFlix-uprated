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
///  * HLS VOD media playlists: segments are prefetched in parallel ahead of
///    the playhead segment and the playlist is rewritten to localhost, so
///    segment fetches hit disk instead of the CDN. Master playlists stay
///    with libVLC's adaptive logic (rewriting a ladder means choosing rungs
///    ourselves, badly); live playlists are never touched.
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

  /// HLS state: every upstream URI the rewritten playlist references, by
  /// index; segment indices in playlist order.
  final List<Uri> _hlsUpstreams = <Uri>[];
  final List<int> _hlsSegmentOrder = <int>[];
  List<Duration> _hlsDurations = const <Duration>[];
  String _hlsPlaylist = '';
  int _playheadSegment = 0;
  final Set<int> _hlsHave = <int>{};
  final Set<int> _hlsInFlight = <int>{};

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
    if (isHls && _hlsHave.isNotEmpty && _hlsDurations.isNotEmpty) {
      var bytes = 0;
      var seconds = 0.0;
      for (var i = 0; i < _hlsSegmentOrder.length; i++) {
        if (!_hlsHave.contains(_hlsSegmentOrder[i])) continue;
        if (i >= _hlsDurations.length) break;
        final f = _segmentFile(_hlsSegmentOrder[i]);
        if (f.existsSync()) {
          bytes += f.lengthSync();
          seconds += _hlsDurations[i].inMilliseconds / 1000;
        }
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
      var total = Duration.zero;
      for (var i = _playheadSegment; i < _hlsSegmentOrder.length; i++) {
        if (!_hlsHave.contains(_hlsSegmentOrder[i])) break;
        if (i < _hlsDurations.length) total += _hlsDurations[i];
      }
      return total;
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
      return _hlsSegmentOrder.isNotEmpty &&
          _hlsSegmentOrder.every(_hlsHave.contains);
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
      session._desiredConnections = baseConnectionsFor(tier);
      final ok = kind == SourceKind.hls
          ? await session._startHls(upstream, startPosition)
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

  Future<bool> _startHls(Uri upstream, Duration startPosition) async {
    final client = _newClient();
    try {
      final result = await _get(
        client,
        upstream,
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
      // Master ladder or live edge: libVLC adaptive owns it. Rewriting a
      // master means picking rungs ourselves; a live playlist moves.
      if (isMasterPlaylist(body) || !isVodPlaylist(body)) return false;
      _hlsDurations = hlsSegmentDurations(body);
      if (_hlsDurations.isEmpty) return false;
      final playlistUrl = result.finalUrl;
      // Segment order = bare lines in order; tag URIs (keys/maps) are
      // registered too but are not segments.
      for (final line in body.split('\n')) {
        final t = line.trim();
        if (t.isEmpty || t.startsWith('#')) continue;
        _hlsSegmentOrder.add(_registerHlsUpstream(playlistUrl.resolve(t)));
      }
      if (_hlsSegmentOrder.isEmpty) return false;
      _hlsPlaylist = rewriteHlsPlaylist(
        content: body,
        playlistUrl: playlistUrl,
        localUrlFor: (uri) =>
            'http://127.0.0.1:__PORT__/$_token/seg/${_registerHlsUpstream(uri)}',
      );
      _playheadSegment = hlsSegmentIndexAt(_hlsDurations, startPosition);
      return true;
    } on Object {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  int _registerHlsUpstream(Uri uri) {
    final existing = _hlsUpstreams.indexOf(uri);
    if (existing >= 0) return existing;
    _hlsUpstreams.add(uri);
    return _hlsUpstreams.length - 1;
  }

  int? _nextHlsSegment() {
    // Prefetch window: ahead of the playhead, bounded so a long film does
    // not download itself whole onto a stick. Backpressure via the cap.
    final capSegments = math.max(
      12,
      cacheCapBytesFor(tier) ~/ (2 * 1024 * 1024),
    );
    for (
      var i = _playheadSegment;
      i < _hlsSegmentOrder.length && i < _playheadSegment + capSegments;
      i++
    ) {
      final index = _hlsSegmentOrder[i];
      if (!_hlsHave.contains(index) && !_hlsInFlight.contains(index)) {
        return index;
      }
    }
    return null;
  }

  Future<void> _hlsWorker() async {
    final client = _newClient();
    try {
      while (!_disposed && !_failed) {
        if (_activeWorkers > _desiredConnections) return;
        final index = _nextHlsSegment();
        if (index == null) {
          if (complete) return;
          await _waitForChange(const Duration(seconds: 2));
          continue;
        }
        _hlsInFlight.add(index);
        try {
          await _downloadHlsSegment(client, index);
          if (_recentErrors > 0) _recentErrors--;
        } on Object {
          _recentErrors++;
          _desiredConnections = adaptConnections(
            current: _desiredConnections,
            throughputBeforeBps: null,
            throughputAfterBps: null,
            recentErrors: _recentErrors,
          );
          await Future<void>.delayed(const Duration(milliseconds: 600));
        } finally {
          _hlsInFlight.remove(index);
          _notifyWaiters();
        }
      }
    } finally {
      _activeWorkers--;
      client.close(force: true);
    }
  }

  Future<void> _downloadHlsSegment(HttpClient client, int index) async {
    final result = await _get(
      client,
      _hlsUpstreams[index],
    ).timeout(const Duration(seconds: 20));
    final response = result.response;
    if (response.statusCode >= 400) {
      await response.drain<void>().catchError((Object _) {});
      throw HttpException('segment $index: HTTP ${response.statusCode}');
    }
    final tmp = File('${_dir.path}/seg_$index.part');
    final sink = tmp.openWrite();
    try {
      await for (final data in response.timeout(const Duration(seconds: 30))) {
        if (_disposed) throw const HttpException('disposed');
        sink.add(data);
        _noteBytes(data.length);
        _downloadedBytes += data.length;
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    await tmp.rename(_segmentFile(index).path);
    _hlsHave.add(index);
    _evictHls();
    _notifyWaiters();
  }

  void _evictHls() {
    // Keep a few segments behind for back-seek; delete the rest.
    final keepFrom = math.max(0, _playheadSegment - 4);
    for (var i = 0; i < keepFrom && i < _hlsSegmentOrder.length; i++) {
      final index = _hlsSegmentOrder[i];
      if (_hlsHave.remove(index)) {
        unawaited(
          _segmentFile(index)
              .delete()
              .catchError((Object _) => _segmentFile(index)),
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
      if (isHls && parts[1] == 'seg' && parts.length >= 3) {
        final index = int.tryParse(parts[2]);
        if (index == null || index < 0 || index >= _hlsUpstreams.length) {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
        }
        await _serveHlsSegment(request, index);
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

  Future<void> _serveHlsSegment(HttpRequest request, int index) async {
    if (!_hlsHave.contains(index)) {
      // On-demand: fetch it now (a seek landed here) rather than 404ing.
      if (!_hlsInFlight.contains(index)) {
        _hlsInFlight.add(index);
        final client = _newClient();
        unawaited(
          _downloadHlsSegment(
            client,
            index,
          ).catchError((Object _) {}).whenComplete(() {
            _hlsInFlight.remove(index);
            client.close(force: true);
            _notifyWaiters();
          }),
        );
      }
      final deadline = DateTime.now().add(kChunkServeWait);
      while (!_hlsHave.contains(index) &&
          !_disposed &&
          DateTime.now().isBefore(deadline)) {
        await _waitForChange(const Duration(milliseconds: 250));
      }
    }
    final file = _segmentFile(index);
    if (!_hlsHave.contains(index) || !file.existsSync()) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
      return;
    }
    final length = file.lengthSync();
    // Byte-range segments (EXT-X-BYTERANGE / EXT-X-MAP): libVLC asks for
    // a slice of one big file per segment. Serving the whole file for
    // every segment (the 3.3.0 behaviour) destroys segment timing —
    // racing scenes, timeline jumps. Honour Range exactly.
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
