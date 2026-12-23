import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/theme/app_theme.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';
import 'package:yumeflix/shared/widgets/custom_bottom_nav.dart';
import 'package:yumeflix/shared/widgets/glass_card.dart';

/// 3.2.1 dock glass: user asked for a little transparency + blur.
/// Real glass = translucent tint over a strong dock-only blur with
/// a saturation lift (behind-content = unreadable colour shapes);
/// fake glass (TV/low-end) = dense translucent fill, no
/// BackdropFilter/saveLayer, exactly as before.
Widget _app({required Brightness brightness, GlassQuality? quality}) {
  final dock = CustomBottomNavBar(currentIndex: 0, onTap: (_) {});
  return MaterialApp(
    theme: brightness == Brightness.dark
        ? AppTheme.createDarkTheme(null)
        : AppTheme.createLightTheme(null),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    home: Scaffold(
      body: const Center(child: Text('content behind the dock')),
      bottomNavigationBar: quality == null
          ? dock
          : GlassQualityScope(quality: quality, child: dock),
    ),
  );
}

GlassSurface _dockSurface(WidgetTester tester) => tester.widget<GlassSurface>(
  find.descendant(
    of: find.byType(CustomBottomNavBar),
    matching: find.byType(GlassSurface),
  ),
);

void main() {
  group('dock glass constants', () {
    test('translucent real tint, dense fake tint, strong blur', () {
      expect(CustomBottomNavBar.fillAlphaDark, inInclusiveRange(0.65, 0.80));
      expect(CustomBottomNavBar.fillAlphaLight, inInclusiveRange(0.65, 0.85));
      expect(CustomBottomNavBar.fakeFillAlphaDark, greaterThanOrEqualTo(0.92));
      expect(CustomBottomNavBar.fakeFillAlphaLight, greaterThanOrEqualTo(0.92));
      // The blur is what makes the translucency safe over text.
      expect(CustomBottomNavBar.glassSigma, greaterThanOrEqualTo(18));
      expect(CustomBottomNavBar.glassSaturation, greaterThan(1.0));
    });
  });

  for (final brightness in Brightness.values) {
    testWidgets('real glass blurs on capable phones ($brightness)', (
      tester,
    ) async {
      await tester.pumpWidget(_app(brightness: brightness));
      await tester.pump();

      final surface = _dockSurface(tester);
      expect(surface.fill!.a, lessThan(0.85));
      expect(
        surface.sigma,
        brightness == Brightness.dark
            ? CustomBottomNavBar.glassSigma
            : CustomBottomNavBar.glassSigmaLight,
      );
      expect(surface.saturation, CustomBottomNavBar.glassSaturation);
      expect(
        find.descendant(
          of: find.byType(CustomBottomNavBar),
          matching: find.byType(BackdropFilter),
        ),
        findsOneWidget,
      );
      // All four tabs still present and tappable.
      expect(find.byIcon(Icons.home), findsOneWidget);
      expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
    });

    testWidgets('fake glass has no blur on TV/low-end ($brightness)', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(brightness: brightness, quality: GlassQuality.fake),
      );
      await tester.pump();

      final surface = _dockSurface(tester);
      expect(surface.fakeFill!.a, greaterThanOrEqualTo(0.92));
      expect(
        find.descendant(
          of: find.byType(CustomBottomNavBar),
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );
    });
  }
}
