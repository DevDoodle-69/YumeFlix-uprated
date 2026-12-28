import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/features/details/presentation/details_controller.dart';
import 'package:yumeflix/features/home/presentation/home_screen.dart';
import 'package:yumeflix/shared/widgets/artwork_image.dart';

void main() {
  group('artworkUrlCandidates (3.0.9 list posters)', () {
    test('https upgrade is tried before plain http', () {
      final candidates = artworkUrlCandidates(
        'http://cdn.example.com/poster.jpg',
      );
      expect(candidates.first, 'https://cdn.example.com/poster.jpg');
      expect(candidates, contains('http://cdn.example.com/poster.jpg'));
    });

    test('TMDB poster walks the size ladder down to w185', () {
      final candidates = artworkUrlCandidates(
        'https://image.tmdb.org/t/p/w500/abc.jpg',
      );
      expect(candidates.first, 'https://image.tmdb.org/t/p/w500/abc.jpg');
      expect(candidates, contains('https://image.tmdb.org/t/p/w342/abc.jpg'));
      expect(candidates.last, 'https://image.tmdb.org/t/p/w185/abc.jpg');
    });

    test('TMDB backdrop walks original down through w780', () {
      final candidates = artworkUrlCandidates(
        'https://image.tmdb.org/t/p/original/abc.jpg',
      );
      expect(candidates, contains('https://image.tmdb.org/t/p/w780/abc.jpg'));
      expect(candidates.last, 'https://image.tmdb.org/t/p/w185/abc.jpg');
    });

    test('unusable values yield no candidates', () {
      expect(artworkUrlCandidates(''), isEmpty);
      expect(artworkUrlCandidates('not a url'), isEmpty);
      expect(artworkUrlCandidates(null), isEmpty);
    });
  });

  group('mergeDetailsItem (3.0.9 blank details body)', () {
    final base = MultimediaItem(
      title: 'Dexter',
      url: 'https://example.com/dexter',
      posterUrl: 'https://image.tmdb.org/t/p/w500/d.jpg',
      bannerUrl: 'https://image.tmdb.org/t/p/w1280/d.jpg',
      description: 'A forensic analyst leads a double life.',
      year: 2006,
      score: 8.2,
    );

    test('partial fetched item never blanks known fields', () {
      final fetched = MultimediaItem(
        title: '',
        url: base.url,
        posterUrl: '',
        episodes: [
          Episode(name: 'E1', url: 'https://example.com/e1', episode: 1),
        ],
      );
      final merged = mergeDetailsItem(base, fetched);
      expect(merged.title, 'Dexter');
      expect(merged.posterUrl, base.posterUrl);
      expect(merged.bannerUrl, base.bannerUrl);
      expect(merged.description, base.description);
      expect(merged.year, 2006);
      expect(merged.score, 8.2);
      expect(merged.episodes, hasLength(1));
    });

    test('present fetched values win', () {
      final fetched = MultimediaItem(
        title: 'Dexter: New Blood',
        url: base.url,
        posterUrl: 'https://image.tmdb.org/t/p/w500/new.jpg',
        description: 'Ten years later.',
      );
      final merged = mergeDetailsItem(base, fetched);
      expect(merged.title, 'Dexter: New Blood');
      // Artwork already on screen wins over the fetched copy:
      // swapping poster/banner URLs mid-page flickered both.
      expect(merged.posterUrl, base.posterUrl);
      expect(merged.bannerUrl, base.bannerUrl);
      expect(merged.description, 'Ten years later.');
    });

    test('details fetch is time-bounded', () {
      expect(
        detailsFetchTimeout,
        lessThanOrEqualTo(const Duration(seconds: 30)),
      );
      expect(detailsFetchTimeout, greaterThan(Duration.zero));
    });
  });

  group('provider pill (3.0.9 truncation)', () {
    test('phone width leaves room for All-in-one', () {
      // 360 dp phone, 16 dp page insets, ~130 dp Sora wordmark.
      final pillMax = homeProviderPillMaxWidth(
        availableWidth: 328,
        wordmarkWidth: 130,
      );
      // Pill chrome after slimming is 56 dp; the name gets the rest.
      expect(pillMax - 56, greaterThanOrEqualTo(76));
    });
  });
}
