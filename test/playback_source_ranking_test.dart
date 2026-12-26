import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/providers/device_info_provider.dart';
import 'package:yumeflix/features/player/domain/network_buffer.dart';
import 'package:yumeflix/features/player/domain/playback_recovery.dart';
import 'package:yumeflix/features/player/domain/source_ranking.dart';

ProbeSample sample({bool healthy = true, int latencyMs = 200, DateTime? at}) =>
    ProbeSample(
      healthy: healthy,
      latency: Duration(milliseconds: latencyMs),
      at: at ?? DateTime(2026, 1, 1, 12),
    );

void main() {
  final now = DateTime(2026, 1, 1, 12, 0, 10);

  group('rankCandidates', () {
    test('quality order wins when latencies are close', () {
      final ranked = rankCandidates(
        priorityOrder: const [0, 1, 2],
        samples: {
          0: sample(latencyMs: 500),
          1: sample(latencyMs: 300),
          2: sample(latencyMs: 100),
        },
        now: now,
      );
      // 1 is 200ms faster but pays a 400ms priority penalty; 2 pays 800ms.
      expect(ranked, [0, 1, 2]);
    });

    test('a much faster lower source beats a slow preferred one', () {
      final ranked = rankCandidates(
        priorityOrder: const [0, 1],
        samples: {0: sample(latencyMs: 2400), 1: sample(latencyMs: 150)},
        now: now,
      );
      expect(ranked, [1, 0]);
    });

    test('healthy beats unmeasured beats unhealthy, quality order inside', () {
      final ranked = rankCandidates(
        priorityOrder: const [0, 1, 2, 3],
        samples: {
          0: sample(healthy: false, latencyMs: 2500),
          2: sample(latencyMs: 900),
        },
        now: now,
      );
      expect(ranked, [2, 1, 3, 0]);
    });

    test('stale samples count as unmeasured', () {
      final ranked = rankCandidates(
        priorityOrder: const [0, 1],
        samples: {
          0: sample(latencyMs: 100, at: DateTime(2026, 1, 1, 11, 58)),
          1: sample(latencyMs: 900),
        },
        now: now,
      );
      expect(ranked, [1, 0]);
    });

    test('ring order is the priority order, not numeric order', () {
      final ranked = rankCandidates(
        priorityOrder: const [2, 0, 1],
        samples: {
          2: sample(latencyMs: 2000),
          0: sample(latencyMs: 200),
          1: sample(latencyMs: 200),
        },
        now: now,
      );
      expect(ranked.first, 0);
    });
  });

  group('beatsIncumbent', () {
    test('requires beating the penalty margin', () {
      expect(
        beatsIncumbent(
          candidatePosition: 1,
          candidate: sample(latencyMs: 300),
          incumbentPosition: 0,
          incumbent: sample(latencyMs: 500),
        ),
        isFalse,
      );
      expect(
        beatsIncumbent(
          candidatePosition: 1,
          candidate: sample(latencyMs: 50),
          incumbentPosition: 0,
          incumbent: sample(latencyMs: 900),
        ),
        isTrue,
      );
    });

    test('unhealthy never beats, healthy always beats unhealthy', () {
      expect(
        beatsIncumbent(
          candidatePosition: 0,
          candidate: sample(healthy: false, latencyMs: 10),
          incumbentPosition: 1,
          incumbent: sample(latencyMs: 2000),
        ),
        isFalse,
      );
      expect(
        beatsIncumbent(
          candidatePosition: 2,
          candidate: sample(latencyMs: 2000),
          incumbentPosition: 0,
          incumbent: sample(healthy: false, latencyMs: 10),
        ),
        isTrue,
      );
    });
  });

  group('ProbeCache', () {
    test('expires samples and evicts them on sight', () {
      final cache = ProbeCache(ttl: const Duration(seconds: 45));
      cache.put('https://a.example/v', sample(at: DateTime(2026, 1, 1, 12)));
      expect(cache.get('https://a.example/v', now: now), isNotNull);
      expect(
        cache.get('https://a.example/v', now: DateTime(2026, 1, 1, 12, 1)),
        isNull,
      );
      expect(cache.length, 0);
    });

    test('is bounded, oldest first', () {
      final cache = ProbeCache(maxEntries: 3);
      for (var i = 0; i < 5; i++) {
        cache.put('https://h$i.example/v', sample());
      }
      expect(cache.length, 3);
      expect(cache.get('https://h0.example/v', now: now), isNull);
      expect(cache.get('https://h4.example/v', now: now), isNotNull);
    });

    test('re-putting refreshes position', () {
      final cache = ProbeCache(maxEntries: 2);
      cache.put('a', sample());
      cache.put('b', sample());
      cache.put('a', sample());
      cache.put('c', sample());
      expect(cache.get('a', now: now), isNotNull);
      expect(cache.get('b', now: now), isNull);
    });
  });

  group('FailoverBudget', () {
    test('allows three automatic failovers, then refuses', () {
      final budget = FailoverBudget();
      expect(budget.recordFailover(), isTrue);
      expect(budget.recordFailover(), isTrue);
      expect(budget.recordFailover(), isTrue);
      expect(budget.canFailOver, isFalse);
      expect(budget.recordFailover(), isFalse);
      expect(budget.used, kMaxAutomaticFailovers);
    });

    test('reset earns a fresh budget', () {
      final budget = FailoverBudget()
        ..recordFailover()
        ..recordFailover()
        ..reset();
      expect(budget.canFailOver, isTrue);
      expect(budget.used, 0);
    });
  });

  group('bounded network buffer', () {
    test('stored values are clamped to the offered range at point of use', () {
      expect(resolveNetworkBufferMb(8192, DeviceTier.low), 128);
      expect(resolveNetworkBufferMb(1, DeviceTier.high), 64);
      expect(resolveNetworkBufferMb(-5, DeviceTier.standard), 64);
    });

    test('offered choices pass through, defaults by tier', () {
      expect(resolveNetworkBufferMb(256, DeviceTier.low), 128);
      expect(resolveNetworkBufferMb(256, DeviceTier.standard), 256);
      expect(resolveNetworkBufferMb(1024, DeviceTier.standard), 256);
      expect(resolveNetworkBufferMb(1024, DeviceTier.high), 1024);
      expect(resolveNetworkBufferMb(null, DeviceTier.low), 128);
      expect(resolveNetworkBufferMb(null, DeviceTier.standard), 256);
      expect(resolveNetworkBufferMb(null, DeviceTier.high), 512);
    });
  });

  group('firstFrameDeadlineFor', () {
    test('shorter when an alternate is waiting', () {
      expect(
        firstFrameDeadlineFor(isTorrent: false, hasAlternatives: true),
        const Duration(seconds: 8),
      );
      expect(
        firstFrameDeadlineFor(isTorrent: false, hasAlternatives: false),
        kFirstFrameDeadline,
      );
    });

    test('torrents keep their minutes either way', () {
      expect(
        firstFrameDeadlineFor(isTorrent: true, hasAlternatives: true),
        kTorrentStallRecoverAfter,
      );
    });
  });
}
