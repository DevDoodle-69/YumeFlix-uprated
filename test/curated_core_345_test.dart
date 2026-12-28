import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/curation/curated_core.dart';
import 'package:yumeflix/core/curation/health_probe_gate.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/core/extensions/models/extension_plugin.dart';
import 'package:yumeflix/core/theme/winter_theme.dart';
import 'package:yumeflix/core/utils/stream_quality_sorter.dart';
import 'package:yumeflix/features/player/domain/series_playback_prefs.dart';
import 'package:yumeflix/features/player/domain/sleep_timer.dart';
import 'package:yumeflix/features/player/domain/source_ranking.dart';
import 'package:yumeflix/features/settings/presentation/player_settings_provider.dart';

ExtensionPlugin plugin(
  String name, {
  List<String> languages = const [],
  List<String> categories = const [],
  int status = 1,
  int version = 1,
  String? description,
}) => ExtensionPlugin(
  packageName: 'com.example.${name.toLowerCase().replaceAll(' ', '')}',
  name: name,
  repositoryId: 'repo',
  sourceUrl: 'https://example.invalid/$name.sky',
  version: version,
  status: status,
  languages: languages,
  categories: categories,
  description: description,
);

StreamResult stream(String source, String url, {String provider = 'P'}) =>
    StreamResult(url: url, source: source, providerName: provider);

void main() {
  group('curated Hindi core', () {
    test('Hindi providers first, capped, dead providers sink', () {
      final plugins = [
        for (var i = 0; i < 40; i++) plugin('Generic $i'),
        plugin('HindiHub', languages: ['hi'], categories: ['Movie']),
        plugin('BollywoodBox', description: 'Hindi movies dual audio'),
        plugin('DeadHindi', languages: ['hi'], status: 0),
        plugin('All-in-one'),
      ];
      final core = curatedCorePlugins(plugins);
      expect(core.length, kCuratedCoreLimit);
      expect(core.first.name, 'HindiHub');
      expect(core.map((p) => p.name), contains('BollywoodBox'));
      expect(core.map((p) => p.name), isNot(contains('DeadHindi')));
    });

    test('language pick steers the core', () {
      final plugins = [
        plugin('HindiHub', languages: ['hi']),
        plugin('TamilHub', languages: ['ta']),
      ];
      expect(
        curatedCorePlugins(plugins, language: 'ta').first.name,
        'TamilHub',
      );
    });

    test('packs are opt-in only', () {
      final plugins = [
        plugin('HindiHub', languages: ['hi']),
        plugin('AniWave', categories: ['Anime']),
        plugin('LiveHub', categories: ['Live TV']),
        for (var i = 0; i < 30; i++) plugin('Generic $i'),
      ];
      final coreOnly = firstOpenInstallList(plugins);
      expect(coreOnly.map((p) => p.name), isNot(contains('AniWave')));
      final withAnime = firstOpenInstallList(plugins, optedInPacks: {'anime'});
      expect(withAnime.map((p) => p.name), contains('AniWave'));
      expect(withAnime.map((p) => p.name), isNot(contains('LiveHub')));
      final everything = firstOpenInstallList(plugins, optedInPacks: {'all'});
      expect(everything.length, plugins.length);
    });
  });

  group('dedup', () {
    test('plugins dedup by package and name, highest version wins', () {
      final deduped = dedupPlugins([
        plugin('Hub', version: 1),
        plugin('Hub', version: 3),
        plugin('Other'),
      ]);
      expect(deduped.length, 2);
      expect(deduped.firstWhere((p) => p.name == 'Hub').version, 3);
    });

    test('search results dedup by title/year/type, richest copy kept', () {
      MultimediaItem item(String title, {int? year, String poster = ''}) =>
          MultimediaItem(
            title: title,
            url: 'https://x/$title$year',
            posterUrl: poster,
            year: year,
          );
      final deduped = dedupMultimediaItems([
        item('Dangal (2016) Hindi Dual Audio'),
        item('Dangal', year: 2016, poster: 'p.jpg'),
        item('Dangal', year: 2024, poster: 'p.jpg'),
      ]);
      expect(deduped.length, 2);
      expect(deduped.first.posterUrl, 'p.jpg');
    });

    test('streams dedup by normalised URL and provider label', () {
      final deduped = dedupStreams([
        stream('1080p Hindi', 'https://cdn.example/a.mkv?utm_source=x'),
        stream('1080p Hindi', 'https://cdn.example/a.mkv', provider: 'Q'),
        stream('720p', 'https://cdn.example/b.mkv'),
        stream('720p', 'https://cdn.example/c.mkv'),
      ]);
      // Same URL collapses; same-label mirrors at other paths stay.
      expect(deduped.length, 3);
    });
  });

  group('Hindi/Dual Audio ranking and badges', () {
    test('dual Hindi first, then Hindi, unknown, other language', () {
      final ranked = rankStreamsByLanguage([
        stream('1080p English', 'https://x/1'),
        stream('720p', 'https://x/2'),
        stream('720p Hindi', 'https://x/3'),
        stream('480p Hindi Dual Audio', 'https://x/4'),
      ], 'hi');
      expect(ranked.map((s) => s.url), [
        'https://x/4',
        'https://x/3',
        'https://x/2',
        'https://x/1',
      ]);
    });

    test('badges only from advertised labels', () {
      expect(
        sourceLanguageBadges(stream('Hindi Dual Audio 1080p', 'https://x/1')),
        containsAll(['Hindi', 'Dual Audio']),
      );
      expect(sourceLanguageBadges(stream('1080p', 'https://x/2')), isEmpty);
      // "Chilling" must not read as Hindi.
      expect(
        sourceLanguageBadges(stream('Chilling 1080p', 'https://x/3')),
        isEmpty,
      );
    });
  });

  group('health scoring and gate', () {
    test('fast healthy beats slow-drip and dead', () {
      expect(
        healthScore(healthy: true, latency: const Duration(milliseconds: 150)),
        greaterThan(
          healthScore(
            healthy: true,
            latency: const Duration(milliseconds: 150),
            throughputBps: 50 * 1024,
          ),
        ),
      );
      expect(healthScore(healthy: false, latency: Duration.zero), 0);
      expect(healthLabel(95), 'Fast');
      expect(healthLabel(0), 'Down');
    });

    test('gate drops proven-dead when a live source exists', () async {
      final result = await healthGateSources(
        [
          stream('1080p English', 'https://x/dead'),
          stream('720p Hindi', 'https://x/live'),
          stream('720p', 'magnet:?xt=urn:btih:abc'),
        ],
        probe: (s) async => s.url.contains('magnet')
            ? null
            : ProbeSample(
                healthy: s.url.contains('live'),
                latency: const Duration(milliseconds: 200),
                at: DateTime.now(),
              ),
      );
      expect(result.droppedDead, 1);
      expect(result.streams.first.url, 'https://x/live');
      expect(
        result.streams.map((s) => s.url),
        isNot(contains('https://x/dead')),
      );
    });

    test('gate fails open when every probe says dead', () async {
      final result = await healthGateSources(
        [stream('720p', 'https://x/1'), stream('720p', 'https://x/2')],
        probe: (s) async => ProbeSample(
          healthy: false,
          latency: const Duration(seconds: 2),
          at: DateTime.now(),
        ),
      );
      expect(result.streams.length, 2);
      expect(result.droppedDead, 0);
    });

    test('gate timeout is unmeasured, not dead', () async {
      final result = await healthGateSources(
        [stream('720p Hindi', 'https://x/slow')],
        probe: (s) => Future.delayed(
          const Duration(seconds: 5),
          () => ProbeSample(
            healthy: true,
            latency: const Duration(seconds: 5),
            at: DateTime.now(),
          ),
        ),
        perProbeTimeout: const Duration(milliseconds: 50),
        deadline: const Duration(milliseconds: 200),
      );
      expect(result.streams.length, 1);
      expect(result.droppedDead, 0);
    });
  });

  group('audio/subtitle track matching', () {
    test('declared Hindi tag beats name mention beats dual', () {
      final picked = pickTrackForLanguage(const [
        TrackChoice(id: 1, name: 'English', language: 'en'),
        TrackChoice(id: 2, name: 'AAC 5.1 Hindi'),
        TrackChoice(id: 3, name: 'Track 3', language: 'hin'),
      ], 'hi');
      expect(picked?.id, 3);
    });

    test('no match returns null, engine default stands', () {
      expect(
        pickTrackForLanguage(const [
          TrackChoice(id: 1, name: 'English', language: 'en'),
        ], 'hi'),
        isNull,
      );
    });
  });

  group('data saver cap', () {
    test('cap wins over preference, any becomes the cap', () {
      expect(
        cappedQualityPreference(
          QualityPreference.q1080,
          QualityPreference.q720,
        ),
        QualityPreference.q720,
      );
      expect(
        cappedQualityPreference(QualityPreference.any, QualityPreference.q480),
        QualityPreference.q480,
      );
      expect(
        cappedQualityPreference(QualityPreference.q480, QualityPreference.q720),
        QualityPreference.q480,
      );
    });
  });

  group('sleep timer', () {
    test('duration fires, end-of-episode fires only at the end', () {
      var now = DateTime(2026, 1, 1, 22);
      final timer = SleepTimer(clock: () => now);
      timer.armMinutes(30);
      expect(timer.durationExpired, isFalse);
      now = now.add(const Duration(minutes: 31));
      expect(timer.durationExpired, isTrue);

      timer.armMinutes(-1);
      expect(
        timer.endOfEpisodeReached(
          position: const Duration(minutes: 20),
          duration: const Duration(minutes: 45),
        ),
        isFalse,
      );
      expect(
        timer.endOfEpisodeReached(
          position: const Duration(minutes: 45),
          duration: const Duration(minutes: 45),
        ),
        isTrue,
      );
      timer.cancel();
      expect(timer.isArmed, isFalse);
    });
  });

  group('winter theme season', () {
    test('auto Dec 10 to Jan 25 inclusive, yearly', () {
      expect(isWinterSeason(DateTime(2026, 12, 9)), isFalse);
      expect(isWinterSeason(DateTime(2026, 12, 10)), isTrue);
      expect(isWinterSeason(DateTime(2026, 12, 29)), isTrue);
      expect(isWinterSeason(DateTime(2027, 1, 25)), isTrue);
      expect(isWinterSeason(DateTime(2027, 1, 26)), isFalse);
      expect(isWinterSeason(DateTime(2027, 12, 10)), isTrue);
      expect(
        winterThemeActive(WinterThemeMode.off, DateTime(2026, 12, 25)),
        isFalse,
      );
      expect(
        winterThemeActive(WinterThemeMode.on, DateTime(2026, 6, 1)),
        isTrue,
      );
      expect(winterFlakeCount(isTv: true, isLowEnd: false), 16);
      expect(winterFlakeCount(isTv: false, isLowEnd: false), 36);
    });
  });

  group('per-series playback prefs', () {
    test('round-trips speed and track identity, clamps speed', () {
      const prefs = SeriesPlaybackPrefs(
        speed: 1.25,
        audioLanguage: 'hi',
        audioName: 'AAC Hindi',
        subtitleLanguage: 'en',
      );
      final decoded = SeriesPlaybackPrefs.decode(prefs.encode());
      expect(decoded?.speed, 1.25);
      expect(decoded?.audioLanguage, 'hi');
      expect(decoded?.subtitleLanguage, 'en');
      expect(SeriesPlaybackPrefs.decode('{"speed": 9}')?.speed, 3.0);
      expect(SeriesPlaybackPrefs.decode('not json'), isNull);
    });

    test('key prefers TMDB id, stable for URL', () {
      final a = MultimediaItem(
        title: 'Show',
        url: 'https://x/show',
        posterUrl: '',
        tmdbId: 42,
      );
      expect(seriesPrefsKey(a), 'tmdb_42');
      final b = MultimediaItem(
        title: 'Show',
        url: 'https://x/show',
        posterUrl: '',
      );
      expect(seriesPrefsKey(b), seriesPrefsKey(b));
    });
  });
}
