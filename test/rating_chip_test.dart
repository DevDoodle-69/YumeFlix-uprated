import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/shared/widgets/cinematic_poster_card.dart';
import 'package:yumeflix/shared/widgets/glass_card.dart';

/// Unrated/unreleased titles arrive with a 0.0 score; a "★ 0.0" chip
/// (seen in search on an unreleased title) reads as a real rating.
/// No rating surface may render null/zero/negative ratings.
void main() {
  group('isDisplayableRating', () {
    test('hides null, zero, negative and non-finite ratings', () {
      expect(isDisplayableRating(null), isFalse);
      expect(isDisplayableRating(0), isFalse);
      expect(isDisplayableRating(0.0), isFalse);
      expect(isDisplayableRating(-1), isFalse);
      expect(isDisplayableRating(double.nan), isFalse);
      expect(isDisplayableRating(double.infinity), isFalse);
    });

    test('shows real ratings', () {
      expect(isDisplayableRating(0.1), isTrue);
      expect(isDisplayableRating(8.5), isTrue);
    });

    test('text form hides "0.0" and unparseable values', () {
      expect(isDisplayableRatingText('0.0'), isFalse);
      expect(isDisplayableRatingText(''), isFalse);
      expect(isDisplayableRatingText(null), isFalse);
      expect(isDisplayableRatingText('N/A'), isFalse);
      expect(isDisplayableRatingText('8.5'), isTrue);
    });
  });

  Widget app(Widget child) => MaterialApp(
    home: Scaffold(body: Center(child: child)),
  );

  testWidgets('GlassChip.rating renders nothing for 0.0', (tester) async {
    await tester.pumpWidget(app(GlassChip.rating('0.0')));
    expect(find.text('0.0'), findsNothing);
    expect(find.byIcon(Icons.star_rounded), findsNothing);
  });

  testWidgets('GlassChip.rating shows a real rating', (tester) async {
    await tester.pumpWidget(app(GlassChip.rating('8.5')));
    expect(find.text('8.5'), findsOneWidget);
    expect(find.byIcon(Icons.star_rounded), findsOneWidget);
  });

  Future<void> pumpPoster(WidgetTester tester, double? rating) async {
    await tester.pumpWidget(
      ProviderScope(
        child: app(
          SizedBox(
            height: 300,
            child: CinematicPosterCard(
              imageUrl: null,
              title: 'Unreleased Title',
              heroTag: 'rating-test-$rating',
              rating: rating,
              typeLabel: 'MOVIE',
              width: 220,
              onTap: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('poster card hides a 0.0 rating chip', (tester) async {
    await pumpPoster(tester, 0.0);
    expect(find.text('0.0'), findsNothing);
    expect(find.byIcon(Icons.star_rounded), findsNothing);
    // The type chip still renders; only the rating is suppressed.
    expect(find.text('MOVIE'), findsOneWidget);
  });

  testWidgets('poster card shows a real rating chip', (tester) async {
    await pumpPoster(tester, 8.5);
    expect(find.text('8.5'), findsOneWidget);
  });
}
