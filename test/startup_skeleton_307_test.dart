import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/features/home/presentation/home_screen.dart';
import 'package:yumeflix/features/home/presentation/home_state.dart';
import 'package:yumeflix/shared/widgets/artwork_image.dart';

void main() {
  group('startup artwork never throws (3.0.7 root cause)', () {
    test('non-URL artwork values yield no candidates', () {
      // The values a plugin can hand back that used to throw inside
      // CachedNetworkImage during build and replace the hero with
      // the global error view until auto-advance.
      for (final bad in [
        'data:image/png;base64,iVBORw0KGgo=',
        'not a url at all',
        'ftp://example.com/a.jpg',
        'https://',
        '://missing-scheme.jpg',
        '',
        null,
      ]) {
        expect(artworkUrlCandidates(bad), isEmpty, reason: '$bad');
      }
    });

    test('real artwork URLs still load', () {
      expect(
        artworkUrlCandidates('https://image.tmdb.org/t/p/w1280/a.jpg'),
        isNotEmpty,
      );
      expect(artworkUrlCandidates('//cdn.example.com/a.jpg'), isNotEmpty);
      expect(isLoadableArtworkUrl('https://cdn.example.com/a.jpg'), isTrue);
      expect(isLoadableArtworkUrl('data:image/png;base64,x'), isFalse);
    });

    testWidgets('ArtworkImage with a bad URL renders placeholder, '
        'never an error view', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: ArtworkImage(
            imageUrl: 'data:image/png;base64,iVBORw0KGgo=',
            width: 100,
            height: 100,
            errorWidget: _placeholder,
          ),
        ),
      );
      expect(find.byKey(const ValueKey('art-placeholder')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('HomeStartupGate state machine', () {
    bool reveal(
      HomeState state, {
      bool min = true,
      bool art = false,
      bool cap = false,
      bool hero = true,
    }) => HomeStartupGate.canReveal(
      state: state,
      minDisplayElapsed: min,
      heroArtworkReady: art,
      artworkCapElapsed: cap,
      hasHero: hero,
    );

    test('anti-flash: nothing reveals before the minimum display', () {
      expect(reveal(const HomeSuccess({}), min: false, art: true), isFalse);
      expect(reveal(const HomeError('x'), min: false), isFalse);
      expect(reveal(const HomeOffline(), min: false), isFalse);
    });

    test('loading never reveals', () {
      expect(reveal(const HomeLoading(), art: true, cap: true), isFalse);
    });

    test('success waits for hero artwork, then reveals', () {
      expect(reveal(const HomeSuccess({})), isFalse);
      expect(reveal(const HomeSuccess({}), art: true), isTrue);
    });

    test('artwork cap reveals even if the hero image is slow', () {
      expect(reveal(const HomeSuccess({}), cap: true), isTrue);
    });

    test('success with no hero reveals after the minimum', () {
      expect(reveal(const HomeSuccess({}), hero: false), isTrue);
    });

    test('terminal states reveal after the minimum (Retry, not '
        'Restart App)', () {
      expect(reveal(const HomeError('x')), isTrue);
      expect(reveal(const HomeOffline()), isTrue);
      expect(reveal(const HomeNoProvider()), isTrue);
    });

    test('timing constants stay in the researched window', () {
      // Skeleton min-display 300-500 ms; artwork hold capped so a
      // slow image cannot hold home hostage.
      expect(
        HomeStartupGate.minDisplay.inMilliseconds,
        inInclusiveRange(300, 600),
      );
      expect(
        HomeStartupGate.artworkCap.inMilliseconds,
        inInclusiveRange(800, 2000),
      );
    });
  });
}

Widget _placeholder(BuildContext context) =>
    const SizedBox(key: ValueKey('art-placeholder'), width: 100, height: 100);
