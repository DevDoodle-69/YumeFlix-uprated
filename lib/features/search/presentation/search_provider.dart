import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:dio/dio.dart';

import '../../../../core/curation/curated_core.dart';
import '../../../../core/extensions/extension_manager.dart';
import '../../../../core/extensions/base_provider.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../explore/data/explore_tmdb_provider.dart';
import '../../../core/storage/settings_repository.dart';

part 'search_provider.g.dart';

enum SearchFilter { content, live }

class ProviderSearchResult {
  final String providerId;
  final String providerName;
  final List<MultimediaItem> results;
  final String? error;

  ProviderSearchResult({
    required this.providerId,
    required this.providerName,
    required this.results,
    this.error,
  });
}

class SearchAggregateState {
  final List<ProviderSearchResult> results;
  final bool isLoading;

  /// Providers that threw instead of answering. Tracked because an
  /// empty [results] list means two very different things — every
  /// provider answered and matched nothing, or the providers could
  /// not be reached at all — and the UI must not call the second
  /// one "No results found".
  final int failedProviderCount;

  /// Of [failedProviderCount], how many looked like a dead network
  /// (socket/DNS/timeout) rather than a provider-side failure.
  final int offlineFailureCount;

  /// Providers this search set out to ask. Zero with a non-empty
  /// query means there is nothing installed/enabled to search.
  final int totalProviderCount;

  /// Providers that have finished, one way or another, so far.
  /// Drives honest progress ("37 of 82 sources answered") instead of
  /// an unmoving skeleton, and separates "answered, no match" from
  /// "failed" in the final verdict.
  final int completedProviderCount;

  const SearchAggregateState({
    this.results = const [],
    this.isLoading = false,
    this.failedProviderCount = 0,
    this.offlineFailureCount = 0,
    this.totalProviderCount = 0,
    this.completedProviderCount = 0,
  });

  bool get hasResults => results.any((r) => r.results.isNotEmpty);

  /// Providers that answered (with or without matches). Note a
  /// provider whose JS search swallows its own error and returns an
  /// empty list counts here — the aggregate layer cannot see inside
  /// that, so copy must say "answered", never "searched fine".
  int get answeredProviderCount {
    final answered = completedProviderCount - failedProviderCount;
    return answered < 0 ? 0 : answered;
  }

  /// Results are on screen but some providers failed: show the
  /// results, with the failure as a secondary note — never let the
  /// failure replace results that did arrive.
  bool get hasPartialFailure => hasResults && failedProviderCount > 0;
}

/// Why a finished, result-less search is a failure rather than a
/// genuine zero-results verdict.
enum SearchFailureKind { offline, error, noProviders }

/// Classifies a search state for the empty-results UI, or null when
/// the state is not a failure: still loading, has results, or every
/// provider answered and simply matched nothing (the one case where
/// "No results found" is honest).
///
/// Any failure at all disqualifies the zero-results verdict — a
/// failed provider might have held the match. Offline is claimed
/// only when every provider failed and at least one failure looked
/// like a dead network; a partial failure is a provider error, not
/// proof the device is offline.
SearchFailureKind? searchFailureKindFor(SearchAggregateState state) {
  if (state.isLoading || state.hasResults) return null;
  if (state.totalProviderCount == 0) return SearchFailureKind.noProviders;
  if (state.failedProviderCount == 0) return null;
  final allFailed = state.failedProviderCount >= state.totalProviderCount;
  if (allFailed && state.offlineFailureCount > 0) {
    return SearchFailureKind.offline;
  }
  return SearchFailureKind.error;
}

/// Whether [error] looks like a dead network rather than a
/// provider/site failure. Scrapers wrap failures in plain
/// exceptions, so the type is often gone and the text is all that
/// is left — match both (same approach as home's offline check).
bool searchErrorLooksOffline(Object error) {
  if (error is io.SocketException ||
      error is io.HandshakeException ||
      error is TimeoutException) {
    return true;
  }
  if (error is DioException &&
      (error.type == DioExceptionType.connectionError ||
          error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.sendTimeout ||
          error.type == DioExceptionType.receiveTimeout)) {
    return true;
  }
  final text = error.toString();
  return text.contains('SocketException') ||
      text.contains('HandshakeException') ||
      text.contains('TimeoutException') ||
      text.contains('Failed host lookup') ||
      text.contains('Network is unreachable') ||
      text.contains('Connection refused') ||
      text.contains('Connection reset') ||
      text.contains('Connection timed out') ||
      text.contains('connectionError');
}

/// Hard bounds for one aggregate search. The Undroid retest crashed to
/// the launcher ~40 s into the first search with 82 provider sources
/// installed: the old fan-out ran up to 8 providers at once (core-count
/// based), each lazily evaluating its JS plugin into the shared QuickJS
/// runtime, each allowed the JS bridge's full 90 s invoke timeout, each
/// allowed to hand back 5,000 items that were then copied through a
/// fresh compute() isolate per provider. On a memory-constrained
/// emulator that is an OOM/native kill, not a Dart exception — no
/// try/catch saves it; only doing less at once does.
const int kSearchMaxConcurrentProvidersMobile = 4;
const int kSearchMaxConcurrentProvidersDesktop = 6;

/// Per-provider deadline for search. The JS bridge allows 90 s per
/// invoke, which lets a handful of hung providers hold every slot for
/// minutes while the user stares at a skeleton. 30 s still leaves room
/// for a first-run plugin eval plus a slow site (or one Cloudflare
/// solve); past it the provider is counted failed, its HTTP is
/// cancelled, and the slot moves on. Partial results already on screen
/// are unaffected.
const Duration kSearchProviderTimeout = Duration(seconds: 30);

/// Most results kept per provider. A search rail shows a handful of
/// posters; retaining hundreds per provider across 80+ providers is
/// pure memory and image-decode pressure.
const int kSearchMaxResultsPerProvider = 60;

/// Most raw items even looked at per provider, before filtering. The
/// JS layer already caps a plugin at 5,000; mapping/filtering all of
/// them for every provider is wasted work nobody will scroll to.
const int kSearchMaxRawResultsPerProvider = 400;

/// A provider that missed [kSearchProviderTimeout]. Deliberately not a
/// [TimeoutException]: one slow provider is not evidence the device is
/// offline, and [searchErrorLooksOffline] must not read it as such.
class _ProviderDeadlineExceeded implements Exception {
  final String providerName;
  const _ProviderDeadlineExceeded(this.providerName);
  @override
  String toString() => 'provider deadline exceeded: $providerName';
}

final _wordEdgeNoise = RegExp(
  r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$',
  unicode: true,
);

List<String> _normalizedWords(String text) => text
    .toLowerCase()
    .split(RegExp(r'\s+'))
    .map((w) => w.replaceAll(_wordEdgeNoise, ''))
    .where((w) => w.isNotEmpty)
    .toList();

/// Whether [title] plausibly answers [queryParts]. Word-prefix match
/// on punctuation-stripped words, so "[Avengers] Endgame" and
/// "Avengers: Endgame" both answer "avengers" (the old raw
/// split-and-prefix dropped bracketed/punctuated titles wholesale,
/// which is one way answering providers produced an empty screen), or
/// the whole query appearing as a phrase in the title.
bool searchTitleMatchesQuery(String title, List<String> queryParts) {
  if (queryParts.isEmpty) return true;
  final words = _normalizedWords(title);
  if (words.isEmpty) return false;
  final everyPartPrefixesAWord = queryParts.every(
    (part) => words.any((word) => word.startsWith(part)),
  );
  if (everyPartPrefixesAWord) return true;
  return words.join(' ').contains(queryParts.join(' '));
}

/// Filters, dedups and caps one provider's raw answer, mapping items
/// to the light shape search cards need. Episodes and other heavy
/// payloads are dropped (details refetches them); descriptions are
/// truncated. Runs inline: with the raw cap this is trivial work, and
/// the old per-provider compute() isolate spawn + payload copy across
/// 80+ providers was itself part of the memory churn.
List<MultimediaItem> boundSearchResults(
  List<MultimediaItem> raw,
  String providerId,
  List<String> queryParts,
) {
  final seen = <String>{};
  final kept = <MultimediaItem>[];
  final limit = raw.length > kSearchMaxRawResultsPerProvider
      ? kSearchMaxRawResultsPerProvider
      : raw.length;
  // Collect past the display cap, then dedup: duplicates of one title
  // (same normalised title/year/type, 3.4.5) must not eat rail slots
  // that distinct titles behind them would have filled.
  for (
    var i = 0;
    i < limit && kept.length < kSearchMaxResultsPerProvider * 2;
    i++
  ) {
    final item = raw[i];
    if (item.title.trim().isEmpty || item.url.trim().isEmpty) continue;
    if (!searchTitleMatchesQuery(item.title, queryParts)) continue;
    final dedupKey = item.url.trim().toLowerCase();
    if (!seen.add(dedupKey)) continue;
    final description = item.description;
    kept.add(
      MultimediaItem(
        title: item.title,
        url: item.url,
        posterUrl: item.posterUrl,
        bannerUrl: item.bannerUrl,
        description: description != null && description.length > 400
            ? description.substring(0, 400)
            : description,
        contentType: item.contentType,
        provider: providerId,
        year: item.year,
        score: item.score,
        duration: item.duration,
      ),
    );
  }
  return dedupMultimediaItems(kept)
      .take(kSearchMaxResultsPerProvider)
      .toList(growable: false);
}

/// Runs [query] across [providers] with bounded concurrency, a
/// per-provider deadline, incremental (partial) results as providers
/// answer, and real cancellation.
///
/// Cancellation is a generation token in effect: [cancelSignal]
/// completing, the returned stream losing its listener, or
/// [isCancelled] turning true all stop the queue, cancel in-flight
/// providers' HTTP tokens and drop their queued JS evals. The old
/// code only *noticed* cancellation when a provider finished, so
/// changing the query while providers hung stacked a second fan-out
/// on top of the first.
///
/// No provider failure — sync throw, async error, JS engine error,
/// deadline — escapes this stream as an error; failures are counted
/// in the state and results from answering providers still emit.
Stream<SearchAggregateState> runProviderSearch({
  required List<NovaFlixProvider> providers,
  required String query,
  required bool Function() isCancelled,
  Future<void>? cancelSignal,
  int? maxConcurrent,
  Duration providerTimeout = kSearchProviderTimeout,
  void Function()? onFinished,
}) {
  // One entry per provider source, even if registration duplicated a
  // shell: duplicates would double-search and collide as list keys.
  final seenIds = <String>{};
  final uniqueProviders = <NovaFlixProvider>[];
  for (final provider in providers) {
    String id;
    try {
      id = provider.packageName;
    } catch (_) {
      continue;
    }
    if (seenIds.add(id)) uniqueProviders.add(provider);
  }

  final total = uniqueProviders.length;
  if (query.trim().isEmpty || total == 0) {
    return Stream.value(
      SearchAggregateState(
        results: const [],
        isLoading: false,
        totalProviderCount: query.trim().isEmpty ? total : 0,
      ),
    );
  }

  final slots =
      maxConcurrent ??
      ((io.Platform.isAndroid || io.Platform.isIOS)
          ? kSearchMaxConcurrentProvidersMobile
          : kSearchMaxConcurrentProvidersDesktop);
  final queryParts = _normalizedWords(query);

  final results = <ProviderSearchResult>[];
  var failedProviderCount = 0;
  var offlineFailureCount = 0;
  var completedProviderCount = 0;
  var activeJobs = 0;
  var cancelled = false;
  var finished = false;
  final queue = List<NovaFlixProvider>.of(uniqueProviders);
  final activeTokens = <CancelToken>{};
  final activeProviders = <NovaFlixProvider>{};

  Timer? throttleTimer;
  var pendingEmit = false;
  var lastEmittedSignature = '';

  late final StreamController<SearchAggregateState> controller;

  bool dead() => cancelled || isCancelled();

  SearchAggregateState snapshot({required bool loading}) =>
      SearchAggregateState(
        results: List.of(results),
        isLoading: loading,
        failedProviderCount: failedProviderCount,
        offlineFailureCount: offlineFailureCount,
        totalProviderCount: total,
        completedProviderCount: completedProviderCount,
      );

  void doEmit({bool force = false}) {
    pendingEmit = false;
    if (controller.isClosed || dead()) return;
    final loading = queue.isNotEmpty || activeJobs > 0;
    // Skip rebuilds when nothing the UI shows has changed. Progress
    // (completed count) is part of the signature: a skeleton that
    // never moves for 40 s reads as a hang even when providers are
    // answering empty one by one.
    final signature =
        '${results.length}/$completedProviderCount/'
        '$failedProviderCount/$loading';
    if (!force && signature == lastEmittedSignature) return;
    lastEmittedSignature = signature;
    try {
      controller.add(snapshot(loading: loading));
    } catch (_) {
      // A closed/raced controller must never become an uncaught
      // async error that takes the app down mid-search.
    }
  }

  void scheduleEmit({bool force = false}) {
    if (dead() || controller.isClosed) return;
    if (force) {
      throttleTimer?.cancel();
      throttleTimer = null;
      doEmit(force: true);
      return;
    }
    pendingEmit = true;
    final throttle = (io.Platform.isAndroid || io.Platform.isIOS)
        ? const Duration(milliseconds: 400)
        : const Duration(milliseconds: 150);
    throttleTimer ??= Timer(throttle, () {
      throttleTimer = null;
      if (pendingEmit) doEmit();
    });
  }

  void cancelEverything() {
    if (cancelled) return;
    cancelled = true;
    queue.clear();
    throttleTimer?.cancel();
    throttleTimer = null;
    for (final token in activeTokens) {
      if (!token.isCancelled) {
        try {
          token.cancel('Search cancelled');
        } catch (_) {}
      }
    }
    // Drop JS evals still queued for in-flight providers so the
    // shared runtime is not left chewing on an abandoned search.
    for (final provider in activeProviders) {
      try {
        provider.cancelInit();
      } catch (_) {}
    }
    if (!controller.isClosed) {
      unawaited(controller.close().catchError((_) {}));
    }
  }

  void finishIfDone() {
    if (finished || dead()) return;
    if (activeJobs > 0 || queue.isNotEmpty) return;
    finished = true;
    scheduleEmit(force: true);
    try {
      onFinished?.call();
    } catch (_) {}
    if (!controller.isClosed) {
      unawaited(controller.close().catchError((_) {}));
    }
  }

  late final void Function() pump;

  Future<void> runOne(NovaFlixProvider provider) async {
    final token = CancelToken();
    activeTokens.add(token);
    activeProviders.add(provider);
    try {
      if (dead() || token.isCancelled) return;
      final rawResults = await provider
          .search(query, cancelToken: token)
          .timeout(
            providerTimeout,
            onTimeout: () {
              // Free the slot and stop the work, not just the wait:
              // cancelling the token hangs up the provider's HTTP,
              // cancelInit drops any JS eval still queued for it.
              if (!token.isCancelled) {
                try {
                  token.cancel('Search provider deadline exceeded');
                } catch (_) {}
              }
              try {
                provider.cancelInit();
              } catch (_) {}
              throw _ProviderDeadlineExceeded(provider.packageName);
            },
          );
      if (dead() || token.isCancelled) return;
      final bounded = boundSearchResults(
        rawResults,
        provider.packageName,
        queryParts,
      );
      if (bounded.isNotEmpty) {
        results.add(
          ProviderSearchResult(
            providerId: provider.packageName,
            providerName: provider.name,
            results: bounded,
          ),
        );
      }
    } catch (e) {
      // Isolated per provider, whatever it threw — including JS
      // engine errors. Cancellation is not a failure.
      if (dead()) return;
      if (e is DioException && e.type == DioExceptionType.cancel) return;
      failedProviderCount++;
      if (e is! _ProviderDeadlineExceeded && searchErrorLooksOffline(e)) {
        offlineFailureCount++;
      }
    } finally {
      activeJobs--;
      activeTokens.remove(token);
      activeProviders.remove(provider);
      if (!dead()) {
        completedProviderCount++;
        scheduleEmit();
        pump();
        finishIfDone();
      }
    }
  }

  pump = () {
    while (!dead() && activeJobs < slots && queue.isNotEmpty) {
      final provider = queue.removeAt(0);
      activeJobs++;
      // runOne never throws (every path is caught), but belt and
      // braces: an unawaited future erroring is exactly how a
      // search takes the whole app down.
      unawaited(runOne(provider).catchError((_) {}));
    }
  };

  controller = StreamController<SearchAggregateState>(
    onListen: () {
      scheduleEmit(force: true);
      pump();
      finishIfDone();
    },
    onCancel: cancelEverything,
  );

  if (cancelSignal != null) {
    unawaited(cancelSignal.then((_) => cancelEverything()).catchError((_) {}));
  }

  return controller.stream;
}

Stream<SearchAggregateState> searchAllProviders(
  Ref ref,
  String query,
  ExtensionManager manager, {
  required SearchFilter filter,
  required bool Function() isCancelled,
  Future<void>? cancelSignal,
}) {
  final allProviders = manager.getAllProviders();
  final preferredAudio = ref
      .read(settingsRepositoryProvider)
      .getPreferredAudioLanguage()
      .trim()
      .toLowerCase();
  final providers = allProviders.where((p) {
    final isLiveOnly =
        p.supportedTypes.isNotEmpty &&
        p.supportedTypes.every((t) => t == ProviderType.livestream);
    if (filter == SearchFilter.live ? !isLiveOnly : isLiveOnly) return false;
    if (preferredAudio == 'all' || preferredAudio.isEmpty) return true;
    // Manifests use both ISO codes (ar, ar-SA) and human names (Arabic).
    // Providers without a declaration remain searchable; their item-level
    // metadata is not reliable enough to discard a valid result.
    if (p.languages.isEmpty) return true;
    return p.languages.any((language) {
      final value = language.trim().toLowerCase();
      return value == preferredAudio ||
          value.startsWith('$preferredAudio-') ||
          value.startsWith(preferredAudio) ||
          (preferredAudio == 'ar' && value.contains('arab')) ||
          (preferredAudio == 'en' && value.contains('english')) ||
          (preferredAudio == 'hi' && value.contains('hindi'));
    });
  }).toList();
  // Language-fit ordering (3.4.5): providers advertising the preferred
  // audio language are asked first, so their rails land first. Stable
  // for equal scores; no provider is dropped by this.
  if (preferredAudio != 'all' && preferredAudio.isNotEmpty) {
    final indexed = providers.asMap().entries.toList()
      ..sort((a, b) {
        int score(NovaFlixProvider p) =>
            p.languages.any((l) => normalizeLanguageCode(l) == preferredAudio)
            ? 1
            : 0;
        final byScore = score(b.value).compareTo(score(a.value));
        return byScore != 0 ? byScore : a.key.compareTo(b.key);
      });
    providers
      ..clear()
      ..addAll([for (final e in indexed) e.value]);
  }
  debugPrint(
    '[SEARCH] query="$query", providerSources=${providers.length} '
    '(installed plugins may fan out into sub-providers)',
  );

  return runProviderSearch(
    providers: providers,
    query: query,
    isCancelled: isCancelled,
    cancelSignal: cancelSignal,
    onFinished: manager.runGC,
  );
}

@Riverpod(keepAlive: true)
class SearchQuery extends _$SearchQuery {
  @override
  String build() => '';

  void set(String query) => state = query;
}

@Riverpod(keepAlive: true)
class SearchFilterNotifier extends _$SearchFilterNotifier {
  @override
  SearchFilter build() => SearchFilter.content;

  void set(SearchFilter filter) => state = filter;
}

@Riverpod(keepAlive: true)
Stream<SearchAggregateState> searchResults(Ref ref) {
  final query = ref.watch(searchQueryProvider);
  final filter = ref.watch(searchFilterProvider);
  final manager = ref.read(extensionManagerProvider.notifier);

  debugPrint('[SEARCH DBG] searchResults PROVIDER BUILT — query="$query"');

  var cancelled = false;
  final cancelSignal = Completer<void>();
  ref.onDispose(() {
    cancelled = true;
    // Completing the signal is what actually stops the old fan-out
    // (queue dropped, HTTP tokens cancelled, queued JS evals
    // dropped) the moment the query changes or search is left —
    // a polled flag alone let hung providers keep running under
    // the next search.
    if (!cancelSignal.isCompleted) cancelSignal.complete();
  });

  return searchAllProviders(
    ref,
    query,
    manager,
    filter: filter,
    isCancelled: () => cancelled,
    cancelSignal: cancelSignal.future,
  );
}

class SearchSuggestionState {
  final List<String> suggestions;
  final bool isLoading;
  final String query;

  const SearchSuggestionState({
    this.suggestions = const [],
    this.isLoading = false,
    this.query = '',
  });

  SearchSuggestionState copyWith({
    List<String>? suggestions,
    bool? isLoading,
    String? query,
  }) {
    return SearchSuggestionState(
      suggestions: suggestions ?? this.suggestions,
      isLoading: isLoading ?? this.isLoading,
      query: query ?? this.query,
    );
  }
}

@riverpod
class SearchSuggestionController extends _$SearchSuggestionController {
  Timer? _debounce;

  @override
  SearchSuggestionState build() {
    ref.onDispose(() {
      _debounce?.cancel();
    });
    return const SearchSuggestionState();
  }

  void onQueryChanged(String query) {
    if (query == state.query) return;

    final trimmed = query.trim();
    if (trimmed.length < 2) {
      _debounce?.cancel();
      state = state.copyWith(
        query: query,
        suggestions: const [],
        isLoading: false,
      );
      return;
    }

    state = state.copyWith(query: query, isLoading: true);

    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      try {
        final tmdb = ref.read(tmdbServiceProvider);
        final suggestions = await tmdb.getSuggestions(
          query: query,
          language: 'en-US',
        );
        if (state.query == query) {
          state = state.copyWith(suggestions: suggestions, isLoading: false);
        }
      } catch (_) {
        if (state.query == query) {
          state = state.copyWith(suggestions: const [], isLoading: false);
        }
      }
    });
  }

  void clear() {
    _debounce?.cancel();
    state = const SearchSuggestionState();
  }
}
