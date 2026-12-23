import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/theme/design_tokens.dart';
import 'package:yumeflix/features/home/presentation/home_screen.dart';
import 'package:yumeflix/features/player/domain/stream_resolver.dart';
import 'package:yumeflix/shared/widgets/artwork_image.dart';
import 'package:yumeflix/shared/widgets/custom_bottom_nav.dart';

/// 3.0.6: hero bottom hairline + brand wordmark font.
///
/// The hairline was fractional-pixel antialiasing at the hero/canvas
/// boundary: the raw hero height (64% of screen height) lands
/// mid-physical-pixel on real devices, so the melt gradient's last
/// row blended with artwork beneath it. The height is now snapped
/// to whole physical pixels (plus gradient overscan + canvas strip
/// overlap in the widget), verified across common DPRs here.
void main() {
  group('snapToPhysicalPixels', () {
    test('lands on whole physical pixels at every DPR', () {
      for (final dpr in [1.0, 2.0, 2.625, 3.0, 3.5]) {
        for (final value in [460.0, 512.34, 597.12, 680.0, 333.33]) {
          final snapped = snapToPhysicalPixels(value, dpr);
          final physical = snapped * dpr;
          expect(
            (physical - physical.round()).abs(),
            lessThan(1e-9),
            reason: '$value @ $dpr -> $snapped ($physical physical)',
          );
          // Never moves by more than half a physical pixel.
          expect((snapped - value).abs(), lessThanOrEqualTo(0.5 / dpr + 1e-9));
        }
      }
    });

    test('degenerate DPR returns the value unchanged', () {
      expect(snapToPhysicalPixels(512.34, 0), 512.34);
    });
  });

  group('homeHeroHeight', () {
    test('boundary is a whole physical row on phone sizes/DPRs', () {
      const sizes = [
        Size(360, 800),
        Size(390, 844),
        Size(412, 915),
        Size(920 / 2.625, 2048 / 2.625), // user device screenshot
        Size(800, 360), // landscape
      ];
      for (final size in sizes) {
        for (final dpr in [1.0, 2.0, 2.625, 3.0, 3.5]) {
          for (final isLarge in [false, true]) {
            final h = homeHeroHeight(size, isLarge: isLarge, dpr: dpr);
            final physical = h * dpr;
            expect(
              (physical - physical.round()).abs(),
              lessThan(1e-9),
              reason: '$size dpr=$dpr large=$isLarge h=$h',
            );
          }
        }
      }
    });

    test('keeps the 3.0.5 proportions within half a pixel', () {
      const size = Size(390, 844);
      final raw = (size.height * 0.64).clamp(460.0, 680.0);
      expect(
        (homeHeroHeight(size, isLarge: false, dpr: 3) - raw).abs(),
        lessThan(0.2),
      );
    });
  });

  group('artwork URL forms (search/details/library breakage)', () {
    test('normalises plugin URL forms', () {
      expect(
        normalizeArtworkUrl('//image.tmdb.org/t/p/w500/a.jpg'),
        'https://image.tmdb.org/t/p/w500/a.jpg',
      );
      expect(
        normalizeArtworkUrl('  "/a.jpg" '),
        'https://image.tmdb.org/t/p/w500/a.jpg',
      );
      expect(
        normalizeArtworkUrl('/a.jpg?x=1'),
        'https://image.tmdb.org/t/p/w500/a.jpg?x=1',
      );
      expect(
        normalizeArtworkUrl('a.jpg'),
        'https://image.tmdb.org/t/p/w500/a.jpg',
      );
      expect(
        normalizeArtworkUrl('http://image.tmdb.org/t/p/w500/a.jpg'),
        'https://image.tmdb.org/t/p/w500/a.jpg',
      );
      expect(
        normalizeArtworkUrl('https://cdn.example.com/a b.jpg'),
        'https://cdn.example.com/a%20b.jpg',
      );
    });
    test('candidates include https upgrade and smaller TMDB size', () {
      expect(
        artworkUrlCandidates('http://image.tmdb.org/t/p/original/a.jpg'),
        contains('https://image.tmdb.org/t/p/w780/a.jpg'),
      );
      expect(artworkUrlCandidates(''), isEmpty);
    });
  });

  group('friendly stream errors', () {
    test('raw plugin codes never reach the viewer', () {
      expect(friendlyStreamDetail('JsPluginException(NO_STREAMS)'), '');
      expect(
        friendlyStreamDetail('JsPluginException[SITE_BLOCKED]: blocked'),
        'blocked',
      );
      expect(isNoStreamsDetail('JsPluginException(NO_STREAMS)'), isTrue);
    });
  });

  group('dock opacity', () {
    // 3.2.1: translucent tint paired with a strong dock-only blur
    // (sigma 22) — text behind is illegible shapes, glass is back.
    // Fake glass has no blur, so it stays dense.
    test('translucent tint, strong blur, dense fake glass', () {
      expect(CustomBottomNavBar.fillAlphaDark, inInclusiveRange(0.65, 0.80));
      expect(CustomBottomNavBar.glassSigma, greaterThanOrEqualTo(18));
      expect(CustomBottomNavBar.fakeFillAlphaDark, greaterThanOrEqualTo(0.92));
    });
  });

  group('brand wordmark font', () {
    test('Sora is the brand family, distinct from the UI ramp', () {
      expect(YumeDesign.brandFontFamily, 'Sora');
    });

    test('font assets + OFL license are bundled and declared', () {
      for (final path in [
        'assets/fonts/Sora-ExtraBold.ttf',
        'assets/fonts/Sora-Bold.ttf',
        'assets/fonts/Sora-OFL.txt',
      ]) {
        expect(File(path).existsSync(), isTrue, reason: path);
        expect(File(path).lengthSync(), greaterThan(1000), reason: path);
      }
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('family: Sora'));
      expect(pubspec, contains('assets/fonts/Sora-ExtraBold.ttf'));
      expect(
        File('assets/fonts/Sora-OFL.txt').readAsStringSync(),
        contains('SIL Open Font License'),
      );
    });
  });
}
