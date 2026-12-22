import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/features/home/presentation/home_screen.dart';
import 'package:yumeflix/features/home/presentation/widgets/home_empty_state.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';

Widget _app(Widget child) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );
}

MultimediaItem _item() => MultimediaItem(
  title: 'A Film',
  url: 'https://example.com/1',
  posterUrl: '',
);

void main() {
  group('homeHasVisibleContent', () {
    test('empty map and only-empty rails have no content', () {
      expect(
        homeHasVisibleContent(
          data: const {},
          hasContinueWatching: false,
          hasSyncedProgress: false,
        ),
        isFalse,
      );
      expect(
        homeHasVisibleContent(
          data: const {'Trending': [], 'Movies': []},
          hasContinueWatching: false,
          hasSyncedProgress: false,
        ),
        isFalse,
      );
    });

    test('a non-empty rail is content', () {
      expect(
        homeHasVisibleContent(
          data: {
            'Movies': [_item()],
          },
          hasContinueWatching: false,
          hasSyncedProgress: false,
        ),
        isTrue,
      );
    });

    test('local rows alone are content (no empty state over them)', () {
      expect(
        homeHasVisibleContent(
          data: const {},
          hasContinueWatching: true,
          hasSyncedProgress: false,
        ),
        isTrue,
      );
      expect(
        homeHasVisibleContent(
          data: const {},
          hasContinueWatching: false,
          hasSyncedProgress: true,
        ),
        isTrue,
      );
    });
  });

  group('HomeEmptyState', () {
    testWidgets('empty provider names the provider and offers both actions', (
      tester,
    ) async {
      var retries = 0;
      var setups = 0;
      await tester.pumpWidget(
        _app(
          HomeEmptyState(
            kind: HomeEmptyKind.empty,
            providerName: 'MovieSubLK',
            onRetry: () => retries++,
            onSetupExtensions: () => setups++,
            bottomPadding: 110,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('MovieSubLK returned no content'), findsOneWidget);
      expect(find.byIcon(Icons.movie_filter_outlined), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('home-empty-retry')));
      await tester.tap(
        find.byKey(const ValueKey('home-empty-setup-extensions')),
      );
      expect(retries, 1);
      expect(setups, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('offline and error read differently from empty', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          HomeEmptyState(
            kind: HomeEmptyKind.offline,
            onRetry: () {},
            onSetupExtensions: () {},
            onGoToDownloads: () {},
            bottomPadding: 110,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('No Internet Connection'), findsOneWidget);
      expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
      expect(find.text('Go to Downloads'), findsOneWidget);
      expect(find.text('Set up extensions'), findsOneWidget);

      await tester.pumpWidget(
        _app(
          HomeEmptyState(
            kind: HomeEmptyKind.error,
            errorDetails: 'HTTP 503 from provider',
            onRetry: () {},
            onSetupExtensions: () {},
            bottomPadding: 110,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Site Not Reachable'), findsOneWidget);
      expect(find.byIcon(Icons.cloud_off_rounded), findsOneWidget);
      expect(find.textContaining('HTTP 503'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Set up extensions'), findsOneWidget);
    });

    testWidgets('CTAs sit fully above a floating dock and take the tap', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 640);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var retries = 0;
      var dockTaps = 0;
      // Dock geometry mirrors CustomBottomNavBar: 62 high, 12 above
      // the bottom edge. Home passes reserved height + breathing
      // room as bottomPadding (here 110).
      const dockHeight = 62.0;
      const dockBottom = 12.0;
      await tester.pumpWidget(
        _app(
          Stack(
            children: [
              HomeEmptyState(
                kind: HomeEmptyKind.empty,
                providerName: 'MovieSubLK',
                onRetry: () => retries++,
                onSetupExtensions: () {},
                bottomPadding: 110,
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
      for (final key in ['home-empty-retry', 'home-empty-setup-extensions']) {
        final rect = tester.getRect(find.byKey(ValueKey(key)));
        expect(
          rect.bottom,
          lessThanOrEqualTo(dockTop),
          reason: '$key must clear the dock',
        );
      }
      // Tapping the centre of Retry hits Retry, not the dock.
      await tester.tap(find.byKey(const ValueKey('home-empty-retry')));
      expect(retries, 1);
      expect(dockTaps, 0);
    });

    testWidgets('CTA icon+label group is centred in the pill, 48+ tall', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _app(
          HomeEmptyState(
            kind: HomeEmptyKind.offline,
            onRetry: () {},
            onSetupExtensions: () {},
            onGoToDownloads: () {},
            bottomPadding: 110,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      for (final (key, icon, label) in [
        ('home-empty-retry', Icons.refresh_rounded, 'Retry'),
        (
          'home-empty-setup-extensions',
          Icons.extension_rounded,
          'Set up extensions',
        ),
        (
          'home-empty-downloads',
          Icons.download_for_offline_rounded,
          'Go to Downloads',
        ),
      ]) {
        final button = tester.getRect(find.byKey(ValueKey(key)));
        final iconRect = tester.getRect(find.byIcon(icon));
        final labelRect = tester.getRect(find.text(label));
        // Icon+label as one group sits in the middle of the pill:
        // equal space either side, vertically centred on each other.
        final groupCentre = (iconRect.left + labelRect.right) / 2;
        expect(
          (groupCentre - button.center.dx).abs(),
          lessThan(1.5),
          reason: '$key group not centred horizontally',
        );
        expect(
          (iconRect.center.dy - labelRect.center.dy).abs(),
          lessThan(1.5),
          reason: '$key icon/label not on one centre line',
        );
        expect(
          (labelRect.center.dy - button.center.dy).abs(),
          lessThan(1.5),
          reason: '$key label not centred vertically',
        );
        expect(button.height, greaterThanOrEqualTo(48));
        expect(button.left, greaterThanOrEqualTo(0));
        expect(button.right, lessThanOrEqualTo(320));
      }
    });

    testWidgets('scroll shell reserves the dock clearance as padding', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          const HomeCenteredScrollView(
            bottomPadding: 118,
            child: Text('content'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final scrollView = tester.widget<SingleChildScrollView>(
        find.byType(SingleChildScrollView),
      );
      expect((scrollView.padding! as EdgeInsets).bottom, 118);
    });
  });
}
