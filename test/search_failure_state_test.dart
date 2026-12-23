import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/features/search/presentation/search_provider.dart';
import 'package:yumeflix/features/search/presentation/widgets/search_failure_state.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';

Widget _app(Widget child) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );
}

SearchAggregateState _state({
  bool isLoading = false,
  int failed = 0,
  int offline = 0,
  int total = 3,
  bool withResults = false,
}) {
  return SearchAggregateState(
    isLoading: isLoading,
    failedProviderCount: failed,
    offlineFailureCount: offline,
    totalProviderCount: total,
    results: withResults
        ? [
            ProviderSearchResult(
              providerId: 'p1',
              providerName: 'P1',
              results: [
                MultimediaItem(
                  title: 'A Film',
                  url: 'https://example.com/1',
                  posterUrl: '',
                ),
              ],
            ),
          ]
        : const [],
  );
}

void main() {
  group('searchFailureKindFor', () {
    test('genuine zero results is not a failure', () {
      // Every provider answered, none matched.
      expect(searchFailureKindFor(_state()), isNull);
    });

    test('loading and results are never failures', () {
      expect(searchFailureKindFor(_state(isLoading: true, failed: 3)), isNull);
      expect(
        searchFailureKindFor(_state(failed: 2, offline: 2, withResults: true)),
        isNull,
      );
    });

    test('no providers to search is its own state', () {
      expect(
        searchFailureKindFor(_state(total: 0)),
        SearchFailureKind.noProviders,
      );
    });

    test('all providers failing offline reads as offline', () {
      expect(
        searchFailureKindFor(_state(failed: 3, offline: 3)),
        SearchFailureKind.offline,
      );
      expect(
        searchFailureKindFor(_state(failed: 1, offline: 1, total: 1)),
        SearchFailureKind.offline,
      );
    });

    test('provider failures without a dead network read as error', () {
      expect(
        searchFailureKindFor(_state(failed: 3, offline: 0)),
        SearchFailureKind.error,
      );
    });

    test('partial failure is an error, never a zero-results verdict', () {
      expect(
        searchFailureKindFor(_state(failed: 1, offline: 1)),
        SearchFailureKind.error,
      );
      expect(searchFailureKindFor(_state(failed: 2)), SearchFailureKind.error);
    });
  });

  group('searchErrorLooksOffline', () {
    test('socket and dio connection errors are offline', () {
      expect(
        searchErrorLooksOffline(const SocketException('Failed host lookup')),
        isTrue,
      );
      expect(
        searchErrorLooksOffline(
          DioException(
            requestOptions: RequestOptions(path: '/'),
            type: DioExceptionType.connectionError,
          ),
        ),
        isTrue,
      );
      // Scrapers wrap failures; the text is all that survives.
      expect(
        searchErrorLooksOffline(Exception('SocketException: unreachable')),
        isTrue,
      );
    });

    test('provider-side failures are not offline', () {
      expect(searchErrorLooksOffline(Exception('HTTP 503')), isFalse);
      expect(
        searchErrorLooksOffline(
          DioException(
            requestOptions: RequestOptions(path: '/'),
            type: DioExceptionType.badResponse,
          ),
        ),
        isFalse,
      );
    });
  });

  group('SearchFailureState', () {
    testWidgets('offline offers Retry and never says no results', (
      tester,
    ) async {
      var retries = 0;
      await tester.pumpWidget(
        _app(
          SearchFailureState(
            kind: SearchFailureKind.offline,
            failedProviderCount: 1,
            totalProviderCount: 1,
            onRetry: () => retries++,
            bottomPadding: 98,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('No Internet Connection'), findsOneWidget);
      expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
      expect(find.textContaining('No results found'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('search-failure-retry')));
      expect(retries, 1);
    });

    testWidgets('partial error names the failed count', (tester) async {
      await tester.pumpWidget(
        _app(
          SearchFailureState(
            kind: SearchFailureKind.error,
            failedProviderCount: 2,
            totalProviderCount: 5,
            answeredProviderCount: 3,
            onRetry: () {},
            bottomPadding: 98,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('2 of 5 provider sources failed'),
        findsOneWidget,
      );
      // The answering sources are named too: results were not hidden,
      // the rest genuinely matched nothing.
      expect(
        find.textContaining('other 3 answered with no match'),
        findsOneWidget,
      );
      expect(find.textContaining('No results found'), findsNothing);
      expect(find.text('Retry'), findsOneWidget);
    });

    testWidgets('no providers offers extension setup', (tester) async {
      var setups = 0;
      await tester.pumpWidget(
        _app(
          SearchFailureState(
            kind: SearchFailureKind.noProviders,
            onRetry: () {},
            onSetupExtensions: () => setups++,
            bottomPadding: 98,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('No providers to search'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('search-failure-setup-extensions')),
      );
      expect(setups, 1);
    });

    testWidgets('Retry clears a floating dock and takes the tap', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 640);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var retries = 0;
      var dockTaps = 0;
      const dockHeight = 62.0;
      const dockBottom = 12.0;
      await tester.pumpWidget(
        _app(
          Stack(
            children: [
              SearchFailureState(
                kind: SearchFailureKind.error,
                failedProviderCount: 1,
                totalProviderCount: 1,
                onRetry: () => retries++,
                onSetupExtensions: () {},
                bottomPadding: 98,
              ),
              Positioned(
                left: 16,
                right: 16,
                bottom: dockBottom,
                height: dockHeight,
                child: GestureDetector(
                  onTap: () => dockTaps++,
                  child: const ColoredBox(color: Colors.black),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      const dockTop = 640 - dockBottom - dockHeight;
      final rect = tester.getRect(
        find.byKey(const ValueKey('search-failure-retry')),
      );
      expect(rect.bottom, lessThanOrEqualTo(dockTop));
      await tester.tap(find.byKey(const ValueKey('search-failure-retry')));
      expect(retries, 1);
      expect(dockTaps, 0);
    });
    testWidgets('CTA group is centred in the pill on a narrow phone', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _app(
          SearchFailureState(
            kind: SearchFailureKind.error,
            failedProviderCount: 1,
            totalProviderCount: 1,
            onRetry: () {},
            onSetupExtensions: () {},
            bottomPadding: 98,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      for (final (key, icon, label) in [
        ('search-failure-retry', Icons.refresh_rounded, 'Retry'),
        (
          'search-failure-setup-extensions',
          Icons.extension_rounded,
          'Set up extensions',
        ),
      ]) {
        final button = tester.getRect(find.byKey(ValueKey(key)));
        final iconRect = tester.getRect(find.byIcon(icon));
        final labelRect = tester.getRect(find.text(label));
        final groupCentre = (iconRect.left + labelRect.right) / 2;
        expect((groupCentre - button.center.dx).abs(), lessThan(1.5));
        expect((iconRect.center.dy - labelRect.center.dy).abs(), lessThan(1.5));
        expect(button.height, greaterThanOrEqualTo(48));
        expect(button.right, lessThanOrEqualTo(320));
      }
    });
  });
}
