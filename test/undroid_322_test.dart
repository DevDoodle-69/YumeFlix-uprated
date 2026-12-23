import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/storage/storage_service.dart';
import 'package:yumeflix/core/theme/app_theme.dart';
import 'package:yumeflix/core/widgets/app_error_boundary.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';
import 'package:yumeflix/shared/widgets/artwork_image.dart';
import 'package:yumeflix/shared/widgets/custom_bottom_nav.dart';
import 'package:yumeflix/shared/widgets/shimmer_placeholder.dart';

/// 3.2.2 Undroid 3.2.1 fresh-install findings.
void main() {
  group('first open never white Restart App', () {
    test('storage getters are safe before init completes', () {
      // Regression: 3.2.0 bounded storage init at 4 s and entered
      // the app with late boxes unassigned; getThemeMode() in the
      // first provider build threw LateInitializationError and the
      // global error view filled the window.
      final storage = StorageService();
      expect(storage.isReady, isFalse);
      expect(storage.getThemeMode(), isNull);
      expect(storage.getLanguage(), isNull);
    });

    testWidgets('error view is dark canvas with Retry, not Restart App', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createLightTheme(null),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: AppErrorView(
            details: FlutterErrorDetails(exception: Exception('boom')),
            showDiagnostics: false,
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Restart App'), findsNothing);
      final material = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(AppErrorView),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(material.color, const Color(0xFF0A1219));
    });
  });

  group('light theme legibility', () {
    test('light dock tint denser + blur stronger, still glass', () {
      expect(CustomBottomNavBar.fillAlphaLight, greaterThan(0.76));
      expect(CustomBottomNavBar.fillAlphaLight, lessThan(0.90));
      expect(
        CustomBottomNavBar.glassSigmaLight,
        greaterThan(CustomBottomNavBar.glassSigma),
      );
    });

    testWidgets('light shimmer is a visible warm block, not white', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createLightTheme(null),
          home: Scaffold(body: ShimmerPlaceholder(width: 100, height: 150)),
        ),
      );
      await tester.pump();
      final container = tester.widget<Container>(
        find.descendant(
          of: find.byType(ShimmerPlaceholder),
          matching: find.byType(Container),
        ),
      );
      final color = (container.decoration! as ShapeDecoration).color!;
      // Well below near-white: luminance of the old grey300 block
      // on the cream canvas read as a blank white card.
      expect(color.computeLuminance(), lessThan(0.65));
    });
  });

  group('artwork chain degrades gracefully', () {
    test('stalled attempts have a deadline', () {
      expect(
        ArtworkImage.attemptTimeout,
        lessThanOrEqualTo(const Duration(seconds: 8)),
      );
    });

    test('TMDB poster ladder walks down sizes', () {
      final candidates = artworkUrlCandidates(
        'https://image.tmdb.org/t/p/w500/a.jpg',
      );
      expect(candidates.first, contains('/w500/'));
      expect(candidates.any((c) => c.contains('/w342/')), isTrue);
      expect(candidates.any((c) => c.contains('/w185/')), isTrue);
    });
  });
}
