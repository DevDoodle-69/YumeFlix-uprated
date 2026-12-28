/// Ranking resolved sources by measured health, not just list position.
///
/// The resolver's list order is a *quality* order: the viewer's preferred
/// rendition first, then the rest. Opening strictly in that order means a
/// preferred source on a host that answers in three seconds beats a
/// near-identical one that answers in two hundred milliseconds, and the
/// viewer pays the difference as startup spinner. Opening strictly by
/// latency would be just as wrong in the other direction: the fastest host
/// is often the one serving the smallest rendition.
///
/// So latency is scored with a priority penalty: each step down the quality
/// order costs [kPriorityPenalty] of imagined latency. A lower source only
/// wins when it is faster by more than its penalty, which keeps quality the
/// default and lets a genuinely quicker host rescue a slow start.
///
/// Everything here is pure and clock-injected so the rules can be tested
/// with fakes; the network probe that produces [ProbeSample]s lives in
/// `stream_resolver.dart`.
library;

import '../../../core/curation/curated_core.dart' show healthScore;

/// One health probe's answer for one source.
class ProbeSample {
  const ProbeSample({
    required this.healthy,
    required this.latency,
    required this.at,
    this.throughputBps,
  });

  /// Whether the source answered with a playable-looking status.
  final bool healthy;

  /// Time from dispatch to first response byte/status. For an unhealthy
  /// sample this is how long the failure took, which ranking ignores.
  final Duration latency;

  /// When the sample was taken, on whatever clock the caller injected.
  final DateTime at;

  /// Measured download throughput of the probe body, bytes/second, or null
  /// when unmeasured (HLS playlist, uncheckable, legacy sample). Latency
  /// alone ranked a fast-answering but slow-dripping host first - exactly
  /// the source that then buffers. Throughput is what playback consumes.
  final double? throughputBps;

  /// 0–100 health score (3.4.5): reachable, latency and throughput in
  /// one number for ranking and badges. 0 when unhealthy.
  int get health => healthScore(
    healthy: healthy,
    latency: latency,
    throughputBps: throughputBps,
  );
}

/// Throughput below which a source cannot sustain even SD video smoothly
/// (~1.5 Mbps). Such a source is penalised heavily in ranking: it answered,
/// but opening it buys buffering.
const double kMinSmoothThroughputBps = 1.5 * 1024 * 1024 / 8;

/// Imagined-latency penalty for a measured-slow source, scaled by how far
/// under [kMinSmoothThroughputBps] it fell, capped so quality order still
/// matters among slow sources.
Duration throughputPenalty(ProbeSample sample) {
  final bps = sample.throughputBps;
  if (bps == null || bps >= kMinSmoothThroughputBps) return Duration.zero;
  final deficit = 1 - (bps / kMinSmoothThroughputBps).clamp(0.0, 1.0);
  return Duration(milliseconds: (deficit * 4000).round());
}

/// Imagined latency charged per step down the quality order.
///
/// 400 ms is roughly the smallest startup difference a viewer can feel.
/// Below it, quality should win; above it, waiting for the preferred host
/// costs more than the rendition step is worth.
const Duration kPriorityPenalty = Duration(milliseconds: 400);

/// A preferred source that answers this fast is opened immediately, without
/// waiting to see whether a lower source is faster still. The grace window
/// in the probe race only exists to rescue a slow start, and this is not
/// one.
const Duration kFastEnoughLatency = Duration(milliseconds: 600);

/// How long the probe race waits, after the first healthy answer, for
/// in-flight probes that might beat it by more than their priority penalty.
///
/// Bounded and short: it is only ever spent when the first healthy source
/// was slow or low-priority, and it caps the extra startup delay ranking
/// can add at this much.
const Duration kRankingGrace = Duration(milliseconds: 400);

/// How long a probe sample may be reused before it is measured again.
///
/// Hosts do not change character in under a minute, and the pre-warm on the
/// details screen typically happens seconds before Play is pressed. Longer
/// than this and a host that has since died would be ranked on stale
/// evidence; the probe race would still catch it, just later.
const Duration kProbeSampleTtl = Duration(seconds: 45);

/// Score for ranking: lower is better. Only meaningful for healthy samples.
Duration rankedScore({
  required int priorityPosition,
  required ProbeSample sample,
}) =>
    sample.latency +
    throughputPenalty(sample) +
    // Health penalty (3.4.5): a low-health source pays imagined latency
    // proportional to its score deficit, so fastest *healthy* wins.
    Duration(milliseconds: (100 - sample.health) * 10) +
    kPriorityPenalty * priorityPosition;

/// Orders candidate indices best-first from probe evidence.
///
/// [priorityOrder] is the quality order (indices into the caller's stream
/// list). [samples] is keyed by the same indices; a missing or stale sample
/// means "not measured", which ranks behind every measured-healthy source
/// and ahead of every measured-unhealthy one, keeping quality order inside
/// each band. Unhealthy sources are ranked last rather than dropped: the
/// probe is wrong about some slow hosts, and failover may still need them.
List<int> rankCandidates({
  required List<int> priorityOrder,
  required Map<int, ProbeSample> samples,
  required DateTime now,
  Duration ttl = kProbeSampleTtl,
}) {
  ProbeSample? fresh(int index) {
    final sample = samples[index];
    if (sample == null) return null;
    if (now.difference(sample.at) > ttl) return null;
    return sample;
  }

  final healthy = <int>[];
  final unmeasured = <int>[];
  final unhealthy = <int>[];
  for (final index in priorityOrder) {
    final sample = fresh(index);
    if (sample == null) {
      unmeasured.add(index);
    } else if (sample.healthy) {
      healthy.add(index);
    } else {
      unhealthy.add(index);
    }
  }
  healthy.sort((a, b) {
    final byScore =
        rankedScore(
          priorityPosition: priorityOrder.indexOf(a),
          sample: fresh(a)!,
        ).compareTo(
          rankedScore(
            priorityPosition: priorityOrder.indexOf(b),
            sample: fresh(b)!,
          ),
        );
    if (byScore != 0) return byScore;
    return priorityOrder.indexOf(a).compareTo(priorityOrder.indexOf(b));
  });
  return <int>[...healthy, ...unmeasured, ...unhealthy];
}

/// Whether [candidate] beats [incumbent] by enough to open it instead.
///
/// Both must be healthy samples. This is the race's early-exit test in
/// reverse: the incumbent is what would open now, and only a margin larger
/// than the priority-penalty difference justifies waiting or switching.
bool beatsIncumbent({
  required int candidatePosition,
  required ProbeSample candidate,
  required int incumbentPosition,
  required ProbeSample incumbent,
}) {
  if (!candidate.healthy) return false;
  if (!incumbent.healthy) return true;
  return rankedScore(priorityPosition: candidatePosition, sample: candidate) <
      rankedScore(priorityPosition: incumbentPosition, sample: incumbent);
}

/// A bounded, expiring store of probe samples keyed by stream URL.
///
/// Bounded because URLs are signed and effectively unique per resolve: an
/// unbounded map keyed by them grows for the life of the process and never
/// hits again. [kProbeCacheMaxEntries] is several titles' worth of
/// candidates; the oldest entries go first.
class ProbeCache {
  ProbeCache({
    this.maxEntries = kProbeCacheMaxEntries,
    this.ttl = kProbeSampleTtl,
  });

  static const int kProbeCacheMaxEntries = 64;

  final int maxEntries;
  final Duration ttl;

  // Insertion-ordered: re-putting a key moves it to the newest end.
  final Map<String, ProbeSample> _samples = <String, ProbeSample>{};

  int get length => _samples.length;

  void put(String url, ProbeSample sample) {
    _samples.remove(url);
    _samples[url] = sample;
    while (_samples.length > maxEntries) {
      _samples.remove(_samples.keys.first);
    }
  }

  /// The sample for [url] if it is still fresh at [now], else null. A stale
  /// entry is evicted on sight so it cannot be resurrected by a later read
  /// with an older clock.
  ProbeSample? get(String url, {required DateTime now}) {
    final sample = _samples[url];
    if (sample == null) return null;
    if (now.difference(sample.at) > ttl) {
      _samples.remove(url);
      return null;
    }
    return sample;
  }

  void clear() => _samples.clear();
}

/// The shared probe cache: pre-warm writes it, the resolver's race and the
/// player's failover read it. One instance because the whole point is that
/// a measurement taken on the details screen is still there when playback
/// starts seconds later.
final ProbeCache sharedProbeCache = ProbeCache();

/// How many *next-source* failovers one incident may spend automatically.
///
/// Same-source retries are a separate, smaller budget in the player. This
/// caps the walk to other candidates: each dead candidate can cost a whole
/// first-frame deadline, so an unbounded walk over a long list is minutes
/// of spinner. Two alternates after the first choice, then the error state
/// with the source list, where the viewer can pick deliberately. Reset by
/// healthy playback, so a network drop an hour in gets a fresh budget.
const int kMaxAutomaticFailovers = 3;

/// Counts automatic next-source failovers for one incident.
class FailoverBudget {
  FailoverBudget({this.maxFailovers = kMaxAutomaticFailovers});

  final int maxFailovers;
  int _used = 0;

  int get used => _used;
  bool get canFailOver => _used < maxFailovers;

  /// Records one next-source move. Returns false when the budget is spent
  /// and the caller should surface the error instead of moving.
  bool recordFailover() {
    if (!canFailOver) return false;
    _used++;
    return true;
  }

  void reset() => _used = 0;
}
