import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/extensions/default_extension_selector.dart';

void main() {
  group('preferred4kHdProviderId', () {
    test('selects an installed provider whose name is exactly 4K HD', () {
      expect(
        preferred4kHdProviderId([
          (packageName: 'vendor.4k', name: ' 4K HD ', isDebug: false),
          (packageName: 'vendor.other', name: 'Cinema', isDebug: false),
        ]),
        'vendor.4k',
      );
    });

    test('does not choose a debug-only or differently named provider', () {
      expect(
        preferred4kHdProviderId([
          (packageName: 'local.4k.debug', name: '4K HD', isDebug: true),
          (packageName: 'vendor.hub', name: '4K HD Hub', isDebug: false),
          (packageName: 'vendor.hd', name: 'HD 4K', isDebug: false),
        ]),
        isNull,
      );
    });

    test('chooses duplicate exact-name providers by stable package ID', () {
      expect(
        preferred4kHdProviderId([
          (packageName: 'z.vendor', name: '4K HD', isDebug: false),
          (packageName: 'a.vendor', name: '4K HD', isDebug: false),
        ]),
        'a.vendor',
      );
    });

    test(
      'never overrides a previously saved provider choice or explicit None',
      () {
        expect(
          preferred4kHdProviderId([
            (packageName: 'vendor.4k', name: '4K HD', isDebug: false),
          ], hasSavedSelection: true),
          isNull,
        );
      },
    );
  });

  group('preferredFirstRunProviderId', () {
    test('prefers All-in-one over 4K HD on a fresh install', () {
      expect(
        preferredFirstRunProviderId([
          (packageName: 'vendor.4k', name: '4K HD', isDebug: false),
          (packageName: 'vendor.all', name: 'All-in-one', isDebug: false),
        ]),
        'vendor.all',
      );
    });

    test('falls back to 4K HD when All-in-one is not installed', () {
      expect(
        preferredFirstRunProviderId([
          (packageName: 'vendor.other', name: 'Cinema', isDebug: false),
          (packageName: 'vendor.4k', name: '4K HD', isDebug: false),
        ]),
        'vendor.4k',
      );
    });

    test('matches All-in-one spelling variants, ignores debug', () {
      expect(
        preferredFirstRunProviderId([
          (packageName: 'vendor.all', name: 'All In One', isDebug: false),
        ]),
        'vendor.all',
      );
      expect(
        preferredFirstRunProviderId([
          (packageName: 'local.all', name: 'All-in-one', isDebug: true),
        ]),
        isNull,
      );
    });

    test('never overrides a saved selection', () {
      expect(
        preferredFirstRunProviderId([
          (packageName: 'vendor.all', name: 'All-in-one', isDebug: false),
        ], hasSavedSelection: true),
        isNull,
      );
    });
  });

  group('homeFallbackProviderIds', () {
    final providers = [
      (packageName: 'vendor.4k', name: '4K HD', isDebug: false),
      (packageName: 'vendor.cinema', name: 'Cinema', isDebug: false),
      (packageName: 'vendor.all', name: 'All-in-one', isDebug: false),
      (packageName: 'vendor.anime', name: 'Anime', isDebug: false),
      (packageName: 'local.debug', name: 'Debug', isDebug: true),
    ];

    test('tries All-in-one first, excludes current and debug, bounded', () {
      expect(
        homeFallbackProviderIds(providers, currentProviderId: 'vendor.4k'),
        ['vendor.all', 'vendor.cinema', 'vendor.anime'],
      );
    });

    test('does not repeat the current provider or duplicates', () {
      expect(
        homeFallbackProviderIds([
          ...providers,
          (packageName: 'vendor.all', name: 'All-in-one', isDebug: false),
        ], currentProviderId: 'vendor.all'),
        ['vendor.4k', 'vendor.cinema', 'vendor.anime'],
      );
    });

    test('empty when nothing else is installed', () {
      expect(
        homeFallbackProviderIds([
          (packageName: 'vendor.4k', name: '4K HD', isDebug: false),
        ], currentProviderId: 'vendor.4k'),
        isEmpty,
      );
    });
  });

  group('empty-home fallback decision', () {
    test('homeContentIsEmpty covers empty map and empty rails', () {
      expect(homeContentIsEmpty(<String, List<int>>{}), isTrue);
      expect(
        homeContentIsEmpty(<String, List<int>>{'Trending': [], 'Movies': []}),
        isTrue,
      );
      expect(
        homeContentIsEmpty(<String, List<int>>{
          'Trending': [],
          'Movies': [1],
        }),
        isFalse,
      );
    });

    test('only an automatic selection may fall back', () {
      expect(
        shouldAutoFallbackHome(
          selectionIsAutomatic: true,
          contentIsEmpty: true,
        ),
        isTrue,
      );
      // A provider the user picked by hand keeps its empty state.
      expect(
        shouldAutoFallbackHome(
          selectionIsAutomatic: false,
          contentIsEmpty: true,
        ),
        isFalse,
      );
      expect(
        shouldAutoFallbackHome(
          selectionIsAutomatic: true,
          contentIsEmpty: false,
        ),
        isFalse,
      );
    });
  });

  group('automaticProviderPreferenceRank', () {
    test('All-in-one outranks 4K HD outranks anything else', () {
      expect(automaticProviderPreferenceRank('All-in-one'), 0);
      expect(automaticProviderPreferenceRank('all in one'), 0);
      expect(automaticProviderPreferenceRank('4K HD'), 1);
      expect(automaticProviderPreferenceRank('321Movies UK'), 2);
    });
  });
}
