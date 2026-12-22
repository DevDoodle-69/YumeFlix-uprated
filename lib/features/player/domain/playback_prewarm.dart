/// Pre-resolving sources while the viewer is still reading the details
/// screen, so pressing Play does not start with a plugin round trip.
///
/// What this deliberately does NOT do is pre-download media. Pulling the
/// first chunk of the chosen stream ahead of time would compete with the
/// player for the same bandwidth the moment playback starts, waste data on
/// every title the viewer merely looked at, and can burn a single-use
/// signed URL before libVLC ever sees it. Instead the warm-up is:
///
///  * resolve the candidate list through the plugin (the slow, serial part
///    of startup), and
///  * probe the top candidates with a one-byte ranged request, which warms
///    DNS and the CDN edge and produces the latency samples the resolver
///    ranks by.
///
/// Honest limit: the probe runs on Dart's HTTP stack and libVLC has its
/// own, so no TLS session or socket is handed over. The wins are the
/// plugin round trip already being done, DNS/edge caches being warm, and
/// ranking evidence existing before the race starts — not a pre-filled
/// playback buffer. There is no such thing as zero buffering on a cold
/// network source; this removes avoidable waiting in front of the buffer
/// libVLC still has to fill.
library;

import 'dart:async';

import '../../../core/domain/entity/multimedia_item.dart';
import 'source_ranking.dart';

/// How long a pre-resolved candidate list may be reused.
///
/// Short, because plugin URLs are routinely signed with expiries measured
/// in minutes. Ninety seconds covers reading a synopsis and pressing Play;
/// past it, resolving again is cheaper than opening a dead signed link and
/// spending a failover discovering that.
const Duration kPrewarmTtl = Duration(seconds: 90);

/// Titles whose candidates are kept at once. A viewer browsing back and
/// forth between two or three details screens keeps all of them warm; a
/// long browse does not accumulate signed URLs for titles long gone.
const int kPrewarmMaxEntries = 4;

/// Candidates probed during warm-up. Matches the resolver race's width, so
/// every candidate the race would dispatch already has a sample.
const int kPrewarmProbeCount = 3;

/// Identity of one pre-warm: the title plus the plugin token that would be
/// resolved for it. The token is part of the key because episodes of one
/// series share the title and resolve to different streams.
String prewarmKey({required String itemUrl, required String videoUrl}) =>
    '$itemUrl\u0000$videoUrl';

class _PrewarmEntry {
  const _PrewarmEntry(this.streams, this.at);
  final List<StreamResult> streams;
  final DateTime at;
}

/// Bounded, expiring store of pre-resolved candidate lists.
class PlaybackPrewarmCache {
  PlaybackPrewarmCache({
    this.maxEntries = kPrewarmMaxEntries,
    this.ttl = kPrewarmTtl,
  });

  final int maxEntries;
  final Duration ttl;
  final Map<String, _PrewarmEntry> _entries = <String, _PrewarmEntry>{};

  int get length => _entries.length;

  void put(String key, List<StreamResult> streams, {required DateTime now}) {
    if (streams.isEmpty) return;
    _entries.remove(key);
    _entries[key] = _PrewarmEntry(
      List<StreamResult>.unmodifiable(streams),
      now,
    );
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  /// The fresh candidate list for [key], or null. Stale entries are
  /// evicted on sight, same rule as [ProbeCache].
  List<StreamResult>? get(String key, {required DateTime now}) {
    final entry = _entries[key];
    if (entry == null) return null;
    if (now.difference(entry.at) > ttl) {
      _entries.remove(key);
      return null;
    }
    return entry.streams;
  }

  void remove(String key) => _entries.remove(key);
  void clear() => _entries.clear();
}

/// Loads the candidate list for one title. Injected so tests never touch a
/// plugin or the network.
typedef PrewarmLoader = Future<List<StreamResult>> Function();

/// Probes one candidate, returning its sample or null when the candidate
/// cannot be probed (torrent, local file). Injected for the same reason.
typedef PrewarmProber = Future<ProbeSample?> Function(StreamResult stream);

/// Runs warm-ups single-flight per key, cancellably, and never throws:
/// a failed warm-up must be indistinguishable from no warm-up, because the
/// ordinary resolve path is still there when Play is pressed.
class PrewarmCoordinator {
  PrewarmCoordinator({
    PlaybackPrewarmCache? cache,
    ProbeCache? probeCache,
    DateTime Function()? clock,
  }) : cache = cache ?? PlaybackPrewarmCache(),
       probeCache = probeCache ?? sharedProbeCache,
       _clock = clock ?? DateTime.now;

  final PlaybackPrewarmCache cache;
  final ProbeCache probeCache;
  final DateTime Function() _clock;

  final Map<String, Future<void>> _inFlight = <String, Future<void>>{};
  final Map<String, int> _generations = <String, int>{};

  bool isWarming(String key) => _inFlight.containsKey(key);

  /// Starts (or joins) the warm-up for [key]. Fire-and-forget safe: the
  /// returned future completes normally even when loading or probing fails,
  /// and a warm-up cancelled via [cancel] writes nothing.
  Future<void> warm({
    required String key,
    required PrewarmLoader load,
    required PrewarmProber probe,
    int probeCount = kPrewarmProbeCount,
  }) {
    if (cache.get(key, now: _clock()) != null) return Future<void>.value();
    final existing = _inFlight[key];
    if (existing != null) return existing;
    final generation = (_generations[key] ?? 0) + 1;
    _generations[key] = generation;
    bool cancelled() => _generations[key] != generation;

    late final Future<void> run;
    run = _runWarm(
      key: key,
      load: load,
      probe: probe,
      probeCount: probeCount,
      cancelled: cancelled,
      generation: generation,
    );
    _inFlight[key] = run;
    return run;
  }

  Future<void> _runWarm({
    required String key,
    required PrewarmLoader load,
    required PrewarmProber probe,
    required int probeCount,
    required bool Function() cancelled,
    required int generation,
  }) async {
    try {
      final streams = await load();
      if (cancelled() || streams.isEmpty) return;
      cache.put(key, streams, now: _clock());
      // Probe in parallel, top candidates only. A probe failure is just
      // a missing sample; ranking treats it as unmeasured.
      await Future.wait<void>(<Future<void>>[
        for (final stream in streams.take(probeCount))
          _probeOne(stream, probe, cancelled),
      ]);
    } catch (_) {
      // The plugin failed early; Play will resolve (and report) itself.
    } finally {
      // Only our own entry: a cancelled-then-restarted warm owns the slot
      // now, and its generation differs.
      if (_generations[key] == generation) {
        final _ = _inFlight.remove(key);
      }
    }
  }

  Future<void> _probeOne(
    StreamResult stream,
    PrewarmProber probe,
    bool Function() cancelled,
  ) async {
    try {
      final sample = await probe(stream);
      if (sample != null && !cancelled()) {
        probeCache.put(stream.url, sample);
      }
    } catch (_) {
      // Warm-up is best-effort by definition.
    }
  }

  /// Abandons the warm-up for [key]: its result, if it lands later, is
  /// discarded. The underlying plugin call cannot be un-sent, so this is
  /// about not caching or probing on behalf of a screen that has gone.
  void cancel(String key) {
    _generations[key] = (_generations[key] ?? 0) + 1;
    final _ = _inFlight.remove(key);
  }

  void cancelAll() {
    for (final key in _generations.keys.toList()) {
      cancel(key);
    }
    _inFlight.clear();
  }
}

/// The shared coordinator: details screens warm it, the player reads the
/// cache. One instance for the same reason as [sharedProbeCache].
final PrewarmCoordinator sharedPrewarmCoordinator = PrewarmCoordinator();
