import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/features/player/domain/playback_prewarm.dart';
import 'package:yumeflix/features/player/domain/source_ranking.dart';

StreamResult stream(String url) => StreamResult(url: url, source: 'Test');

ProbeSample healthySample() => ProbeSample(
  healthy: true,
  latency: const Duration(milliseconds: 120),
  at: DateTime(2026, 1, 1, 12),
);

void main() {
  group('PlaybackPrewarmCache', () {
    test('expires after the TTL and evicts on sight', () {
      final cache = PlaybackPrewarmCache();
      final t0 = DateTime(2026, 1, 1, 12);
      cache.put('k', [stream('https://a.example/v')], now: t0);
      expect(
        cache.get('k', now: t0.add(const Duration(seconds: 30))),
        isNotNull,
      );
      expect(
        cache.get('k', now: t0.add(kPrewarmTtl + const Duration(seconds: 1))),
        isNull,
      );
      expect(cache.length, 0);
    });

    test('is bounded and ignores empty lists', () {
      final cache = PlaybackPrewarmCache(maxEntries: 2);
      final t0 = DateTime(2026, 1, 1, 12);
      cache.put('empty', const [], now: t0);
      expect(cache.length, 0);
      for (var i = 0; i < 4; i++) {
        cache.put('k$i', [stream('https://h$i.example/v')], now: t0);
      }
      expect(cache.length, 2);
      expect(cache.get('k0', now: t0), isNull);
      expect(cache.get('k3', now: t0), isNotNull);
    });
  });

  group('PrewarmCoordinator', () {
    late PlaybackPrewarmCache cache;
    late ProbeCache probeCache;
    late PrewarmCoordinator coordinator;
    final t0 = DateTime(2026, 1, 1, 12);

    setUp(() {
      cache = PlaybackPrewarmCache();
      probeCache = ProbeCache();
      coordinator = PrewarmCoordinator(
        cache: cache,
        probeCache: probeCache,
        clock: () => t0,
      );
    });

    test('loads once, caches, and probes only the top candidates', () async {
      var loads = 0;
      final probed = <String>[];
      await coordinator.warm(
        key: 'k',
        load: () async {
          loads++;
          return [for (var i = 0; i < 6; i++) stream('https://h$i.example/v')];
        },
        probe: (s) async {
          probed.add(s.url);
          return healthySample();
        },
      );
      expect(loads, 1);
      expect(cache.get('k', now: t0), hasLength(6));
      expect(probed, hasLength(kPrewarmProbeCount));
      expect(probeCache.length, kPrewarmProbeCount);

      // A second warm while fresh is a no-op.
      await coordinator.warm(
        key: 'k',
        load: () async {
          loads++;
          return const [];
        },
        probe: (_) async => null,
      );
      expect(loads, 1);
    });

    test('concurrent warms for one key are single-flight', () async {
      var loads = 0;
      final gate = Completer<List<StreamResult>>();
      Future<List<StreamResult>> load() {
        loads++;
        return gate.future;
      }

      final a = coordinator.warm(
        key: 'k',
        load: load,
        probe: (_) async => null,
      );
      final b = coordinator.warm(
        key: 'k',
        load: load,
        probe: (_) async => null,
      );
      gate.complete([stream('https://a.example/v')]);
      await Future.wait([a, b]);
      expect(loads, 1);
      expect(cache.get('k', now: t0), isNotNull);
    });

    test('a cancelled warm writes nothing', () async {
      final gate = Completer<List<StreamResult>>();
      final run = coordinator.warm(
        key: 'k',
        load: () => gate.future,
        probe: (_) async => healthySample(),
      );
      coordinator.cancel('k');
      gate.complete([stream('https://a.example/v')]);
      await run;
      expect(cache.get('k', now: t0), isNull);
      expect(probeCache.length, 0);
    });

    test(
      'loader and probe failures never throw and cache nothing bad',
      () async {
        await coordinator.warm(
          key: 'boom',
          load: () async => throw StateError('plugin down'),
          probe: (_) async => null,
        );
        expect(cache.get('boom', now: t0), isNull);

        await coordinator.warm(
          key: 'k',
          load: () async => [stream('https://a.example/v')],
          probe: (_) async => throw StateError('probe down'),
        );
        // The candidate list is still cached; only the sample is missing.
        expect(cache.get('k', now: t0), isNotNull);
        expect(probeCache.length, 0);
      },
    );

    test('unprobeable candidates produce no sample', () async {
      await coordinator.warm(
        key: 'k',
        load: () async => [stream('magnet:?xt=urn:btih:abc')],
        probe: (_) async => null,
      );
      expect(cache.get('k', now: t0), isNotNull);
      expect(probeCache.length, 0);
    });
  });

  test('prewarmKey separates episodes of one title', () {
    expect(
      prewarmKey(itemUrl: 'show', videoUrl: 'ep1'),
      isNot(prewarmKey(itemUrl: 'show', videoUrl: 'ep2')),
    );
  });
}
