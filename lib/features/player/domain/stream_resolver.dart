/// Turning a `PlayerRouteExtra` into something an engine can actually open.
///
/// `PlayerRouteExtra.videoUrl` is not a URL. It is an opaque token handed to
/// the active plugin's `loadStreams()`, and plugins are free to put anything
/// in it — an episode page, a `tmdb:` id, or a JSON array of candidate
/// sources — so it must never be handed to `Uri.parse`.
///
/// Resolution is engine-agnostic: it ends at a [StreamResult] and nothing here
/// knows which engine opens it, so both players share this.
library;

import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart'
    show ProviderListenable;
import 'package:http/http.dart' as http;

import '../../../core/curation/curated_core.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/storage/settings_repository.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/extensions/providers.dart';
import '../../../core/storage/history_repository.dart';
import '../../../core/network/http_defaults.dart';
import '../../../core/utils/app_utils.dart';
import '../../../core/utils/stream_quality_sorter.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../library/presentation/history_provider.dart';
import 'provider_health.dart';
import 'source_aggregation.dart';
import 'source_ranking.dart';
import '../../settings/presentation/player_settings_provider.dart';

/// Just enough of Riverpod to read providers. Both `Ref.read` and
/// `WidgetRef.read` satisfy this, so the resolver can be called from a
/// Notifier or straight from a widget without caring which it got.
typedef ProviderReader = T Function<T>(ProviderListenable<T> provider);

/// A resolved, ordered candidate list plus the one to open first.
class ResolvedPlayback {
  const ResolvedPlayback({
    required this.streams,
    required this.index,
    this.qualityFilteredFallback = false,
  });

  /// Quality-filtered and sorted, best first. Never empty.
  final List<StreamResult> streams;

  /// Index into [streams] of the stream to play. Later indices are the
  /// failover order.
  final int index;

  /// The quality filter matched nothing and was dropped, so [streams] is
  /// unfiltered. Callers may want to say so.
  final bool qualityFilteredFallback;

  StreamResult get selected => streams[index];
}

/// The identity a stream must present on the network.
///
/// Shared so that every request about one stream looks like the same client.
/// A CDN that ties a signed URL to the requesting agent will 403 if the probe,
/// the licence fetch and the engine disagree — and libVLC's own default
/// User-Agent is rejected outright by many of them.
Map<String, String> playbackHeaders(StreamResult stream) {
  final headers = <String, String>{...?stream.headers};
  final hasUserAgent = headers.keys.any((k) => k.toLowerCase() == 'user-agent');
  if (!hasUserAgent) headers['User-Agent'] = kDefaultBrowserUserAgent;
  return headers;
}

/// Turns a resolved candidate into a URL an engine can actually open.
///
/// Only torrents need work: the torrent service downloads and seeds a
/// `magnet:` link or a `.torrent`, then serves it over loopback HTTP, and the
/// engine plays that. The loopback hop means no headers are involved.
///
/// Returns null when the torrent could not be prepared, which the caller
/// should surface rather than pass to the engine.
Future<String?> playableUrlFor({
  required ProviderReader read,
  required StreamResult stream,
}) async {
  if (isTorrentSource(stream)) {
    return read(torrentServiceProvider).getStreamUrl(stream.url);
  }
  return AppUtils.normalizeUrl(stream.url);
}

/// Whether this candidate has to go through the torrent service first.
///
/// The path check is deliberately narrowed by [StreamResult.source]: a bare
/// absolute path is normally a local file, and only a torrent-sourced one is a
/// seeded file the service already knows about.
bool isTorrentSource(StreamResult stream) =>
    stream.url.startsWith('magnet:') ||
    stream.url.endsWith('.torrent') ||
    (stream.url.startsWith('/') && stream.source.contains('Torrent'));

/// A URL that names itself as on-demand. Vetoes [_liveUrlShapes], because those
/// are guesses and this is the source saying what it is: Xtream Codes serves
/// VOD from `/movie/` and `/series/`, and Wowza's on-demand HLS lives under
/// `/vod/` while still being cut into `chunklist_*.m3u8` files.
final RegExp _vodMarkers = RegExp(r'/(vod|movies?|series)/');

/// URL shapes that in practice only IPTV and live packagers produce.
///
/// Deliberately narrower than "ends in .m3u8" — a VOD HLS ladder is also
/// `.m3u8`, and calling those live would kill seeking and resume across a large
/// slice of ordinary content. So: the path segments IPTV portals mount channels
/// under, the two live-edge playlist names (`stream.m3u8` from most origins,
/// `chunklist` from Wowza), and the Xtream Codes query that asks for a channel
/// list rather than a file.
final RegExp _liveUrlShapes = RegExp(
  r'/live/|/iptv/|stream\.m3u8|chunklist|(type|output)=m3u8',
);

/// Whether this source should be treated as live.
///
/// The item's own content type wins, then the URL scheme, then the URL's
/// shape. Torrents and local files are always VOD however they are labelled.
/// Decided from data both engines can see rather than from an engine report,
/// because liveness changes buffering, seeking, progress writing and what
/// end-of-media means.
///
/// The URL-shape pass matters because plugins routinely hand back an IPTV feed
/// typed as `movie`. Without it that stream gets VOD caching instead of
/// `:live-caching`, writes progress against a duration that means nothing, and
/// on a drop takes the end-of-media branch instead of reconnecting.
bool isLiveSource(MultimediaItem item, String url) {
  if (url.isEmpty) return item.contentType == MultimediaContentType.livestream;
  final lower = url.toLowerCase();
  if (lower.startsWith('magnet:') ||
      lower.endsWith('.torrent') ||
      lower.startsWith('/')) {
    return false;
  }
  if (item.contentType == MultimediaContentType.livestream) return true;
  if (lower.startsWith('rtmp://') ||
      lower.startsWith('rtsp://') ||
      lower.startsWith('mms://') ||
      lower.startsWith('udp://') ||
      lower.startsWith('rtp://')) {
    return true;
  }
  if (_vodMarkers.hasMatch(lower)) return false;
  return _liveUrlShapes.hasMatch(lower);
}

/// Why resolution gave up, as a code the UI can localize.
///
/// Resolution runs with no BuildContext, so it names the failure and
/// [describeStreamFailure] renders it.
enum StreamResolutionFailure {
  noProvider,
  nothingToPlay,
  loadFailed,
  cancelled,
  noStreams,
}

/// Resolution failed in a way worth showing the user.
class StreamResolutionException implements Exception {
  const StreamResolutionException(
    this.failure, {
    this.detail,
    this.providerName,
    this.providerPackage,
  });

  final StreamResolutionFailure failure;

  /// The provider that came up empty/failed, when one did. The error
  /// screen names it ("AnimeDubHindi returned no streams…") and its
  /// Pick Another Provider action excludes exactly this package on the
  /// re-resolve, instead of asking the same dead provider again.
  final String? providerName;
  final String? providerPackage;

  /// The underlying error text, when there is one worth passing on.
  final String? detail;

  /// The developer-facing form, for logs and `toString()`. Derived from
  /// [failure] so a diagnostic can never describe a different failure from the
  /// one the viewer is shown. English on purpose; [describeStreamFailure] is
  /// what the viewer sees.
  String get message => switch (failure) {
    StreamResolutionFailure.noProvider => 'No provider selected.',
    StreamResolutionFailure.nothingToPlay => 'Nothing to play.',
    StreamResolutionFailure.loadFailed => 'Could not load sources: $detail',
    StreamResolutionFailure.cancelled => 'Cancelled.',
    StreamResolutionFailure.noStreams => 'No streams found.',
  };

  @override
  String toString() => message;
}

/// Strips raw exception machinery from a plugin error detail before
/// it can reach the viewer: 'JsPluginException(NO_STREAMS)' and
/// friends are diagnostics, not UI copy. Returns '' when nothing
/// human-readable remains (caller then shows the plain failure).
String friendlyStreamDetail(String? detail) {
  var text = (detail ?? '').trim();
  if (text.isEmpty) return '';
  // 3.4.2: a deadline is not a crash report. "Future not completed"
  // (TimeoutException's toString) reached the viewer verbatim when
  // CineFreak's links took over the old 8 s deadline.
  final lower = text.toLowerCase();
  if (lower.contains('future not completed') ||
      lower.contains('timeoutexception') ||
      lower.contains('timed out')) {
    return 'the provider took too long to answer — try again, '
        'or pick another source';
  }
  // Drop leading exception class / code wrappers.
  text = text.replaceFirst(
    RegExp(r'^[A-Za-z_]*(Exception|Error)(\[[^\]]*\]|\([^)]*\))?[:\s-]*'),
    '',
  );
  // Bare SCREAMING_CODE tokens are plugin codes, not sentences.
  if (RegExp(r'^[A-Z][A-Z0-9_]{2,}$').hasMatch(text)) return '';
  text = text.replaceAll(RegExp(r'\b[A-Z][A-Z0-9]+(_[A-Z0-9]+)+\b'), '').trim();
  text = text.replaceAll(RegExp(r'\s{2,}'), ' ');
  return text;
}

/// Whether a plugin error really means "no streams" (shown as the
/// friendly no-streams state, never as a raw code).
@visibleForTesting
bool isNoStreamsDetail(String? detail) =>
    (detail ?? '').toUpperCase().contains('NO_STREAMS') ||
    (detail ?? '').toUpperCase().contains('NO STREAMS');

/// The viewer-facing wording for a failed resolution.
String describeStreamFailure(
  AppLocalizations l10n,
  StreamResolutionException failure,
) => switch (failure.failure) {
  StreamResolutionFailure.noProvider => l10n.playerNoProviderSelected,
  StreamResolutionFailure.nothingToPlay => l10n.playerNothingToPlay,
  StreamResolutionFailure.loadFailed =>
    isNoStreamsDetail(failure.detail)
        ? l10n.playerNoStreamsFound
        : l10n.playerCouldNotLoadSources(friendlyStreamDetail(failure.detail)),
  StreamResolutionFailure.cancelled => l10n.playerResolutionCancelled,
  StreamResolutionFailure.noStreams =>
    (failure.providerName == null || failure.providerName!.isEmpty)
        ? l10n.playerNoStreamsFound
        : '${failure.providerName} returned no streams for this title. '
              'Pick another provider, or retry.',
};

/// Where one candidate's health probe has got to.
///
/// [trying] is reported when the probe is dispatched rather than when it
/// answers, because the probes run as a parallel race.
enum ProbeOutcome { trying, healthy, unhealthy }

/// Primary plugin link-fetch deadline. 8 s (3.3.3) killed healthy
/// providers whose JS chain legitimately needs longer (CineFreak on
/// device); 20 s with the aggregate race below means a slow primary
/// no longer blocks playback when another provider answers first.
const Duration kPrimaryLinksTimeout = Duration(seconds: 20);

/// Grace for aggregated extras after primary links arrive (3.3.3).
const Duration kAggregatePostPrimaryGrace = Duration(milliseconds: 900);

/// Session cache of primary plugin links (3.3.3): reopening the same
/// title/episode within minutes skips the plugin round trip entirely.
/// Signed URLs age out, so TTL is short.
class PrimaryStreamCache {
  PrimaryStreamCache({this.ttl = const Duration(minutes: 5)});
  final Duration ttl;
  final Map<String, ({DateTime at, List<StreamResult> streams})> _e = {};
  List<StreamResult>? get(String key, {required DateTime now}) {
    final e = _e[key];
    if (e == null) return null;
    if (now.difference(e.at) > ttl) {
      _e.remove(key);
      return null;
    }
    return e.streams;
  }

  void put(String key, List<StreamResult> streams, {required DateTime now}) {
    if (_e.length >= 24) _e.remove(_e.keys.first);
    _e[key] = (at: now, streams: streams);
  }

  void clear() => _e.clear();
}

final PrimaryStreamCache _primaryStreamCache = PrimaryStreamCache();

/// Resolves [videoUrl] for [item] into playable streams.
///
/// [preloadedStreams] short-circuits the plugin call, for callers that have
/// already aggregated sources across plugins. It is taken as given — neither
/// re-sorted, re-filtered nor overridden by watch history — so its first entry
/// is what opens.
///
/// [preResolvedStreams] also short-circuits the plugin call, but it is the
/// plugin's own raw answer fetched early by the details-screen pre-warm
/// (see playback_prewarm.dart), not a viewer's choice: quality filtering,
/// the saved-source preference and the probe race all still apply, exactly
/// as if the plugin had just answered. Ignored when [preloadedStreams] is
/// present, because a hand-picked list outranks a warmed one.
///
/// [probeCandidates] is how many candidates are health-checked at once, in
/// priority order, with a dead one's place going to the next in line until a
/// healthy one is known - so a dead link fails over before the engine spins on
/// a connect timeout. Pass 0 to skip probing. [probeBudget] caps how long that
/// may take before playback starts on the best found so far.
///
/// [onCandidates] fires as soon as the ordered list exists; indices in every
/// later report and in [ResolvedPlayback] are indices into that list.
/// [onProbe] fires for each candidate as it is dispatched and again as it
/// settles. Neither changes what is resolved.
///
/// Completing [pick] with an index into that list ends the race on exactly
/// that candidate: the viewer chose it from the source list while the check
/// was running, and the probes do not overrule them. Distinct from
/// [isCancelled], which abandons resolution entirely. Completing [abandon]
/// ends a check still running, for a caller that has stopped waiting - the
/// screen closing - so nothing it armed outlives it.
Future<ResolvedPlayback> resolvePlayback({
  required ProviderReader read,
  required MultimediaItem item,
  required String videoUrl,
  Episode? episode,
  List<StreamResult>? preloadedStreams,
  List<StreamResult>? preResolvedStreams,
  int probeCandidates = 5,
  Duration probeBudget = kProbeBudget,
  bool Function()? isCancelled,
  void Function(List<StreamResult> streams)? onCandidates,
  void Function(int index, ProbeOutcome outcome)? onProbe,
  Future<int>? pick,
  Future<void>? abandon,
  Set<String> excludedProviders = const <String>{},
  bool forceProviderSearch = false,
}) async {
  // Pick Another Provider on a direct file / torrent / addon list
  // (3.4.6): without this, the direct-stream shortcut handed the same
  // dead link straight back and "switching" changed nothing. Forced
  // search is aggregate-only across installed providers, by title.
  final direct = forceProviderSearch ? null : _directStream(item, videoUrl);
  if (direct != null) {
    final streams = [direct];
    onCandidates?.call(streams);
    return ResolvedPlayback(streams: streams, index: 0);
  }

  final preloaded = preloadedStreams ?? const <StreamResult>[];
  final preResolved = preResolvedStreams ?? const <StreamResult>[];
  // Pick Another Provider (3.4.6): the excluded package is not asked
  // again — not as primary, not inside aggregation. When the title's own
  // provider is the excluded one, resolution is aggregate-only across
  // every other installed provider.
  var provider = forceProviderSearch ? null : _resolveProvider(read, item);
  String? excludedPrimaryName;
  if (provider != null && excludedProviders.contains(provider.packageName)) {
    excludedPrimaryName = provider.name;
    provider = null;
  }
  final aggregateProviders = read(extensionManagerProvider.notifier)
      .getAllProviders()
      .where(
        (p) =>
            p.packageName != provider?.packageName &&
            !excludedProviders.contains(p.packageName) &&
            p.hasSearch &&
            !p.isDebug,
      )
      .toList();
  if (provider == null &&
      preloaded.isEmpty &&
      preResolved.isEmpty &&
      aggregateProviders.isEmpty) {
    throw const StreamResolutionException(StreamResolutionFailure.noProvider);
  }
  if (videoUrl.isEmpty &&
      preloaded.isEmpty &&
      preResolved.isEmpty &&
      aggregateProviders.isEmpty) {
    throw const StreamResolutionException(
      StreamResolutionFailure.nothingToPlay,
    );
  }

  // A list handed in is a choice the viewer already made: the sheets put the
  // tapped source first and have ranked the rest themselves.
  final handPicked = preloaded.isNotEmpty;

  // Cross-provider aggregation (3.1.0) runs alongside the primary ask:
  // other installed providers are searched for the same title/episode in
  // parallel, bounded by a grace window after the primary answers, so
  // first playback is not held hostage but failover/ranking get real
  // alternatives instead of one provider's slow hosts. Hand-picked lists
  // are the viewer's choice and are never augmented.
  final aggregateFuture = handPicked
      ? Future<List<StreamResult>>.value(const [])
      : aggregateSources(
          providers: aggregateProviders,
          item: item,
          episode: episode,
        );

  /// The fallback wait (3.4.6): the primary came up empty or threw, so
  /// aggregation is no longer a background extra — it is the only route
  /// to playback and gets the long grace, joining the in-flight work
  /// rather than reading its short-grace partial as "nobody has it".
  Future<List<StreamResult>> fallbackAggregate() => handPicked
      ? Future<List<StreamResult>>.value(const [])
      : aggregateSources(
          providers: aggregateProviders,
          item: item,
          episode: episode,
          grace: kAggregateFallbackGrace,
        );

  List<StreamResult> raw;
  final cacheKey = provider == null
      ? null
      : '${provider.packageName}|$videoUrl';
  final cachedPrimary = cacheKey == null
      ? null
      : _primaryStreamCache.get(cacheKey, now: DateTime.now());
  if (handPicked) {
    raw = preloaded;
  } else if (preResolved.isNotEmpty) {
    raw = preResolved;
  } else if (cachedPrimary != null && cachedPrimary.isNotEmpty) {
    raw = cachedPrimary;
  } else if (provider == null) {
    // Aggregate-only: the title's provider was excluded (Pick Another
    // Provider) or none is selected. Full fallback wait, not the grace.
    raw = await fallbackAggregate();
  } else {
    final primary = provider;
    try {
      // Progressive (3.4.2): primary and cross-provider aggregate
      // race — whichever produces links first starts playback, the
      // other keeps running in the background (primary still fills
      // the session cache when it lands). One slow/dead provider
      // must never hold the whole title hostage.
      final primaryFuture = primary
          .loadStreams(videoUrl)
          .timeout(kPrimaryLinksTimeout)
          .then((streams) {
            if (streams.isNotEmpty) {
              sharedProviderHealth.recordSuccess(primary.packageName);
              if (cacheKey != null) {
                _primaryStreamCache.put(
                  cacheKey,
                  List.of(streams),
                  now: DateTime.now(),
                );
              }
            } else {
              // Empty is a health signal (3.4.6): demote, so aggregation
              // and the next title ask healthy providers first. Recorded
              // here, not at the race verdict, so it lands even when the
              // aggregate won and nobody is awaiting this future any more.
              sharedProviderHealth.recordEmpty(primary.packageName);
            }
            return streams;
          });
      // Neither side may win the race with an empty answer (3.4.6): an
      // empty primary used to win instantly, after which only the
      // short-grace aggregate partial stood between the viewer and
      // "No streams found" — even while other providers were still
      // mid-chain with links coming.
      final primaryWin = primaryFuture.then(
        (streams) => streams.isEmpty
            ? Completer<List<StreamResult>>().future
            : Future<List<StreamResult>>.value(streams),
      );
      final aggregateWin = aggregateFuture.then(
        (extra) => extra.isEmpty
            ? Completer<List<StreamResult>>().future
            : Future<List<StreamResult>>.value(extra),
      );
      // The race can now also end with nobody producing links: primary
      // empty/failed AND aggregate settled empty. Bound the wait by the
      // primary settling, then take the full fallback wait below.
      raw = await Future.any([
        primaryWin,
        aggregateWin,
        // Only an *empty* primary settles the race this way: a non-empty
        // one must win through primaryWin, never lose to its own shadow.
        primaryFuture.then(
          (streams) => streams.isEmpty
              ? const <StreamResult>[]
              : Completer<List<StreamResult>>().future,
        ),
      ]);
      if (raw.isEmpty) {
        // Primary answered empty (demoted above): auto-fallback to the
        // other providers with the long grace before any error is shown.
        raw = await fallbackAggregate();
      }
    } catch (e) {
      // Primary failed: demote it and give aggregated sources the full
      // fallback wait to save playback.
      sharedProviderHealth.recordFailure(primary.packageName);
      final extra = await fallbackAggregate();
      if (extra.isEmpty) {
        if (isCancelled?.call() ?? false) {
          throw const StreamResolutionException(
            StreamResolutionFailure.cancelled,
          );
        }
        throw StreamResolutionException(
          isNoStreamsDetail('$e')
              ? StreamResolutionFailure.noStreams
              : StreamResolutionFailure.loadFailed,
          detail: '$e',
          providerName: primary.name,
          providerPackage: primary.packageName,
        );
      }
      raw = extra;
    }
  }
  if (!handPicked && raw.isNotEmpty) {
    // First playable early (3.3.3): primary links are in hand, so only
    // a short grace for aggregated extras — never the full aggregate
    // wait. Late extras still land in the aggregate session cache.
    final extra = await Future.any([
      aggregateFuture,
      Future<List<StreamResult>>.delayed(
        kAggregatePostPrimaryGrace,
        () => const <StreamResult>[],
      ),
    ]);
    if (extra.isNotEmpty) raw = mergeSources(raw, extra);
  } else if (!handPicked && provider != null) {
    // Raw is empty here only via a hand-picked/pre-resolved empty list
    // shape the branches above did not take; aggregation still gets its
    // say before the verdict.
    final extra = await fallbackAggregate();
    if (extra.isNotEmpty) raw = mergeSources(raw, extra);
  }
  if (isCancelled?.call() ?? false) {
    throw const StreamResolutionException(StreamResolutionFailure.cancelled);
  }
  // A cached aggregate from the failed resolve may still carry the
  // excluded provider's own links; switching providers must not hand
  // them straight back.
  if (excludedPrimaryName != null) {
    raw = raw.where((s) => s.providerName != excludedPrimaryName).toList();
  }
  if (raw.isEmpty) {
    throw StreamResolutionException(
      StreamResolutionFailure.noStreams,
      providerName: provider?.name ?? excludedPrimaryName,
      providerPackage:
          provider?.packageName ??
          (excludedProviders.isEmpty ? null : excludedProviders.first),
    );
  }

  // Ranking that list again opens a source nobody picked, and a filter can
  // drop the picked one out of it entirely.
  var didFallback = false;
  final settings = await _playerSettings(read);
  // Dedup before ranking (3.4.5): the same link from the primary and an
  // aggregated provider is one candidate, not two failover slots.
  // Hand-picked lists are the viewer's own order and stay untouched.
  final deduped = handPicked ? raw : dedupStreams(raw);
  final streams = handPicked || settings == null
      ? deduped
      : await _byQuality(read, deduped, settings, (v) => didFallback = v);
  if (streams.isEmpty) {
    throw const StreamResolutionException(StreamResolutionFailure.noStreams);
  }
  onCandidates?.call(streams);

  final saved = handPicked ? 0 : _savedStreamIndex(read, item, streams);
  final index = probeCandidates <= 1
      ? saved
      : await _firstHealthyStream(
          streams,
          startIndex: saved,
          limit: probeCandidates,
          budget: probeBudget,
          isCancelled: isCancelled,
          onProbe: onProbe,
          pick: pick,
          abandon: abandon,
        );

  return ResolvedPlayback(
    streams: streams,
    index: index,
    qualityFilteredFallback: didFallback,
  );
}

/// Local files, remote casts and torrents are already playable and never go
/// through a plugin.
StreamResult? _directStream(MultimediaItem item, String videoUrl) {
  final isTorrent =
      item.provider == 'Torrent' ||
      videoUrl.startsWith('magnet:') ||
      videoUrl.endsWith('.torrent');
  final isDirect =
      item.provider == 'Remote' ||
      item.provider == 'Local' ||
      AppUtils.isLocalFile(videoUrl);

  if (!isTorrent && !isDirect) return null;
  return StreamResult(
    url: videoUrl,
    source: isTorrent ? 'Torrent' : 'Video',
    providerName: item.provider ?? 'Local',
    headers: const {},
  );
}

/// The plugin [resolvePlayback] would ask for [item]'s streams, or null when
/// it would ask none: a local file, a torrent or a direct link plays as it is.
///
/// For saying who is being waited on. Resolution itself does not go through
/// this, but it answers from the same two functions, so the two cannot name
/// different plugins.
NovaFlixProvider? pluginFor(
  ProviderReader read,
  MultimediaItem item,
  String videoUrl,
) {
  if (_directStream(item, videoUrl) != null) return null;
  return _resolveProvider(read, item);
}

NovaFlixProvider? _resolveProvider(ProviderReader read, MultimediaItem item) {
  final active = read(activeProviderProvider);
  final wanted = item.provider;
  if (wanted != null) {
    final match = read(extensionManagerProvider.notifier)
        .getAllProviders()
        .firstWhereOrNull((p) => p.packageName == wanted || p.name == wanted);
    if (match != null) return match;
  }
  return active;
}

/// Settings can still be loading when playback starts. Silently skipping the
/// quality preference for that window would make the chosen source depend on
/// how warm the cache was, so wait for it instead.
Future<PlayerSettings?> _playerSettings(ProviderReader read) async {
  final snapshot = read(playerSettingsProvider);
  final data = snapshot.asData;
  if (data != null) return data.value;
  try {
    return await read(playerSettingsProvider.future);
  } catch (_) {
    return null;
  }
}

/// Metered link → mobileQuality, unmetered → wifiQuality. If the filter leaves
/// nothing it is dropped rather than failing playback, and [onFallback] reports
/// that.
///
/// Asked once, when playback is resolved, and deliberately not re-asked on a
/// handover: the candidate order is also what failover walks, and the walk
/// records which indices it has tried, so re-sorting mid-session would make
/// that record point at different sources. A viewer who leaves Wi-Fi keeps the
/// rendition they are watching until something else reopens the media, which
/// is the same answer every other player gives.
Future<List<StreamResult>> _byQuality(
  ProviderReader read,
  List<StreamResult> streams,
  PlayerSettings settings,
  void Function(bool) onFallback,
) async {
  var preference = await isOnMeteredNetwork()
      ? settings.mobileQuality
      : settings.wifiQuality;
  var filterMode = settings.qualityFilterMode;
  String preferredAudio = 'all';
  try {
    final repo = read(settingsRepositoryProvider);
    preferredAudio = repo.getPreferredAudioLanguage();
    // Data saver (3.4.5): an explicit cap on any network, applied as
    // at-or-below so a 1080p source cannot open under a 720p cap when a
    // capped source exists. The filter's own fallback keeps the list
    // non-empty when nothing fits the cap.
    if (repo.isDataSaverEnabled()) {
      preference = cappedQualityPreference(
        preference,
        qualityPreferenceFromName(repo.getDataSaverCap()),
      );
      filterMode = QualityFilterMode.atOrBelow;
    }
  } catch (_) {
    // Settings unavailable: quality preference alone still applies.
  }
  final filtered = filterStreamsByQuality(
    streams,
    preference,
    filterMode,
    onFallback: onFallback,
  );
  final byQuality = sortStreamsByQuality(filtered, preference);
  // Hindi/Dual Audio ranking (3.4.5): for a viewer who picked a content
  // language, sources advertising it (dual/multi first) open ahead of
  // other-language sources; quality order holds inside each band.
  return rankStreamsByLanguage(byQuality, preferredAudio);
}

/// The source the user last watched this title on, so switching episodes keeps
/// the working provider instead of re-picking from scratch.
int _savedStreamIndex(
  ProviderReader read,
  MultimediaItem item,
  List<StreamResult> streams,
) {
  try {
    final isSeries =
        item.contentType == MultimediaContentType.series ||
        item.contentType == MultimediaContentType.anime;

    String? lastUrl;
    if (isSeries) {
      lastUrl = read(historyRepositoryProvider).getLastStreamUrl(item.url);
    }
    lastUrl ??= read(watchHistoryProvider)
        .firstWhereOrNull((h) => h.item.url == item.url)
        ?.lastStreamUrl;

    if (lastUrl != null) {
      final found = streams.indexWhere((s) => s.url == lastUrl);
      if (found != -1) return found;
    }
  } catch (e) {
    if (kDebugMode) debugPrint('resolvePlayback: saved stream lookup: $e');
  }
  return 0;
}

/// How long the rolling check may run before playback starts regardless: on
/// the best candidate it has found, or the preferred one when it has found
/// none. Fifty dead links at up to six seconds a batch is minutes of spinner.
///
/// Six seconds, down from ten: a probe is now a single ranged request with a
/// 2.5-second timeout (see [probeSource]), so two full rounds of dead
/// candidates fit inside the budget, and anything still unanswered after
/// that is a host playback should not wait on. Fresh samples from the
/// pre-warm usually settle the race with no network at all.
const Duration kProbeBudget = Duration(seconds: 4);

/// How long one probe waits for its ranged request to answer.
///
/// Long enough for a cold TLS handshake to a distant CDN, short enough that
/// a dead host costs less than the first-frame deadline it is protecting
/// the viewer from. The pre-warm probes with a shorter timeout still,
/// because nobody is waiting on those.
const Duration kProbeTimeout = Duration(milliseconds: 2000);

/// Checks candidates in priority order, [limit] at a time, and resolves to
/// the best healthy one by ranked score (see source_ranking.dart): quality
/// order, unless a lower candidate answered faster by more than its
/// priority penalty.
///
/// Rolling: a candidate found dead hands its place to the next unchecked one
/// in line, so the check keeps [limit] going until something answers - and
/// carries on doing so after it has answered, in the background, for the ones
/// still out: the source list shows every slot filled rather than a dead one
/// left where it fell. Completing the caller's `abandon` stops it.
///
/// The ranking grace: a preferred candidate answering inside
/// [kFastEnoughLatency] wins on the spot, because waiting to compare it
/// against slower-priority hosts would only add spinner. Any other first
/// healthy answer - slow, or not the preferred one - opens a
/// [kRankingGrace] window for the probes already in flight to beat it by
/// score. That window is the most ranking can ever add to startup, and it
/// is only spent when the start was already slow.
///
/// Fresh samples in [sharedProbeCache] - measured by the details-screen
/// pre-warm seconds earlier - settle candidates with no network at all.
/// That is the common case after a pre-warm, and it is what makes the
/// ranking free exactly when the viewer has been reading the synopsis.
///
/// Falls back to [startIndex] if every candidate fails, so a wrong probe never
/// blocks playback outright, and to the best found so far once [budget] runs
/// out.
Future<int> _firstHealthyStream(
  List<StreamResult> streams, {
  required int startIndex,
  required int limit,
  required Duration budget,
  bool Function()? isCancelled,
  void Function(int index, ProbeOutcome outcome)? onProbe,
  Future<int>? pick,
  Future<void>? abandon,
}) async {
  if (streams.isEmpty) return 0;
  final start = startIndex.clamp(0, streams.length - 1);

  // Every candidate, in priority order: the preferred one, then the rest of
  // the ring after it.
  final order = <int>[
    for (var i = 0; i < streams.length; i++) (start + i) % streams.length,
  ];
  if (order.length <= 1) return start;

  final completer = Completer<int>();
  final samples = <int, ProbeSample>{};
  var dispatched = 0;
  var inFlight = 0;
  var abandoned = false;
  Timer? deadline;
  Timer? grace;

  /// Ends the check on [index]. Both timers go in the same breath, not
  /// after the caller wakes: a probe answering as the screen closes would
  /// otherwise leave them armed behind a dead screen.
  void finish(int index) {
    if (completer.isCompleted) return;
    deadline?.cancel();
    grace?.cancel();
    completer.complete(index);
  }

  /// The best answer the check has actually produced: the highest-ranked
  /// healthy candidate, or [start] when there is none.
  int bestSoFar() {
    final ranked = rankCandidates(
      priorityOrder: order,
      samples: samples,
      now: DateTime.now(),
    );
    final best = ranked.first;
    return (samples[best]?.healthy ?? false) ? best : start;
  }

  void decide() {
    if (completer.isCompleted) return;
    final healthy = <int>[
      for (final index in order)
        if (samples[index]?.healthy ?? false) index,
    ];
    if (healthy.isEmpty) {
      if (dispatched == order.length && inFlight == 0) finish(start);
      return;
    }
    final best = bestSoFar();
    // The preferred source, answering fast: nothing in flight can justify
    // making the viewer wait for a comparison.
    if (best == order.first && samples[best]!.latency <= kFastEnoughLatency) {
      finish(best);
      return;
    }
    // Nothing left to compare against.
    if (inFlight == 0) {
      finish(best);
      return;
    }
    // A slow or low-priority winner: give the probes already out one short
    // window to beat it by score, then open the best known.
    grace ??= Timer(kRankingGrace, () => finish(bestSoFar()));
  }

  late final void Function() pump;

  void record(int idx, ProbeSample sample) {
    // Reported before the completion guard, so a candidate that answers after
    // the check is over still explains itself rather than staying "trying"
    // on screen forever.
    onProbe?.call(
      idx,
      sample.healthy ? ProbeOutcome.healthy : ProbeOutcome.unhealthy,
    );
    samples[idx] = sample;
    // Also once decided: the replacement is for the list, not the choice.
    if (!sample.healthy && !abandoned) pump();
    decide();
  }

  void pumpRace() {
    while (!abandoned && inFlight < limit && dispatched < order.length) {
      final idx = order[dispatched++];
      final cached = sharedProbeCache.get(
        streams[idx].url,
        now: DateTime.now(),
      );
      if (cached != null) {
        // Measured moments ago by the pre-warm. Reporting it through the
        // same path as a live answer keeps the source list honest about
        // which rows are known-good.
        record(idx, cached);
        continue;
      }
      inFlight++;
      onProbe?.call(idx, ProbeOutcome.trying);
      unawaited(
        probeSource(streams[idx]).then((sample) {
          inFlight--;
          // Uncheckable candidates pass without a measurement; the zero
          // latency keeps them ranked by priority alone.
          record(
            idx,
            sample ??
                ProbeSample(
                  healthy: true,
                  latency: Duration.zero,
                  at: DateTime.now(),
                ),
          );
        }),
      );
    }
  }

  var pumping = false;
  pump = () {
    // record() calls back into pump for a dead candidate's replacement.
    // Cached answers settle synchronously, so without this guard a long
    // list of cached-dead candidates recurses once per candidate; the
    // outer loop already re-checks its condition after every record.
    if (pumping) return;
    pumping = true;
    try {
      pumpRace();
    } finally {
      pumping = false;
    }
  };

  // Armed before the probes are dispatched: a pick that has already happened
  // must win the race rather than lose it by a microtask.
  if (pick != null) {
    unawaited(
      pick.then((index) {
        if (index < 0 || index >= streams.length) return;
        finish(index);
      }),
    );
  }

  if (abandon != null) {
    unawaited(
      abandon.then((_) {
        abandoned = true;
        finish(start);
      }),
    );
  }
  deadline = Timer(budget, () => finish(bestSoFar()));

  pump();

  final winner = await completer.future;
  if (isCancelled?.call() ?? false) return start;
  return winner;
}

/// Whether the health probe has no way to look at this candidate, and so
/// passes it without asking: a torrent is served by the local engine once it
/// is seeded, and a bare path is a file on this device.
///
/// A pass from the probe on one of these therefore says nothing, which the
/// source list has to know before it calls one reachable.
bool isUncheckableSource(StreamResult stream) =>
    stream.url.startsWith('magnet:') ||
    stream.url.endsWith('.torrent') ||
    stream.url.startsWith('/');

/// The health probe for one source, outside the race: the same ranged
/// request, for a source opened without having been checked - picked by
/// the viewer from past the top few, or reached by failover. Always a fresh
/// measurement, never the cache: the caller is asking about a source it is
/// about to open, and a stale "healthy" is exactly what it must not hear.
Future<bool> isReachable(StreamResult stream) async =>
    (await probeSource(stream))?.healthy ?? true;

/// Probes one source with a single one-byte ranged GET and times it.
///
/// One request, not HEAD-then-GET: a large share of CDNs reject or mishandle
/// HEAD, and the old sequence paid a full timeout for the HEAD before the
/// GET that actually answered - up to six seconds per dead candidate. A
/// ranged GET is also the request playback itself will make, so a pass
/// means the real thing works, headers and all, and the byte it returns
/// warms the CDN edge for the engine's own request moments later.
///
/// The body is cancelled after the first chunk: a server that ignores the
/// Range header starts sending the whole file, and the probe must never
/// become a download competing with playback.
///
/// Returns null for a candidate that cannot be probed (see
/// [isUncheckableSource]) - no measurement exists, and inventing one would
/// rank a torrent against measured hosts on fiction. Every measured sample
/// is written to [sharedProbeCache] so failover and the next resolve rank
/// on evidence instead of re-asking.
Future<ProbeSample?> probeSource(
  StreamResult stream, {
  Duration timeout = kProbeTimeout,
}) async {
  if (isUncheckableSource(stream)) return null;

  final uri = Uri.tryParse(stream.url);
  final stopwatch = Stopwatch()..start();
  ProbeSample sample(bool healthy, {double? throughputBps}) {
    stopwatch.stop();
    final result = ProbeSample(
      healthy: healthy,
      latency: stopwatch.elapsed,
      at: DateTime.now(),
      throughputBps: throughputBps,
    );
    sharedProbeCache.put(stream.url, result);
    return result;
  }

  if (uri == null || !uri.hasScheme) return sample(false);

  final client = http.Client();
  try {
    final request = http.Request('GET', uri);
    request.headers.addAll(playbackHeaders(stream));
    // 256 KiB ranged GET (3.1.0): one byte measured latency only, and a
    // fast-answering slow-drip host ranked first then buffered. Reading a
    // bounded body measures real throughput - what playback consumes -
    // while the cap + timeout keep the probe from becoming a download.
    // HLS playlists are small; their throughput stays unmeasured (null)
    // rather than fake-ranked on playlist bytes.
    final isPlaylist = uri.path.toLowerCase().endsWith('.m3u8');
    request.headers.putIfAbsent(
      'Range',
      () => isPlaylist ? 'bytes=0-0' : 'bytes=0-262143',
    );
    final resp = await client.send(request).timeout(timeout);
    // 416 means the range was refused but the resource answered - the host
    // is alive and the engine's own request is a different shape.
    final healthy = resp.statusCode < 400 || resp.statusCode == 416;
    if (!healthy || isPlaylist) {
      await resp.stream.listen((_) {}).cancel();
      return sample(healthy);
    }
    var bytes = 0;
    final bodyWatch = Stopwatch()..start();
    await for (final chunk in resp.stream.timeout(timeout)) {
      bytes += chunk.length;
      if (bytes >= 262144) break;
    }
    bodyWatch.stop();
    final seconds = bodyWatch.elapsedMicroseconds / 1e6;
    final throughput = seconds > 0 && bytes >= 16384 ? bytes / seconds : null;
    return sample(true, throughputBps: throughput);
  } catch (_) {
    return sample(false);
  } finally {
    client.close();
  }
}
