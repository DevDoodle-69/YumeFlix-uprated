/// Cross-provider source aggregation (3.1.0).
///
/// Playback used to ask ONLY the title's own provider for streams: if that
/// provider's hosts were slow, buffering was guaranteed and failover walked
/// the same slow list. This asks the other installed providers for the same
/// title in parallel - search by title, exact-match, open details, pick the
/// same episode, loadStreams - and merges their sources (deduped, labelled
/// by provider) behind the primary list. The probe race then ranks the
/// merged list by measured latency + throughput, so a fast host from
/// another provider can win and failover has real alternatives.
///
/// Bounded everywhere: concurrency cap, per-provider timeout, overall grace
/// after the primary answer (first playable is never held hostage), result
/// cap, and a short session cache. A provider that fails, times out or has
/// no exact title match contributes nothing and says nothing.
library;

import 'dart:async';

import '../../../core/curation/curated_core.dart'
    show dedupStreams, streamUrlKey;
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/base_provider.dart';
import 'provider_health.dart';

/// Providers asked at once. JS plugins share an engine queue; four matches
/// the aggregate-search bound that proved stable on device.
const int kAggregateConcurrency = 4;

/// Most providers asked per title. Beyond this the tail is obscure mirrors
/// of the same hosts and startup cost outruns the benefit.
const int kAggregateMaxProviders = 12;

/// One provider's whole search->details->streams chain ceiling.
const Duration kAggregateProviderTimeout = Duration(seconds: 8);

/// How long aggregation may hold resolution after the primary provider has
/// answered. Sources arriving later still land in the session cache for the
/// next open/failover resolve, but first playback starts on time.
const Duration kAggregateGrace = Duration(seconds: 4);

/// How long aggregation may hold resolution when it is the *only* hope
/// left — the primary provider answered empty or threw (3.4.6). The short
/// grace above exists so a healthy primary is never held hostage; when
/// there is no primary answer, cutting fallback off at 4 s while providers
/// are still mid-chain is what turned "AnimeDubHindi has no streams" into
/// a dead-end error instead of another provider's links. Joining the
/// in-flight aggregate (single-flight below) means this longer wait costs
/// no duplicate plugin work.
const Duration kAggregateFallbackGrace = Duration(seconds: 20);

/// Merged-source cap handed to the probe race.
const int kAggregateMaxStreams = 40;

String normalizeTitle(String title) => title
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9 ]'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// Decoration tokens providers bolt onto a title: languages, audio shape,
/// rip source, quality, "full movie", season markers. They describe the
/// *release*, not the title, and they differ per provider — which is why
/// exact-title matching never found a fallback for a title listed as
/// "Your Name Hindi/English/Japanese Multi Audio BluRay": every other
/// provider calls it "Your Name", so aggregation contributed nothing and
/// an empty primary answer became "No streams found" (3.4.6).
const Set<String> _decorationTokens = {
  // Languages / audio shape.
  'hindi', 'english', 'japanese', 'tamil', 'telugu', 'malayalam',
  'kannada', 'bengali', 'bangla', 'punjabi', 'marathi', 'urdu', 'korean',
  'chinese', 'spanish', 'french', 'german', 'multi', 'dual', 'audio',
  'dubbed', 'dub', 'subbed', 'subtitled', 'subtitles', 'subtitle', 'subs',
  'esub', 'esubs', 'org', 'original',
  // Rip source / quality.
  'bluray', 'blu', 'ray', 'brrip', 'bdrip', 'webrip', 'web', 'dl', 'webdl',
  'hdrip', 'dvdrip', 'hdtv', 'cam', 'ts', 'hd', 'fhd', 'uhd', '4k', '2160p',
  '1440p', '1080p', '720p', '480p', '360p', 'x264', 'x265', 'hevc', '10bit',
  // Packaging words.
  'full', 'movie', 'film', 'complete', 'pack',
};

final RegExp _seasonEpisodeToken = RegExp(r'^(s|e|ep)\d{1,3}$');
final RegExp _yearToken = RegExp(r'^(19|20)\d{2}$');

/// The title with release decoration stripped: what other providers will
/// call this title, and what aggregation should search and match on.
/// Applied to both sides of a comparison, so a real title word that
/// happens to be in the decoration set ("The English Patient") is
/// stripped consistently and still matches itself. Falls back to the
/// plain normalised title when stripping would leave nothing.
String coreTitle(String title) {
  final tokens = normalizeTitle(title).split(' ');
  final kept = <String>[];
  var skipNextNumber = false;
  for (final token in tokens) {
    if (token.isEmpty) continue;
    if (skipNextNumber && int.tryParse(token) != null) {
      skipNextNumber = false;
      continue;
    }
    skipNextNumber = false;
    if (token == 'season' || token == 'episode') {
      skipNextNumber = true;
      continue;
    }
    if (_decorationTokens.contains(token) ||
        _seasonEpisodeToken.hasMatch(token) ||
        _yearToken.hasMatch(token)) {
      continue;
    }
    kept.add(token);
  }
  return kept.isEmpty ? normalizeTitle(title) : kept.join(' ');
}

/// Whether [candidate] is the same title as [item]: same core title
/// (release decoration stripped, see [coreTitle]), and years must agree
/// when both are known (remakes share titles). Still exact on the core:
/// "Dune" never matches "Dune Part Two".
bool isSameTitle(MultimediaItem item, MultimediaItem candidate) {
  if (coreTitle(item.title) != coreTitle(candidate.title)) {
    return false;
  }
  final a = item.year;
  final b = candidate.year;
  if (a != null && b != null && a != b) return false;
  return true;
}

/// The episode token to ask [details] for: same season/episode numbers for
/// series/anime, first episode (or the item url) for a movie.
String? episodeTokenFor(MultimediaItem details, Episode? episode) {
  final episodes = details.episodes ?? const <Episode>[];
  if (episode != null && (episode.season > 0 || episode.episode > 0)) {
    for (final e in episodes) {
      if (e.season == episode.season && e.episode == episode.episode) {
        return e.url;
      }
    }
    return null; // Provider has the show but not this episode: no guess.
  }
  if (episodes.isNotEmpty) return episodes.first.url;
  return details.url.isEmpty ? null : details.url;
}

/// Session cache: title+episode -> merged extra sources. Signed URLs age
/// out in minutes; ten is a viewing session's failover window.
class AggregateCache {
  AggregateCache({this.ttl = const Duration(minutes: 10)});

  final Duration ttl;
  final Map<String, ({DateTime at, List<StreamResult> streams})> _entries = {};

  static String keyFor(MultimediaItem item, Episode? episode) =>
      '${coreTitle(item.title)}|${item.year ?? ''}|'
      '${episode?.season ?? 0}x${episode?.episode ?? 0}';

  List<StreamResult>? get(String key, {required DateTime now}) {
    final entry = _entries[key];
    if (entry == null) return null;
    if (now.difference(entry.at) > ttl) {
      _entries.remove(key);
      return null;
    }
    return entry.streams;
  }

  void put(String key, List<StreamResult> streams, {required DateTime now}) {
    if (_entries.length >= 24) _entries.remove(_entries.keys.first);
    _entries[key] = (at: now, streams: streams);
  }

  void clear() => _entries.clear();
}

final AggregateCache sharedAggregateCache = AggregateCache();

/// Aggregates still running, by cache key. Single-flight (3.4.6): the
/// resolver first asks with the short grace (a healthy primary must not
/// wait), then — if the primary answered empty or threw — asks again with
/// [kAggregateFallbackGrace]. The second call must join the work already
/// running, not restart every provider's search chain; joining is also
/// what lets the fallback wait for providers still mid-chain instead of
/// reading the short-grace partial (often still empty) as the verdict.
final Map<String, Future<List<StreamResult>>> _aggregateInFlight = {};

/// Asks [providers] (already excluding the primary) for [item]'s sources.
/// Never throws; returns what arrived within [grace], deduped by URL and
/// labelled with the producing provider's name. Providers are asked
/// healthy-first: one demoted for empty/failed answers (see
/// provider_health.dart) goes last, and a matched title that yields no
/// streams demotes its provider further.
Future<List<StreamResult>> aggregateSources({
  required List<NovaFlixProvider> providers,
  required MultimediaItem item,
  Episode? episode,
  Duration grace = kAggregateGrace,
  void Function(List<StreamResult> streams)? onLateArrival,
}) async {
  final key = AggregateCache.keyFor(item, episode);
  final cached = sharedAggregateCache.get(key, now: DateTime.now());
  if (cached != null && cached.isNotEmpty) return cached;
  if (providers.isEmpty || item.title.trim().isEmpty) return const [];

  final running = _aggregateInFlight[key];
  if (running != null) {
    // Join, with this caller's own grace. The partial-at-grace shape is
    // the settled list's prefix problem: a joiner that times out gets
    // nothing rather than a partial it cannot see, so only the long
    // fallback grace is a meaningful join; the resolver is the caller
    // and that is exactly how it joins.
    return Future.any([
      running,
      Future<List<StreamResult>>.delayed(grace, () => const <StreamResult>[]),
    ]);
  }

  // Healthy first, demoted last, then the cap: with more providers than
  // the cap, demotion is what pushes a repeatedly-empty provider out of
  // the asked set entirely.
  final wanted = sharedProviderHealth
      .order(providers, (p) => p.packageName)
      .take(kAggregateMaxProviders)
      .toList();
  // Search the core title: other providers list "Your Name", not the
  // decorated release name this title arrived with.
  final query = coreTitle(item.title);
  final found = <StreamResult>[];
  final seen = <String>{};
  var next = 0;
  var settled = false;

  Future<void> askOne(NovaFlixProvider provider) async {
    var matched = false;
    try {
      final results = await provider
          .search(query.isEmpty ? item.title : query)
          .timeout(kAggregateProviderTimeout);
      final match = results.where((r) => isSameTitle(item, r)).firstOrNull;
      // No match is not a health signal: the provider simply does not
      // carry this title. Only a claimed title with nothing behind it
      // (or a throw after claiming it) demotes.
      if (match == null) return;
      matched = true;
      final details = await provider
          .getDetails(match.url)
          .timeout(kAggregateProviderTimeout);
      final token = episodeTokenFor(details, episode);
      if (token == null || token.isEmpty) {
        sharedProviderHealth.recordEmpty(provider.packageName);
        return;
      }
      final streams = await provider
          .loadStreams(token)
          .timeout(kAggregateProviderTimeout);
      var contributed = 0;
      for (final stream in streams) {
        if (stream.url.isEmpty || !seen.add(streamUrlKey(stream.url))) {
          continue;
        }
        contributed++;
        found.add(
          stream.providerName.trim().isEmpty || stream.providerName == 'Unknown'
              ? stream.copyWith(providerName: provider.name)
              : stream,
        );
        if (found.length >= kAggregateMaxStreams) break;
      }
      if (contributed > 0) {
        sharedProviderHealth.recordSuccess(provider.packageName);
      } else {
        // Claimed the title, produced nothing playable: demote, so the
        // next title asks healthy providers first.
        sharedProviderHealth.recordEmpty(provider.packageName);
      }
    } catch (_) {
      // One provider failing is the normal case, not an error to surface.
      // After a match it is still a health signal.
      if (matched) sharedProviderHealth.recordFailure(provider.packageName);
    }
  }

  Future<void> worker() async {
    while (next < wanted.length && found.length < kAggregateMaxStreams) {
      await askOne(wanted[next++]);
    }
  }

  late final Future<List<StreamResult>> all;
  all = Future.wait([for (var i = 0; i < kAggregateConcurrency; i++) worker()])
      .then((_) {
        settled = true;
        if (identical(_aggregateInFlight[key], all)) {
          _aggregateInFlight.remove(key);
        }
        // Never cache an empty aggregate (3.4.6): an empty answer cached
        // for ten minutes made every retry and every same-title open
        // re-read "nobody has it" without asking anyone, long after the
        // providers that were merely slow would have answered.
        if (found.isNotEmpty) {
          sharedAggregateCache.put(key, List.of(found), now: DateTime.now());
        }
        return List<StreamResult>.of(found);
      });
  _aggregateInFlight[key] = all;

  // Grace bound: return what has arrived; late arrivals still populate the
  // cache (and notify) for the next resolve instead of being thrown away.
  final raced = await Future.any([
    all,
    Future<List<StreamResult>>.delayed(grace, () => List.of(found)),
  ]);
  if (!settled) {
    unawaited(
      all.then((streams) {
        if (streams.length > raced.length) onLateArrival?.call(streams);
      }),
    );
  }
  return raced;
}

/// Primary streams first, aggregated extras behind, deduped (3.4.5:
/// normalised URL + same provider/label/host, not just exact URL).
List<StreamResult> mergeSources(
  List<StreamResult> primary,
  List<StreamResult> extra,
) => dedupStreams([...primary, ...extra]).take(kAggregateMaxStreams).toList();
