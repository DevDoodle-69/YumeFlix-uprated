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

/// Merged-source cap handed to the probe race.
const int kAggregateMaxStreams = 40;

String normalizeTitle(String title) => title
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9 ]'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// Whether [candidate] is the same title as [item]: exact normalised title,
/// and years must agree when both are known (remakes share titles).
bool isSameTitle(MultimediaItem item, MultimediaItem candidate) {
  if (normalizeTitle(item.title) != normalizeTitle(candidate.title)) {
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
      '${normalizeTitle(item.title)}|${item.year ?? ''}|'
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

/// Asks [providers] (already excluding the primary) for [item]'s sources.
/// Never throws; returns what arrived within the bounds, deduped by URL and
/// labelled with the producing provider's name.
Future<List<StreamResult>> aggregateSources({
  required List<NovaFlixProvider> providers,
  required MultimediaItem item,
  Episode? episode,
  Duration grace = kAggregateGrace,
  void Function(List<StreamResult> streams)? onLateArrival,
}) async {
  final key = AggregateCache.keyFor(item, episode);
  final cached = sharedAggregateCache.get(key, now: DateTime.now());
  if (cached != null) return cached;
  if (providers.isEmpty || item.title.trim().isEmpty) return const [];

  final wanted = providers.take(kAggregateMaxProviders).toList();
  final found = <StreamResult>[];
  final seen = <String>{};
  var next = 0;
  var settled = false;

  Future<void> askOne(NovaFlixProvider provider) async {
    try {
      final results = await provider
          .search(item.title)
          .timeout(kAggregateProviderTimeout);
      final match = results.where((r) => isSameTitle(item, r)).firstOrNull;
      if (match == null) return;
      final details = await provider
          .getDetails(match.url)
          .timeout(kAggregateProviderTimeout);
      final token = episodeTokenFor(details, episode);
      if (token == null || token.isEmpty) return;
      final streams = await provider
          .loadStreams(token)
          .timeout(kAggregateProviderTimeout);
      for (final stream in streams) {
        if (stream.url.isEmpty || !seen.add(streamUrlKey(stream.url))) continue;
        found.add(
          stream.providerName.trim().isEmpty || stream.providerName == 'Unknown'
              ? stream.copyWith(providerName: provider.name)
              : stream,
        );
        if (found.length >= kAggregateMaxStreams) return;
      }
    } catch (_) {
      // One provider failing is the normal case, not an error to surface.
    }
  }

  Future<void> worker() async {
    while (next < wanted.length && found.length < kAggregateMaxStreams) {
      await askOne(wanted[next++]);
    }
  }

  final all =
      Future.wait([for (var i = 0; i < kAggregateConcurrency; i++) worker()])
          .then((_) {
            settled = true;
            sharedAggregateCache.put(key, List.of(found), now: DateTime.now());
            return List<StreamResult>.of(found);
          });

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
