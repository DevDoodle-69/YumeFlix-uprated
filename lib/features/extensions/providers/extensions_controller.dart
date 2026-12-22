import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/extensions/models/extension_plugin.dart';
import '../../../../core/extensions/models/extension_repository.dart';
import '../../../../core/extensions/extension_manager.dart';
import '../../../../core/extensions/providers.dart';
import '../../../../core/extensions/services/repository_service.dart';
import '../../../core/storage/settings_repository.dart';

part 'extensions_controller.g.dart';

/// Whether the device is on a connection the user pays for by the byte.
///
/// A `Provider` holding a function rather than a `FutureProvider` so a test can
/// pin the answer with no platform channel and no cached async value, and so
/// each call asks afresh - a laptop moves between Wi-Fi and a phone hotspot
/// inside one app session.
final meteredConnectionProvider = Provider<Future<bool> Function()>(
  (ref) => isMeteredConnection,
);

/// Deliberately answers "no" unless the platform positively says cellular.
///
/// Wi-Fi or Ethernet anywhere in the list settles it: an Android phone
/// tethering over Wi-Fi still reports `wifi`, and a wired desktop must never be
/// mistaken for a phone on a data plan. `vpn` and `other` - all iOS and macOS
/// report while a VPN is up - say nothing about the transport underneath, and a
/// plugin failure must not become a permanent block on ever checking again.
Future<bool> isMeteredConnection() async {
  try {
    final results = await Connectivity().checkConnectivity();
    if (results.contains(ConnectivityResult.wifi) ||
        results.contains(ConnectivityResult.ethernet)) {
      return false;
    }
    return results.contains(ConnectivityResult.mobile) ||
        results.contains(ConnectivityResult.satellite);
  } catch (_) {
    return false;
  }
}

// State for the Extensions Screen (Sealed Class Hierarchy)
sealed class ExtensionsState {
  final List<ExtensionPlugin> installedPlugins;
  final List<ExtensionRepository> repositories;
  final Map<String, List<ExtensionPlugin>> availablePlugins; // Key: Repo URL
  final Map<String, ExtensionPlugin> availableUpdates; // Key: PackageID
  final Set<String> installingPlugins; // Key: PackageName

  const ExtensionsState({
    this.installedPlugins = const [],
    this.repositories = const [],
    this.availablePlugins = const {},
    this.availableUpdates = const {},
    this.installingPlugins = const {},
  });
}

final class ExtensionsLoading extends ExtensionsState {
  const ExtensionsLoading({
    super.installedPlugins,
    super.repositories,
    super.availablePlugins,
    super.availableUpdates,
    super.installingPlugins,
  });
}

final class ExtensionsSuccess extends ExtensionsState {
  const ExtensionsSuccess({
    required super.installedPlugins,
    required super.repositories,
    required super.availablePlugins,
    required super.availableUpdates,
    super.installingPlugins,
  });
}

final class ExtensionsError extends ExtensionsState {
  final String message;

  const ExtensionsError(
    this.message, {
    super.installedPlugins,
    super.repositories,
    super.availablePlugins,
    super.availableUpdates,
    super.installingPlugins,
  });
}

/// Phase of a single-plugin install, for live progress UI (first-run setup).
enum PluginInstallPhase { downloading, installing }

/// Outcome of one plugin install. Returned, never thrown, so a caller
/// installing many plugins (first-run setup) can fail one row and keep
/// going instead of losing the whole batch to one bad download.
class PluginInstallResult {
  const PluginInstallResult({
    required this.success,
    this.plugin,
    this.installedPlugin,
    this.error,
  });

  final bool success;

  /// The plugin that was asked for, when known.
  final ExtensionPlugin? plugin;

  /// The plugin as installed on disk (manifest from the `.sky`/assets),
  /// when the install got that far.
  final ExtensionPlugin? installedPlugin;

  /// Short, user-safe failure reason when [success] is false.
  final String? error;
}

/// One loaded (or placeholder) repository plus its plugins.
typedef _RepoEntry = ({
  ExtensionRepository repo,
  List<ExtensionPlugin> plugins,
  bool reachable,
});

@Riverpod(keepAlive: true)
class ExtensionsController extends _$ExtensionsController {
  /// SharedPreferences key holding the repository URLs the user has added.
  static const String repoUrlsKey = 'extension_repo_urls';

  /// Whether the default repository has already been seeded once.
  ///
  /// Seeding is a fresh-install act, not a standing rule: once seeded (or
  /// once any repository exists), a user who removes every repository
  /// must not have the default silently re-added on the next launch.
  static const String defaultRepoSeededKey = 'extension_default_repo_seeded_v1';

  /// Branded manual-entry alias; resolves to [defaultRepositoryUrl].
  static const String defaultRepositoryAlias = DefaultRepository.alias;

  /// Legacy shortcode; kept for persisted-entry migration and the
  /// fresh-vs-upgrade check. It no longer reaches a shortener.
  static const String defaultRepositoryShortcode = DefaultRepository.shortcode;

  /// Direct default-repository manifest URL — the primary address for
  /// seeding, first-run discovery, and manual alias entry. No shortener
  /// is involved anywhere in the default path.
  static const String defaultRepositoryUrl = DefaultRepository.directUrl;

  /// SharedPreferences key holding when [autoCheckForUpdates] last completed,
  /// as milliseconds since epoch.
  static const String lastAutoCheckKey = 'extensions_last_update_check';

  /// How long after a completed background check the next launch may run one.
  ///
  /// Matches `NuvioRepository.autoUpdateInterval`, and for the same reason: a
  /// cold start is not evidence that a repository moved, and someone who opens
  /// the app six times a day does not want six rounds of manifest fetches.
  static const Duration autoCheckInterval = Duration(hours: 6);

  Future<void>? _initFuture;

  @override
  ExtensionsState build() {
    return const ExtensionsLoading();
  }

  /// Call once (e.g. from Extensions screen or app startup) to load plugins and repos.
  ///
  /// Concurrent callers share the in-flight future instead of returning
  /// early: first-run setup installs plugins while startup init may still
  /// be fetching repositories, and it must be able to wait for init to land
  /// before refreshing state, or init's older snapshot would overwrite the
  /// just-installed plugins in state.
  Future<void> ensureInitialized() => _initFuture ??= _init();

  Future<void> _init() async {
    state = ExtensionsLoading(
      installedPlugins: state.installedPlugins,
      repositories: state.repositories,
      availablePlugins: state.availablePlugins,
      availableUpdates: state.availableUpdates,
      installingPlugins: state.installingPlugins,
    );
    try {
      final storageService = ref.read(pluginStorageServiceProvider);
      final repositoryService = ref.read(repositoryServiceProvider);

      // 1. Load Installed Plugins
      final plugins = await storageService.listInstalledPlugins();
      if (ref.read(settingsRepositoryProvider).getDevLoadAssets()) {
        final assetPlugins = await _loadAssetPlugins();
        plugins.addAll(assetPlugins);
      }

      // 2. Seed / migrate persisted repository URLs BEFORE any fetch.
      //
      // Fresh install: the default repository (direct URL, no shortener)
      // is persisted immediately, so it exists in Settings > Repositories
      // even when the first launch is offline and every fetch fails.
      // Previously seeding went through addRepository(shortcode), which
      // persisted only after a successful fetch through cutt.ly — offline,
      // nothing was ever saved and the tab stayed empty forever.
      // Legacy persisted forms (`universe`, `yumeflix`, the short link)
      // migrate to the direct URL here too.
      final prefs = await SharedPreferences.getInstance();
      final urls = await _seedAndCanonicalizeRepoUrls(prefs);

      // 3. Load Repositories.
      //
      // One repository per future rather than a serial loop: the manifest and
      // its plugin lists are independent per repo, and a user with five
      // repositories used to wait for five round trips end to end - on the
      // Extensions screen that is five spinner-seconds they watch.
      // Container (mega) repositories expand to their leaf repositories;
      // unreachable ones stay as honest placeholder entries instead of
      // vanishing, so the tab is never empty while a repo is persisted
      // and Retry/remove keep working.
      final fetched = await Future.wait(
        urls.map((url) => _loadRepoExpanded(url, repositoryService)),
      );

      final repos = <ExtensionRepository>[];
      final available = <String, List<ExtensionPlugin>>{};
      final persistedUrls = <String>[];
      // Rebuilt in the persisted order, which Future.wait preserves, so the
      // list the user sees does not reshuffle itself by network latency.
      for (var i = 0; i < fetched.length; i++) {
        final result = fetched[i];
        for (final entry in result.entries) {
          if (repos.any((r) => r.url == entry.repo.url)) continue;
          repos.add(entry.repo);
          available[entry.repo.url] = entry.plugins;
        }
        // A successfully expanded container is replaced in persistence by
        // its leaves (so removing a leaf sticks); an unreachable repo
        // keeps its own URL persisted for the next attempt.
        for (final leafUrl in result.persistedUrls) {
          if (!persistedUrls.contains(leafUrl)) persistedUrls.add(leafUrl);
        }
      }
      if (!_sameStringList(persistedUrls, urls)) {
        await prefs.setStringList(repoUrlsKey, persistedUrls);
      }

      // 4. Set Final State Once. Downloading and installing the default
      // repository's plugins is first-run setup's job
      // (lib/features/first_run/); this init path stays load-only so
      // startup never blocks on plugin downloads.
      state = ExtensionsSuccess(
        installedPlugins: plugins,
        repositories: repos,
        availablePlugins: available,
        availableUpdates: state.availableUpdates,
        installingPlugins: state.installingPlugins,
      );
    } catch (e) {
      if (kDebugMode) debugPrint('Extensions init failed: $e');
      state = ExtensionsError(
        _friendlyError(
          e,
          fallback:
              'Could not load your plugins and repositories. '
              'Check your connection and try again.',
        ),
        installedPlugins: state.installedPlugins,
        repositories: state.repositories,
        availablePlugins: state.availablePlugins,
        availableUpdates: state.availableUpdates,
        installingPlugins: state.installingPlugins,
      );
    }
  }

  /// Persists the default repository on a fresh install and canonicalises
  /// legacy persisted forms to the direct URL. Returns the URL list to
  /// load. Never touches the network, so it works fully offline.
  Future<List<String>> _seedAndCanonicalizeRepoUrls(
    SharedPreferences prefs,
  ) async {
    final stored = prefs.getStringList(repoUrlsKey) ?? const <String>[];
    final seeded = prefs.getBool(defaultRepoSeededKey) ?? false;

    final urls = <String>[];
    for (final entry in stored) {
      final canonical = DefaultRepository.canonicalUrl(entry) ?? entry.trim();
      if (canonical.isNotEmpty && !urls.contains(canonical)) {
        urls.add(canonical);
      }
    }

    if (urls.isEmpty && !seeded) {
      // Fresh install: seed the default repository now, fetch or no fetch.
      urls.add(defaultRepositoryUrl);
    }
    if (!seeded) {
      // Seed exactly once. An install that already has repositories is
      // not fresh; marking it seeded stops a later "removed everything"
      // from being mistaken for a fresh install.
      await prefs.setBool(defaultRepoSeededKey, true);
    }
    if (!_sameStringList(urls, stored)) {
      await prefs.setStringList(repoUrlsKey, urls);
    }
    return urls;
  }

  /// Ensures the default repository is persisted (and visible as a
  /// placeholder entry) without any network call.
  ///
  /// First-run setup calls this when it ends offline: the repository must
  /// exist in Settings > Repositories for manual retry even though
  /// discovery never reached it. No-op when any repository is already
  /// persisted/loaded or the default was seeded and deliberately removed.
  Future<void> seedDefaultRepository() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getStringList(repoUrlsKey) ?? const <String>[];
      final seeded = prefs.getBool(defaultRepoSeededKey) ?? false;
      if (stored.isNotEmpty) {
        if (!seeded) await prefs.setBool(defaultRepoSeededKey, true);
        return;
      }
      if (seeded) return; // Removed on purpose; do not resurrect.
      await prefs.setStringList(repoUrlsKey, [defaultRepositoryUrl]);
      await prefs.setBool(defaultRepoSeededKey, true);
      if (state.repositories.isEmpty) {
        final placeholder = _placeholderRepository(defaultRepositoryUrl);
        state = ExtensionsSuccess(
          installedPlugins: state.installedPlugins,
          repositories: [placeholder],
          availablePlugins: {
            ...state.availablePlugins,
            placeholder.url: const [],
          },
          availableUpdates: state.availableUpdates,
          installingPlugins: state.installingPlugins,
        );
      }
    } catch (e) {
      if (kDebugMode) debugPrint('seedDefaultRepository failed: $e');
    }
  }

  /// Fetches one persisted repository, expanding containers to their
  /// leaves. Never throws and never returns empty entries: an
  /// unreachable/malformed repository becomes a placeholder entry that
  /// keeps its persisted URL, so it stays visible, removable, and
  /// retryable instead of silently disappearing. A bad repository must
  /// not take the others down with it, which is why the catch is here
  /// rather than around [Future.wait].
  Future<({List<_RepoEntry> entries, List<String> persistedUrls})>
  _loadRepoExpanded(String url, RepositoryService repositoryService) async {
    final canonical = DefaultRepository.canonicalUrl(url) ?? url;
    try {
      final entries = await _fetchExpanded(
        canonical,
        repositoryService,
        visited: <String>{},
        depth: 0,
      );
      if (entries.isEmpty) {
        return (
          entries: [_placeholderEntry(canonical)],
          persistedUrls: [canonical],
        );
      }
      return (
        entries: entries,
        persistedUrls: [for (final e in entries) e.repo.url],
      );
    } catch (e) {
      if (kDebugMode) debugPrint('Failed to load persisted repo $url: $e');
      return (
        entries: [_placeholderEntry(canonical, error: e)],
        persistedUrls: [canonical],
      );
    }
  }

  /// Recursive container expansion shared by init-load and manual add.
  ///
  /// A pure container (included repos, no plugin lists of its own — the
  /// default mega repository is one) contributes its leaves, not itself.
  /// A leaf contributes itself plus its plugins. Sub-repository failures
  /// become placeholder leaves; only a top-level failure throws (as a
  /// friendly [RepositoryException]) so manual add can report it.
  Future<List<_RepoEntry>> _fetchExpanded(
    String url,
    RepositoryService repositoryService, {
    required Set<String> visited,
    required int depth,
  }) async {
    final canonical = DefaultRepository.canonicalUrl(url) ?? url;
    if (!visited.add(canonical)) return const [];
    final repo = await repositoryService.fetchRepository(canonical);
    if (repo == null) {
      throw const RepositoryException(
        RepositoryErrorCategory.invalid,
        "That link doesn't point to a valid plugin repository.",
      );
    }

    if (repo.includedRepos.isNotEmpty && depth < 3) {
      final entries = <_RepoEntry>[];
      for (final subUrl in repo.includedRepos) {
        try {
          entries.addAll(
            await _fetchExpanded(
              subUrl,
              repositoryService,
              visited: visited,
              depth: depth + 1,
            ),
          );
        } catch (e) {
          if (kDebugMode) {
            debugPrint('Failed to load included repo $subUrl: $e');
          }
          final subCanonical = DefaultRepository.canonicalUrl(subUrl) ?? subUrl;
          if (!entries.any((entry) => entry.repo.url == subCanonical)) {
            entries.add(_placeholderEntry(subCanonical, error: e));
          }
        }
      }
      // Pure container: leaves only. A repo with its own plugin lists
      // AND included repos is rejected by manifest validation, so this
      // branch is the only container shape that reaches here.
      if (repo.pluginLists.isEmpty) return entries;
      final detailed = await repositoryService.getRepoPluginsDetailed(repo);
      return [
        (repo: repo, plugins: detailed.plugins, reachable: true),
        ...entries,
      ];
    }

    final detailed = await repositoryService.getRepoPluginsDetailed(repo);
    return [(repo: repo, plugins: detailed.plugins, reachable: true)];
  }

  _RepoEntry _placeholderEntry(String url, {Object? error}) {
    return (
      repo: _placeholderRepository(url, error: error),
      plugins: const <ExtensionPlugin>[],
      reachable: false,
    );
  }

  /// Honest stand-in for a persisted repository that could not be
  /// fetched yet. The default repository uses its real manifest name;
  /// anything else is named from its URL. The description says plainly
  /// that it has not loaded, so a 0-plugin placeholder is never mistaken
  /// for an empty-but-working repository.
  ExtensionRepository _placeholderRepository(String url, {Object? error}) {
    final isDefault = DefaultRepository.isDefaultInput(url);
    final reason = error is RepositoryException
        ? switch (error.category) {
            RepositoryErrorCategory.offline =>
              'Could not be reached yet. '
                  'It will load when you are back online.',
            RepositoryErrorCategory.timeout =>
              'Took too long to load. '
                  'Check your connection and try again.',
            RepositoryErrorCategory.notFound =>
              'Could not be found. Check the link, or remove it.',
            RepositoryErrorCategory.server =>
              'Its server is having trouble right now. Try again later.',
            RepositoryErrorCategory.invalid =>
              "This link doesn't point to a valid plugin repository.",
            RepositoryErrorCategory.unknown =>
              'Could not be loaded yet. Try again.',
          }
        : 'Not loaded yet. It will load when the repository can be reached.';
    return ExtensionRepository(
      name: isDefault ? DefaultRepository.name : _nameFromUrl(url),
      url: isDefault ? defaultRepositoryUrl : url,
      pluginLists: const [],
      description: reason,
    );
  }

  static String _nameFromUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return url;
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    return segments.isEmpty ? uri.host : '${uri.host}/${segments.last}';
  }

  static bool _sameStringList(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// User-safe text for [error]: a [RepositoryException] already carries
  /// a friendly categorised message; anything else collapses to
  /// [fallback]. Raw exception text never reaches the UI.
  static String _friendlyError(Object error, {required String fallback}) {
    if (error is RepositoryException) return error.message;
    if (error is TimeoutException) {
      return 'That took too long. Check your connection and try again.';
    }
    return fallback;
  }

  Future<void> loadInstalledPlugins() async {
    state = ExtensionsLoading(
      installedPlugins: state.installedPlugins,
      repositories: state.repositories,
      availablePlugins: state.availablePlugins,
      availableUpdates: state.availableUpdates,
      installingPlugins: state.installingPlugins,
    );
    try {
      final storageService = ref.read(pluginStorageServiceProvider);
      final plugins = await storageService.listInstalledPlugins();

      // Load Asset Plugins if enabled
      if (ref.read(settingsRepositoryProvider).getDevLoadAssets()) {
        final assetPlugins = await _loadAssetPlugins();
        if (kDebugMode) {
          debugPrint(
            "ExtensionsController: Loaded ${assetPlugins.length} asset plugins",
          );
        }
        plugins.addAll(assetPlugins);
      } else {
        if (kDebugMode) {
          debugPrint("ExtensionsController: Asset loading disabled");
        }
      }

      state = ExtensionsSuccess(
        installedPlugins: plugins,
        repositories: state.repositories,
        availablePlugins: state.availablePlugins,
        availableUpdates: state.availableUpdates,
        installingPlugins: state.installingPlugins,
      );
    } catch (e) {
      if (kDebugMode) debugPrint('loadInstalledPlugins failed: $e');
      state = ExtensionsError(
        _friendlyError(
          e,
          fallback: 'Could not load your installed plugins. Try again.',
        ),
        installedPlugins: state.installedPlugins,
        repositories: state.repositories,
        availablePlugins: state.availablePlugins,
        availableUpdates: state.availableUpdates,
        installingPlugins: state.installingPlugins,
      );
    }
  }

  Future<List<ExtensionPlugin>> _loadAssetPlugins() async {
    try {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      final assets = manifest.listAssets();

      // Find all .json manifest files. Each manifest.json represents a plugin.
      final manifestFiles = assets
          .where(
            (key) => key.startsWith('assets/plugins/') && key.endsWith('.json'),
          )
          .toList();

      final plugins = <ExtensionPlugin>[];

      for (final configFile in manifestFiles) {
        final content = await rootBundle.loadString(configFile);
        // The .js file is expected to have the same name as the .json file
        final jsFile = configFile.replaceFirst('.json', '.js');

        final plugin = _parseJsonManifest(content, jsFile);
        if (plugin != null) {
          plugins.add(plugin);
        }
      }
      return plugins;
    } catch (e) {
      if (kDebugMode) debugPrint("Error loading asset plugins: $e");
      return [];
    }
  }

  ExtensionPlugin? _parseJsonManifest(String content, String jsFilePath) {
    try {
      final json = Map<String, dynamic>.from(jsonDecode(content) as Map);

      // Dart 3 Pattern Matching for manifest extraction
      final (packageName, id) = (
        json['packageName'] as String?,
        json['id'] as String?,
      );

      if (packageName == null && id == null) {
        json['packageName'] = "local.asset.${jsFilePath.split('/').last}";
      }

      // Apply .debug suffix for asset plugins
      if (jsFilePath.startsWith('assets/')) {
        final currentPkg = (json['packageName'] ?? json['id']).toString();
        if (!currentPkg.endsWith('.debug')) {
          json['packageName'] = "$currentPkg.debug";
        }
      }

      // Important: The sourceUrl for the provider is the .js file
      json['url'] = jsFilePath;

      return ExtensionPlugin.fromJson(json, 'LocalAssets');
    } catch (e) {
      if (kDebugMode) {
        debugPrint("Error parsing json manifest for $jsFilePath: $e");
      }
      return null;
    }
  }

  /// The launch-time update check, off the launch critical path and asking
  /// before it spends anything.
  ///
  /// Returns the display names of the plugins with an update waiting, or an
  /// empty list when the check did not run at all. Every early return here is
  /// a decision not to touch the network:
  ///
  ///  * no repositories persisted - nothing could ever be found;
  ///  * checked within [autoCheckInterval] - a relaunch is not news;
  ///  * a metered connection - manifests are small, but on a data plan small is
  ///    still the user's money spent on something they did not ask for. Opening
  ///    the Extensions screen still fetches: that is the user asking.
  ///
  /// [force] is what a deliberate, user-initiated refresh passes.
  Future<List<String>> autoCheckForUpdates({bool force = false}) async {
    final prefs = await SharedPreferences.getInstance();
    if ((prefs.getStringList(repoUrlsKey) ?? const <String>[]).isEmpty) {
      return const <String>[];
    }

    if (!force) {
      final last = prefs.getInt(lastAutoCheckKey);
      if (last != null) {
        // A negative age means the clock moved backwards; treat that as due
        // rather than as "checked in the future" and never check again.
        final age = DateTime.now().difference(
          DateTime.fromMillisecondsSinceEpoch(last),
        );
        if (!age.isNegative && age < autoCheckInterval) return const <String>[];
      }
      if (await ref.read(meteredConnectionProvider)()) return const <String>[];
    }

    await ensureInitialized();
    final pending = await checkForUpdates();
    await prefs.setInt(lastAutoCheckKey, DateTime.now().millisecondsSinceEpoch);
    return pending;
  }

  /// Records which installed plugins have a newer version published, in
  /// [ExtensionsState.availableUpdates]. Installs nothing.
  ///
  /// It used to download and install every one of them on the spot, called
  /// from the first post-frame callback of a cold start. Putting third-party
  /// executable JavaScript on someone's device is not a decision an app makes
  /// on their behalf while they wait for the home screen - so this now only
  /// finds them, and the Extensions screen's per-plugin update button, which
  /// already renders off this map, is where the consent happens.
  ///
  /// Returns the display names of the plugins with an update waiting.
  Future<List<String>> checkForUpdates() async {
    final updates = <String, ExtensionPlugin>{};
    final onlineMap = <String, ExtensionPlugin>{};

    for (final list in state.availablePlugins.values) {
      for (final plugin in list) {
        onlineMap[plugin.packageName] = plugin;
      }
    }

    for (final installed in state.installedPlugins) {
      final online = onlineMap[installed.packageName];
      if (online != null && online.version > installed.version) {
        updates[installed.packageName] = online;
      }
    }

    // Written even when empty, so a plugin the user has since updated by hand
    // stops advertising an update - but not when that would be a no-op state
    // churn, and not over an error state whose message is still on screen.
    final unchanged =
        updates.length == state.availableUpdates.length &&
        updates.keys.every(state.availableUpdates.containsKey);
    if (!unchanged && state is! ExtensionsError) {
      state = ExtensionsSuccess(
        installedPlugins: state.installedPlugins,
        repositories: state.repositories,
        availablePlugins: state.availablePlugins,
        availableUpdates: updates,
        installingPlugins: state.installingPlugins,
      );
    }

    return updates.values.map((plugin) => plugin.name).toList();
  }

  /// Adds a repository from a URL, a shortcode, or the `yumeflix` alias.
  ///
  /// The alias (and the legacy `universe` shortcode / short link) resolves
  /// to the direct manifest URL — no shortener is contacted. Containers
  /// expand to their leaf repositories, which are what gets persisted.
  ///
  /// Failure honesty: an unreachable-but-plausible repository is still
  /// persisted and shown as a placeholder entry, so Retry (re-adding, or
  /// the next launch) and remove keep working offline; a code/link that
  /// does not exist or is not a repository is not persisted. Either way
  /// the error state carries a friendly categorised message, never raw
  /// transport text.
  Future<void> addRepository(String url, {Set<String>? visitedUrls}) async {
    final canonical = DefaultRepository.canonicalUrl(url) ?? url.trim();
    // Cycle detection for callers that recurse manually.
    visitedUrls ??= {};
    if (visitedUrls.contains(canonical)) {
      if (kDebugMode) {
        debugPrint('Recursion detected: skipping repeated repo $canonical');
      }
      return;
    }

    state = ExtensionsLoading(
      installedPlugins: state.installedPlugins,
      repositories: state.repositories,
      availablePlugins: state.availablePlugins,
      availableUpdates: state.availableUpdates,
      installingPlugins: state.installingPlugins,
    );
    try {
      final repositoryService = ref.read(repositoryServiceProvider);
      final entries = await _fetchExpanded(
        canonical,
        repositoryService,
        visited: visitedUrls,
        depth: 0,
      );
      if (entries.isEmpty) {
        throw const RepositoryException(
          RepositoryErrorCategory.invalid,
          "That link doesn't point to a valid plugin repository.",
        );
      }

      // Replace any placeholder for this input (e.g. the seeded default
      // repository) and any stale copies of the fetched leaves.
      final replacedUrls = <String>{
        canonical,
        url.trim(),
        for (final entry in entries) entry.repo.url,
      };
      final currentRepos =
          state.repositories
              .where((r) => !replacedUrls.contains(r.url))
              .toList()
            ..addAll(entries.map((e) => e.repo));
      final currentAvailable = Map<String, List<ExtensionPlugin>>.from(
        state.availablePlugins,
      )..removeWhere((key, _) => replacedUrls.contains(key));
      for (final entry in entries) {
        currentAvailable[entry.repo.url] = entry.plugins;
      }

      // Persist the leaves, not the container/alias that led to them.
      final prefs = await SharedPreferences.getInstance();
      final urls = <String>[];
      for (final stored
          in prefs.getStringList(repoUrlsKey) ?? const <String>[]) {
        final storedCanonical =
            DefaultRepository.canonicalUrl(stored) ?? stored.trim();
        if (!replacedUrls.contains(storedCanonical) &&
            !urls.contains(storedCanonical)) {
          urls.add(storedCanonical);
        }
      }
      for (final entry in entries) {
        if (!urls.contains(entry.repo.url)) urls.add(entry.repo.url);
      }
      await prefs.setStringList(repoUrlsKey, urls);
      await prefs.setBool(defaultRepoSeededKey, true);

      state = ExtensionsSuccess(
        repositories: currentRepos,
        availablePlugins: currentAvailable,
        installedPlugins: state.installedPlugins,
        availableUpdates: state.availableUpdates,
        installingPlugins: state.installingPlugins,
      );
    } catch (e) {
      if (kDebugMode) debugPrint('addRepository($url) failed: $e');
      final retryable =
          e is RepositoryException &&
          (e.category == RepositoryErrorCategory.offline ||
              e.category == RepositoryErrorCategory.timeout ||
              e.category == RepositoryErrorCategory.server ||
              e.category == RepositoryErrorCategory.unknown);
      var repos = state.repositories;
      var available = state.availablePlugins;
      if (retryable) {
        // Keep the repository: persisted + visible placeholder, so the
        // user can retry when back online instead of re-typing it.
        try {
          final prefs = await SharedPreferences.getInstance();
          final urls = <String>[];
          for (final stored
              in prefs.getStringList(repoUrlsKey) ?? const <String>[]) {
            final storedCanonical =
                DefaultRepository.canonicalUrl(stored) ?? stored.trim();
            if (storedCanonical.isNotEmpty && !urls.contains(storedCanonical)) {
              urls.add(storedCanonical);
            }
          }
          if (!urls.contains(canonical)) urls.add(canonical);
          await prefs.setStringList(repoUrlsKey, urls);
          await prefs.setBool(defaultRepoSeededKey, true);
        } catch (_) {
          // Persistence is best-effort here; the placeholder below still
          // shows for this session and the error message stands.
        }
        final placeholder = _placeholderRepository(canonical, error: e);
        repos =
            state.repositories.where((r) => r.url != placeholder.url).toList()
              ..add(placeholder);
        available = Map<String, List<ExtensionPlugin>>.from(
          state.availablePlugins,
        )..[placeholder.url] = const [];
      }
      state = ExtensionsError(
        _friendlyError(
          e,
          fallback:
              'Could not add that repository. '
              'Check your connection and try again.',
        ),
        installedPlugins: state.installedPlugins,
        repositories: repos,
        availablePlugins: available,
        availableUpdates: state.availableUpdates,
        installingPlugins: state.installingPlugins,
      );
    }
  }

  Future<void> removeRepository(String url) async {
    try {
      final canonical = DefaultRepository.canonicalUrl(url) ?? url;
      final currentRepos = List<ExtensionRepository>.from(state.repositories)
        ..removeWhere((r) => r.url == url || r.url == canonical);

      final currentAvailable =
          Map<String, List<ExtensionPlugin>>.from(state.availablePlugins)
            ..remove(url)
            ..remove(canonical);

      // Update State with Repo Removed (keeping installedPlugins intact)
      state = ExtensionsSuccess(
        installedPlugins: state.installedPlugins,
        repositories: currentRepos,
        availablePlugins: currentAvailable,
        availableUpdates: state.availableUpdates,
        installingPlugins: state.installingPlugins,
      );

      // Remove persistence, including legacy forms of the same repository.
      // The seeded flag stays set, so removing the default repository is
      // respected and it is not re-seeded next launch.
      final prefs = await SharedPreferences.getInstance();
      final urls = (prefs.getStringList(repoUrlsKey) ?? <String>[])
          .where(
            (stored) =>
                stored != url &&
                (DefaultRepository.canonicalUrl(stored) ?? stored) != canonical,
          )
          .toList();
      await prefs.setStringList(repoUrlsKey, urls);
      await prefs.setBool(defaultRepoSeededKey, true);

      // Reload installed plugins to update the UI
      await loadInstalledPlugins();
    } catch (e) {
      if (kDebugMode) debugPrint('removeRepository($url) failed: $e');
      state = ExtensionsError(
        'Could not remove that repository. Try again.',
        installedPlugins: state.installedPlugins,
        repositories: state.repositories,
        availablePlugins: state.availablePlugins,
        availableUpdates: state.availableUpdates,
        installingPlugins: state.installingPlugins,
      );
    }
  }

  Future<void> installPlugin(ExtensionPlugin plugin) async {
    await installPlugins([plugin]);
  }

  Future<void> installPlugins(List<ExtensionPlugin> plugins) async {
    final newInstalling = Set<String>.from(state.installingPlugins);
    for (final p in plugins) {
      newInstalling.add(p.packageName);
    }

    state = ExtensionsSuccess(
      installedPlugins: state.installedPlugins,
      repositories: state.repositories,
      availablePlugins: state.availablePlugins,
      availableUpdates: state.availableUpdates,
      installingPlugins: newInstalling,
    );
    try {
      final repositoryService = ref.read(repositoryServiceProvider);
      final storageService = ref.read(pluginStorageServiceProvider);

      for (final plugin in plugins) {
        File? savedFile;

        // Standard HTTP Download
        savedFile = await repositoryService.downloadPlugin(plugin.sourceUrl);

        if (savedFile != null) {
          final installedPlugin = await storageService.installPlugin(
            savedFile.path,
            plugin.repositoryId,
          );
          final targetPlugin = installedPlugin ?? plugin;

          // Await ExtensionManager loading dynamic/static providers BEFORE stopping the spinner!
          try {
            await ref
                .read(extensionManagerProvider.notifier)
                .reloadPlugin(targetPlugin);
          } catch (e) {
            if (kDebugMode) {
              debugPrint("Error initializing plugin providers: $e");
            }
          }

          // Clear this plugin from availableUpdates
          final newUpdates = Map<String, ExtensionPlugin>.from(
            state.availableUpdates,
          )..remove(targetPlugin.packageName);

          final currentInstalling = Set<String>.from(state.installingPlugins)
            ..remove(targetPlugin.packageName);

          final newInstalled = List<ExtensionPlugin>.from(
            state.installedPlugins,
          );
          final existingIndex = newInstalled.indexWhere(
            (p) => p.packageName == targetPlugin.packageName,
          );
          if (existingIndex >= 0) {
            newInstalled[existingIndex] = targetPlugin;
          } else {
            newInstalled.add(targetPlugin);
          }

          state = ExtensionsSuccess(
            installedPlugins: newInstalled,
            repositories: state.repositories,
            availablePlugins: state.availablePlugins,
            availableUpdates: newUpdates,
            installingPlugins: currentInstalling,
          );

          if (await savedFile.exists()) {
            await savedFile.delete();
          }
        } else {
          // Download failed, remove from installing set
          final currentInstalling = Set<String>.from(state.installingPlugins)
            ..remove(plugin.packageName);
          state = ExtensionsSuccess(
            installedPlugins: state.installedPlugins,
            repositories: state.repositories,
            availablePlugins: state.availablePlugins,
            availableUpdates: state.availableUpdates,
            installingPlugins: currentInstalling,
          );
        }
      }
      await loadInstalledPlugins();
    } catch (e) {
      final currentInstalling = Set<String>.from(state.installingPlugins);
      for (final p in plugins) {
        currentInstalling.remove(p.packageName);
      }
      if (kDebugMode) debugPrint('installPlugins failed: $e');
      state = ExtensionsError(
        _friendlyError(
          e,
          fallback:
              'Could not install that plugin. '
              'Check your connection and try again.',
        ),
        installedPlugins: state.installedPlugins,
        repositories: state.repositories,
        availablePlugins: state.availablePlugins,
        availableUpdates: state.availableUpdates,
        installingPlugins: currentInstalling,
      );
    }
  }

  /// Installs one plugin with phase reporting and a hard download timeout,
  /// returning the outcome instead of throwing.
  ///
  /// This is the first-run setup path: it is safe to call concurrently for
  /// different plugins (state updates are synchronous read-modify-writes),
  /// one plugin's failure cannot take down its neighbours, and a plugin
  /// whose JS fails to load is still a successful install — the files are
  /// on disk, the provider shell is lazy, and the failure stays isolated to
  /// that plugin. Unlike [installPlugins] it does not reload the whole
  /// installed list per plugin; callers doing a batch call
  /// [loadInstalledPlugins] once at the end.
  Future<PluginInstallResult> installPluginWithProgress(
    ExtensionPlugin plugin, {
    void Function(PluginInstallPhase phase)? onPhase,
    Duration downloadTimeout = const Duration(seconds: 60),
    Duration installTimeout = const Duration(seconds: 30),
  }) async {
    if (plugin.sourceUrl.trim().isEmpty) {
      return PluginInstallResult(
        success: false,
        plugin: plugin,
        error: 'No download link for this plugin.',
      );
    }
    _setInstalling(plugin.packageName, true);
    File? savedFile;
    try {
      onPhase?.call(PluginInstallPhase.downloading);
      savedFile = await ref
          .read(repositoryServiceProvider)
          .downloadPlugin(plugin.sourceUrl, timeout: downloadTimeout);
      if (savedFile == null) {
        return PluginInstallResult(
          success: false,
          plugin: plugin,
          error: 'Download failed. Check your connection.',
        );
      }

      onPhase?.call(PluginInstallPhase.installing);
      final installedPlugin = await ref
          .read(pluginStorageServiceProvider)
          .installPlugin(savedFile.path, plugin.repositoryId)
          .timeout(installTimeout);
      final targetPlugin = installedPlugin ?? plugin;

      await _reloadPluginGuarded(targetPlugin);
      _upsertInstalled(targetPlugin);
      return PluginInstallResult(
        success: true,
        plugin: plugin,
        installedPlugin: targetPlugin,
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('installPluginWithProgress(${plugin.packageName}): $e');
      }
      return PluginInstallResult(
        success: false,
        plugin: plugin,
        error: e is TimeoutException
            ? 'Timed out. Check your connection.'
            : 'Install failed.',
      );
    } finally {
      _setInstalling(plugin.packageName, false);
      try {
        if (savedFile != null && await savedFile.exists()) {
          await savedFile.delete();
        }
      } catch (_) {}
    }
  }

  /// Installs a plugin bundled in the app assets (first-run setup's
  /// MovieSubLK) so it is available even with no network. Same
  /// never-throws contract as [installPluginWithProgress].
  Future<PluginInstallResult> installBundledPlugin({
    required String manifestAsset,
    required String jsAsset,
    String repositoryId = 'Bundled',
    void Function(PluginInstallPhase phase)? onPhase,
  }) async {
    ExtensionPlugin? parsed;
    try {
      onPhase?.call(PluginInstallPhase.installing);
      final manifestContent = await rootBundle.loadString(manifestAsset);
      final jsSource = await rootBundle.loadString(jsAsset);
      final manifest = Map<String, dynamic>.from(
        jsonDecode(manifestContent) as Map,
      );
      parsed = ExtensionPlugin.fromJson(manifest, repositoryId);
      _setInstalling(parsed.packageName, true);
      final installedPlugin = await ref
          .read(pluginStorageServiceProvider)
          .installBundledPlugin(
            manifest: manifest,
            jsSource: jsSource,
            repositoryId: repositoryId,
          );
      await _reloadPluginGuarded(installedPlugin);
      _upsertInstalled(installedPlugin);
      return PluginInstallResult(
        success: true,
        plugin: parsed,
        installedPlugin: installedPlugin,
      );
    } catch (e) {
      if (kDebugMode) debugPrint('installBundledPlugin($manifestAsset): $e');
      return PluginInstallResult(
        success: false,
        plugin: parsed,
        error: 'Built-in plugin could not be installed.',
      );
    } finally {
      if (parsed != null) _setInstalling(parsed.packageName, false);
    }
  }

  /// Loads a plugin's providers, isolating any JS failure to that plugin.
  /// A load failure never fails the install: the files are on disk and the
  /// provider shell loads lazily on first use.
  Future<void> _reloadPluginGuarded(ExtensionPlugin plugin) async {
    try {
      await ref
          .read(extensionManagerProvider.notifier)
          .reloadPlugin(plugin)
          .timeout(const Duration(seconds: 20));
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Plugin load isolated for ${plugin.packageName}: $e');
      }
    }
  }

  void _setInstalling(String packageName, bool installing) {
    final current = Set<String>.from(state.installingPlugins);
    final changed = installing
        ? current.add(packageName)
        : current.remove(packageName);
    if (!changed) return;
    state = ExtensionsSuccess(
      installedPlugins: state.installedPlugins,
      repositories: state.repositories,
      availablePlugins: state.availablePlugins,
      availableUpdates: state.availableUpdates,
      installingPlugins: current,
    );
  }

  /// Synchronous read-modify-write, so concurrent installs cannot lose each
  /// other's state updates.
  void _upsertInstalled(ExtensionPlugin plugin) {
    final installed = List<ExtensionPlugin>.from(state.installedPlugins);
    final existingIndex = installed.indexWhere(
      (p) => p.packageName == plugin.packageName,
    );
    if (existingIndex >= 0) {
      installed[existingIndex] = plugin;
    } else {
      installed.add(plugin);
    }
    final updates = Map<String, ExtensionPlugin>.from(state.availableUpdates)
      ..remove(plugin.packageName);
    state = ExtensionsSuccess(
      installedPlugins: installed,
      repositories: state.repositories,
      availablePlugins: state.availablePlugins,
      availableUpdates: updates,
      installingPlugins: state.installingPlugins,
    );
  }

  Future<void> updatePlugin(ExtensionPlugin plugin) async {
    await installPlugin(plugin);
  }

  Future<void> uninstallPlugin(ExtensionPlugin plugin) async {
    final storageService = ref.read(pluginStorageServiceProvider);
    await storageService.deletePlugin(plugin);
    await loadInstalledPlugins();
  }
}
