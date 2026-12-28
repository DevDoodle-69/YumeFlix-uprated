import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/core/extensions/base_provider.dart';
import 'package:yumeflix/core/extensions/extension_manager.dart';
import 'package:yumeflix/features/player/domain/provider_health.dart';
import 'package:yumeflix/features/player/domain/stream_resolver.dart';
import 'package:yumeflix/features/settings/presentation/player_settings_provider.dart';
import 'package:yumeflix/features/player/domain/source_aggregation.dart';
import 'package:yumeflix/features/player/presentation/player_platform_service.dart';
import 'package:yumeflix/features/player/presentation/vlc/player_startup_view.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';

MultimediaItem item(String title, {int? year, List<Episode>? episodes}) =>
    MultimediaItem(
      title: title,
      url: 'u-$title',
      posterUrl: '',
      year: year,
      episodes: episodes,
    );

class FakeProvider extends NovaFlixProvider {
  FakeProvider(
    this.name,
    this.results, {
    this.streams = const [],
    this.loadError,
    this.loadGate,
  });
  @override
  final String name;
  final List<MultimediaItem> results;
  final List<StreamResult> streams;
  final Object? loadError;

  /// When set, loadStreams waits for it — a slow provider / a resolve
  /// still in "Getting links" when Back is pressed.
  final Completer<void>? loadGate;
  String? lastQuery;
  var loadCalls = 0;
  @override
  String get packageName => 'pkg.$name';
  @override
  String get mainUrl => '';
  @override
  String get version => '1';
  @override
  List<String> get languages => const ['en'];
  @override
  Set<ProviderType> get supportedTypes => {ProviderType.movie};
  @override
  Future<List<MultimediaItem>> search(String q, {cancelToken}) async {
    lastQuery = q;
    return results;
  }

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => {};
  @override
  Future<MultimediaItem> getDetails(String url) async => results.first;
  @override
  Future<List<StreamResult>> loadStreams(String url) async {
    loadCalls++;
    if (loadGate != null) await loadGate!.future;
    if (loadError != null) throw loadError!;
    return streams;
  }
}

class _FakeManager extends ExtensionManager {
  _FakeManager(this.providers);
  final List<NovaFlixProvider> providers;
  @override
  List<NovaFlixProvider> build() => providers;
  @override
  List<NovaFlixProvider> getAllProviders() => providers;
}

class _FakeActive extends ActiveProvider {
  _FakeActive(this.active);
  final NovaFlixProvider? active;
  @override
  NovaFlixProvider? build() => active;
}

class _FakeSettings extends PlayerSettingsNotifier {
  @override
  FutureOr<PlayerSettings> build() => const PlayerSettings();
}

/// A ProviderReader over a container whose only providers are fakes:
/// the resolver's common path, exercised for every provider type
/// without plugins, Hive, or the network (probeCandidates: 1 skips the
/// health-probe race).
ProviderReader readerFor(
  List<NovaFlixProvider> providers, {
  NovaFlixProvider? active,
}) {
  final container = ProviderContainer(
    overrides: [
      extensionManagerProvider.overrideWith(() => _FakeManager(providers)),
      activeProviderProvider.overrideWith(() => _FakeActive(active)),
      playerSettingsProvider.overrideWith(() => _FakeSettings()),
    ],
  );
  addTearDown(container.dispose);
  return <T>(provider) => container.read(provider);
}

FakeProvider fallbackProvider() => FakeProvider(
  'FallbackFlix',
  [
    item(
      'Your Name',
      year: 2016,
      episodes: [Episode(name: 'm', url: 'tok')],
    ),
  ],
  streams: const [
    StreamResult(
      url: 'https://cdn.example/your-name/index.m3u8',
      source: 'HLS 1080p',
    ),
  ],
);

MultimediaItem titled(String provider) => MultimediaItem(
  title: 'Your Name Hindi/English/Japanese Multi Audio BluRay',
  url: 'title-url',
  posterUrl: '',
  year: 2016,
  provider: provider,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    sharedAggregateCache.clear();
    sharedProviderHealth.clear();
  });

  group('core title matching (AnimeDubHindi reproduction)', () {
    test('decorated release title cores to the plain title', () {
      expect(
        coreTitle('Your Name Hindi/English/Japanese Multi Audio BluRay'),
        'your name',
      );
      expect(
        isSameTitle(
          item(
            'Your Name Hindi/English/Japanese Multi Audio BluRay',
            year: 2016,
          ),
          item('Your Name', year: 2016),
        ),
        isTrue,
      );
    });

    test('core matching stays exact: sequels and remakes do not match', () {
      expect(
        isSameTitle(item('Dune Hindi Dubbed'), item('Dune Part Two')),
        isFalse,
      );
      expect(
        isSameTitle(item('Dune Hindi', year: 2021), item('Dune', year: 1984)),
        isFalse,
      );
    });
  });

  group('provider health demotion', () {
    test('empty/failure demote, success restores, order is healthy-first', () {
      final health = ProviderHealthRegistry();
      health.recordEmpty('pkg.dead');
      health.recordFailure('pkg.dead');
      health.recordEmpty('pkg.slow');
      expect(health.isDemoted('pkg.dead'), isTrue);
      expect(health.order(['pkg.dead', 'pkg.good', 'pkg.slow'], (p) => p), [
        'pkg.good',
        'pkg.slow',
        'pkg.dead',
      ]);
      health.recordSuccess('pkg.dead');
      expect(health.isDemoted('pkg.dead'), isFalse);
      expect(health.order(['pkg.dead', 'pkg.good', 'pkg.slow'], (p) => p), [
        'pkg.dead',
        'pkg.good',
        'pkg.slow',
      ]);
    });

    test('demotion is forgiven after its TTL', () {
      final health = ProviderHealthRegistry(ttl: const Duration(minutes: 30));
      final then = DateTime(2026, 1, 1);
      health.recordEmpty('pkg.dead', now: then);
      expect(
        health.isDemoted(
          'pkg.dead',
          now: then.add(const Duration(minutes: 31)),
        ),
        isFalse,
      );
    });
  });

  group('aggregate auto-fallback', () {
    test('decorated title finds streams on another provider', () async {
      final other = FakeProvider(
        'CineJoy',
        [
          item(
            'Your Name',
            year: 2016,
            episodes: [Episode(name: 'm', url: 'tok')],
          ),
        ],
        streams: const [StreamResult(url: 'https://a/1.m3u8', source: 'Rock')],
      );
      final extra = await aggregateSources(
        providers: [other],
        item: item(
          'Your Name Hindi/English/Japanese Multi Audio BluRay',
          year: 2016,
        ),
      );
      expect(extra, hasLength(1));
      expect(extra.single.providerName, 'CineJoy');
      // Searched by core title, not the decorated release name.
      expect(other.lastQuery, 'your name');
    });

    test(
      'matched-but-empty provider is demoted; empty is not cached',
      () async {
        final empty = FakeProvider('EmptyDub', [
          item(
            'Your Name',
            year: 2016,
            episodes: [Episode(name: 'm', url: 't')],
          ),
        ]);
        final title = item('Your Name Hindi Dubbed', year: 2016);
        expect(
          await aggregateSources(providers: [empty], item: title),
          isEmpty,
        );
        expect(sharedProviderHealth.isDemoted('pkg.EmptyDub'), isTrue);
        // Not cached: a second ask reaches the provider again instead of
        // re-reading a ten-minute-old empty verdict.
        empty.lastQuery = null;
        await aggregateSources(providers: [empty], item: title);
        expect(empty.lastQuery, isNotNull);
      },
    );
  });

  group('orientation restore once', () {
    testWidgets('delivered restore is final, force does not re-issue', (
      tester,
    ) async {
      final requests = <List<DeviceOrientation>>[];
      final service = PlayerPlatformService(
        targetPlatform: () => TargetPlatform.android,
        setPreferredOrientations: (o) async => requests.add(List.of(o)),
      );
      service.applyLandscapeOrientation();
      await tester.pump();
      await tester.pump();
      // Back, then dispose: exactly one portrait request total.
      service.restoreOrientation(PlayerFormFactor.phone);
      await tester.pump();
      await tester.pump();
      service.restoreOrientation(PlayerFormFactor.phone, force: true);
      service.restoreOrientation(PlayerFormFactor.phone, force: true);
      await tester.pump();
      await tester.pump();
      expect(requests, const [
        [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight],
        [DeviceOrientation.portraitUp],
      ]);
      // And landscape can never be re-pinned after the restore.
      service.applyLandscapeOrientation(force: true);
      await tester.pump();
      expect(requests, hasLength(2));
    });
  });

  group('error screen actions', () {
    testWidgets('Retry + Pick Another Provider with no sources at all', (
      tester,
    ) async {
      var switched = 0;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: PlayerStartupView(
            title: 'Your Name',
            status: 'AnimeDubHindi returned no streams for this title.',
            failed: true,
            onPick: (_) {},
            onBack: () {},
            onRetry: () {},
            onSwitchSource: () => switched++,
            switchSourceLabel: 'Pick Another Provider',
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Pick Another Provider'), findsOneWidget);
      await tester.tap(find.text('Pick Another Provider'));
      expect(switched, 1);
    });
  });

  group('resolvePlayback common path (every provider type)', () {
    test('empty plugin primary auto-falls back + demotes', () async {
      final primary = FakeProvider('EmptyDub', const []);
      final resolved = await resolvePlayback(
        read: readerFor([primary, fallbackProvider()], active: primary),
        item: titled('EmptyDub'),
        videoUrl: 'token',
        probeCandidates: 1,
      );
      expect(resolved.selected.url, contains('.m3u8'));
      expect(sharedProviderHealth.isDemoted('pkg.EmptyDub'), isTrue);
    });

    test('throwing plugin primary (NO_STREAMS) auto-falls back', () async {
      final primary = FakeProvider(
        'ThrowDub',
        const [],
        loadError: Exception('NO_STREAMS'),
      );
      final resolved = await resolvePlayback(
        read: readerFor([primary, fallbackProvider()], active: primary),
        item: titled('ThrowDub'),
        videoUrl: 'token',
        probeCandidates: 1,
      );
      expect(resolved.selected.url, contains('.m3u8'));
      expect(sharedProviderHealth.isDemoted('pkg.ThrowDub'), isTrue);
    });

    test('slow primary does not hold playback hostage', () async {
      final gate = Completer<void>();
      final primary = FakeProvider('SlowDub', const [], loadGate: gate);
      final resolved = await resolvePlayback(
        read: readerFor([primary, fallbackProvider()], active: primary),
        item: titled('SlowDub'),
        videoUrl: 'token',
        probeCandidates: 1,
      ).timeout(const Duration(seconds: 10));
      expect(resolved.selected.url, contains('.m3u8'));
      gate.complete();
    });

    test(
      'all providers empty: clear named error, provider identity kept',
      () async {
        final primary = FakeProvider('EmptyDub', const []);
        await expectLater(
          resolvePlayback(
            read: readerFor([primary], active: primary),
            item: titled('EmptyDub'),
            videoUrl: 'token',
            probeCandidates: 1,
          ),
          throwsA(
            isA<StreamResolutionException>()
                .having(
                  (e) => e.failure,
                  'failure',
                  StreamResolutionFailure.noStreams,
                )
                .having(
                  (e) => e.providerPackage,
                  'providerPackage',
                  'pkg.EmptyDub',
                ),
          ),
        );
      },
    );

    test(
      'back during Getting links cancels: no candidates, no error state',
      () async {
        final gate = Completer<void>();
        final primary = FakeProvider('SlowDub', const [], loadGate: gate);
        var leaving = false;
        var candidatesSeen = 0;
        final future = resolvePlayback(
          read: readerFor([primary], active: primary),
          item: titled('SlowDub'),
          videoUrl: 'token',
          probeCandidates: 1,
          // The screen's isCancelled: disposed || leaving || stale
          // generation. Back flips this and bumps the generation.
          isCancelled: () => leaving,
          onCandidates: (_) => candidatesSeen++,
        );
        // Back pressed while links are still being fetched.
        leaving = true;
        gate.complete();
        await expectLater(
          future,
          throwsA(
            isA<StreamResolutionException>().having(
              (e) => e.failure,
              'failure',
              StreamResolutionFailure.cancelled,
            ),
          ),
        );
        expect(candidatesSeen, 0);
      },
    );

    test('direct file + torrent: switch forces provider search', () async {
      for (final (provider, url) in [
        ('Local', '/storage/movie.mkv'),
        ('Torrent', 'magnet:?xt=urn:btih:abc'),
      ]) {
        sharedAggregateCache.clear();
        final direct = await resolvePlayback(
          read: readerFor([fallbackProvider()]),
          item: titled(provider),
          videoUrl: url,
          probeCandidates: 1,
        );
        expect(direct.selected.url, url);
        // Pick Another Provider must not hand the same link back.
        final switched = await resolvePlayback(
          read: readerFor([fallbackProvider()]),
          item: titled(provider),
          videoUrl: url,
          probeCandidates: 1,
          forceProviderSearch: true,
        );
        expect(switched.selected.url, contains('.m3u8'));
      }
    });

    test('excluded provider is never re-asked on switch', () async {
      final primary = FakeProvider('EmptyDub', const []);
      final resolved = await resolvePlayback(
        read: readerFor([primary, fallbackProvider()], active: primary),
        item: titled('EmptyDub'),
        videoUrl: 'token',
        probeCandidates: 1,
        excludedProviders: {'pkg.EmptyDub'},
        forceProviderSearch: true,
      );
      expect(resolved.selected.url, contains('.m3u8'));
      expect(primary.loadCalls, 0);
    });

    test('addon/preloaded empty list falls through to providers', () async {
      final primary = FakeProvider('EmptyDub', const []);
      final resolved = await resolvePlayback(
        read: readerFor([primary, fallbackProvider()], active: primary),
        item: titled('EmptyDub'),
        videoUrl: 'token',
        probeCandidates: 1,
        preloadedStreams: const [],
      );
      expect(resolved.selected.url, contains('.m3u8'));
    });
  });
}
