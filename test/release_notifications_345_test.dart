import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/notifications/release_notifications.dart';

ReleaseItem item(
  int id, {
  String type = 'movie',
  String? lang,
  double popularity = 0,
}) {
  return ReleaseItem(
    tmdbId: id,
    mediaType: type,
    title: 'Title $id',
    originalLanguage: lang,
    popularity: popularity,
  );
}

void main() {
  group('release notifications (3.4.5)', () {
    test('first check seeds seen IDs and announces nothing', () {
      final outcome = evaluateReleaseCheck(
        candidates: [
          item(1),
          item(2, type: 'tv'),
        ],
        previouslySeen: const [],
        enabledCategories: ReleaseCategory.values.toSet(),
      );
      expect(outcome.seeded, isTrue);
      expect(outcome.toAnnounce, isEmpty);
      expect(outcome.seenKeys, containsAll(['movie:1', 'tv:2']));
    });

    test('only unseen, category-enabled releases announce, capped', () {
      final outcome = evaluateReleaseCheck(
        candidates: [
          item(1, popularity: 10), // already seen
          item(2, popularity: 5),
          item(3, popularity: 50),
          item(4, popularity: 40),
          item(5, popularity: 30),
          item(6, type: 'tv', popularity: 99), // series off
        ],
        previouslySeen: const ['movie:1'],
        enabledCategories: {ReleaseCategory.movies},
      );
      expect(outcome.seeded, isFalse);
      // Cap 3, most popular first; series excluded entirely.
      expect(outcome.toAnnounce.map((i) => i.tmdbId), [3, 4, 5]);
      // Capped tail and announced all become seen; excluded tv does not.
      expect(
        outcome.seenKeys,
        containsAll(['movie:1', 'movie:2', 'movie:3', 'movie:4', 'movie:5']),
      );
      expect(outcome.seenKeys, isNot(contains('tv:6')));
    });

    test('Hindi category claims Hindi titles even with movies off', () {
      final outcome = evaluateReleaseCheck(
        candidates: [
          item(1, lang: 'hi'),
          item(2, lang: 'en'),
          item(3, type: 'tv', lang: 'hi'),
        ],
        previouslySeen: const ['movie:99'],
        enabledCategories: {ReleaseCategory.hindi},
      );
      expect(outcome.toAnnounce.map((i) => i.tmdbId), containsAll([1, 3]));
      expect(outcome.toAnnounce.map((i) => i.tmdbId), isNot(contains(2)));
    });

    test('duplicate candidates across lists dedup by seen key', () {
      final outcome = evaluateReleaseCheck(
        candidates: [
          item(1, lang: 'hi'),
          item(1, lang: 'hi'),
        ],
        previouslySeen: const ['movie:99'],
        enabledCategories: ReleaseCategory.values.toSet(),
      );
      expect(outcome.toAnnounce, hasLength(1));
    });

    test('quiet hours wrap past midnight; equal bounds disable', () {
      const quiet = QuietHours(startMinute: 23 * 60, endMinute: 7 * 60);
      expect(quiet.contains(DateTime(2026, 12, 29, 23, 30)), isTrue);
      expect(quiet.contains(DateTime(2026, 12, 29, 3, 0)), isTrue);
      expect(quiet.contains(DateTime(2026, 12, 29, 12, 0)), isFalse);
      expect(quiet.contains(DateTime(2026, 12, 29, 7, 0)), isFalse);
      const off = QuietHours(startMinute: 0, endMinute: 0);
      expect(off.enabled, isFalse);
      expect(off.contains(DateTime(2026, 12, 29, 0, 0)), isFalse);
    });

    test('tap payload round-trips and rejects junk', () {
      final release = item(42, type: 'tv');
      final target = ReleaseTapTarget.parse(release.payload);
      expect(target?.tmdbId, 42);
      expect(target?.mediaType, 'tv');
      expect(ReleaseTapTarget.parse(null), isNull);
      expect(ReleaseTapTarget.parse('not json'), isNull);
      expect(ReleaseTapTarget.parse('{"tmdbId":"x"}'), isNull);
    });

    test('TMDB json maps title/overview/cover; nameless dropped', () {
      final parsed = ReleaseItem.fromTmdbJson({
        'id': 7,
        'name': 'Some Series',
        'overview': 'A description.',
        'poster_path': '/p.jpg',
        'backdrop_path': '/b.jpg',
        'original_language': 'hi',
        'first_air_date': '2026-12-28',
        'popularity': 12.5,
      }, 'tv');
      expect(parsed?.title, 'Some Series');
      expect(parsed?.overview, 'A description.');
      expect(parsed?.posterUrl, 'https://image.tmdb.org/t/p/w500/p.jpg');
      expect(parsed?.isHindi, isTrue);
      expect(ReleaseItem.fromTmdbJson({'id': 8}, 'movie'), isNull);
    });
  });
}
