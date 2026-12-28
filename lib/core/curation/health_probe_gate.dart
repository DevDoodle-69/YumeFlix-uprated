/// Health probe gate (3.4.5): probe sources before showing/playing them,
/// rank by measured health + language fit, and keep proven-dead sources
/// out of the way — without ever emptying the list on a probe's say-so.
///
/// The probe itself is injected (the resolver's ranged-GET probe in the
/// app, a fake in tests), so this file owns only the gate policy:
/// bounded concurrency, a per-source timeout, an overall deadline, and
/// fail-open ranking. A source that cannot be probed (torrent, local
/// file) passes as unmeasured, never as dead.
library;

import 'dart:async';

import '../../features/player/domain/source_ranking.dart';
import '../domain/entity/multimedia_item.dart';
import 'curated_core.dart';

/// Probes one source; null means uncheckable (pass, unmeasured).
typedef SourceProbe = Future<ProbeSample?> Function(StreamResult stream);

class HealthGateResult {
  const HealthGateResult({
    required this.streams,
    required this.samples,
    required this.droppedDead,
  });

  /// Ranked best-first: healthy by health+language, then unmeasured,
  /// then (only when nothing else exists) proven-dead.
  final List<StreamResult> streams;

  /// Probe evidence keyed by stream URL, for badges/scoring in the UI.
  final Map<String, ProbeSample> samples;

  /// Proven-dead sources held back because a live alternative exists.
  final int droppedDead;

  int healthOf(StreamResult stream) {
    final sample = samples[stream.url];
    if (sample == null) return -1; // Unmeasured.
    return healthScore(
      healthy: sample.healthy,
      latency: sample.latency,
      throughputBps: sample.throughputBps,
    );
  }
}

/// Per-source probe cap inside the gate. The resolver's own probe already
/// times out at 2 s; this is the gate's belt to that braces for any probe.
const Duration kHealthGateProbeTimeout = Duration(milliseconds: 2500);

/// Whole-gate deadline: showing sources must never wait longer than this
/// on health checks. Sources still unanswered at the deadline rank as
/// unmeasured, not dead.
const Duration kHealthGateDeadline = Duration(seconds: 5);

const int kHealthGateConcurrency = 5;

/// Runs [probe] over [streams] (deduped first) and returns them gated
/// and ranked for [language]. Never throws; a throwing probe marks only
/// its own source unhealthy.
Future<HealthGateResult> healthGateSources(
  List<StreamResult> streams, {
  required SourceProbe probe,
  String language = kDefaultContentLanguage,
  Duration perProbeTimeout = kHealthGateProbeTimeout,
  Duration deadline = kHealthGateDeadline,
  int concurrency = kHealthGateConcurrency,
}) async {
  final candidates = dedupStreams(streams);
  if (candidates.isEmpty) {
    return const HealthGateResult(streams: [], samples: {}, droppedDead: 0);
  }
  final samples = <String, ProbeSample>{};
  final unmeasured = <String>{};
  var next = 0;
  final stopwatch = Stopwatch()..start();

  Future<void> worker() async {
    while (next < candidates.length) {
      if (stopwatch.elapsed >= deadline) return;
      final stream = candidates[next++];
      try {
        final sample = await probe(stream).timeout(perProbeTimeout);
        if (sample == null) {
          unmeasured.add(stream.url);
        } else {
          samples[stream.url] = sample;
        }
      } on TimeoutException {
        // Too slow to prove itself inside the gate: unmeasured, not dead.
        unmeasured.add(stream.url);
      } catch (_) {
        samples[stream.url] = ProbeSample(
          healthy: false,
          latency: perProbeTimeout,
          at: DateTime.now(),
        );
      }
    }
  }

  final workers = concurrency.clamp(1, candidates.length);
  await Future.wait([for (var i = 0; i < workers; i++) worker()])
      .timeout(deadline + perProbeTimeout, onTimeout: () => const []);

  int band(StreamResult stream) {
    final sample = samples[stream.url];
    if (sample == null) return 1; // Unmeasured / uncheckable.
    return sample.healthy ? 0 : 2;
  }

  final ranked = candidates.asMap().entries.toList()
    ..sort((a, b) {
      final byBand = band(a.value).compareTo(band(b.value));
      if (byBand != 0) return byBand;
      // Language fit, then measured health (fastest first), then the
      // caller's quality order.
      final byLanguage = sourceLanguageScore(
        b.value,
        language,
      ).compareTo(sourceLanguageScore(a.value, language));
      if (byLanguage != 0) return byLanguage;
      final sampleA = samples[a.value.url];
      final sampleB = samples[b.value.url];
      if (sampleA != null && sampleB != null) {
        final byHealth =
            healthScore(
              healthy: sampleB.healthy,
              latency: sampleB.latency,
              throughputBps: sampleB.throughputBps,
            ).compareTo(
              healthScore(
                healthy: sampleA.healthy,
                latency: sampleA.latency,
                throughputBps: sampleA.throughputBps,
              ),
            );
        if (byHealth != 0) return byHealth;
        final byLatency = sampleA.latency.compareTo(sampleB.latency);
        if (byLatency != 0) return byLatency;
      }
      return a.key.compareTo(b.key);
    });

  final ordered = [for (final e in ranked) e.value];
  final live = ordered.where((s) => band(s) < 2).toList();
  // Fail-open: dead sources are held back only when something live or
  // unmeasured remains. If every probe said dead, the probe is probably
  // wrong (or the network is), and the viewer still gets the list.
  if (live.isEmpty) {
    return HealthGateResult(streams: ordered, samples: samples, droppedDead: 0);
  }
  return HealthGateResult(
    streams: live,
    samples: samples,
    droppedDead: ordered.length - live.length,
  );
}
