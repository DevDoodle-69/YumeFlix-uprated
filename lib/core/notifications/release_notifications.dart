import 'dart:convert';

/// Release notifications (3.4.5) — pure logic.
///
/// Honest limit, stated in Settings too: there is no YumeFlix server, so
/// there is no push. Android WorkManager wakes the app periodically
/// (we ask for every 6 hours; Android's floor is 15 minutes and the OS
/// may batch/delay further) and the check below runs against TMDB's
/// now-playing / on-the-air / Hindi discover lists. A release can
/// therefore be announced hours after it appears, never instantly.

/// Notification categories the user can toggle independently.
enum ReleaseCategory { movies, series, hindi }

/// One candidate release from TMDB metadata.
class ReleaseItem {
  const ReleaseItem({
    required this.tmdbId,
    required this.mediaType, // 'movie' | 'tv'
    required this.title,
    this.overview,
    this.posterUrl,
    this.backdropUrl,
    this.originalLanguage,
    this.releaseDate,
    this.popularity = 0,
  });

  final int tmdbId;
  final String mediaType;
  final String title;
  final String? overview;
  final String? posterUrl;
  final String? backdropUrl;
  final String? originalLanguage;
  final String? releaseDate;
  final double popularity;

  /// Stable dedup key across checks.
  String get seenKey => '$mediaType:$tmdbId';

  bool get isHindi => originalLanguage?.toLowerCase() == 'hi';

  /// Which enabled category (if any) claims this item. Hindi wins over
  /// the plain movie/series buckets so a Hindi film is announced once,
  /// under Hindi, when that category is on.
  ReleaseCategory? categoryFor(Set<ReleaseCategory> enabled) {
    if (isHindi && enabled.contains(ReleaseCategory.hindi)) {
      return ReleaseCategory.hindi;
    }
    if (mediaType == 'movie' && enabled.contains(ReleaseCategory.movies)) {
      return ReleaseCategory.movies;
    }
    if (mediaType == 'tv' && enabled.contains(ReleaseCategory.series)) {
      return ReleaseCategory.series;
    }
    // Hindi category on but movies/series off: still claim Hindi items
    // above; a non-Hindi item with its bucket off is not announced.
    return null;
  }

  /// Notification tap payload: enough to open TMDB details directly.
  String get payload => jsonEncode({
    'tmdbId': tmdbId,
    'mediaType': mediaType,
    'title': title,
    'posterUrl': posterUrl,
  });

  static ReleaseItem? fromTmdbJson(
    Map<String, dynamic> json,
    String mediaType, {
    String imageBase = 'https://image.tmdb.org/t/p/w500',
    String backdropBase = 'https://image.tmdb.org/t/p/w780',
  }) {
    final id = json['id'];
    if (id is! int) return null;
    final title = (json['title'] ?? json['name'] ?? '').toString().trim();
    if (title.isEmpty) return null;
    String? img(Object? path, String base) {
      final p = path?.toString() ?? '';
      if (p.isEmpty) return null;
      return p.startsWith('http') ? p : '$base$p';
    }

    return ReleaseItem(
      tmdbId: id,
      mediaType: mediaType,
      title: title,
      overview: (json['overview'] as String?)?.trim(),
      posterUrl: img(json['poster_path'], imageBase),
      backdropUrl: img(json['backdrop_path'], backdropBase),
      originalLanguage: json['original_language'] as String?,
      releaseDate: (json['release_date'] ?? json['first_air_date']) as String?,
      popularity: (json['popularity'] as num?)?.toDouble() ?? 0,
    );
  }
}

/// Parsed tap payload.
class ReleaseTapTarget {
  const ReleaseTapTarget({
    required this.tmdbId,
    required this.mediaType,
    this.title,
    this.posterUrl,
  });

  final int tmdbId;
  final String mediaType;
  final String? title;
  final String? posterUrl;

  static ReleaseTapTarget? parse(String? payload) {
    if (payload == null || payload.isEmpty) return null;
    try {
      final map = jsonDecode(payload);
      if (map is! Map<String, dynamic>) return null;
      final id = map['tmdbId'];
      final type = map['mediaType'];
      if (id is! int || (type != 'movie' && type != 'tv')) return null;
      return ReleaseTapTarget(
        tmdbId: id,
        mediaType: type as String,
        title: map['title'] as String?,
        posterUrl: map['posterUrl'] as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Quiet hours as minutes-from-midnight; wraps past midnight when
/// [endMinute] <= [startMinute] (e.g. 23:00–07:00). Equal start/end
/// means quiet hours are off.
class QuietHours {
  const QuietHours({this.startMinute = 23 * 60, this.endMinute = 7 * 60});

  final int startMinute;
  final int endMinute;

  bool get enabled => startMinute != endMinute;

  bool contains(DateTime now) {
    if (!enabled) return false;
    final minute = now.hour * 60 + now.minute;
    if (startMinute < endMinute) {
      return minute >= startMinute && minute < endMinute;
    }
    return minute >= startMinute || minute < endMinute;
  }

  static String label(int minute) {
    final h = (minute ~/ 60) % 24;
    final m = minute % 60;
    final suffix = h < 12 ? 'AM' : 'PM';
    final hour12 = h % 12 == 0 ? 12 : h % 12;
    return '$hour12:${m.toString().padLeft(2, '0')} $suffix';
  }
}

/// Result of one check: what to announce now, and the seen-set to store.
class ReleaseCheckOutcome {
  const ReleaseCheckOutcome({
    required this.toAnnounce,
    required this.seenKeys,
    required this.seeded,
  });

  final List<ReleaseItem> toAnnounce;

  /// Full seen set after this check (bounded, most recent kept).
  final List<String> seenKeys;

  /// True when this was the first-ever check: everything found was
  /// recorded as seen and nothing announced, so enabling the feature
  /// never spams a backlog of already-released titles.
  final bool seeded;
}

/// Cap on notifications per check — a burst of releases becomes the
/// most popular few, the rest are marked seen silently.
const int kMaxReleaseNotificationsPerCheck = 3;

/// Bound on the persisted seen set.
const int kMaxSeenReleaseKeys = 600;

/// Pure check policy: category filter, seen dedup, first-run seeding,
/// popularity order, per-check cap.
ReleaseCheckOutcome evaluateReleaseCheck({
  required List<ReleaseItem> candidates,
  required List<String> previouslySeen,
  required Set<ReleaseCategory> enabledCategories,
  int maxAnnounce = kMaxReleaseNotificationsPerCheck,
}) {
  final seen = previouslySeen.toSet();
  final firstRun = previouslySeen.isEmpty;

  // Dedup candidates themselves (same title can appear in now-playing
  // and Hindi discover).
  final byKey = <String, ReleaseItem>{};
  for (final item in candidates) {
    byKey.putIfAbsent(item.seenKey, () => item);
  }
  final eligible = byKey.values
      .where((item) => item.categoryFor(enabledCategories) != null)
      .toList();

  final fresh = eligible.where((item) => !seen.contains(item.seenKey)).toList()
    ..sort((a, b) => b.popularity.compareTo(a.popularity));

  // Everything eligible becomes seen, announced or not, so a capped
  // burst does not re-announce its tail next check.
  final nextSeen = <String>[
    ...previouslySeen,
    for (final item in eligible)
      if (!seen.contains(item.seenKey)) item.seenKey,
  ];
  final bounded = nextSeen.length > kMaxSeenReleaseKeys
      ? nextSeen.sublist(nextSeen.length - kMaxSeenReleaseKeys)
      : nextSeen;

  return ReleaseCheckOutcome(
    toAnnounce: firstRun ? const [] : fresh.take(maxAnnounce).toList(),
    seenKeys: bounded,
    seeded: firstRun,
  );
}

/// Persisted settings for the feature. Stored in SharedPreferences (not
/// the Hive settings box) because the WorkManager background isolate
/// reads them without the app's storage stack.
class ReleaseNotificationSettings {
  const ReleaseNotificationSettings({
    this.enabled = false,
    this.categories = const {
      ReleaseCategory.movies,
      ReleaseCategory.series,
      ReleaseCategory.hindi,
    },
    this.quietHours = const QuietHours(),
  });

  final bool enabled;
  final Set<ReleaseCategory> categories;
  final QuietHours quietHours;

  ReleaseNotificationSettings copyWith({
    bool? enabled,
    Set<ReleaseCategory>? categories,
    QuietHours? quietHours,
  }) {
    return ReleaseNotificationSettings(
      enabled: enabled ?? this.enabled,
      categories: categories ?? this.categories,
      quietHours: quietHours ?? this.quietHours,
    );
  }
}

/// SharedPreferences keys (single source for UI, worker and tests).
abstract final class ReleaseNotificationKeys {
  static const enabled = 'release_notif_enabled_v1';
  static const categories = 'release_notif_categories_v1';
  static const quietStart = 'release_notif_quiet_start_v1';
  static const quietEnd = 'release_notif_quiet_end_v1';
  static const seen = 'release_notif_seen_v1';

  /// Effective TMDB key mirrored from app storage at boot so the
  /// background isolate can fetch without Hive.
  static const tmdbKeyMirror = 'release_notif_tmdb_key_v1';
}
