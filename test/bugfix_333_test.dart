import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/features/player/domain/playback_recovery.dart';
import 'package:yumeflix/features/player/domain/source_aggregation.dart';
import 'package:yumeflix/features/player/domain/source_ranking.dart';
import 'package:yumeflix/features/player/domain/stream_resolver.dart';
import 'package:yumeflix/features/first_run/first_run_setup_sheet.dart';

void main() {
  group('3.3.3 source probing bounds', () {
    test('first-frame 8s with alternatives, 15s sole', () {
      expect(
        firstFrameDeadlineFor(isTorrent: false, hasAlternatives: true),
        const Duration(seconds: 8),
      );
      expect(
        firstFrameDeadlineFor(isTorrent: false, hasAlternatives: false),
        const Duration(seconds: 15),
      );
    });
    test('probe budget/timeout short', () {
      expect(kProbeBudget, const Duration(seconds: 4));
      expect(kProbeTimeout, const Duration(milliseconds: 2000));
    });
    test('failover budget bounded', () {
      final b = FailoverBudget();
      expect(b.recordFailover(), isTrue);
      expect(b.recordFailover(), isTrue);
      expect(b.recordFailover(), isTrue);
      expect(b.recordFailover(), isFalse);
    });
  });
  group('3.3.3 link fetching bounds', () {
    test('primary deadline + post-primary grace', () {
      expect(kPrimaryLinksTimeout, const Duration(seconds: 20));
      expect(kAggregatePostPrimaryGrace, const Duration(milliseconds: 900));
      expect(kAggregateProviderTimeout, const Duration(seconds: 8));
    });
    test('primary cache ttl', () {
      final c = PrimaryStreamCache();
      final now = DateTime(2026);
      c.put('k', const [], now: now);
      expect(c.get('k', now: now), isNotNull);
      expect(c.get('k', now: now.add(const Duration(minutes: 6))), isNull);
    });
  });
  test('setup popup opaque (no bleed-through garble)', () {
    expect(FirstRunSetupSheet.surfaceAlphaDark, 1.0);
    expect(FirstRunSetupSheet.surfaceAlphaLight, 1.0);
  });
}
