import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'storage_service.dart';

part 'settings_repository.g.dart';

@Riverpod(keepAlive: true)
SettingsRepository settingsRepository(Ref ref) {
  return SettingsRepository(ref.watch(storageServiceProvider));
}

class SettingsRepository {
  final StorageService _storageService;

  SettingsRepository(this._storageService);

  Future<void> saveThemeMode(String mode) async {
    await _storageService.saveThemeMode(mode);
  }

  String? getThemeMode() {
    return _storageService.getThemeMode();
  }

  Future<void> setSidebarExpanded(bool expanded) async {
    await _storageService.setSidebarExpanded(expanded);
  }

  bool? getSidebarExpanded() {
    return _storageService.getSidebarExpanded();
  }

  Future<void> setFullScreenMode(bool enabled) async {
    await _storageService.setFullScreenMode(enabled);
  }

  bool? getFullScreenMode() {
    return _storageService.getFullScreenMode();
  }

  Future<void> setDefaultHomeScreen(String path) async {
    await _storageService.setDefaultHomeScreen(path);
  }

  String getDefaultHomeScreen() {
    return _storageService.getDefaultHomeScreen();
  }

  Future<void> setDownloadDirectory(String? path) =>
      _storageService.setDownloadDirectory(path);

  String? getDownloadDirectory() => _storageService.getDownloadDirectory();

  Future<void> setDownloadConcurrency(int value) =>
      _storageService.setDownloadConcurrency(value);

  int getDownloadConcurrency() => _storageService.getDownloadConcurrency();

  Future<void> setDownloadChunks(int value) =>
      _storageService.setDownloadChunks(value);

  int getDownloadChunks() => _storageService.getDownloadChunks();

  /// User-supplied TMDB API key. Empty string means "not set" — callers fall
  /// back to the compile-time `--dart-define=TMDB_API_KEY` value.
  static const String kTmdbApiKey = 'tmdb_api_key';

  Future<void> setTmdbApiKey(String value) =>
      _storageService.setString(kTmdbApiKey, value.isEmpty ? null : value);

  String getTmdbApiKey() => _storageService.getString(kTmdbApiKey) ?? '';

  Future<void> setTitlePosition(String position) async {
    await _storageService.setTitlePosition(position);
  }

  String getTitlePosition() {
    return _storageService.getTitlePosition();
  }

  Future<void> setDevLoadAssets(bool enabled) async {
    await _storageService.setDevLoadAssets(enabled);
  }

  bool getDevLoadAssets() {
    return _storageService.getDevLoadAssets();
  }

  Future<void> setActiveProviderId(
    String? id, {
    bool isAutomatic = false,
    String? name,
  }) => _storageService.setActiveProviderId(
    id,
    isAutomatic: isAutomatic,
    name: name,
  );

  String? get cachedActiveProviderName =>
      _storageService.cachedActiveProviderName;

  bool get activeProviderSelectionIsAutomatic =>
      _storageService.activeProviderSelectionIsAutomatic;

  String? getActiveProviderId() {
    return _storageService.getActiveProviderId();
  }

  bool hasActiveProviderSelection() =>
      _storageService.hasActiveProviderSelection();

  Future<void> setCustomBaseUrl(String packageName, String? url) =>
      _storageService.setCustomBaseUrl(packageName, url);

  String? getCustomBaseUrl(String packageName) =>
      _storageService.getCustomBaseUrl(packageName);

  Future<void> setLanguage(String lang) async {
    await _storageService.setLanguage(lang);
  }

  /// `null` when the user has never chosen a language - see
  /// [StorageService.getLanguage].
  String? getLanguage() {
    return _storageService.getLanguage();
  }

  Future<void> setExploreLanguage(String lang) async {
    await _storageService.setExploreLanguage(lang);
  }

  String getExploreLanguage() {
    return _storageService.getExploreLanguage();
  }

  Future<void> setPreferredAudioLanguage(String language) =>
      _storageService.setPreferredAudioLanguage(language);

  String getPreferredAudioLanguage() =>
      _storageService.getPreferredAudioLanguage();

  Future<void> setPreferredSubtitleLanguage(String language) =>
      _storageService.setPreferredSubtitleLanguage(language);

  String getPreferredSubtitleLanguage() =>
      _storageService.getPreferredSubtitleLanguage();

  Future<void> setDataSaverEnabled(bool enabled) =>
      _storageService.setDataSaverEnabled(enabled);

  bool isDataSaverEnabled() => _storageService.isDataSaverEnabled();

  Future<void> setDataSaverCap(String cap) =>
      _storageService.setDataSaverCap(cap);

  String getDataSaverCap() => _storageService.getDataSaverCap();

  /// Per-series playback preferences (speed + audio/subtitle track),
  /// stored as one JSON string per series key. See
  /// `features/player/domain/series_playback_prefs.dart`.
  String? getSeriesPlaybackPrefsJson(String seriesKey) =>
      _storageService.getString('series_playback_prefs_$seriesKey');

  Future<void> setSeriesPlaybackPrefsJson(String seriesKey, String? json) =>
      _storageService.setString('series_playback_prefs_$seriesKey', json);

  Future<void> setWinterThemeMode(String mode) =>
      _storageService.setWinterThemeMode(mode);

  String getWinterThemeMode() => _storageService.getWinterThemeMode();

  Future<void> setWatchHistoryEnabled(bool enabled) async {
    await _storageService.setWatchHistoryEnabled(enabled);
  }

  bool isWatchHistoryEnabled() {
    return _storageService.isWatchHistoryEnabled();
  }

  Future<void> setSearchHistory(List<String> queries) async {
    await _storageService.setSearchHistory(queries);
  }

  List<String> getSearchHistory() {
    return _storageService.getSearchHistory();
  }

  Future<void> setAlwaysOnTop(bool enabled) async {
    await _storageService.setAlwaysOnTop(enabled);
  }

  bool isAlwaysOnTop() {
    return _storageService.isAlwaysOnTop();
  }

  Future<void> setGithubProxyEnabled(bool enabled) async {
    await _storageService.setGithubProxyEnabled(enabled);
  }

  bool isGithubProxyEnabled() {
    return _storageService.isGithubProxyEnabled();
  }

  Future<void> setIntroDbIntegrationEnabled(bool enabled) async {
    await _storageService.setIntroDbIntegrationEnabled(enabled);
  }

  bool isIntroDbIntegrationEnabled() {
    return _storageService.isIntroDbIntegrationEnabled();
  }

  Future<void> setAnimeSkipIntegrationEnabled(bool enabled) async {
    await _storageService.setAnimeSkipIntegrationEnabled(enabled);
  }

  bool isAnimeSkipIntegrationEnabled() {
    return _storageService.isAnimeSkipIntegrationEnabled();
  }

  Future<void> setPlayerSetting(String key, dynamic value) async {
    await _storageService.setPlayerSetting(key, value);
  }

  T? getPlayerSetting<T>(String key, {T? defaultValue}) {
    return _storageService.getPlayerSetting<T>(key, defaultValue: defaultValue);
  }

  Future<void> clearPreferences({bool keepRepos = true}) async {
    await _storageService.clearPreferences(keepRepos: keepRepos);
  }

  Future<void> deleteAllData() async {
    await _storageService.deleteAllData();
  }

  Future<int> computeImageVideoCacheBytes() =>
      _storageService.computeImageVideoCacheBytes();

  Future<void> clearImageVideoCache() => _storageService.clearImageVideoCache();
}
