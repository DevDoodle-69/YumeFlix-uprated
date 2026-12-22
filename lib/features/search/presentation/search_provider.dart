import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:dio/dio.dart';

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

  const SearchAggregateState({
    this.results = const [],
    this.isLoading = false,
    this.failedProviderCount = 0,
    this.offlineFailureCount = 0,
    this.totalProviderCount = 0,
  });

  bool get hasResults => results.any((r) => r.results.isNotEmpty);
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

// ---------------------------------------------------------------------------
// Background isolate helper — runs title filtering off the main thread.
// ---------------------------------------------------------------------------
class _FilterParams {
  final List<MultimediaItem> items;
  final List<String> queryParts;
  const _FilterParams(this.items, this.queryParts);
}

List<MultimediaItem> _filterItems(_FilterParams params) {
  return params.items.where((item) {
    final titleLower = item.title.toLowerCase();
    final titleParts = titleLower
        .split(' ')
        .where((s) => s.isNotEmpty)
        .toList();
    for (final qPart in params.queryParts) {
      bool foundPrefix = false;
      for (final tPart in titleParts) {
        if (tPart.startsWith(qPart)) {
          foundPrefix = true;
          break;
        }
      }
      if (!foundPrefix) return false;
    }
    return true;
  }).toList();
}

Stream<SearchAggregateState> searchAllProviders(
  Ref ref,
  String query,
  ExtensionManager manager, {
  required SearchFilter filter,
  required bool Function() isCancelled,
}) async* {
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
  debugPrint(
    '[SEARCH DBG] searchAllProviders called: query="$query", providers=${providers.length}, cancelled=${isCancelled()}',
  );

  if (query.isEmpty || providers.isEmpty) {
    // totalProviderCount stays honest: 0 here with a real query is
    // how the UI knows there was nothing to search with, as opposed
    // to providers answering with no matches.
    yield SearchAggregateState(
      results: const [],
      isLoading: false,
      totalProviderCount: query.isEmpty ? providers.length : 0,
    );
    return;
  }

  yield SearchAggregateState(
    results: const [],
    isLoading: true,
    totalProviderCount: providers.length,
  );

  final results = <ProviderSearchResult>[];
  var failedProviderCount = 0;
  var offlineFailureCount = 0;
  final queryLower = query.toLowerCase();
  final queryParts = queryLower.split(' ').where((s) => s.isNotEmpty).toList();

  final controller = StreamController<SearchAggregateState>();

  // Semaphore sizing based on hardware
  int getSemaphoreSize() {
    int maxSlots = 8;
    try {
      final cores = io.Platform.numberOfProcessors;
      if (io.Platform.isMacOS || io.Platform.isWindows || io.Platform.isLinux) {
        maxSlots = 32;
      } else {
        // Mobile: eval burst queue serializes HTTP callbacks, but CF bypass
        // WebView GPU init is still expensive — cap at 8 to avoid triggering
        // too many concurrent CF solves while the spawn semaphore queues them.
        maxSlots = (cores).clamp(4, 8);
      }
    } catch (_) {}
    return maxSlots;
  }

  final maxSlots = getSemaphoreSize();
  int activeJobs = 0;

  // Livestream-only providers (large M3U playlists) are deprioritized to the
  // back of the queue. They still run and IPTV channel searches work; we just
  // let movie/series providers finish their burst first to reduce peak jank.
  final sortedProviders = List<NovaFlixProvider>.from(providers)
    ..sort((a, b) {
      final aLiveOnly =
          a.supportedTypes.isNotEmpty &&
          a.supportedTypes.every((t) => t == ProviderType.livestream);
      final bLiveOnly =
          b.supportedTypes.isNotEmpty &&
          b.supportedTypes.every((t) => t == ProviderType.livestream);
      if (aLiveOnly == bLiveOnly) return 0;
      return aLiveOnly ? 1 : -1;
    });
  final queue = List<NovaFlixProvider>.from(sortedProviders);
  final List<CancelToken> activeTokens = [];
  final List<NovaFlixProvider> activeProviders = [];
  bool isCompleted = false;

  Timer? throttleTimer;
  bool pendingEmit = false;
  // Track what was last emitted so we skip rebuilds when nothing new arrived.
  int lastEmittedResultCount = 0;

  void doEmit({bool force = false}) {
    if (controller.isClosed || isCancelled()) {
      return;
    }
    final stillLoading = queue.isNotEmpty || activeJobs > 0;
    // Skip the rebuild if no new results have arrived since the last emit
    // (e.g. a batch of providers all returned empty). Always emit on the
    // final event so isLoading flips to false.
    if (!force && stillLoading && results.length == lastEmittedResultCount) {
      pendingEmit = false;
      return;
    }
    lastEmittedResultCount = results.length;
    final totalItems = results.fold<int>(0, (sum, r) => sum + r.results.length);
    debugPrint(
      '[SEARCH DBG] doEmit — ${results.length} providers, $totalItems items, loading=$stillLoading',
    );
    controller.add(
      SearchAggregateState(
        results: List.from(results),
        isLoading: stillLoading,
        failedProviderCount: failedProviderCount,
        offlineFailureCount: offlineFailureCount,
        totalProviderCount: providers.length,
      ),
    );
    pendingEmit = false;
  }

  void scheduleEmit({bool force = false}) {
    if (isCancelled() || controller.isClosed) return;

    if (force) {
      throttleTimer?.cancel();
      throttleTimer = null;
      doEmit(force: true);
      return;
    }

    pendingEmit = true;
    // Mobile gets a wider throttle window to reduce rebuild frequency
    // during high-concurrency search phases (70 providers).
    final throttleDuration = (io.Platform.isAndroid || io.Platform.isIOS)
        ? const Duration(milliseconds: 500)
        : const Duration(milliseconds: 150);
    throttleTimer ??= Timer(throttleDuration, () {
      throttleTimer = null;
      if (pendingEmit) doEmit();
    });
  }

  void processNext() {
    if (isCancelled()) {
      for (final t in activeTokens) {
        if (!t.isCancelled) t.cancel('Search cancelled');
      }
      activeTokens.clear();
      // Drop any IIFE evals still waiting in the JS queue for active providers.
      for (final p in activeProviders) {
        p.cancelInit();
      }
      activeProviders.clear();
      return;
    }

    // Fill up to max slots
    while (activeJobs < maxSlots && queue.isNotEmpty) {
      final provider = queue.removeAt(0);
      activeJobs++;
      final token = CancelToken();
      activeTokens.add(token);
      activeProviders.add(provider);

      Future(() async {
        if (isCancelled() || token.isCancelled) {
          debugPrint(
            '[SEARCH DBG] SKIP ${provider.packageName} — cancelled before start',
          );
          return;
        }

        try {
          debugPrint('[SEARCH DBG] START ${provider.packageName}');
          final rawResults = await provider.search(query, cancelToken: token);
          debugPrint(
            '[SEARCH DBG] DONE ${provider.packageName} — rawResults=${rawResults.length}',
          );
          if (isCancelled() || token.isCancelled) {
            debugPrint(
              '[SEARCH DBG] CANCELLED after search ${provider.packageName}',
            );
            return;
          }

          final providerItems = rawResults
              .map(
                (item) => MultimediaItem(
                  title: item.title,
                  url: item.url,
                  posterUrl: item.posterUrl,
                  bannerUrl: item.bannerUrl,
                  description: item.description,
                  contentType: item.contentType,
                  episodes: item.episodes,
                  provider: provider.packageName,
                ),
              )
              .toList();

          // For small result sets, skip the compute() isolate overhead
          // (spawn + serialize + deserialize costs more than the filter work).
          final filtered = providerItems.length < 30
              ? _filterItems(_FilterParams(providerItems, queryParts))
              : await compute(
                  _filterItems,
                  _FilterParams(providerItems, queryParts),
                );
          debugPrint(
            '[SEARCH DBG] FILTERED ${provider.packageName} — ${filtered.length}/${providerItems.length} items',
          );

          if (isCancelled() || token.isCancelled) {
            debugPrint(
              '[SEARCH DBG] CANCELLED after filter ${provider.packageName}',
            );
            return;
          }

          // Only add to state when there are actual results — empty entries
          // grow the list, force larger List.from() copies in doEmit, and
          // cause needless ListView rebuilds for no visual change.
          if (filtered.isNotEmpty) {
            results.add(
              ProviderSearchResult(
                providerId: provider.packageName,
                providerName: provider.name,
                results: filtered,
              ),
            );
            debugPrint(
              '[SEARCH DBG] ADDED ${provider.packageName} — total results sets=${results.length}',
            );
          }
        } catch (e) {
          debugPrint('[SEARCH DBG] ERROR ${provider.packageName}: $e');
          if (isCancelled() || token.isCancelled) {
            debugPrint(
              '[SEARCH DBG] CANCELLED during error ${provider.packageName}',
            );
            return;
          }
          if (e is DioException && e.type == DioExceptionType.cancel) return;
          // No error *entries* in the results list (they would grow
          // state for no visual benefit), but the failure itself is
          // counted: without this, a dead network finished as an
          // empty result set and the UI called it "No results
          // found". The final forced emit carries the counts.
          failedProviderCount++;
          if (searchErrorLooksOffline(e)) offlineFailureCount++;
        } finally {
          activeJobs--;
          activeTokens.remove(token);
          activeProviders.remove(provider);

          final isLast = activeJobs == 0 && queue.isEmpty;
          debugPrint(
            '[SEARCH DBG] FINALLY ${provider.packageName} — activeJobs=$activeJobs, queueLeft=${queue.length}, isLast=$isLast, cancelled=${isCancelled()}, controllerClosed=${controller.isClosed}',
          );
          scheduleEmit(force: isLast);

          if (isLast && !isCompleted) {
            isCompleted = true;
            debugPrint(
              '[SEARCH DBG] ALL DONE — total result sets=${results.length}',
            );
            manager.runGC();
            if (!controller.isClosed) {
              unawaited(
                Future.microtask(() {
                  if (!controller.isClosed) controller.close();
                }),
              );
            }
          } else if (!isCancelled()) {
            processNext();
          }
        }
      });
    }
  }

  processNext();

  yield* controller.stream;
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
  ref.onDispose(() {
    debugPrint('[SEARCH DBG] searchResults DISPOSED — query="$query"');
    cancelled = true;
  });

  return searchAllProviders(
    ref,
    query,
    manager,
    filter: filter,
    isCancelled: () => cancelled,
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
