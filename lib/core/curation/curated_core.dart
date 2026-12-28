/// Curated-core curation (3.4.5): language-aware provider/source ranking,
/// dedup, extension packs, health scoring and audio/subtitle track matching.
///
/// Pure logic only — no I/O, no widgets, no engine. The first-run controller,
/// search, the sources sheet and the stream resolver all rank through here so
/// "Hindi first" means the same thing on every surface. Playback itself
/// (libVLC origin-direct, 3.4.4) is untouched by anything in this file.
library;

import '../domain/entity/multimedia_item.dart';
import '../extensions/models/extension_plugin.dart';

/// One language the first-open picker offers. Hindi leads: the curated core
/// is Hindi-first by default, and the picker is how a viewer changes that.
class ContentLanguage {
  const ContentLanguage(this.code, this.label, this.nativeLabel);
  final String code;
  final String label;
  final String nativeLabel;
}

const List<ContentLanguage> kContentLanguages = [
  ContentLanguage('hi', 'Hindi', 'हिन्दी'),
  ContentLanguage('en', 'English', 'English'),
  ContentLanguage('bn', 'Bengali', 'বাংলা'),
  ContentLanguage('ur', 'Urdu', 'اردو'),
  ContentLanguage('ta', 'Tamil', 'தமிழ்'),
  ContentLanguage('te', 'Telugu', 'తెలుగు'),
  ContentLanguage('ml', 'Malayalam', 'മലയാളം'),
  ContentLanguage('kn', 'Kannada', 'ಕನ್ನಡ'),
  ContentLanguage('mr', 'Marathi', 'मराठी'),
  ContentLanguage('pa', 'Punjabi', 'ਪੰਜਾਬੀ'),
  ContentLanguage('all', 'All languages', 'Everything'),
];

const String kDefaultContentLanguage = 'hi';

/// Spoken/written names and ISO-639-2 codes that mean [code] in plugin
/// manifests, source labels and track names ("AAC 5.1 Hindi", "hin", "HIN").
const Map<String, List<String>> kLanguageAliases = {
  'hi': ['hindi', 'hin', 'bollywood', 'desi'],
  'en': ['english', 'eng'],
  'bn': ['bengali', 'bangla', 'ben'],
  'ur': ['urdu', 'urd'],
  'ta': ['tamil', 'tam'],
  'te': ['telugu', 'tel'],
  'ml': ['malayalam', 'mal'],
  'kn': ['kannada', 'kan'],
  'mr': ['marathi', 'mar'],
  'pa': ['punjabi', 'panjabi', 'pan'],
  'ar': ['arabic', 'ara'],
  'ja': ['japanese', 'jpn'],
  'ko': ['korean', 'kor'],
  'es': ['spanish', 'spa'],
  'fr': ['french', 'fra', 'fre'],
  'de': ['german', 'deu', 'ger'],
  'tr': ['turkish', 'tur'],
  'ru': ['russian', 'rus'],
};

String normalizeLanguageCode(String? raw) {
  final value = (raw ?? '').trim().toLowerCase();
  if (value.isEmpty || value == 'und') return '';
  final primary = value.split(RegExp(r'[-_]')).first;
  for (final entry in kLanguageAliases.entries) {
    if (entry.key == primary || entry.value.contains(primary)) {
      return entry.key;
    }
  }
  // A full name ("Hindi") as the whole value.
  for (final entry in kLanguageAliases.entries) {
    if (entry.value.contains(value)) return entry.key;
  }
  return primary.length <= 3 ? primary : '';
}

bool _mentionsLanguage(String text, String code) {
  if (code.isEmpty || code == 'all') return false;
  final lower = ' ${text.toLowerCase()} ';
  // Whole-token code (" hi ", "[hin]") — a substring search would read
  // "Chilling" as Hindi and "Streamflow" as a language.
  final token = RegExp(
    r'[^a-z0-9](' +
        code +
        r'|' +
        (kLanguageAliases[code]?.join('|') ?? code) +
        r')[^a-z0-9]',
  );
  return token.hasMatch(lower);
}

/// Languages a piece of source/provider text advertises, as ISO codes.
Set<String> detectLanguages(String text) => {
  for (final code in kLanguageAliases.keys)
    if (_mentionsLanguage(text, code)) code,
};

bool isDualAudioText(String text) {
  final lower = text.toLowerCase();
  return lower.contains('dual audio') ||
      lower.contains('dual-audio') ||
      lower.contains('dual ') && lower.contains('audio') ||
      RegExp(r'\bdual\b').hasMatch(lower) && lower.contains('hin');
}

bool isMultiAudioText(String text) {
  final lower = text.toLowerCase();
  return lower.contains('multi audio') ||
      lower.contains('multi-audio') ||
      lower.contains('multi lang') ||
      lower.contains('multilingual');
}

// ---------------------------------------------------------------------------
// Dedup
// ---------------------------------------------------------------------------

String _normalizeTitle(String title) => title
    .toLowerCase()
    .replaceAll(RegExp(r'\b(19|20)\d{2}\b'), ' ')
    .replaceAll(
      RegExp(
        r'\b(hindi|english|dual|multi|audio|dubbed|dub|subbed|sub|hd|fhd|uhd|4k|1080p|720p|480p|360p|webrip|web-dl|bluray|brrip|hdrip|cam|hq)\b',
      ),
      ' ',
    )
    .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
    .trim()
    .replaceAll(RegExp(r'\s+'), ' ');

/// Same title from five providers is one result, not five. Keyed on the
/// normalised title + year + type; the copy kept is the one with a poster,
/// then the higher score, then first seen. Different years (remakes) and
/// different types (film vs series) never collapse.
List<MultimediaItem> dedupMultimediaItems(List<MultimediaItem> items) {
  final byKey = <String, MultimediaItem>{};
  final order = <String>[];
  for (final item in items) {
    final title = _normalizeTitle(item.title);
    // Year may live only in the title ("Dangal (2016) Hindi") on one
    // provider and in the year field on another.
    final year =
        item.year ??
        int.tryParse(
          RegExp(r'\b(19|20)\d{2}\b').firstMatch(item.title)?.group(0) ?? '',
        );
    final key = title.isEmpty
        ? 'url:${item.url.trim().toLowerCase()}'
        : '$title|${year ?? ''}|${item.contentType.name}';
    final existing = byKey[key];
    if (existing == null) {
      byKey[key] = item;
      order.add(key);
    } else if (_itemRichness(item) > _itemRichness(existing)) {
      byKey[key] = item;
    }
  }
  return [for (final key in order) byKey[key]!];
}

int _itemRichness(MultimediaItem item) =>
    (item.posterUrl.trim().isNotEmpty ? 4 : 0) +
    (item.bannerUrl?.trim().isNotEmpty == true ? 2 : 0) +
    ((item.score ?? 0) > 0 ? 1 : 0) +
    (item.year != null ? 1 : 0);

/// URL identity for stream dedup: scheme/host/path plus the query minus
/// tracking noise. Signed parameters stay — dropping them would merge
/// distinct signed links and keep a dead one.
String streamUrlKey(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || !uri.hasScheme) return url.trim().toLowerCase();
  const tracking = {
    'utm_source',
    'utm_medium',
    'utm_campaign',
    'ref',
    'fbclid',
  };
  final query = Map<String, String>.of(uri.queryParameters)
    ..removeWhere((k, _) => tracking.contains(k.toLowerCase()));
  final sortedKeys = query.keys.toList()..sort();
  return '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}'
      '${uri.hasPort ? ':${uri.port}' : ''}${uri.path}'
      '${sortedKeys.isEmpty ? '' : '?${sortedKeys.map((k) => '$k=${query[k]}').join('&')}'}';
}

/// Duplicate sources collapse by normalised URL. Same label on the same
/// host at a different path is a mirror, not a duplicate — it stays as a
/// failover candidate. First (best-ranked) copy wins.
List<StreamResult> dedupStreams(List<StreamResult> streams) {
  final seenUrls = <String>{};
  final kept = <StreamResult>[];
  for (final stream in streams) {
    if (stream.url.trim().isEmpty) continue;
    if (!seenUrls.add(streamUrlKey(stream.url))) continue;
    kept.add(stream);
  }
  return kept;
}

/// Plugins dedup by package, keeping the highest version; a second plugin
/// with the same normalised name from another repo is the same provider
/// twice and also collapses (higher version wins).
List<ExtensionPlugin> dedupPlugins(List<ExtensionPlugin> plugins) {
  final byPackage = <String, ExtensionPlugin>{};
  for (final plugin in plugins) {
    final key = plugin.packageName.trim().toLowerCase();
    if (key.isEmpty) continue;
    final existing = byPackage[key];
    if (existing == null || plugin.version > existing.version) {
      byPackage[key] = plugin;
    }
  }
  final byName = <String, ExtensionPlugin>{};
  final order = <String>[];
  for (final plugin in byPackage.values) {
    final name = plugin.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (name.isEmpty) {
      order.add(plugin.packageName);
      byName[plugin.packageName] = plugin;
      continue;
    }
    final existing = byName[name];
    if (existing == null) {
      byName[name] = plugin;
      order.add(name);
    } else if (plugin.version > existing.version) {
      byName[name] = plugin;
    }
  }
  return [for (final key in order) byName[key]!];
}

// ---------------------------------------------------------------------------
// Provider curation + packs
// ---------------------------------------------------------------------------

String _pluginText(ExtensionPlugin plugin) => [
  plugin.name,
  plugin.description ?? '',
  plugin.categories.join(' '),
  plugin.languages.join(' '),
].join(' ');

/// How strongly a plugin advertises [language]: declared language beats a
/// name/description mention, which beats nothing. Aggregators that carry
/// everything score as a weak match for every language — they are how a
/// fresh install has content before any specialist provider proves itself.
int pluginLanguageScore(ExtensionPlugin plugin, String language) {
  final code = normalizeLanguageCode(language);
  if (code.isEmpty || code == 'all') return 0;
  var score = 0;
  if (plugin.languages.any((l) => normalizeLanguageCode(l) == code)) {
    score += 40;
  }
  if (_mentionsLanguage(_pluginText(plugin), code)) score += 25;
  final name = plugin.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  if (name.contains('allinone') || name.contains('allin1')) score += 18;
  if (name == '4khd') score += 10;
  return score;
}

/// Overall core-worthiness: language match first, then a healthy status
/// (1 = Ok), movie/series coverage, and a real description. Down providers
/// (status 0) sink — installing a dead provider first is the old 66-wait
/// in miniature.
int pluginCoreScore(ExtensionPlugin plugin, String language) {
  var score = pluginLanguageScore(plugin, language);
  score += switch (plugin.status) {
    1 => 12,
    2 => 4,
    3 => 2,
    _ => -20,
  };
  final categories = plugin.categories.join(' ').toLowerCase();
  if (categories.contains('movie')) score += 4;
  if (categories.contains('series') || categories.contains('tv')) score += 4;
  // Anime/live-only providers are opt-in packs, not core filler: they
  // must not eat core slots ahead of general movie/series providers.
  final packOnly =
      (categories.contains('anime') ||
          categories.contains('live') ||
          categories.contains('iptv')) &&
      !categories.contains('movie') &&
      !categories.contains('series');
  if (packOnly) score -= 30;
  if ((plugin.description ?? '').trim().isNotEmpty) score += 2;
  if (plugin.isDebug) score -= 100;
  return score;
}

/// Most providers a first open installs before the viewer can watch.
/// The rest are opt-in packs, not a 66-extension wait.
const int kCuratedCoreLimit = 16;

/// The curated core for [language]: deduped, best first, capped. When no
/// plugin advertises the language, the healthiest general providers fill
/// the core rather than leaving a fresh install with nothing.
List<ExtensionPlugin> curatedCorePlugins(
  List<ExtensionPlugin> plugins, {
  String language = kDefaultContentLanguage,
  int limit = kCuratedCoreLimit,
}) {
  final eligible = dedupPlugins(plugins).where((p) => !p.isDebug).toList();
  // A provider the repository marks Down never takes a core slot while
  // any live alternative exists.
  final live = eligible.where((p) => p.status != 0).toList();
  final ranked = (live.length >= limit ? live : eligible)
    ..sort((a, b) {
      final byScore = pluginCoreScore(
        b,
        language,
      ).compareTo(pluginCoreScore(a, language));
      if (byScore != 0) return byScore;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  return ranked.take(limit).toList(growable: false);
}

/// An opt-in bundle of providers beyond the curated core. Nothing here
/// installs unless the viewer asks for it (setup toggle or Settings).
class ExtensionPack {
  const ExtensionPack({
    required this.id,
    required this.label,
    required this.description,
  });
  final String id;
  final String label;
  final String description;
}

const List<ExtensionPack> kExtensionPacks = [
  ExtensionPack(
    id: 'anime',
    label: 'Anime pack',
    description: 'Anime providers',
  ),
  ExtensionPack(
    id: 'live',
    label: 'Live TV pack',
    description: 'Live channels and IPTV providers',
  ),
  ExtensionPack(
    id: 'regional',
    label: 'Regional pack',
    description: 'Bengali, Tamil, Telugu, Malayalam and more',
  ),
  ExtensionPack(
    id: 'all',
    label: 'Everything pack',
    description: 'Every remaining provider from the repository',
  ),
];

bool pluginMatchesPack(ExtensionPlugin plugin, String packId) {
  final text = _pluginText(plugin).toLowerCase();
  return switch (packId) {
    'anime' => text.contains('anime'),
    'live' =>
      text.contains('live') ||
          text.contains('iptv') ||
          text.contains('channel'),
    'regional' => const [
      'bn',
      'ta',
      'te',
      'ml',
      'kn',
      'mr',
      'pa',
      'ur',
    ].any((code) => pluginLanguageScore(plugin, code) >= 25),
    'all' => true,
    _ => false,
  };
}

/// Plugins [packId] would add beyond [alreadyPlanned] package names.
List<ExtensionPlugin> pluginsForPack(
  List<ExtensionPlugin> plugins,
  String packId, {
  Set<String> alreadyPlanned = const {},
}) => dedupPlugins(plugins)
    .where(
      (p) =>
          !p.isDebug &&
          !alreadyPlanned.contains(p.packageName) &&
          pluginMatchesPack(p, packId),
    )
    .toList(growable: false);

/// Core + whatever packs the viewer opted into, core first, deduped.
/// This is the whole first-open install list.
List<ExtensionPlugin> firstOpenInstallList(
  List<ExtensionPlugin> plugins, {
  String language = kDefaultContentLanguage,
  Set<String> optedInPacks = const {},
}) {
  final core = curatedCorePlugins(plugins, language: language);
  final planned = {for (final p in core) p.packageName};
  final result = [...core];
  for (final pack in kExtensionPacks) {
    if (!optedInPacks.contains(pack.id)) continue;
    for (final plugin in pluginsForPack(
      plugins,
      pack.id,
      alreadyPlanned: planned,
    )) {
      planned.add(plugin.packageName);
      result.add(plugin);
    }
  }
  return result;
}

// ---------------------------------------------------------------------------
// Source language ranking + badges
// ---------------------------------------------------------------------------

String _streamText(StreamResult stream) =>
    '${stream.providerName} ${stream.source}';

/// Language fit of one source for [language], higher is better:
/// exact-language dual/multi audio first (the viewer can switch tracks),
/// then exact language, then unlabelled (unknown — may still be right),
/// then a source labelled only in other languages.
int sourceLanguageScore(StreamResult stream, String language) {
  final code = normalizeLanguageCode(language);
  if (code.isEmpty || code == 'all') return 0;
  final text = _streamText(stream);
  final languages = detectLanguages(text);
  final dual = isDualAudioText(text) || isMultiAudioText(text);
  if (languages.contains(code)) return dual ? 100 : 90;
  if (dual) return 70; // Dual/multi usually carries the wanted track too.
  if (languages.isEmpty) return 40;
  return 0;
}

/// Stable language ranking: Hindi/dual sources first for a Hindi viewer,
/// original (quality/health) order preserved inside each band.
List<StreamResult> rankStreamsByLanguage(
  List<StreamResult> streams,
  String language,
) {
  final code = normalizeLanguageCode(language);
  if (code.isEmpty || code == 'all' || streams.length <= 1) return streams;
  final indexed = streams.asMap().entries.toList()
    ..sort((a, b) {
      final byScore = sourceLanguageScore(
        b.value,
        code,
      ).compareTo(sourceLanguageScore(a.value, code));
      if (byScore != 0) return byScore;
      return a.key.compareTo(b.key);
    });
  return [for (final e in indexed) e.value];
}

/// Short badges for a source row: `Hindi`, `Dual Audio`, `Multi Audio`,
/// or another detected language's name. Empty when nothing is advertised —
/// an unlabelled source gets no invented badge.
List<String> sourceLanguageBadges(StreamResult stream) {
  final text = _streamText(stream);
  final badges = <String>[];
  final languages = detectLanguages(text);
  for (final option in kContentLanguages) {
    if (languages.contains(option.code)) badges.add(option.label);
  }
  if (isDualAudioText(text)) badges.add('Dual Audio');
  if (isMultiAudioText(text)) badges.add('Multi Audio');
  return badges;
}

// ---------------------------------------------------------------------------
// Health scoring
// ---------------------------------------------------------------------------

/// 0–100 health from one probe: reachable, latency and throughput.
/// Unhealthy is 0. A fast answer that drips bytes scores below a slightly
/// slower host that can actually feed playback.
int healthScore({
  required bool healthy,
  required Duration latency,
  double? throughputBps,
}) {
  if (!healthy) return 0;
  var score = 100;
  final ms = latency.inMilliseconds;
  if (ms > 200) score -= ((ms - 200) ~/ 100).clamp(0, 45);
  final bps = throughputBps;
  if (bps != null) {
    const smoothBps = 1.5 * 1024 * 1024 / 8;
    if (bps < smoothBps) {
      score -= ((1 - bps / smoothBps) * 40).round();
    }
  }
  return score.clamp(0, 100);
}

String healthLabel(int score) => switch (score) {
  >= 85 => 'Fast',
  >= 60 => 'Good',
  >= 1 => 'Slow',
  _ => 'Down',
};

// ---------------------------------------------------------------------------
// Audio / subtitle track matching
// ---------------------------------------------------------------------------

/// The track facts matching needs, engine-agnostic so it is unit-testable
/// without libVLC.
class TrackChoice {
  const TrackChoice({required this.id, this.name = '', this.language});
  final int id;
  final String name;
  final String? language;
}

/// Score of one track for [language]: declared language tag beats a name
/// mention ("AAC 5.1 Hindi"), dual/multi names are a weak positive, an
/// explicitly different language is negative.
int trackLanguageScore(TrackChoice track, String language) {
  final code = normalizeLanguageCode(language);
  if (code.isEmpty || code == 'all') return 0;
  final declared = normalizeLanguageCode(track.language);
  if (declared == code) return 100;
  if (_mentionsLanguage(track.name, code)) return 90;
  if (isDualAudioText(track.name) || isMultiAudioText(track.name)) return 50;
  if (declared.isNotEmpty) return -10;
  final named = detectLanguages(track.name);
  if (named.isNotEmpty && !named.contains(code)) return -10;
  return 0;
}

/// The track to select for [language], or null when nothing matches —
/// null leaves the engine's own default, which beats guessing wrong.
TrackChoice? pickTrackForLanguage(List<TrackChoice> tracks, String language) {
  TrackChoice? best;
  var bestScore = 0;
  for (final track in tracks) {
    final score = trackLanguageScore(track, language);
    if (score > bestScore) {
      best = track;
      bestScore = score;
    }
  }
  return best;
}
