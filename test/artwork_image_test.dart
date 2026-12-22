import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/features/home/presentation/home_screen.dart';
import 'package:yumeflix/shared/widgets/artwork_image.dart';

void main() {
  group('normalizeArtworkUrl', () {
    test('empty stays empty', () {
      expect(normalizeArtworkUrl(null), '');
      expect(normalizeArtworkUrl('  '), '');
    });
    test('protocol-relative gains https', () {
      expect(
        normalizeArtworkUrl('//image.tmdb.org/t/p/w500/a.jpg'),
        'https://image.tmdb.org/t/p/w500/a.jpg',
      );
    });
    test('http TMDB upgraded to https', () {
      expect(
        normalizeArtworkUrl('http://image.tmdb.org/t/p/w500/a.jpg'),
        'https://image.tmdb.org/t/p/w500/a.jpg',
      );
    });
    test('bare TMDB path expanded', () {
      expect(
        normalizeArtworkUrl('/a.jpg'),
        'https://image.tmdb.org/t/p/w500/a.jpg',
      );
    });
    test('normal https URL untouched, whitespace trimmed', () {
      expect(
        normalizeArtworkUrl('  https://cdn.example.com/p.png '),
        'https://cdn.example.com/p.png',
      );
    });
  });

  group('heroTitleOpacity', () {
    // Hero 560 tall, status inset 24: controls bottom = 78.
    double op(double offset) =>
        heroTitleOpacity(offset: offset, heroHeight: 560, topInset: 24);
    test('fully visible at rest', () => expect(op(0), 1));
    test('gone before title top reaches controls', () {
      // Title top on screen = 560-34-150-offset; at offset 320 it is
      // 56, above controls bottom 78 — must already be invisible.
      expect(op(320), 0);
      expect(op(400), 0);
    });
    test('fades monotonically in between', () {
      expect(op(220), greaterThan(op(260)));
      expect(op(260), greaterThan(0));
      expect(op(260), lessThan(1));
    });
  });
}
