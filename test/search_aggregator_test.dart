import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/core/extensions/base_provider.dart';
import 'package:yumeflix/features/search/presentation/search_provider.dart';
import 'package:yumeflix/features/search/presentation/widgets/search_failure_state.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';

MultimediaItem _item(String title, String url) =>
    MultimediaItem(title: title, url: url, posterUrl: '');

class _FakeProvider extends NovaFlixProvider {
  _FakeProvider(this._id, {required this.behaviour, this.onStart, this.onEnd});

  final String _id;
  final Future<List<MultimediaItem>> Function(CancelToken? token) behaviour;
  final void Function()? onStart;
  final void Function()? onEnd;

  int searchCalls = 0;
  int cancelInitCalls = 0;
  CancelToken? lastToken;

  @override
  String get packageName => _id;
  @override
  String get name => _id;
  @override
  String get mainUrl => '';
  @override
  String get version => '1';
  @override
  List<String> get languages => const ['en'];
  @override
  Set<ProviderType> get supportedTypes => {ProviderType.movie};

  @override
  void cancelInit() => cancelInitCalls++;

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async {
    searchCalls++;
    lastToken = cancelToken;
    onStart?.call();
    try {
      return await behaviour(cancelToken);
    } finally {
      onEnd?.call();
    }
  }

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => {};
  @override
  Future<MultimediaItem> getDetails(String url) async => _item('x', url);
  @override
  Future<List<StreamResult>> loadStreams(String url) async => [];
}

_FakeProvider _answers(
  String id, {
  Duration delay = Duration.zero,
  List<MultimediaItem>? items,
}) => _FakeProvider(
  id,
  behaviour: (_) async {
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    return items ?? [_item('Avengers Endgame', 'https://x/$id')];
  },
);

void main() {
  group('runProviderSearch', () {
    test('concurrency is bounded no matter how many providers', () async {
      var active = 0;
      var maxActive = 0;
      final providers = [
        for (var i = 0; i < 24; i++)
          _FakeProvider(
            'p$i',
            onStart: () {
              active++;
              if (active > maxActive) maxActive = active;
            },
            onEnd: () => active--,
            behaviour: (_) async {
              await Future<void>.delayed(const Duration(milliseconds: 20));
              return [_item('Avengers', 'https://x/$i')];
            },
          ),
      ];

      final states = await runProviderSearch(
        providers: providers,
        query: 'avengers',
        isCancelled: () => false,
        maxConcurrent: 4,
      ).toList();

      expect(maxActive, lessThanOrEqualTo(4));
      final last = states.last;
      expect(last.isLoading, isFalse);
      expect(last.completedProviderCount, 24);
      expect(last.totalProviderCount, 24);
      expect(last.results, hasLength(24));
      expect(last.failedProviderCount, 0);
    });

    test('default bound is small (mobile 4 / desktop 6)', () {
      expect(kSearchMaxConcurrentProvidersMobile, 4);
      expect(kSearchMaxConcurrentProvidersDesktop, 6);
      expect(kSearchProviderTimeout, const Duration(seconds: 30));
    });

    test('a hung provider times out, is counted failed, and results from '
        'the rest still arrive', () async {
      final hung = _FakeProvider(
        'hung',
        behaviour: (_) => Completer<List<MultimediaItem>>().future,
      );
      final states = await runProviderSearch(
        providers: [hung, _answers('good1'), _answers('good2')],
        query: 'avengers',
        isCancelled: () => false,
        maxConcurrent: 3,
        providerTimeout: const Duration(milliseconds: 80),
      ).toList();

      final last = states.last;
      expect(last.isLoading, isFalse);
      expect(last.hasResults, isTrue);
      expect(last.results.map((r) => r.providerId), ['good1', 'good2']);
      expect(last.failedProviderCount, 1);
      // One slow provider is not a dead network.
      expect(last.offlineFailureCount, 0);
      expect(last.answeredProviderCount, 2);
      expect(last.hasPartialFailure, isTrue);
      // The deadline stops the work, not just the wait.
      expect(hung.lastToken!.isCancelled, isTrue);
      expect(hung.cancelInitCalls, greaterThan(0));
      // Partial failure with results is never a failure state.
      expect(searchFailureKindFor(last), isNull);
    });

    test('sync throws and async errors are isolated per provider', () async {
      final syncThrow = _FakeProvider(
        'sync',
        behaviour: (_) => throw StateError('js engine exploded'),
      );
      final asyncThrow = _FakeProvider(
        'async',
        behaviour: (_) async => throw Exception('HTTP 503'),
      );
      final states = await runProviderSearch(
        providers: [syncThrow, asyncThrow, _answers('good')],
        query: 'avengers',
        isCancelled: () => false,
        maxConcurrent: 3,
      ).toList();

      final last = states.last;
      expect(last.hasResults, isTrue);
      expect(last.failedProviderCount, 2);
      expect(last.completedProviderCount, 3);
    });

    test('partial results emit while slow providers still run', () async {
      final slow = _answers('slow', delay: const Duration(milliseconds: 300));
      final stream = runProviderSearch(
        providers: [_answers('fast'), slow],
        query: 'avengers',
        isCancelled: () => false,
        maxConcurrent: 2,
      );
      final firstWithResults = await stream.firstWhere((s) => s.hasResults);
      expect(firstWithResults.isLoading, isTrue);
      expect(
        firstWithResults.results.map((r) => r.providerId),
        contains('fast'),
      );
    });

    test(
      'cancellation stops the queue and cancels in-flight providers',
      () async {
        final cancel = Completer<void>();
        final started = <String>[];
        _FakeProvider hanging(String id) => _FakeProvider(
          id,
          behaviour: (_) {
            started.add(id);
            return Completer<List<MultimediaItem>>().future;
          },
        );
        final providers = [for (var i = 0; i < 10; i++) hanging('p$i')];

        final done = runProviderSearch(
          providers: providers,
          query: 'avengers',
          isCancelled: () => cancel.isCompleted,
          cancelSignal: cancel.future,
          maxConcurrent: 3,
        ).toList();

        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(started, hasLength(3));
        cancel.complete();
        // Stream closes promptly even though providers never answer.
        await done.timeout(const Duration(seconds: 2));
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(started, hasLength(3), reason: 'queued providers never start');
        for (final p in providers.take(3)) {
          expect(p.lastToken!.isCancelled, isTrue);
          expect(p.cancelInitCalls, greaterThan(0));
        }
      },
    );

    test('duplicate provider shells are searched once', () async {
      final a = _answers('dup');
      final b = _answers('dup');
      final states = await runProviderSearch(
        providers: [a, b, _answers('other')],
        query: 'avengers',
        isCancelled: () => false,
      ).toList();
      expect(states.last.totalProviderCount, 2);
      expect(a.searchCalls + b.searchCalls, 1);
    });

    test('results are capped, deduped, and punctuation-tolerant', () async {
      final many = <MultimediaItem>[
        _item('[Avengers] Endgame', 'https://x/1'),
        _item('Avengers: Endgame', 'https://x/1'), // dup url
        _item('Totally Unrelated', 'https://x/2'),
        for (var i = 0; i < 300; i++)
          _item('Avengers Movie $i', 'https://x/m$i'),
      ];
      final states = await runProviderSearch(
        providers: [_answers('big', items: many)],
        query: 'avengers',
        isCancelled: () => false,
      ).toList();
      final kept = states.last.results.single.results;
      expect(kept.length, kSearchMaxResultsPerProvider);
      expect(kept.first.title, '[Avengers] Endgame');
      expect(kept.map((e) => e.url).toSet(), hasLength(kept.length));
      expect(kept.any((e) => e.title == 'Totally Unrelated'), isFalse);
    });

    test('answered-empty plus failures is reported honestly, not as '
        'hidden results', () async {
      final providers = [
        for (var i = 0; i < 3; i++) _answers('empty$i', items: const []),
        _FakeProvider(
          'bad',
          behaviour: (_) async => throw Exception('HTTP 500'),
        ),
      ];
      final states = await runProviderSearch(
        providers: providers,
        query: 'avengers',
        isCancelled: () => false,
      ).toList();
      final last = states.last;
      expect(last.hasResults, isFalse);
      expect(last.failedProviderCount, 1);
      expect(last.answeredProviderCount, 3);
      expect(searchFailureKindFor(last), SearchFailureKind.error);
    });
  });

  group('searchTitleMatchesQuery', () {
    test('punctuated and prefixed titles match', () {
      expect(
        searchTitleMatchesQuery('[Avengers] Endgame', ['avengers']),
        isTrue,
      );
      expect(
        searchTitleMatchesQuery('Avengers: Endgame', ['avengers']),
        isTrue,
      );
      expect(
        searchTitleMatchesQuery('The Avengers (2012)', ['avengers']),
        isTrue,
      );
      expect(searchTitleMatchesQuery('Iron Man', ['avengers']), isFalse);
    });
  });

  group('SearchPartialFailureBanner', () {
    Widget app(Widget child) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    );

    testWidgets('finished partial failure sits above results with Retry', (
      tester,
    ) async {
      var retries = 0;
      await tester.pumpWidget(
        app(
          SearchPartialFailureBanner(
            failedProviderCount: 26,
            totalProviderCount: 82,
            completedProviderCount: 82,
            onRetry: () => retries++,
          ),
        ),
      );
      expect(
        find.textContaining('26 of 82 provider sources failed'),
        findsOneWidget,
      );
      expect(find.textContaining('showing everything'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('search-partial-failure-retry')),
      );
      expect(retries, 1);
    });

    testWidgets('loading variant reports progress, offers no Retry', (
      tester,
    ) async {
      await tester.pumpWidget(
        app(
          const SearchPartialFailureBanner(
            failedProviderCount: 2,
            totalProviderCount: 82,
            completedProviderCount: 37,
            isLoading: true,
          ),
        ),
      );
      expect(find.textContaining('37 of 82'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
    });
  });
}
