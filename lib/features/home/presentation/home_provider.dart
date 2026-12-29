import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../../core/config/app_flavor.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/extensions/default_extension_selector.dart';
import '../../../../core/extensions/extension_manager.dart';
import '../../../../core/storage/storage_service.dart';
import '../../../../core/extensions/base_provider.dart';

import './home_state.dart';

part 'home_provider.g.dart';

@riverpod
class HomeData extends _$HomeData {
  /// Retires superseded fetches. The notifier instance outlives a rebuild, so
  /// bumping this in [build] also cancels a fetch that is still in flight for
  /// the provider the user just switched away from — otherwise its late result
  /// lands on top of the grid the user is already looking at.
  int _fetchToken = 0;

  /// Home rows already fetched while probing fallback candidates,
  /// keyed by provider package. Switching the active provider to the
  /// working candidate rebuilds this notifier; without this the new
  /// provider's home would be fetched a second time (and could even
  /// answer empty on the retry, re-entering the fallback). Consumed
  /// by the first fetch for that provider.
  String? _prefetchedProviderId;
  Map<String, List<MultimediaItem>>? _prefetchedItems;

  /// Last successful rows for the active provider, kept across
  /// rebuilds (stale-while-revalidate): a returning user — or any
  /// rebuild that is not a provider switch — sees the previous
  /// content instantly while a refresh runs behind it, instead of
  /// the skeleton tearing the home down on every open. Only a cold
  /// start with nothing cached shows the startup skeleton.
  String? _cachedProviderId;
  Map<String, List<MultimediaItem>>? _cachedItems;

  /// Skeleton ceiling: a provider that has not answered by then is
  /// treated as failed, so the honest error/offline state with
  /// Retry replaces the shimmer instead of shimmering forever.
  static const Duration loadTimeout = Duration(seconds: kTvOnly ? 15 : 25);

  @override
  HomeState build() {
    _fetchToken++;
    final activeProvider = ref.watch(activeProviderProvider);
    if (activeProvider == null) {
      return const HomeNoProvider();
    }

    // Start initial fetch
    Future.microtask(() => fetch());
    final prefetched = _prefetchedItems;
    if (prefetched != null &&
        _prefetchedProviderId == activeProvider.packageName) {
      return HomeSuccess(prefetched);
    }
    final cached = _cachedItems;
    if (cached != null && _cachedProviderId == activeProvider.packageName) {
      return HomeSuccess(cached);
    }
    // Cache-first cold start (3.3.1): persisted rows paint instantly;
    // fetch() above refreshes behind them. Skeleton only when there
    // has never been a successful home for this provider.
    final persisted = _readPersistedRows(activeProvider.packageName);
    if (persisted != null) {
      _cachedProviderId = activeProvider.packageName;
      _cachedItems = persisted;
      return HomeSuccess(persisted);
    }
    return const HomeLoading();
  }

  Future<void> fetch() async {
    final token = ++_fetchToken;
    // Refresh behind existing content; only a cold load (nothing
    // cached for this provider) enters the skeleton state.
    final activeId = ref.read(activeProviderProvider)?.packageName;
    final hasCached = _cachedItems != null && _cachedProviderId == activeId;
    if (!hasCached && state is! HomeSuccess) {
      state = const HomeLoading();
    }

    final activeProvider = ref.read(activeProviderProvider);
    if (activeProvider == null) {
      state = const HomeNoProvider();
      return;
    }

    // Rows probed during a fallback switch are used as-is, once.
    final prefetched = _prefetchedItems;
    if (prefetched != null &&
        _prefetchedProviderId == activeProvider.packageName) {
      _prefetchedItems = null;
      _prefetchedProviderId = null;
      _cachedProviderId = activeProvider.packageName;
      _cachedItems = prefetched;
      state = HomeSuccess(prefetched);
      return;
    }

    // No reachability probe runs ahead of this: the request is the only honest
    // signal, it reports its own failure a moment later, and a hardcoded public
    // resolver is simply unreachable on networks that block one.
    try {
      final items = await activeProvider.getHome().timeout(loadTimeout);
      if (!_isCurrent(token)) return;
      if (shouldAutoFallbackHome(
        // TV: a picked provider answering empty must not leave a
        // blank home — fall back to a working provider.
        selectionIsAutomatic:
            kTvOnly ||
            ref.read(activeProviderProvider.notifier).selectionIsAutomatic,
        contentIsEmpty: homeContentIsEmpty(items),
      )) {
        final switched = await _tryFallbackProviders(
          token,
          from: activeProvider,
        );
        // A switch rebuilds this notifier (new active provider), which
        // retires this fetch and loads the prefetched rows; only an
        // exhausted fallback falls through to the honest empty state.
        if (switched || !_isCurrent(token)) return;
      }
      _cachedProviderId = activeProvider.packageName;
      _cachedItems = items;
      _persistRows(activeProvider.packageName, items);
      state = HomeSuccess(items);
    } catch (e) {
      if (!_isCurrent(token)) return;
      // An automatically chosen provider that errors (site blocked,
      // TMDB unreachable) gets the same bounded fallback probe as an
      // empty one, so first-run home recovers onto a working
      // provider instead of sticking on an error. Manual picks keep
      // their honest error + Retry (Retry re-runs this fetch).
      if (kTvOnly ||
          ref.read(activeProviderProvider.notifier).selectionIsAutomatic) {
        final switched = await _tryFallbackProviders(
          token,
          from: activeProvider,
        );
        if (switched || !_isCurrent(token)) return;
      }
      // A dead network must still reach the localized offline page rather than
      // a raw exception string, which is all the probe used to buy us.
      // A failed background refresh never tears down content the
      // user is already looking at; the error states are only for
      // a cold load with nothing to show.
      if (hasCached) return;
      state = _looksOffline(e)
          ? const HomeOffline()
          : HomeError(_friendlyMessage(e));
    }
  }

  Map<String, List<MultimediaItem>>? _readPersistedRows(String providerId) {
    try {
      final raw = ref.read(storageServiceProvider).getHomeRowsCache(providerId);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final out = <String, List<MultimediaItem>>{};
      decoded.forEach((key, value) {
        if (value is List) {
          out['$key'] = value
              .whereType<Map>()
              .map(
                (e) => MultimediaItem.fromJson(
                  Map<String, dynamic>.from(e),
                ),
              )
              .toList();
        }
      });
      return homeContentIsEmpty(out) ? null : out;
    } on Object {
      return null;
    }
  }

  void _persistRows(
    String providerId,
    Map<String, List<MultimediaItem>> items,
  ) {
    try {
      // Cap: first 8 rows x 20 items is hero+rails; more only bloats
      // the settings box and slows the cold read it exists to speed up.
      final capped = <String, Object?>{
        for (final e in items.entries.take(8))
          e.key: e.value.take(20).map((i) => i.toJson()).toList(),
      };
      unawaited(
        ref
            .read(storageServiceProvider)
            .setHomeRowsCache(providerId, jsonEncode(capped))
            .catchError((Object _) {}),
      );
    } on Object {
      // Cache is an optimisation; never let it break home.
    }
  }

  /// The automatically chosen provider answered with no home rows:
  /// probe up to three other installed providers (All-in-one first)
  /// and switch to — and remember — the first that returns content.
  /// Bounded and one-shot per fetch: candidates are tried once each,
  /// a switch only happens to a provider already proven non-empty
  /// (its rows are prefetched, so the rebuild cannot re-enter this),
  /// and when every candidate is empty or failing nothing changes —
  /// the caller shows the original provider's empty state. A manual
  /// selection never reaches here (see [shouldAutoFallbackHome]).
  /// Returns true when a switch was made.
  Future<bool> _tryFallbackProviders(
    int token, {
    required NovaFlixProvider from,
  }) async {
    final manager = ref.read(extensionManagerProvider.notifier);
    final candidateIds = homeFallbackProviderIds(
      ref
          .read(extensionManagerProvider)
          .map(
            (provider) => (
              packageName: provider.packageName,
              name: provider.name,
              isDebug: provider.isDebug,
            ),
          ),
      currentProviderId: from.packageName,
    );
    for (final candidateId in candidateIds) {
      final candidate = manager.getProvider(candidateId);
      if (candidate == null) continue;
      final Map<String, List<MultimediaItem>> items;
      try {
        items = await candidate.getHome();
      } catch (_) {
        continue; // A failing candidate is just another empty answer.
      }
      if (!_isCurrent(token)) return false;
      // The user switched providers while we probed: their pick wins.
      if (ref.read(activeProviderProvider)?.packageName != from.packageName) {
        return false;
      }
      if (homeContentIsEmpty(items)) continue;
      _prefetchedProviderId = candidate.packageName;
      _prefetchedItems = items;
      await ref
          .read(activeProviderProvider.notifier)
          .set(candidate, automatic: true);
      return true;
    }
    return false;
  }

  /// False once this fetch has been superseded, or once the provider has been
  /// disposed — a post-dispose `state =` throws `UnmountedRefException` on
  /// Riverpod 3.
  bool _isCurrent(int token) => token == _fetchToken && ref.mounted;

  /// The scraper wraps its failures in a plain `Exception`, so the type is
  /// often gone by the time it reaches here; match on the text too.
  static bool _looksOffline(Object error) {
    if (error is SocketException ||
        error is HandshakeException ||
        error is TimeoutException) {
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
        text.contains('connectionError') ||
        // Plugin network layer reports blocked/unreachable hosts this
        // way (e.g. api.tmdb.org on a filtered network).
        text.contains('SITE_BLOCKED') ||
        text.contains('Site Not Reachable');
  }

  /// User-facing error copy: never a raw exception string.
  static String _friendlyMessage(Object error) {
    final text = error.toString();
    if (text.contains('TimeoutException') || text.contains('timed out')) {
      return 'The provider took too long to answer. Try again.';
    }
    if (text.contains('403') || text.contains('401')) {
      return 'The provider refused the request. Try again, or '
          'choose a different extension.';
    }
    return 'The provider could not load home content. Try again, '
        'or choose a different extension.';
  }
}

@riverpod
class HomeFilter extends _$HomeFilter {
  @override
  ProviderType? build() {
    final storage = ref.read(storageServiceProvider);
    final saved = storage.getHomeCategory();
    if (saved != null) {
      try {
        return ProviderType.values.firstWhere((e) => e.name == saved);
      } catch (_) {}
    }
    return null;
  }

  Future<void> setFilter(ProviderType? type) async {
    state = type;
    final storage = ref.read(storageServiceProvider);
    await storage.setHomeCategory(type?.name);
  }
}
