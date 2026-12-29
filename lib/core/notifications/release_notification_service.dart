import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../config/tmdb_config.dart';
import 'new_year_notification.dart';
import 'release_notifications.dart';

/// Release notifications (3.4.5): local notifications + a periodic
/// WorkManager check against TMDB new-release lists.
///
/// Honest limits (also in Settings copy): no server, so no push.
/// WorkManager is asked for every [checkInterval]; Android's floor is
/// 15 minutes and the OS may batch or delay runs to save battery, so a
/// release is announced at the next check, not the moment it drops.
/// Android only — desktop/TV builds no-op (TVs have no notification
/// shade worth waking for, and the plugins target phones).
class ReleaseNotificationService {
  ReleaseNotificationService._();

  static final ReleaseNotificationService instance =
      ReleaseNotificationService._();

  static const String _uniqueTaskName = 'yumeflix-release-check';
  static const String _taskName = 'releaseCheck';
  static const String _channelId = 'new_releases';
  static const Duration checkInterval = Duration(hours: 6);

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  Future<void>? _initializing;

  /// Set by the app shell once the router exists; receives tap payloads
  /// (including the cold-start launch payload, replayed on assignment).
  void Function(ReleaseTapTarget target)? _onTap;
  ReleaseTapTarget? _pendingTap;

  /// App-update notification tap (payload `app_update:<version>`).
  void Function(String version)? _onUpdateTap;
  String? _pendingUpdateTap;

  set onUpdateTap(void Function(String version)? handler) {
    _onUpdateTap = handler;
    final pending = _pendingUpdateTap;
    if (handler != null && pending != null) {
      _pendingUpdateTap = null;
      handler(pending);
    }
  }

  set onTap(void Function(ReleaseTapTarget target)? handler) {
    _onTap = handler;
    final pending = _pendingTap;
    if (handler != null && pending != null) {
      _pendingTap = null;
      handler(pending);
    }
  }

  bool get _supported => !kIsWeb && Platform.isAndroid;

  Future<void> initialize() async {
    if (!_supported || _initialized) return;
    final active = _initializing;
    if (active != null) return active;
    final future = _initialize();
    _initializing = future;
    try {
      await future;
    } finally {
      if (identical(_initializing, future)) _initializing = null;
    }
  }

  Future<void> _initialize() async {
    _initialized = true;
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    );
    await _plugin.initialize(
      settings,
      onDidReceiveNotificationResponse: (response) =>
          _handlePayload(response.payload),
    );
    // Cold start from a notification tap.
    final launch = await _plugin.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp ?? false) {
      _handlePayload(launch!.notificationResponse?.payload);
    }
    await Workmanager().initialize(releaseCheckCallbackDispatcher);
    // Re-assert the schedule if the feature is on (covers reinstall /
    // OS clearing work). ExistingPeriodicWorkPolicy.keep makes this a
    // no-op when already scheduled.
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(ReleaseNotificationKeys.enabled) ?? false) {
      await _registerPeriodic();
    }
    await _maybeNewYearNotification(prefs);
  }

  /// Happy New Year (3.5.16): Jan 1 only, notification only — no
  /// popup. Five messages rotate yearly with a dynamic year.
  Future<void> _maybeNewYearNotification(SharedPreferences prefs) async {
    final now = DateTime.now();
    if (!isNewYearDay(now)) return;
    const key = 'new_year_notification_year';
    if (prefs.getInt(key) == now.year) return;
    if (!await permissionGranted()) {
      if (!await requestPermission()) return;
    }
    final body = newYearMessageForYear(now.year);
    await _plugin.show(
      20270101,
      newYearTitleForYear(now.year),
      body,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          'new_year',
          'New Year wishes',
          channelDescription: 'A Happy New Year wish on Jan 1',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
        ),
      ),
    );
    await prefs.setInt(key, now.year);
  }

  void _handlePayload(String? payload) {
    if (payload != null && payload.startsWith('app_update:')) {
      final version = payload.substring('app_update:'.length);
      final handler = _onUpdateTap;
      if (handler == null) {
        _pendingUpdateTap = version;
      } else {
        handler(version);
      }
      return;
    }
    final target = ReleaseTapTarget.parse(payload);
    if (target == null) return;
    final handler = _onTap;
    if (handler == null) {
      _pendingTap = target;
    } else {
      handler(target);
    }
  }

  /// System notification for a newly detected app update (3.5.19).
  /// Requests permission when needed; returns false when it cannot
  /// show (unsupported / permission denied) so the caller can retry
  /// on a later check instead of marking the version notified.
  /// Dedup per version is the caller's job (UpdateStore).
  Future<bool> showAppUpdateNotification({
    required String version,
    required bool forced,
  }) async {
    if (!_supported) return false;
    try {
      await initialize();
      if (!await permissionGranted()) {
        if (!await requestPermission()) return false;
      }
      await _plugin.show(
        351900,
        forced
            ? 'YumeFlix $version — update required'
            : 'YumeFlix $version is available',
        forced
            ? 'This update is required. Tap to update now.'
            : 'A new version is ready. Tap to update.',
        const NotificationDetails(
          android: AndroidNotificationDetails(
            'app_updates',
            'App updates',
            channelDescription: 'New YumeFlix version available',
            importance: Importance.high,
            priority: Priority.high,
          ),
        ),
        payload: 'app_update:$version',
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Android 13+ runtime permission. Returns true when notifications
  /// may be shown (pre-13 always true). Never throws.
  Future<bool> requestPermission() async {
    if (!_supported) return false;
    try {
      final android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      final granted = await android?.requestNotificationsPermission();
      return granted ?? true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> permissionGranted() async {
    if (!_supported) return false;
    try {
      final android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      return await android?.areNotificationsEnabled() ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<ReleaseNotificationSettings> loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    return settingsFromPrefs(prefs);
  }

  static ReleaseNotificationSettings settingsFromPrefs(
    SharedPreferences prefs,
  ) {
    final stored = prefs.getStringList(ReleaseNotificationKeys.categories);
    final categories = stored == null
        ? ReleaseCategory.values.toSet()
        : stored
              .map(
                (name) => ReleaseCategory.values
                    .where((c) => c.name == name)
                    .firstOrNull,
              )
              .whereType<ReleaseCategory>()
              .toSet();
    return ReleaseNotificationSettings(
      enabled: prefs.getBool(ReleaseNotificationKeys.enabled) ?? false,
      categories: categories,
      quietHours: QuietHours(
        startMinute:
            prefs.getInt(ReleaseNotificationKeys.quietStart) ?? 23 * 60,
        endMinute: prefs.getInt(ReleaseNotificationKeys.quietEnd) ?? 7 * 60,
      ),
    );
  }

  /// Persists settings and applies the schedule change. Enabling also
  /// mirrors the effective TMDB key for the background isolate and
  /// runs one immediate check (which seeds seen IDs silently on first
  /// enable, so no backlog spam).
  Future<void> saveSettings(ReleaseNotificationSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(ReleaseNotificationKeys.enabled, settings.enabled);
    await prefs.setStringList(
      ReleaseNotificationKeys.categories,
      settings.categories.map((c) => c.name).toList(),
    );
    await prefs.setInt(
      ReleaseNotificationKeys.quietStart,
      settings.quietHours.startMinute,
    );
    await prefs.setInt(
      ReleaseNotificationKeys.quietEnd,
      settings.quietHours.endMinute,
    );
    if (!_supported) return;
    if (settings.enabled) {
      await mirrorTmdbKey();
      await _registerPeriodic();
      unawaited(runReleaseCheck());
    } else {
      await Workmanager().cancelByUniqueName(_uniqueTaskName);
    }
  }

  /// The background isolate cannot read the Hive settings box, so the
  /// effective TMDB key (Settings / Nuvio / build-time) is mirrored
  /// into SharedPreferences at boot and on enable.
  Future<void> mirrorTmdbKey() async {
    try {
      final key = TmdbConfig.apiKey.trim();
      if (key.isEmpty) return;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(ReleaseNotificationKeys.tmdbKeyMirror, key);
    } catch (_) {}
  }

  Future<void> _registerPeriodic() {
    return Workmanager().registerPeriodicTask(
      _uniqueTaskName,
      _taskName,
      frequency: checkInterval,
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: const Duration(minutes: 30),
    );
  }

  /// Shows one release notification: cover image (big picture +
  /// large-icon thumbnail), description, tap payload → details.
  /// Image download failure degrades to a text notification.
  Future<void> showRelease(ReleaseItem item) async {
    final category = item.isHindi
        ? 'New Hindi release'
        : item.mediaType == 'tv'
        ? 'New series'
        : 'New movie';
    final body = (item.overview?.isNotEmpty ?? false)
        ? item.overview!
        : category;

    ByteArrayAndroidBitmap? bigPicture;
    ByteArrayAndroidBitmap? largeIcon;
    final heroUrl = item.backdropUrl ?? item.posterUrl;
    if (heroUrl != null) {
      final bytes = await _downloadImage(heroUrl);
      if (bytes != null) bigPicture = ByteArrayAndroidBitmap(bytes);
    }
    if (item.posterUrl != null && item.posterUrl != heroUrl) {
      final bytes = await _downloadImage(item.posterUrl!);
      if (bytes != null) largeIcon = ByteArrayAndroidBitmap(bytes);
    }

    final details = AndroidNotificationDetails(
      _channelId,
      'New releases',
      channelDescription: 'New movies and series as they release',
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
      largeIcon: largeIcon ?? bigPicture,
      styleInformation: bigPicture != null
          ? BigPictureStyleInformation(
              bigPicture,
              largeIcon: largeIcon,
              contentTitle: item.title,
              summaryText: body,
            )
          : BigTextStyleInformation(body, contentTitle: item.title),
    );
    await _plugin.show(
      // Stable per title (FNV-1a; String.hashCode is not stable
      // across isolates/runs): re-announcing replaces, never stacks.
      stableNotificationId(item.seenKey),
      item.title,
      body,
      NotificationDetails(android: details),
      payload: item.payload,
    );
  }

  Future<Uint8List?> _downloadImage(String url) async {
    try {
      final response = await http
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return null;
      final bytes = response.bodyBytes;
      // Notification bitmaps cross a binder transaction; keep them sane.
      if (bytes.isEmpty || bytes.length > 2 * 1024 * 1024) return null;
      return bytes;
    } catch (_) {
      return null;
    }
  }
}

/// WorkManager entry point. Must stay top-level with the entry-point
/// pragma so the background isolate can find it after tree-shaking.
@pragma('vm:entry-point')
void releaseCheckCallbackDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    try {
      await runReleaseCheck();
      return true;
    } catch (_) {
      return false;
    }
  });
}

/// One check, shared by the periodic worker and the immediate
/// on-enable run. Safe to call in the main isolate too.
Future<void> runReleaseCheck({DateTime? now}) async {
  final prefs = await SharedPreferences.getInstance();
  final settings = ReleaseNotificationService.settingsFromPrefs(prefs);
  if (!settings.enabled || settings.categories.isEmpty) return;

  // Quiet hours defer the whole check without marking anything seen,
  // so releases found later still announce after quiet hours end.
  if (settings.quietHours.contains(now ?? DateTime.now())) return;

  final apiKey = _effectiveTmdbKey(prefs);
  if (apiKey.isEmpty) return;

  final candidates = await _fetchCandidates(apiKey, settings.categories);
  if (candidates.isEmpty) return;

  // Permission revoked: defer without marking seen, so releases
  // still announce if the user re-grants.
  final service = ReleaseNotificationService.instance;
  await service.initialize();
  if (!await service.permissionGranted()) return;

  final outcome = evaluateReleaseCheck(
    candidates: candidates,
    previouslySeen: prefs.getStringList(ReleaseNotificationKeys.seen) ?? [],
    enabledCategories: settings.categories,
  );
  await prefs.setStringList(ReleaseNotificationKeys.seen, outcome.seenKeys);

  if (outcome.toAnnounce.isEmpty) return;
  for (final item in outcome.toAnnounce) {
    await service.showRelease(item);
  }
}

String _effectiveTmdbKey(SharedPreferences prefs) {
  final mirrored = prefs.getString(ReleaseNotificationKeys.tmdbKeyMirror);
  if (mirrored != null && mirrored.trim().isNotEmpty) return mirrored.trim();
  final nuvio = prefs.getString('nuvio_tmdb_api_key');
  if (nuvio != null && nuvio.trim().isNotEmpty) return nuvio.trim();
  return TmdbConfig.buildTimeApiKey.trim();
}

Future<List<ReleaseItem>> _fetchCandidates(
  String apiKey,
  Set<ReleaseCategory> categories,
) async {
  final today = DateTime.now();
  String date(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  final recentFrom = date(today.subtract(const Duration(days: 45)));

  final requests = <(String, String, Map<String, String>)>[
    if (categories.contains(ReleaseCategory.movies))
      ('/movie/now_playing', 'movie', const {}),
    if (categories.contains(ReleaseCategory.series))
      ('/tv/on_the_air', 'tv', const {}),
    if (categories.contains(ReleaseCategory.hindi)) ...[
      (
        '/discover/movie',
        'movie',
        {
          'with_original_language': 'hi',
          'sort_by': 'primary_release_date.desc',
          'primary_release_date.gte': recentFrom,
          'primary_release_date.lte': date(today),
        },
      ),
      (
        '/discover/tv',
        'tv',
        {
          'with_original_language': 'hi',
          'sort_by': 'first_air_date.desc',
          'first_air_date.gte': recentFrom,
          'first_air_date.lte': date(today),
        },
      ),
    ],
  ];

  final items = <ReleaseItem>[];
  await Future.wait([
    for (final (path, mediaType, extra) in requests)
      () async {
        try {
          final uri = Uri.parse('${TmdbConfig.baseUrl}$path').replace(
            queryParameters: {
              'api_key': apiKey,
              'language': 'en-US',
              'page': '1',
              ...extra,
            },
          );
          final response = await http
              .get(uri)
              .timeout(const Duration(seconds: 20));
          if (response.statusCode != 200) return;
          final decoded = _decodeResults(response.body);
          for (final json in decoded) {
            final item = ReleaseItem.fromTmdbJson(json, mediaType);
            if (item != null) items.add(item);
          }
        } catch (_) {
          // One list failing must not sink the others.
        }
      }(),
  ]);
  return items;
}

List<Map<String, dynamic>> _decodeResults(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map<String, dynamic> && decoded['results'] is List) {
      return (decoded['results'] as List)
          .whereType<Map<String, dynamic>>()
          .toList();
    }
  } catch (_) {}
  return const [];
}

/// FNV-1a 31-bit notification id, stable across isolates and runs.
int stableNotificationId(String key) {
  var hash = 0x811c9dc5;
  for (final unit in key.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash & 0x7fffffff;
}
