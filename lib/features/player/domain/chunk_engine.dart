/// The 3.3.0 chunk engine's pure decisions.
///
/// Why a new engine at all: the 3.2.x pre-buffer gate held libVLC paused and
/// hoped its internal buffer filled. For direct files it does not fill in any
/// way we can measure — buffered-ahead was an estimate from byte counters,
/// often unknown, and the gate released on a grace timer. On device (Doraemon
/// 1080p x265 Bluray, 2026-12-24) the clock ran 0:40→1:00 while the picture
/// froze for seconds at a time. Pausing an engine you do not control is not
/// buffering.
///
/// So the app now owns the bytes. Direct-file VOD is downloaded by us, in
/// parallel ranged connections, into a disk chunk cache, and libVLC reads it
/// back from a localhost range server at local speed (progressive_cache.dart).
/// This file is every decision that engine makes that can be tested without
/// a socket: what kind of source this is, what bitrate it probably needs,
/// whether the measured throughput can sustain it, which chunks to fetch in
/// which order, how much playable time is really ahead, when a frozen picture
/// is a decoder problem rather than a network one, and which candidate source
/// is actually playable rather than merely fast to answer.
///
/// Patterns this follows, from players that solved the same problem:
///  * NoBuf-class progressive downloaders: a ~60 s prebuffer window kept
///    continuously, fragment sizes ramping 512 KiB→8 MiB, a byte-range
///    sidecar over a disk cache, ~3 parallel connections beating per-
///    connection CDN throttling, overlapping ranges deduplicated, seek
///    reprioritisation debounced, background fill of gaps, a cache cap with
///    backpressure instead of unbounded growth.
///  * Nuvio/Stremio-class TV players: parallel byte ranges for MKV/MP4,
///    segments for HLS/DASH, more connections when the CDN throttles per
///    connection, a disk progressive cache separate from the RAM buffer, and
///    downloading ahead as a shock absorber. Their cache defaults (2 GiB)
///    assume storage a Fire Stick does not have, so caps here are tiered.
///  * ExoPlayer: SimpleCache LRU + CacheWriter preload ahead of the playhead.
///  * The honest limit all of them share: buffer is measured in playable
///    seconds, and a large buffer only postpones a stall when throughput is
///    below bitrate. It cannot fix an unsustainable source — switching to a
///    playable one can, which is why source intelligence is half this file.
library;

import 'dart:math' as math;

import '../../../core/providers/device_info_provider.dart';

/// What shape a source is, for engine routing.
enum SourceKind {
  /// One http(s) file (mp4/mkv/webm/avi/ts/unknown non-playlist): the chunk
  /// cache downloads it in parallel ranges.
  directFile,

  /// An HLS playlist: segments are prefetched into the cache and the
  /// playlist rewritten to localhost when it is a media playlist.
  hls,

  /// A DASH manifest: libVLC adaptive owns it (ClearKey already proxies).
  dash,

  /// Live: no ahead exists to accumulate. Bypass.
  live,

  /// Torrent: the torrent engine already pieces + caches. Bypass.
  torrent,

  /// A file already on disk. Bypass.
  localFile,

  /// Anything else (rtsp, unknown scheme): hand to libVLC untouched.
  other,
}

const Set<String> _directExtensions = <String>{
  'mp4',
  'mkv',
  'webm',
  'avi',
  'mov',
  'm4v',
  'ts',
  'm2ts',
  'wmv',
  'flv',
  'mpg',
  'mpeg',
  '3gp',
  'ogv',
};

/// Classifies a playable URL for the chunk engine. [isLive] is the caller's
/// verdict (isLiveSource knows the item type; a URL alone cannot always say).
SourceKind classifySource(String url, {required bool isLive}) {
  final lower = url.trim().toLowerCase();
  if (lower.startsWith('magnet:') || lower.endsWith('.torrent')) {
    return SourceKind.torrent;
  }
  if (lower.startsWith('/') || lower.startsWith('file:')) {
    return SourceKind.localFile;
  }
  if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
    return SourceKind.other;
  }
  if (isLive) return SourceKind.live;
  final path = Uri.tryParse(lower)?.path ?? lower;
  if (path.endsWith('.m3u8') || path.endsWith('.m3u')) return SourceKind.hls;
  if (path.endsWith('.mpd')) return SourceKind.dash;
  final dot = path.lastIndexOf('.');
  if (dot >= 0 && dot > path.lastIndexOf('/')) {
    final ext = path.substring(dot + 1);
    if (_directExtensions.contains(ext)) return SourceKind.directFile;
  }
  // No recognisable extension: plugin CDNs serve direct files from opaque
  // paths constantly (…/download?id=…). The cache probe decides by response:
  // a playlist content-type or a range-refusing tiny body falls back to
  // direct libVLC play, so treating the unknown as a file is the useful
  // default and the fallback keeps it safe.
  return SourceKind.directFile;
}

/// Whether the chunk engine should own this source at all.
/// 3.3.2 hybrid: direct files (parallel ranged chunks, proven 3.3.0) AND
/// HLS VOD (correct segment read-ahead, below). 3.3.1 bypassed HLS after
/// device racing, but that threw away background preloading entirely —
/// mid-film buffering is exactly what the viewer then reported. The 3.3.0
/// HLS proxy raced for two concrete reasons, both fixed in the parser/
/// rewriter below: byte-range segments were served the whole underlying
/// file, and duplicate segment URIs collapsed to one cached file. Now
/// every segment is downloaded as its exact bytes (Range slice when
/// EXT-X-BYTERANGE/MAP says so), keyed by playlist index, the byte-range
/// tags are stripped from the rewritten playlist (the slice IS the
/// segment), and every timing tag — EXTINF, DISCONTINUITY,
/// PROGRAM-DATE-TIME, TARGETDURATION, MEDIA-SEQUENCE — is preserved
/// verbatim. Live/DASH/torrent/local still bypass; any HLS parse/proxy
/// failure falls back to direct libVLC play.
bool chunkEngineApplies(SourceKind kind) =>
    kind == SourceKind.directFile || kind == SourceKind.hls;

/// Continuous read-ahead the background loader keeps filled while playing:
/// next moments are always already on disk before the clock reaches them.
/// Larger than the start gate — the gate decides when playback may begin,
/// this decides how much shock absorber exists once it has.
Duration readAheadTargetFor(DeviceTier tier) => switch (tier) {
  DeviceTier.low => const Duration(seconds: 60),
  DeviceTier.standard => const Duration(seconds: 90),
  DeviceTier.high => const Duration(seconds: 120),
};

/// HLS segment downloads in parallel. Segments are already CDN-sized;
/// more than three mostly fights the playhead segment for bandwidth.
const int kHlsMaxConnections = 3;

// ---------------------------------------------------------------------------
// Bitrate estimation
// ---------------------------------------------------------------------------

/// Video codec a label claims, when it claims one.
enum LabelCodec { hevc, avc, av1, unknown }

LabelCodec codecFromLabel(String label) {
  final s = label.toLowerCase();
  if (RegExp(r'\b(x265|h\.?265|hevc)\b').hasMatch(s)) return LabelCodec.hevc;
  if (RegExp(r'\b(av1)\b').hasMatch(s)) return LabelCodec.av1;
  if (RegExp(r'\b(x264|h\.?264|avc)\b').hasMatch(s)) return LabelCodec.avc;
  return LabelCodec.unknown;
}

/// Picture height a label claims (1080 for "1080p", "1920x1080", "FHD"), or
/// null when it claims none.
int? heightFromLabel(String label) {
  final s = label.toLowerCase();
  final dims = RegExp(r'\b\d{3,5}\s*[x×]\s*(\d{3,5})\b').firstMatch(s);
  if (dims != null) return int.tryParse(dims.group(1)!);
  final scan = RegExp(r'\b(2160|1440|1080|720|576|480|360|240)\s*[pi]\b')
      .firstMatch(s);
  if (scan != null) return int.tryParse(scan.group(1)!);
  if (RegExp(r'\b(4k|uhd|ultra[-\s]?hd)\b').hasMatch(s)) return 2160;
  if (RegExp(r'\b(2k|qhd)\b').hasMatch(s)) return 1440;
  if (RegExp(r'\b(fhd|full[-\s]?hd)\b').hasMatch(s)) return 1080;
  if (RegExp(r'\bhd\b').hasMatch(s)) return 720;
  if (RegExp(r'\bsd\b').hasMatch(s)) return 480;
  return null;
}

/// A file size written in a label ("2.1 GB", "700 MB", "1,4 GiB"), in bytes.
int? sizeFromLabel(String label) {
  final m = RegExp(
    r'(\d+(?:[.,]\d+)?)\s*([KMGT])i?B\b',
    caseSensitive: false,
  ).firstMatch(label);
  if (m == null) return null;
  final value = double.tryParse(m.group(1)!.replaceAll(',', '.'));
  if (value == null || value <= 0) return null;
  final mult = switch (m.group(2)!.toUpperCase()) {
    'K' => 1024,
    'M' => 1024 * 1024,
    'G' => 1024 * 1024 * 1024,
    _ => 1024 * 1024 * 1024 * 1024,
  };
  return (value * mult).round();
}

/// Typical total bitrate (video+audio, bits/second) for a rendition, from
/// height + codec + release class. Deliberately mid-to-high: underestimating
/// bitrate is what lets an unsustainable source start and then freeze.
double typicalBitrateBps({
  required int? height,
  required LabelCodec codec,
  required String label,
}) {
  final s = label.toLowerCase();
  // Release class moves bitrate as much as resolution does: a Bluray remux
  // and a WEB-DL at the same height are different animals.
  final releaseFactor = RegExp(r'\b(bluray|blu-ray|remux|bdrip)\b').hasMatch(s)
      ? 1.45
      : RegExp(r'\b(web-?dl|webrip|hdtv)\b').hasMatch(s)
      ? 1.0
      : RegExp(r'\b(hdrip|cam|ts|dvdrip)\b').hasMatch(s)
      ? 0.7
      : 1.15;
  final codecFactor = switch (codec) {
    LabelCodec.hevc => 0.62,
    LabelCodec.av1 => 0.52,
    LabelCodec.avc => 1.0,
    LabelCodec.unknown => 0.85,
  };
  final baseMbps = switch (height) {
    null => 4.0,
    <= 360 => 0.8,
    <= 480 => 1.4,
    <= 576 => 2.0,
    <= 720 => 4.5,
    <= 1080 => 9.0,
    <= 1440 => 16.0,
    _ => 28.0,
  };
  return baseMbps * 1e6 * codecFactor * releaseFactor;
}

/// Best estimate of a source's bitrate in bits/second.
///
/// Exact when size + duration are known (label size or measured content
/// length over runtime); otherwise the label model above. [duration] is the
/// title runtime when known.
double estimateBitrateBps({
  required String label,
  int? sizeBytes,
  Duration? duration,
}) {
  final size = sizeBytes ?? sizeFromLabel(label);
  if (size != null && duration != null && duration > Duration.zero) {
    final bps = size * 8 / (duration.inMilliseconds / 1000);
    // A size/duration pair that implies nonsense (a sample file, a wrong
    // runtime) is worse than the model.
    if (bps > 200e3 && bps < 120e6) return bps;
  }
  return typicalBitrateBps(
    height: heightFromLabel(label),
    codec: codecFromLabel(label),
    label: label,
  );
}

// ---------------------------------------------------------------------------
// Playability: throughput vs bitrate
// ---------------------------------------------------------------------------

/// Headroom demanded before a source is called sustainable. Throughput
/// exactly equal to bitrate stalls on the first dip; ABR practice keeps a
/// 0.7–0.8 safety factor, which inverted is ~1.3x.
const double kSustainableRatio = 1.3;

/// Below this ratio a source will stall no matter how much prebuffer it gets:
/// the buffer drains faster than it fills, forever.
const double kHopelessRatio = 0.85;

enum Playability {
  /// Throughput sustains the bitrate with headroom.
  sustainable,

  /// Tight: prebuffer + parallel connections may carry it; watch it.
  marginal,

  /// Throughput below bitrate: buffering only postpones the freeze.
  unsustainable,

  /// Not measured yet.
  unknown,
}

Playability playabilityFor({
  required double? throughputBps,
  required double bitrateBps,
}) {
  if (throughputBps == null || throughputBps <= 0 || bitrateBps <= 0) {
    return Playability.unknown;
  }
  final ratio = throughputBps / bitrateBps;
  if (ratio >= kSustainableRatio) return Playability.sustainable;
  if (ratio >= kHopelessRatio) return Playability.marginal;
  return Playability.unsustainable;
}

/// One candidate as source intelligence sees it.
class SourceCandidateFacts {
  const SourceCandidateFacts({
    required this.index,
    required this.kind,
    required this.bitrateBps,
    this.throughputBps,
    this.tried = false,
  });

  final int index;
  final SourceKind kind;
  final double bitrateBps;

  /// Measured throughput (probe or prefetch), bytes/second→bits here:
  /// bits/second to match [bitrateBps]. Null when unmeasured.
  final double? throughputBps;
  final bool tried;

  double? get ratio => throughputBps == null || bitrateBps <= 0
      ? null
      : throughputBps! / bitrateBps;

  Playability get playability =>
      playabilityFor(throughputBps: throughputBps, bitrateBps: bitrateBps);
}

/// Picks a better source to switch to when [current] cannot sustain playback,
/// or null to stay. Playable-first: a sustainable HLS ladder (which can step
/// down) or a lower-bitrate file beats a prettier unsustainable one. Never
/// returns a tried source, never the current one, and only switches on
/// evidence — an unmeasured alternative is a guess, taken only when the
/// current source is proven unsustainable and the alternative's bitrate is
/// materially lower or adaptive.
int? betterPlayableSource({
  required SourceCandidateFacts current,
  required List<SourceCandidateFacts> candidates,
}) {
  if (current.playability != Playability.unsustainable &&
      current.playability != Playability.marginal) {
    return null;
  }
  SourceCandidateFacts? best;
  var bestScore = -1.0;
  for (final c in candidates) {
    if (c.index == current.index || c.tried) continue;
    if (c.kind == SourceKind.torrent || c.kind == SourceKind.localFile) {
      continue;
    }
    final ratio = c.ratio;
    // Score: measured ratio wins; HLS gets an adaptive bonus (it can step
    // down instead of freezing); unmeasured lower-bitrate is a weak claim.
    final double score = ratio != null
        ? ratio + (c.kind == SourceKind.hls ? 0.35 : 0)
        : (c.kind == SourceKind.hls
              ? 1.05
              : (c.bitrateBps < current.bitrateBps * 0.7 ? 0.95 : -1.0));
    if (score < 0) continue;
    // Only switch to something plausibly sustainable, or — when current is
    // hopeless — to the best available even if marginal.
    final floor = current.playability == Playability.unsustainable
        ? kHopelessRatio
        : kSustainableRatio;
    if (score < floor) continue;
    if (score > bestScore) {
      bestScore = score;
      best = c;
    }
  }
  return best?.index;
}

/// Orders candidates playable-first for failover: sustainable measured first
/// (highest ratio), then adaptive HLS, then unmeasured, then marginal, then
/// unsustainable last. Quality order breaks ties (stable by input order).
List<int> rankPlayableFirst(List<SourceCandidateFacts> candidates) {
  int band(SourceCandidateFacts c) => switch (c.playability) {
    Playability.sustainable => 0,
    Playability.unknown => c.kind == SourceKind.hls ? 1 : 2,
    Playability.marginal => 3,
    Playability.unsustainable => 4,
  };
  final order = List<int>.generate(candidates.length, (i) => i);
  order.sort((a, b) {
    final ca = candidates[a];
    final cb = candidates[b];
    final byBand = band(ca).compareTo(band(cb));
    if (byBand != 0) return byBand;
    final ra = ca.ratio ?? 0;
    final rb = cb.ratio ?? 0;
    if (ra != rb) return rb.compareTo(ra);
    return a.compareTo(b);
  });
  return <int>[for (final i in order) candidates[i].index];
}

// ---------------------------------------------------------------------------
// Chunk geometry + scheduling
// ---------------------------------------------------------------------------

/// Chunk size ramp (NoBuf pattern): small first fragments so the head and
/// the playhead land fast, growing to large fragments for throughput.
/// Index = chunk ordinal from the playhead region; sizes cap at 8 MiB.
int chunkSizeForOrdinal(int ordinal) {
  const ramp = <int>[512 * 1024, 1024 * 1024, 2 * 1024 * 1024, 4 * 1024 * 1024];
  if (ordinal < ramp.length) return ramp[ordinal];
  return 8 * 1024 * 1024;
}

/// The fixed chunk size the cache actually stores. A ramp complicates the
/// byte-range sidecar (chunk n's offset depends on every size before it);
/// 4 MiB fixed chunks with the ramp applied to *request* grouping gets the
/// same fast-head effect with trivial offset math: chunk i is always
/// [i*4MiB, (i+1)*4MiB). Requests for the first chunks are issued first and
/// in parallel, which is the part that matters.
const int kChunkBytes = 4 * 1024 * 1024;

int chunkCountFor(int totalBytes) =>
    totalBytes <= 0 ? 0 : (totalBytes + kChunkBytes - 1) ~/ kChunkBytes;

int chunkStart(int chunk) => chunk * kChunkBytes;

int chunkEndExclusive(int chunk, int totalBytes) =>
    math.min(chunkStart(chunk) + kChunkBytes, totalBytes);

/// Parallel connections by tier. More connections beat per-connection CDN
/// throttling (Nuvio), but each is a socket + TLS + disk writer on weak
/// silicon. Adaptive within the session: see [adaptConnections].
int baseConnectionsFor(DeviceTier tier) => switch (tier) {
  DeviceTier.low => 3,
  DeviceTier.standard => 4,
  DeviceTier.high => 6,
};

const int kMaxConnections = 8;
const int kMinConnections = 1;

/// Adapts the connection count from measured behaviour: if adding connections
/// raised aggregate throughput, keep climbing (throttled-per-connection CDN);
/// if the server errors/429s or throughput fell, back off. [recentErrors] is
/// connection-level failures in the last window.
int adaptConnections({
  required int current,
  required double? throughputBeforeBps,
  required double? throughputAfterBps,
  required int recentErrors,
}) {
  if (recentErrors >= 2) {
    return math.max(kMinConnections, current - 2);
  }
  if (recentErrors == 1) return math.max(kMinConnections, current - 1);
  if (throughputBeforeBps != null &&
      throughputAfterBps != null &&
      throughputBeforeBps > 0) {
    if (throughputAfterBps > throughputBeforeBps * 1.15) {
      return math.min(kMaxConnections, current + 1);
    }
    if (throughputAfterBps < throughputBeforeBps * 0.8) {
      return math.max(kMinConnections, current - 1);
    }
  }
  return current;
}

/// Disk cache cap by tier. Separate from the RAM buffer (network_buffer):
/// this is storage, and a TV stick may have very little. The cap bounds the
/// downloaded window; chunks behind the playhead are evicted past the
/// behind-window. Whole-title caching happens naturally when the title fits.
int cacheCapBytesFor(DeviceTier tier) => switch (tier) {
  DeviceTier.low => 384 * 1024 * 1024,
  DeviceTier.standard => 768 * 1024 * 1024,
  DeviceTier.high => 1536 * 1024 * 1024,
};

/// How much downloaded media to keep behind the playhead (back-seek without
/// re-download), in bytes of cache. The rest of the cap is ahead-window.
int behindWindowBytesFor(DeviceTier tier) => switch (tier) {
  DeviceTier.low => 32 * 1024 * 1024,
  DeviceTier.standard => 64 * 1024 * 1024,
  DeviceTier.high => 128 * 1024 * 1024,
};

/// Playable seconds to hold ahead before first play, by tier. The NoBuf
/// window is ~60 s continuously; low tier starts a little earlier because
/// its disk/CPU also has to keep up, high tier can afford the full window.
Duration prebufferTargetFor(DeviceTier tier) => switch (tier) {
  // 3.4.2: release earlier. 45–60 s of gate on a huge direct file
  // read as "0%, never started" on device; background fill keeps
  // loading ahead after first frame either way.
  DeviceTier.low => const Duration(seconds: 20),
  DeviceTier.standard => const Duration(seconds: 30),
  DeviceTier.high => const Duration(seconds: 30),
};

/// Rebuffer hold target: higher than a thimbleful, hysteresis so a stall
/// does not restart into the next stall seconds later.
Duration rebufferTargetFor(DeviceTier tier) => switch (tier) {
  DeviceTier.low => const Duration(seconds: 30),
  DeviceTier.standard => const Duration(seconds: 45),
  DeviceTier.high => const Duration(seconds: 45),
};

/// Longest the initial chunk gate may hold before playing anyway (or
/// switching source when intelligence says unsustainable). A slow source
/// must not spinner forever; past this, honest playback + failover judge it.
const Duration kChunkGateCeiling = Duration(seconds: 15);

/// The next chunks to download, in priority order, deduplicated against
/// [have] and [inFlight].
///
/// Priority: the head chunk (container header), the tail chunk (MKV cues /
/// MP4 moov often live at the end — VLC asks for it immediately), the
/// playhead chunk, then sequentially ahead from the playhead, then gap-fill
/// behind/ahead within the window. Only chunks inside
/// [windowStartChunk, windowEndChunk] are scheduled (backpressure: the cap
/// is a window, not a suggestion).
List<int> scheduleChunks({
  required int totalBytes,
  required int playheadByte,
  required Set<int> have,
  required Set<int> inFlight,
  required int windowStartChunk,
  required int windowEndChunk,
  int limit = 64,
}) {
  final total = chunkCountFor(totalBytes);
  if (total == 0) return const <int>[];
  final playheadChunk = (playheadByte ~/ kChunkBytes).clamp(0, total - 1);
  final out = <int>[];
  final seen = <int>{};
  void add(int chunk, {bool force = false}) {
    if (out.length >= limit) return;
    if (chunk < 0 || chunk >= total) return;
    // Head/tail bypass the window: the index is asked for on every seek,
    // wherever the playhead window currently sits.
    if (!force && (chunk < windowStartChunk || chunk > windowEndChunk)) {
      return;
    }
    if (have.contains(chunk) || inFlight.contains(chunk)) return;
    if (!seen.add(chunk)) return;
    out.add(chunk);
  }

  add(0, force: true);
  add(total - 1, force: true);
  add(playheadChunk);
  // Sequentially ahead: contiguous ahead is playable time; scattered chunks
  // are not.
  for (
    var c = playheadChunk + 1;
    c <= windowEndChunk && out.length < limit;
    c++
  ) {
    add(c);
  }
  // Gap-fill inside the window (behind the playhead, for back-seek).
  for (var c = windowStartChunk; c < playheadChunk && out.length < limit; c++) {
    add(c);
  }
  return out;
}

/// Contiguous downloaded bytes starting at [fromByte]. This — not total
/// downloaded — is the buffer: a hole at the playhead is a stall however
/// much sits beyond it.
int contiguousBytesFrom({
  required int fromByte,
  required Set<int> have,
  required int totalBytes,
}) {
  if (totalBytes <= 0 || fromByte >= totalBytes) return 0;
  var chunk = fromByte ~/ kChunkBytes;
  if (!have.contains(chunk)) return 0;
  var end = chunkEndExclusive(chunk, totalBytes);
  chunk++;
  while (chunk < chunkCountFor(totalBytes) && have.contains(chunk)) {
    end = chunkEndExclusive(chunk, totalBytes);
    chunk++;
  }
  return math.max(0, end - fromByte);
}

/// Playable seconds ahead of the playhead from contiguous bytes and the
/// measured/estimated bitrate. Buffer in seconds, not bytes: 50 MB is a
/// minute of Bluray and ten minutes of SD.
Duration playableAhead({
  required int contiguousBytes,
  required double bitrateBps,
}) {
  if (contiguousBytes <= 0 || bitrateBps <= 0) return Duration.zero;
  final seconds = contiguousBytes * 8 / bitrateBps;
  return Duration(milliseconds: (seconds * 1000).round());
}

/// Byte offset a position maps to, assuming roughly constant bitrate.
/// Containers vary, so this is a scheduling estimate, never a seek truth —
/// VLC's own range requests correct it the moment it reads.
int byteForPosition({
  required Duration position,
  required Duration duration,
  required int totalBytes,
}) {
  if (duration <= Duration.zero || totalBytes <= 0) return 0;
  final fraction = (position.inMilliseconds / duration.inMilliseconds).clamp(
    0.0,
    1.0,
  );
  return (fraction * totalBytes).round();
}

/// Chunks to evict: downloaded chunks entirely behind
/// playhead − behindWindow, oldest first, until cached bytes fit the cap.
/// The head and tail chunks are pinned (VLC re-asks for the index on seek).
List<int> evictionPlan({
  required Set<int> have,
  required int totalBytes,
  required int playheadByte,
  required int behindWindowBytes,
  required int capBytes,
}) {
  final total = chunkCountFor(totalBytes);
  var cached = 0;
  for (final c in have) {
    cached += chunkEndExclusive(c, totalBytes) - chunkStart(c);
  }
  final behindLimit = playheadByte - behindWindowBytes;
  final candidates =
      have
          .where(
            (c) =>
                c != 0 &&
                c != total - 1 &&
                chunkEndExclusive(c, totalBytes) <= behindLimit,
          )
          .toList()
        ..sort();
  final evict = <int>[];
  for (final c in candidates) {
    if (cached <= capBytes && chunkEndExclusive(c, totalBytes) <= behindLimit) {
      // Even under cap, far-behind chunks are dead weight on small storage;
      // evict them once they are beyond the behind window.
      evict.add(c);
      cached -= chunkEndExclusive(c, totalBytes) - chunkStart(c);
    }
  }
  return evict;
}

/// Parses an HTTP Range header ("bytes=start-end", "bytes=start-",
/// "bytes=-suffix") against [totalBytes]. Returns inclusive [start, end],
/// or null for no/invalid range (serve 200) — multi-range is refused the
/// same way, VLC does not send it.
({int start, int end})? parseRangeHeader(String? header, int totalBytes) {
  if (header == null || totalBytes <= 0) return null;
  final m = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header.trim());
  if (m == null) return null;
  final startText = m.group(1)!;
  final endText = m.group(2)!;
  if (startText.isEmpty && endText.isEmpty) return null;
  if (startText.isEmpty) {
    final suffix = int.tryParse(endText);
    if (suffix == null || suffix <= 0) return null;
    return (start: math.max(0, totalBytes - suffix), end: totalBytes - 1);
  }
  final start = int.tryParse(startText);
  if (start == null || start < 0 || start >= totalBytes) return null;
  var end = endText.isEmpty ? totalBytes - 1 : int.tryParse(endText);
  if (end == null || end < start) return null;
  end = math.min(end, totalBytes - 1);
  return (start: start, end: end);
}

/// Parses a Content-Range response header: "bytes start-end/total" (total
/// may be *). Null when malformed.
({int start, int end, int? total})? parseContentRange(String? header) {
  if (header == null) return null;
  final m = RegExp(r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$').firstMatch(header.trim());
  if (m == null) return null;
  return (
    start: int.parse(m.group(1)!),
    end: int.parse(m.group(2)!),
    total: m.group(3) == '*' ? null : int.parse(m.group(3)!),
  );
}

// ---------------------------------------------------------------------------
// Frozen-frame guard
// ---------------------------------------------------------------------------

/// What a frozen picture means and what to do about it.
enum FrozenAction {
  /// Pictures are moving, or the freeze is too brief to judge.
  none,

  /// Pause now (audio must not run away from a frozen frame) and hold for
  /// chunks. First response to a network-shaped freeze.
  pauseAndHold,

  /// Try the alternate decode path once (hw↔sw): audio continuing over a
  /// frozen x265 picture is a decoder-profile mismatch as often as it is
  /// network, and VLC hardware decode has known chipset-specific
  /// frozen/black failures.
  flipDecodePath,

  /// Repeated freezes after hold + decode flip: this source/device pairing
  /// will not play smoothly. Fail over, position preserved.
  failOver,
}

/// How long displayed-pictures may stand still, while position advances and
/// playback is expected, before it is a freeze rather than a hiccup.
const Duration kFrozenThreshold = Duration(seconds: 2);

/// Pure frozen-frame verdict.
///
/// [displayedDelta] is pictures displayed in the window, [positionAdvance]
/// how far the clock ran in the same window. A freeze is position advancing
/// with (near) no pictures. Response escalates with [freezeCount] this
/// attempt and whether the decode flip was already spent.
FrozenAction frozenActionFor({
  required Duration window,
  required int displayedDelta,
  required Duration positionAdvance,
  required bool playbackExpected,
  required bool hasVideoTrack,
  required int freezeCount,
  required bool decodeFlipUsed,
}) {
  if (!playbackExpected || !hasVideoTrack) return FrozenAction.none;
  if (window < kFrozenThreshold) return FrozenAction.none;
  if (positionAdvance < const Duration(seconds: 1)) return FrozenAction.none;
  // A picture or two in two seconds is a slideshow, not playback — but a
  // static scene at low fps still displays *some* pictures. Zero-to-two is
  // the freeze signature from the device video (same frame ~6 s).
  if (displayedDelta > 2) return FrozenAction.none;
  if (freezeCount <= 0) return FrozenAction.pauseAndHold;
  if (!decodeFlipUsed) return FrozenAction.flipDecodePath;
  if (freezeCount >= 2) return FrozenAction.failOver;
  return FrozenAction.pauseAndHold;
}

/// Whether this source should be handed to the hardware decoder regardless
/// of the (historically software-default) preference: HEVC/x265 at 720p+ in
/// software is a slideshow on most phones and every stick — exactly the
/// frozen-picture-with-running-audio signature. The frozen guard's decode
/// flip is the safety net when a chipset's hw path is the broken one.
bool preferHardwareDecodeFor({required String label}) {
  final codec = codecFromLabel(label);
  final height = heightFromLabel(label);
  if (codec == LabelCodec.hevc && (height ?? 1080) >= 720) return true;
  if (codec == LabelCodec.av1 && (height ?? 1080) >= 720) return true;
  if ((height ?? 0) >= 1440) return true;
  return false;
}

// ---------------------------------------------------------------------------
// HLS playlist handling (pure)
// ---------------------------------------------------------------------------

/// Whether a playlist is a master (variant list) rather than media.
bool isMasterPlaylist(String content) => content.contains('#EXT-X-STREAM-INF');

/// Whether a media playlist is VOD (has an end). Live playlists are never
/// rewritten/cached — the edge moves.
bool isVodPlaylist(String content) => content.contains('#EXT-X-ENDLIST');

/// Segment durations from a media playlist, in order.
List<Duration> hlsSegmentDurations(String content) {
  final out = <Duration>[];
  for (final line in content.split('\n')) {
    final t = line.trim();
    if (t.startsWith('#EXTINF:')) {
      final seconds = double.tryParse(t.substring(8).split(',').first);
      if (seconds != null && seconds > 0) {
        out.add(Duration(milliseconds: (seconds * 1000).round()));
      }
    }
  }
  return out;
}

/// Index of the segment containing [position], from segment durations.
int hlsSegmentIndexAt(List<Duration> durations, Duration position) {
  var acc = Duration.zero;
  for (var i = 0; i < durations.length; i++) {
    acc += durations[i];
    if (position < acc) return i;
  }
  return durations.isEmpty ? 0 : durations.length - 1;
}

/// Rewrites a media playlist so every segment/key/map URI points at the
/// local cache server. [localUrlFor] maps a resolved upstream URI to its
/// localhost URL. Tag URIs (EXT-X-KEY, EXT-X-MAP, EXT-X-MEDIA) and bare
/// segment lines both go through it; everything else is preserved verbatim.
String rewriteHlsPlaylist({
  required String content,
  required Uri playlistUrl,
  required String Function(Uri upstream) localUrlFor,
}) {
  final lines = content.split('\n');
  final out = <String>[];
  for (final line in lines) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) {
      out.add(line);
      continue;
    }
    if (trimmed.startsWith('#')) {
      out.add(
        trimmed.replaceAllMapped(RegExp(r'URI="([^"]+)"'), (m) {
          final resolved = playlistUrl.resolve(m.group(1)!);
          return 'URI="${localUrlFor(resolved)}"';
        }),
      );
      continue;
    }
    out.add(localUrlFor(playlistUrl.resolve(trimmed)));
  }
  return out.join('\n');
}

// ---------------------------------------------------------------------------
// HLS read-ahead (3.3.2): parse exactly, download exact bytes, rewrite safely
// ---------------------------------------------------------------------------

/// An EXT-X-BYTERANGE / EXT-X-MAP byte range: [length] bytes at [offset].
class HlsByteRange {
  const HlsByteRange({required this.length, required this.offset});
  final int length;
  final int offset;
  int get endExclusive => offset + length;
  @override
  bool operator ==(Object other) =>
      other is HlsByteRange && other.length == length && other.offset == offset;
  @override
  int get hashCode => Object.hash(length, offset);
}

/// One media segment, keyed by playlist [index] — never by URI. Duplicate
/// URIs (byte-range playlists reuse one file; some CDNs reuse names) are
/// different segments with different bytes/timing and must not collapse.
class HlsSegment {
  const HlsSegment({
    required this.index,
    required this.uri,
    required this.duration,
    this.byteRange,
  });
  final int index;
  final Uri uri;
  final Duration duration;

  /// Exact slice to download, when EXT-X-BYTERANGE declared one.
  final HlsByteRange? byteRange;
}

/// A non-segment resource the playlist references: decryption key or
/// EXT-X-MAP initialisation segment. Proxied like segments so headers and
/// byte ranges are honoured; deduplicated by kind+URI+range (the same key
/// or init segment really is the same bytes every time it is named).
class HlsResource {
  const HlsResource({required this.kind, required this.uri, this.byteRange});
  final String kind; // 'key' | 'map'
  final Uri uri;
  final HlsByteRange? byteRange;
}

class HlsMediaPlaylist {
  const HlsMediaPlaylist({
    required this.segments,
    required this.resources,
    required this.isVod,
  });
  final List<HlsSegment> segments;
  final List<HlsResource> resources;
  final bool isVod;
  List<Duration> get durations => <Duration>[
    for (final s in segments) s.duration,
  ];
  Duration get totalDuration => durations.fold(Duration.zero, (a, b) => a + b);
}

Map<String, String> _hlsAttributes(String text) {
  final out = <String, String>{};
  final re = RegExp(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)');
  for (final m in re.allMatches(text)) {
    var value = m.group(2)!;
    if (value.startsWith('"') && value.endsWith('"') && value.length >= 2) {
      value = value.substring(1, value.length - 1);
    }
    out[m.group(1)!] = value;
  }
  return out;
}

HlsByteRange? _parseByteRange(String text, {required int defaultOffset}) {
  final parts = text.trim().split('@');
  final length = int.tryParse(parts.first.trim());
  if (length == null || length <= 0) return null;
  final offset = parts.length > 1
      ? int.tryParse(parts[1].trim())
      : defaultOffset;
  // defaultOffset -1 is the caller's "omitted, resolve later" sentinel.
  if (offset == null || offset < -1) return null;
  return HlsByteRange(length: length, offset: offset);
}

/// Parses a media playlist into segments + resources, or null when it is
/// not safely cacheable (no segments, a segment without EXTINF, non-http
/// segment URI) — the caller then falls back to direct libVLC play.
HlsMediaPlaylist? parseHlsMediaPlaylist(String content, Uri playlistUrl) {
  if (!content.contains('#EXTM3U')) return null;
  final segments = <HlsSegment>[];
  final resources = <HlsResource>[];
  int resourceIndex(HlsResource r) {
    for (var i = 0; i < resources.length; i++) {
      final e = resources[i];
      if (e.kind == r.kind && e.uri == r.uri && e.byteRange == r.byteRange) {
        return i;
      }
    }
    resources.add(r);
    return resources.length - 1;
  }

  Duration? pendingDuration;
  HlsByteRange? pendingRange;
  var pendingRangeNeedsOffset = false;
  Uri? previousSegmentUri;
  var previousRangeEnd = 0;
  for (final raw in content.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#EXTINF:')) {
      final seconds = double.tryParse(line.substring(8).split(',').first);
      if (seconds == null || seconds <= 0) return null;
      pendingDuration = Duration(milliseconds: (seconds * 1000).round());
    } else if (line.startsWith('#EXT-X-BYTERANGE:')) {
      final text = line.substring('#EXT-X-BYTERANGE:'.length);
      // Offset may be omitted: it then continues where the previous
      // segment's range ended (RFC 8216 §4.3.2.2). Resolved against the
      // segment URI below, since the continuation is per-resource.
      pendingRange = _parseByteRange(text, defaultOffset: -1);
      if (pendingRange == null) return null;
      pendingRangeNeedsOffset = pendingRange.offset < 0;
    } else if (line.startsWith('#EXT-X-MAP:')) {
      final attrs = _hlsAttributes(line.substring('#EXT-X-MAP:'.length));
      final uriText = attrs['URI'];
      if (uriText == null) return null;
      final uri = playlistUrl.resolve(uriText);
      if (!uri.isScheme('http') && !uri.isScheme('https')) return null;
      HlsByteRange? range;
      final rangeText = attrs['BYTERANGE'];
      if (rangeText != null) {
        range = _parseByteRange(rangeText, defaultOffset: 0);
        if (range == null) return null;
      }
      resourceIndex(HlsResource(kind: 'map', uri: uri, byteRange: range));
    } else if (line.startsWith('#EXT-X-KEY:')) {
      final attrs = _hlsAttributes(line.substring('#EXT-X-KEY:'.length));
      if ((attrs['METHOD'] ?? 'NONE') != 'NONE') {
        final uriText = attrs['URI'];
        if (uriText == null) return null;
        final uri = playlistUrl.resolve(uriText);
        if (!uri.isScheme('http') && !uri.isScheme('https')) return null;
        resourceIndex(HlsResource(kind: 'key', uri: uri));
      }
    } else if (line.startsWith('#')) {
      continue; // Timing/discontinuity/etc: preserved by the rewriter.
    } else {
      if (pendingDuration == null) return null;
      final uri = playlistUrl.resolve(line);
      if (!uri.isScheme('http') && !uri.isScheme('https')) return null;
      var range = pendingRange;
      if (range != null && pendingRangeNeedsOffset) {
        range = HlsByteRange(
          length: range.length,
          offset: uri == previousSegmentUri ? previousRangeEnd : 0,
        );
      }
      segments.add(
        HlsSegment(
          index: segments.length,
          uri: uri,
          duration: pendingDuration,
          byteRange: range,
        ),
      );
      previousSegmentUri = uri;
      if (range != null) previousRangeEnd = range.endExclusive;
      pendingDuration = null;
      pendingRange = null;
      pendingRangeNeedsOffset = false;
    }
  }
  if (segments.isEmpty) return null;
  return HlsMediaPlaylist(
    segments: segments,
    resources: resources,
    isVod: isVodPlaylist(content),
  );
}

/// One variant (rendition) from a master playlist.
class HlsVariant {
  const HlsVariant({
    required this.uri,
    required this.bandwidthBps,
    this.height,
  });
  final Uri uri;

  /// BANDWIDTH (or AVERAGE-BANDWIDTH), bits/second; 0 when undeclared.
  final int bandwidthBps;
  final int? height;
}

class HlsMasterPlaylist {
  const HlsMasterPlaylist({
    required this.variants,
    required this.hasExternalAudio,
  });
  final List<HlsVariant> variants;

  /// A separate audio rendition playlist exists. Picking one variant and
  /// rewriting it would silently drop that audio, so the caller falls
  /// back to direct libVLC adaptive play instead.
  final bool hasExternalAudio;
}

HlsMasterPlaylist? parseHlsMasterPlaylist(String content, Uri playlistUrl) {
  if (!isMasterPlaylist(content)) return null;
  final variants = <HlsVariant>[];
  var externalAudio = false;
  Map<String, String>? pending;
  for (final raw in content.split('\n')) {
    final line = raw.trim();
    if (line.startsWith('#EXT-X-MEDIA:')) {
      final attrs = _hlsAttributes(line.substring('#EXT-X-MEDIA:'.length));
      if (attrs['TYPE'] == 'AUDIO' && attrs['URI'] != null) {
        externalAudio = true;
      }
    } else if (line.startsWith('#EXT-X-STREAM-INF:')) {
      pending = _hlsAttributes(line.substring('#EXT-X-STREAM-INF:'.length));
    } else if (line.isNotEmpty && !line.startsWith('#') && pending != null) {
      final uri = playlistUrl.resolve(line);
      if (uri.isScheme('http') || uri.isScheme('https')) {
        final bandwidth =
            int.tryParse(pending['BANDWIDTH'] ?? '') ??
            int.tryParse(pending['AVERAGE-BANDWIDTH'] ?? '') ??
            0;
        int? height;
        final resolution = pending['RESOLUTION'];
        if (resolution != null) {
          final parts = resolution.toLowerCase().split('x');
          if (parts.length == 2) height = int.tryParse(parts[1].trim());
        }
        variants.add(
          HlsVariant(uri: uri, bandwidthBps: bandwidth, height: height),
        );
      }
      pending = null;
    }
  }
  if (variants.isEmpty) return null;
  return HlsMasterPlaylist(variants: variants, hasExternalAudio: externalAudio);
}

/// Picks the variant the read-ahead loader will own.
///
/// With measured throughput: the highest rung at or under 75% of it, so
/// downloading runs faster than playback and the ahead-window actually
/// fills (a rung at 100% of throughput never builds buffer; the first
/// dip stalls). Above every rung, the top rung; below every rung, the
/// lowest — buffering cannot save it, source intelligence judges it.
/// Without a measurement: the highest rung at or under the label's
/// height, else the median rung — a conservative start that plays
/// smoothly beats a maximal one that races and stalls.
HlsVariant selectHlsVariant(
  List<HlsVariant> variants, {
  double? throughputBps,
  int? maxHeight,
  int? labelHeight,
}) {
  var pool = variants;
  if (maxHeight != null && maxHeight > 0) {
    final capped = pool
        .where((v) => v.height == null || v.height! <= maxHeight)
        .toList();
    if (capped.isNotEmpty) pool = capped;
  }
  final sorted = List<HlsVariant>.of(pool)
    ..sort((a, b) => a.bandwidthBps.compareTo(b.bandwidthBps));
  if (throughputBps != null && throughputBps > 0) {
    final budget = throughputBps * 0.75;
    HlsVariant? best;
    for (final v in sorted) {
      if (v.bandwidthBps > 0 && v.bandwidthBps <= budget) best = v;
    }
    return best ?? sorted.first;
  }
  if (labelHeight != null) {
    HlsVariant? best;
    for (final v in sorted) {
      if (v.height != null && v.height! <= labelHeight) best = v;
    }
    if (best != null) return best;
  }
  return sorted[sorted.length ~/ 2];
}

/// Rewrites a parsed media playlist to localhost segment/resource URLs.
///
/// Only three things change: segment lines become per-index local URLs,
/// KEY/MAP URIs become local resource URLs, and byte-range declarations
/// are removed (EXT-X-BYTERANGE lines dropped, MAP BYTERANGE attribute
/// stripped) because the cached file already IS that exact slice —
/// leaving the tag would make libVLC slice the slice and destroy timing,
/// the 3.3.0 racing bug. Every other line — EXTINF, DISCONTINUITY,
/// PROGRAM-DATE-TIME, TARGETDURATION, MEDIA-SEQUENCE, KEY IV, ENDLIST —
/// is preserved verbatim.
String rewriteHlsMediaPlaylist({
  required String content,
  required Uri playlistUrl,
  required HlsMediaPlaylist parsed,
  required String Function(int segmentIndex) localSegmentUrl,
  required String Function(int resourceIndex) localResourceUrl,
}) {
  int resourceIndexFor(String kind, Uri uri, HlsByteRange? range) {
    for (var i = 0; i < parsed.resources.length; i++) {
      final r = parsed.resources[i];
      if (r.kind == kind && r.uri == uri && r.byteRange == range) return i;
    }
    return -1;
  }

  final out = <String>[];
  var segment = 0;
  for (final raw in content.split('\n')) {
    final line = raw.trim();
    if (line.startsWith('#EXT-X-BYTERANGE:')) {
      continue; // Slice already applied at download; see doc above.
    }
    if (line.startsWith('#EXT-X-MAP:')) {
      final attrs = _hlsAttributes(line.substring('#EXT-X-MAP:'.length));
      final uri = playlistUrl.resolve(attrs['URI'] ?? '');
      final range = attrs['BYTERANGE'] == null
          ? null
          : _parseByteRange(attrs['BYTERANGE']!, defaultOffset: 0);
      final index = resourceIndexFor('map', uri, range);
      if (index < 0) {
        out.add(raw);
        continue;
      }
      var rewritten = line.replaceAllMapped(
        RegExp(r'URI="[^"]*"'),
        (_) => 'URI="${localResourceUrl(index)}"',
      );
      rewritten = rewritten.replaceAll(RegExp(r',?BYTERANGE="[^"]*"'), '');
      out.add(rewritten);
      continue;
    }
    if (line.startsWith('#EXT-X-KEY:')) {
      final attrs = _hlsAttributes(line.substring('#EXT-X-KEY:'.length));
      if ((attrs['METHOD'] ?? 'NONE') == 'NONE' || attrs['URI'] == null) {
        out.add(raw);
        continue;
      }
      final uri = playlistUrl.resolve(attrs['URI']!);
      final index = resourceIndexFor('key', uri, null);
      if (index < 0) {
        out.add(raw);
        continue;
      }
      out.add(
        line.replaceAllMapped(
          RegExp(r'URI="[^"]*"'),
          (_) => 'URI="${localResourceUrl(index)}"',
        ),
      );
      continue;
    }
    if (line.isEmpty || line.startsWith('#')) {
      out.add(raw);
      continue;
    }
    out.add(localSegmentUrl(segment));
    segment++;
  }
  return out.join('\n');
}

/// Playable time ahead of [position]: contiguous downloaded segments from
/// the playhead segment, minus the part of it already played. A hole at
/// the playhead is zero however much sits beyond it.
Duration hlsAheadDuration({
  required List<Duration> durations,
  required Duration position,
  required Set<int> have,
}) {
  if (durations.isEmpty) return Duration.zero;
  final playhead = hlsSegmentIndexAt(durations, position);
  var start = Duration.zero;
  for (var i = 0; i < playhead; i++) {
    start += durations[i];
  }
  var end = start;
  for (var i = playhead; i < durations.length; i++) {
    if (!have.contains(i)) break;
    end += durations[i];
  }
  final ahead = end - position;
  return ahead < Duration.zero ? Duration.zero : ahead;
}

/// Next segment to prefetch, in-order from the playhead, or null when the
/// read-ahead window is full / the cache cap is reached.
///
/// Projected ahead counts downloaded + in-flight contiguous segments:
/// workers fill the window to [targetAhead] and then idle, refilling as
/// the playhead advances — continuous background loading of the next
/// moments, bounded so a long film does not download itself whole onto
/// a stick. The playhead segment itself is always fetched (seek landing),
/// cap or not.
int? nextHlsPrefetchSegment({
  required List<Duration> durations,
  required int playheadSegment,
  required Set<int> have,
  required Set<int> inFlight,
  required Duration targetAhead,
  required int cachedBytes,
  required int capBytes,
}) {
  if (durations.isEmpty) return null;
  final playhead = playheadSegment.clamp(0, durations.length - 1);
  if (!have.contains(playhead) && !inFlight.contains(playhead)) {
    return playhead;
  }
  var projected = Duration.zero;
  for (var i = playhead; i < durations.length; i++) {
    if (!have.contains(i) && !inFlight.contains(i)) {
      if (projected >= targetAhead) return null;
      if (cachedBytes >= capBytes) return null;
      return i;
    }
    projected += durations[i];
  }
  return null;
}
