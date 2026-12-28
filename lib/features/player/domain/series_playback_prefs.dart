/// Remembered playback choices per series (3.4.5): speed and the
/// audio/subtitle tracks, persisted across episodes and app restarts.
///
/// Track memory before this lived only inside one player session and was
/// deliberately cleared on episode advance, so a viewer who picked the
/// Hindi track and 1.25x for episode 1 re-picked both for episode 2.
/// This stores the *identity* of the choice (language + name, like
/// [RememberedTrack]) rather than a bare engine id, because ids renumber
/// between files.
library;

import 'dart:convert';

import '../../../core/domain/entity/multimedia_item.dart';

class SeriesPlaybackPrefs {
  const SeriesPlaybackPrefs({
    this.speed,
    this.audioLanguage,
    this.audioName,
    this.subtitleLanguage,
    this.subtitleName,
    this.subtitlesOff = false,
  });

  final double? speed;
  final String? audioLanguage;
  final String? audioName;
  final String? subtitleLanguage;
  final String? subtitleName;

  /// The viewer explicitly turned subtitles off for this series.
  final bool subtitlesOff;

  bool get isEmpty =>
      speed == null &&
      audioLanguage == null &&
      audioName == null &&
      subtitleLanguage == null &&
      subtitleName == null &&
      !subtitlesOff;

  SeriesPlaybackPrefs copyWith({
    double? speed,
    String? audioLanguage,
    String? audioName,
    String? subtitleLanguage,
    String? subtitleName,
    bool? subtitlesOff,
    bool clearSubtitle = false,
  }) => SeriesPlaybackPrefs(
    speed: speed ?? this.speed,
    audioLanguage: audioLanguage ?? this.audioLanguage,
    audioName: audioName ?? this.audioName,
    subtitleLanguage: clearSubtitle
        ? null
        : (subtitleLanguage ?? this.subtitleLanguage),
    subtitleName: clearSubtitle ? null : (subtitleName ?? this.subtitleName),
    subtitlesOff: subtitlesOff ?? this.subtitlesOff,
  );

  Map<String, dynamic> toJson() => {
    if (speed != null) 'speed': speed,
    if (audioLanguage != null) 'audioLanguage': audioLanguage,
    if (audioName != null) 'audioName': audioName,
    if (subtitleLanguage != null) 'subtitleLanguage': subtitleLanguage,
    if (subtitleName != null) 'subtitleName': subtitleName,
    if (subtitlesOff) 'subtitlesOff': true,
  };

  String encode() => jsonEncode(toJson());

  static SeriesPlaybackPrefs? decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return null;
      final speed = (json['speed'] as num?)?.toDouble();
      return SeriesPlaybackPrefs(
        // Clamp to the range the speed dialog offers; a hand-edited or
        // future value must not open playback at 8x.
        speed: speed?.clamp(0.25, 3.0),
        audioLanguage: json['audioLanguage'] as String?,
        audioName: json['audioName'] as String?,
        subtitleLanguage: json['subtitleLanguage'] as String?,
        subtitleName: json['subtitleName'] as String?,
        subtitlesOff: json['subtitlesOff'] == true,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Stable key for a series (or film): provider-independent where possible,
/// so the same show from another provider keeps its choices. TMDB/IMDb id
/// wins, then the item URL, then the normalised title.
String seriesPrefsKey(MultimediaItem item) {
  if (item.tmdbId != null) return 'tmdb_${item.tmdbId}';
  final imdb = item.imdbId?.trim();
  if (imdb != null && imdb.isNotEmpty) return 'imdb_$imdb';
  final url = item.url.trim();
  if (url.isNotEmpty) {
    // FNV-1a: short, stable, no crypto import for a prefs key.
    var hash = 0x811c9dc5;
    for (final unit in url.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return 'url_${hash.toRadixString(16)}';
  }
  return 'title_${item.title.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_')}';
}
