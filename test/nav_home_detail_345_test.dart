import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/core/theme/winter_theme.dart';
import 'package:yumeflix/features/details/data/metadata_resolution_service.dart';
import 'package:yumeflix/features/details/presentation/details_controller.dart';
import 'package:yumeflix/shared/widgets/artwork_image.dart';
import 'package:yumeflix/shared/widgets/custom_bottom_nav.dart';
import 'package:yumeflix/shared/widgets/glass_card.dart';

MultimediaItem item(
  String title, {
  MultimediaContentType type = MultimediaContentType.series,
  int? year,
  int? tmdbId,
  String? imdbId,
  String poster = '',
  String? banner,
}) {
  return MultimediaItem(
    title: title,
    url: 'u-$title',
    posterUrl: poster,
    bannerUrl: banner,
    contentType: type,
    year: year,
    tmdbId: tmdbId,
    imdbId: imdbId,
  );
}

void main() {
  group('dock inset / content padding', () {
    Future<({double inset, double content})> measure(
      WidgetTester tester, {
      required double paddingBottom,
      required double viewPaddingBottom,
    }) async {
      late double inset;
      late double content;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(390, 844),
              padding: EdgeInsets.only(bottom: paddingBottom),
              viewPadding: EdgeInsets.only(bottom: viewPaddingBottom),
            ),
            child: Builder(
              builder: (context) {
                inset = CustomBottomNavBar.bottomInsetFor(context);
                content = CustomBottomNavBar.contentBottomPadding(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      return (inset: inset, content: content);
    }

    testWidgets('dock floats above the gesture bar', (tester) async {
      final m = await measure(tester, paddingBottom: 24, viewPaddingBottom: 24);
      // Full gesture inset + 12 margin, never tucked into it.
      expect(m.inset, 36);
      // Outside the shell the dock reserve is added: 62 + 36 + 32.
      expect(m.content, 130);
    });

    testWidgets('inside-shell padding is not double-counted', (tester) async {
      // Shell injects padding = gesture (24) + reserve (98) = 122,
      // viewPadding stays the true gesture inset.
      final m = await measure(
        tester,
        paddingBottom: 122,
        viewPaddingBottom: 24,
      );
      expect(m.content, 154);
    });
  });

  group('metadata matching is exact / type / year / id aware', () {
    test('Dark is not Dark Shadows (1966)', () {
      final source = item('Dark', year: 2017);
      final candidates = [
        item('Dark Shadows', year: 1966, tmdbId: 1),
        item('Dark', year: 2017, tmdbId: 2),
      ];
      expect(
        MetadataResolutionService.findBestMatch(source, candidates)?.tmdbId,
        2,
      );
      // Even alone, the subset title is refused.
      expect(
        MetadataResolutionService.findBestMatch(source, [candidates.first]),
        isNull,
      );
      // And without a source year.
      expect(
        MetadataResolutionService.findBestMatch(item('Dark'), [
          candidates.first,
        ]),
        isNull,
      );
    });

    test('movie vs series exact title is refused', () {
      final source = item(
        'Dark',
        type: MultimediaContentType.movie,
        year: 2017,
      );
      expect(
        MetadataResolutionService.findBestMatch(source, [
          item('Dark', year: 2017, tmdbId: 2),
        ]),
        isNull,
      );
    });

    test('ambiguous exact titles without year/id are refused', () {
      expect(
        MetadataResolutionService.findBestMatch(item('Dark'), [
          item('Dark', year: 2017, tmdbId: 2),
          item('Dark', year: 1954, tmdbId: 3),
        ]),
        isNull,
      );
    });

    test('ids decide: mismatch refuses, match wins', () {
      final source = item('Dark', tmdbId: 2, imdbId: 'tt5753856');
      expect(
        MetadataResolutionService.matchScore(
          sourceTitle: source.title,
          sourceYear: null,
          sourceType: source.contentType,
          sourceTmdbId: source.tmdbId,
          candidate: item('Dark', tmdbId: 99),
        ),
        0,
      );
      expect(
        MetadataResolutionService.findBestMatch(source, [
          item('Dark', year: 1954, tmdbId: 3),
          item('Dark', year: 2017, tmdbId: 2),
        ])?.tmdbId,
        2,
      );
    });

    test('article equivalence still matches exactly', () {
      final source = item(
        'The Dark Knight',
        type: MultimediaContentType.movie,
        year: 2008,
      );
      expect(
        MetadataResolutionService.findBestMatch(source, [
          item(
            'Dark Knight',
            type: MultimediaContentType.movie,
            year: 2008,
            tmdbId: 155,
          ),
        ])?.tmdbId,
        155,
      );
    });
  });

  group('rating format', () {
    test('one decimal everywhere', () {
      expect(formatRating(7.6), '7.6');
      expect(formatRating('7.600'), '7.6');
      expect(formatRating('7.6/10'), '7.6');
      expect(formatRating('0.0'), isNull);
      expect(formatRating(null), isNull);
    });

    testWidgets('chip renders ★ 7.6 for a raw provider string', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: Center(child: GlassChip.rating('7.600'))),
        ),
      );
      expect(find.byIcon(Icons.star_rounded), findsOneWidget);
      expect(find.text('7.6'), findsOneWidget);
    });
  });

  group('artwork URL consistency', () {
    test('TMDB sizes canonicalise per kind (phone profile)', () {
      expect(
        normalizeArtworkUrl('https://image.tmdb.org/t/p/w780/a.jpg'),
        'https://image.tmdb.org/t/p/w500/a.jpg',
      );
      expect(
        normalizeArtworkUrl('https://image.tmdb.org/t/p/original/b.jpg'),
        'https://image.tmdb.org/t/p/w1280/b.jpg',
      );
      expect(
        normalizeArtworkUrl('https://image.tmdb.org/t/p/w500/a.jpg'),
        'https://image.tmdb.org/t/p/w500/a.jpg',
      );
    });

    test('merge keeps artwork already on screen', () {
      final base = item('Dark', poster: 'p-base', banner: 'b-base');
      final fetched = item('Dark', poster: 'p-fetched', banner: 'b-fetched');
      final merged = mergeDetailsItem(base, fetched);
      expect(merged.posterUrl, 'p-base');
      expect(merged.bannerUrl, 'b-base');
      // Fetched fills gaps only.
      final gap = mergeDetailsItem(item('Dark'), fetched);
      expect(gap.posterUrl, 'p-fetched');
      expect(gap.bannerUrl, 'b-fetched');
    });
  });

  group('winter window', () {
    test('Dec 10 – Jan 25 inclusive', () {
      expect(isWinterSeason(DateTime(2026, 12, 9)), isFalse);
      expect(isWinterSeason(DateTime(2026, 12, 10)), isTrue);
      expect(isWinterSeason(DateTime(2027, 1, 25)), isTrue);
      expect(isWinterSeason(DateTime(2027, 1, 26)), isFalse);
    });
  });
}
