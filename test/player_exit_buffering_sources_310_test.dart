import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/core/extensions/base_provider.dart';
import 'package:yumeflix/features/player/domain/playback_recovery.dart';
import 'package:yumeflix/features/player/domain/source_aggregation.dart';
import 'package:yumeflix/features/player/domain/source_ranking.dart';

MultimediaItem item(String title, {int? year, List<Episode>? episodes}) =>
    MultimediaItem(
      title: title,
      url: 'u-$title',
      posterUrl: '',
      year: year,
      episodes: episodes,
    );

class FakeProvider extends NovaFlixProvider {
  FakeProvider(this.name, this.results, {this.streams = const []});
  @override
  final String name;
  final List<MultimediaItem> results;
  final List<StreamResult> streams;
  @override
  String get packageName => 'pkg.$name';
  @override
  String get mainUrl => '';
  @override
  String get version => '1';
  @override
  List<String> get languages => const ['en'];
  @override
  Set<ProviderType> get supportedTypes => {ProviderType.movie};
  @override
  Future<List<MultimediaItem>> search(String q, {cancelToken}) async =>
      results;
  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => {};
  @override
  Future<MultimediaItem> getDetails(String url) async => results.first;
  @override
  Future<List<StreamResult>> loadStreams(String url) async => streams;
}

void main() {
  group('3.1.0 stall ladder is faster', () {
    test('nudge at 10s, recover at 25s (3.4.4 SkyStream gentle ladder)', () {
      expect(kStallNudgeAfter, const Duration(seconds: 10));
      expect(kStallRecoverAfter, const Duration(seconds: 25));
      expect(
        stallActionFor(
          stalledFor: const Duration(seconds: 10),
          hadFrames: true,
          lastAction: StallAction.none,
        ),
        StallAction.nudge,
      );
      expect(
        stallActionFor(
          stalledFor: const Duration(seconds: 25),
          hadFrames: true,
          lastAction: StallAction.nudge,
        ),
        StallAction.recover,
      );
      // HLS/DASH never nudged (SkyStream): seek would discard read-ahead.
      expect(
        stallActionFor(
          stalledFor: const Duration(seconds: 15),
          hadFrames: true,
          lastAction: StallAction.none,
          adaptive: true,
        ),
        StallAction.none,
      );
    });
  });

  group('throughput ranking', () {
    final now = DateTime(2026);
    ProbeSample sample(double? bps, int ms) => ProbeSample(
      healthy: true,
      latency: Duration(milliseconds: ms),
      at: now,
      throughputBps: bps,
    );

    test('slow-drip host loses to slightly slower-answering fast host', () {
      final ranked = rankCandidates(
        priorityOrder: [0, 1],
        samples: {0: sample(20 * 1024, 100), 1: sample(2 * 1024 * 1024, 500)},
        now: now,
      );
      expect(ranked.first, 1);
    });

    test('unmeasured throughput is not penalised', () {
      expect(throughputPenalty(sample(null, 100)), Duration.zero);
      expect(
        throughputPenalty(sample(kMinSmoothThroughputBps, 100)),
        Duration.zero,
      );
      expect(
        throughputPenalty(sample(0, 100)),
        const Duration(milliseconds: 4000),
      );
    });
  });

  group('cross-provider aggregation', () {
    test('exact title + year match only', () {
      expect(
        isSameTitle(item('Your Name.', year: 2016), item('your name', year: 2016)),
        isTrue,
      );
      expect(
        isSameTitle(item('Dune', year: 2021), item('Dune', year: 1984)),
        isFalse,
      );
      expect(isSameTitle(item('Dune'), item('Dune Part Two')), isFalse);
    });

    test('episode token matches season/episode, never guesses', () {
      final details = item(
        'Show',
        episodes: [
          Episode(name: 'e1', url: 's1e1', season: 1, episode: 1),
          Episode(name: 'e2', url: 's1e2', season: 1, episode: 2),
        ],
      );
      expect(
        episodeTokenFor(
          details,
          Episode(name: 'x', url: 'y', season: 1, episode: 2),
        ),
        's1e2',
      );
      expect(
        episodeTokenFor(
          details,
          Episode(name: 'x', url: 'y', season: 2, episode: 1),
        ),
        isNull,
      );
    });

    test('merges labelled sources, dedupes, primary first', () async {
      sharedAggregateCache.clear();
      final provider = FakeProvider(
        'CineJoy',
        [item('Your Name.', year: 2016, episodes: [Episode(name: 'm', url: 'tok')])],
        streams: const [
          StreamResult(url: 'https://a/1.m3u8', source: 'Rock'),
          StreamResult(url: 'https://a/1.m3u8', source: 'dup'),
        ],
      );
      final extra = await aggregateSources(
        providers: [provider],
        item: item('Your Name.', year: 2016),
      );
      expect(extra, hasLength(1));
      expect(extra.single.providerName, 'CineJoy');
      final merged = mergeSources(
        const [StreamResult(url: 'https://p/0.m3u8', source: 'primary')],
        extra,
      );
      expect(merged.map((s) => s.url), [
        'https://p/0.m3u8',
        'https://a/1.m3u8',
      ]);
    });
  });
}
