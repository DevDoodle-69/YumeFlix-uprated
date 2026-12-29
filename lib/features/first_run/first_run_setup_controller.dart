import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/config/app_flavor.dart';
import '../../core/curation/curated_core.dart';
import '../../core/extensions/extension_manager.dart';
import '../../core/storage/settings_repository.dart';
import '../../core/extensions/models/extension_plugin.dart';
import '../../core/extensions/providers.dart';
import '../../core/extensions/services/repository_service.dart';
import '../extensions/providers/extensions_controller.dart';
import '../home/presentation/home_provider.dart';
import 'first_run_setup_engine.dart';
import 'first_run_setup_persistence.dart';
import 'first_run_setup_state.dart';

/// Bundled plugin installed locally as part of setup.
///
/// Decision: yes, include it. The user asked for all plugins/extensions on
/// first open; MovieSubLK ships in the APK (`assets/plugins/moviesublk.*`,
/// the only plugin assets in pubspec), so installing it from disk gives a
/// working source even when the first launch is offline, and it is the
/// app's own ported plugin rather than third-party code fetched blind. If
/// the default repository also lists the same package, the bundled copy
/// wins for this run (no overwrite churn); the normal update check offers
/// a newer repository version later. Flip [includeBundledPlugin] to drop
/// it from setup entirely.
const bool includeBundledPlugin = true;
const String bundledPluginPackageName = 'com.moviesublk.yumeflix';
const String bundledPluginName = 'MovieSubLK';
const String bundledPluginManifestAsset = 'assets/plugins/moviesublk.json';
const String bundledPluginJsAsset = 'assets/plugins/moviesublk.js';

/// What the launch probe learned from disk, before any network work.
typedef FirstRunProbe = ({
  int realInstalledCount,
  Set<String> installedPackages,
  List<String> repoUrls,
});

/// Result of default-repository discovery.
typedef FirstRunDiscovery = ({
  List<ExtensionPlugin> plugins,
  int partialFailures,
});

/// Thrown inside the controller when the default repository is unreachable.
/// Never escapes the controller; it becomes the offline popup state.
/// Carries the friendly categorised reason so the popup can say "offline"
/// vs "timed out" vs "server trouble" without raw transport text.
class _OfflineException implements Exception {
  const _OfflineException([this.error]);

  final RepositoryException? error;
}

final firstRunSetupProvider =
    NotifierProvider<FirstRunSetupController, FirstRunSetupState>(
      FirstRunSetupController.new,
    );

/// Owns first-run auto-setup: decide fresh vs upgrade, show the popup,
/// install the bundled plugin, download every default-repository plugin
/// (concurrency 3, one automatic retry, per-item timeout), persist the
/// outcome, and refresh home/providers when done.
///
/// Crash-proofing: every public method is guarded and never throws; setup
/// runs entirely post-frame (the integration hook calls [checkAndStart]
/// from a post-frame callback), so nothing here can block or break the
/// first frame. A failure anywhere degrades to a popup state with
/// Retry/Continue, or to silence for upgrading users.
class FirstRunSetupController extends Notifier<FirstRunSetupState>
    with WidgetsBindingObserver {
  FirstRunSetupController({
    FirstRunSetupPersistence persistence = const FirstRunSetupPersistence(),
    FirstRunInstaller? installerOverride,
    Future<FirstRunDiscovery> Function()? discovererOverride,
    Future<FirstRunProbe> Function()? probeOverride,
    FirstRunSetupState? initialState,
    bool skipRefresh = false,
    List<Duration> discoveryRetryDelays = const [
      Duration(seconds: 3),
      Duration(seconds: 8),
    ],
    Future<void> Function(Duration delay)? sleeperOverride,
    Stream<List<ConnectivityResult>>? connectivityOverride,
    bool watchResumeTriggers = true,
    Duration autoResumeMinInterval = const Duration(seconds: 20),
  }) : _persistence = persistence,
       _installerOverride = installerOverride,
       _discovererOverride = discovererOverride,
       _probeOverride = probeOverride,
       _initialState = initialState,
       _skipRefresh = skipRefresh,
       _discoveryRetryDelays = discoveryRetryDelays,
       _sleeperOverride = sleeperOverride,
       _connectivityOverride = connectivityOverride,
       _watchResumeTriggers = watchResumeTriggers,
       _autoResumeMinInterval = autoResumeMinInterval;

  final FirstRunSetupPersistence _persistence;
  final FirstRunInstaller? _installerOverride;
  final Future<FirstRunDiscovery> Function()? _discovererOverride;
  final Future<FirstRunProbe> Function()? _probeOverride;
  final FirstRunSetupState? _initialState;
  final bool _skipRefresh;

  /// Spacing between automatic discovery attempts (3.2.3). Length + 1 is
  /// the attempt count: a transient repository/network failure (the
  /// Undroid 3.2.2 run, where earlier runs reached 66/66) must not stop
  /// hands-off setup at the first failure — it retries spaced out, and
  /// only then shows the offline Retry/Continue dialog.
  final List<Duration> _discoveryRetryDelays;
  final Future<void> Function(Duration delay)? _sleeperOverride;
  final Stream<List<ConnectivityResult>>? _connectivityOverride;
  final bool _watchResumeTriggers;
  final Duration _autoResumeMinInterval;

  Future<FirstRunDecision>? _decisionFuture;
  Future<void>? _runFuture;
  bool _dismissedThisSession = false;
  bool _disposed = false;
  Set<String> _installedPackages = const {};
  List<String> _plannedPackages = const [];
  Completer<FirstRunSetupState> _completion = Completer<FirstRunSetupState>();
  void Function(FirstRunSetupState state)? _onCompleted;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  bool? _hadConnection;
  DateTime? _lastAutoResumeAt;

  @override
  FirstRunSetupState build() {
    ref.onDispose(() {
      _disposed = true;
      if (_watchResumeTriggers) {
        WidgetsBinding.instance.removeObserver(this);
      }
      unawaited(_connectivitySub?.cancel());
    });
    if (_watchResumeTriggers) {
      // 3.2.3 resilience: an incomplete setup resumes by itself when the
      // app returns to the foreground or connectivity comes back. This
      // is the same-process relaunch case: checkAndStart is idempotent
      // per session and a dismissed popup stays dismissed, so without
      // these triggers an offline first run never retried until a full
      // process restart — exactly what Undroid showed.
      WidgetsBinding.instance.addObserver(this);
      try {
        _connectivitySub =
            (_connectivityOverride ?? Connectivity().onConnectivityChanged)
                .listen(_onConnectivityChanged, onError: (_) {});
      } catch (_) {
        // No connectivity backend (tests/desktop): foreground resume
        // still applies.
      }
    }
    return _initialState ?? const FirstRunSetupState();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(resumeIncompleteSetup());
    }
  }

  void _onConnectivityChanged(List<ConnectivityResult> results) {
    final hasConnection = results.any((r) => r != ConnectivityResult.none);
    final regained = hasConnection && _hadConnection != true;
    _hadConnection = hasConnection;
    if (regained) unawaited(resumeIncompleteSetup());
  }

  /// Automatic resume for an incomplete setup (foreground / connectivity
  /// regain / empty-home action). No-op while busy, when setup is
  /// complete, or inside the throttle window (connectivity flapping
  /// against a still-unreachable repository must not loop discovery).
  /// Resumes in the background when the user dismissed the popup this
  /// session — home refreshes when it lands — unless [forceShow] (the
  /// explicit empty-home "Finish setup" action).
  Future<void> resumeIncompleteSetup({bool forceShow = false}) async {
    try {
      if (_disposed || state.isBusy) return;
      final now = DateTime.now();
      final last = _lastAutoResumeAt;
      if (!forceShow &&
          last != null &&
          now.difference(last) < _autoResumeMinInterval) {
        return;
      }
      final needsResume =
          state.phase == FirstRunPhase.offline ||
          (state.phase == FirstRunPhase.finished && state.hasFailures);
      if (needsResume) {
        _lastAutoResumeAt = now;
        if (forceShow) _dismissedThisSession = false;
        await retry(showPopup: forceShow || !_dismissedThisSession);
        return;
      }
      // Check itself degraded earlier (phase complete but disk says
      // incomplete): re-run the decision once per trigger, respecting a
      // dismissal / "don't show again" (which persists complete, so it
      // never reaches here).
      if (state.phase == FirstRunPhase.complete && !_dismissedThisSession) {
        final persisted = await _persistence.read();
        if (persisted.incomplete && !persisted.complete && !state.isBusy) {
          _lastAutoResumeAt = now;
          await checkAndStart(force: true);
        }
      }
    } catch (e) {
      if (kDebugMode) debugPrint('FirstRunSetup auto-resume failed: $e');
    }
  }

  /// Registers a one-shot callback fired when a run ends (finished or
  /// offline), after persistence and refresh. The coordinator can also
  /// simply `await waitForCompletion()` instead.
  void setOnCompleted(void Function(FirstRunSetupState state)? callback) {
    _onCompleted = callback;
  }

  /// Completes with the final state when the current run ends. If no run
  /// is needed (upgrade/already complete) it completes with that state.
  Future<FirstRunSetupState> waitForCompletion() => _completion.future;

  /// The integration entry point. Call once, post-frame, from home.
  ///
  /// Resolves as soon as the fresh-vs-upgrade decision is made and the
  /// popup state is set; the downloads continue in the background and are
  /// tracked by [waitForCompletion]. Idempotent within a session: repeat
  /// calls (home rebuilds) return the same decision and never re-show a
  /// popup the user already dismissed. [force] re-runs the check (e.g. a
  /// settings "run setup again" entry, after clearing persistence).
  Future<FirstRunDecision> checkAndStart({bool force = false}) {
    if (!force && _decisionFuture != null) return _decisionFuture!;
    // Never start a second run over one already in flight.
    if (force && state.isBusy && _decisionFuture != null) {
      return _decisionFuture!;
    }
    if (force) {
      _dismissedThisSession = false;
      _decisionFuture = null;
      _runFuture = null;
      if (_completion.isCompleted) {
        _completion = Completer<FirstRunSetupState>();
      }
    }
    return _decisionFuture = _checkAndStart();
  }

  Future<FirstRunDecision> _checkAndStart() async {
    try {
      _setState(state.copyWith(phase: FirstRunPhase.checking));
      final persisted = await _persistence.read();
      _plannedPackages = persisted.plannedPackages;
      _setState(
        state.copyWith(
          selectedLanguage: persisted.selectedLanguage,
          languagePicked: persisted.languagePicked,
          optedInPacks: persisted.optedInPacks,
          hasCompletedOnboarding: persisted.hasCompletedOnboarding,
        ),
      );
      final probe = await _probe();
      _installedPackages = probe.installedPackages;

      final decision = decideFirstRun(
        persistedComplete: persisted.complete,
        persistedIncomplete: persisted.incomplete,
        persistedPlannedPackages: persisted.plannedPackages,
        realInstalledCount: probe.realInstalledCount,
        installedPackages: probe.installedPackages,
        legacyGuideSeen: persisted.legacyGuideSeen,
        persistedRepoUrls: probe.repoUrls,
        defaultRepositoryShortcode:
            ExtensionsController.defaultRepositoryShortcode,
        defaultRepositoryAlias: ExtensionsController.defaultRepositoryAlias,
        defaultRepositoryUrl: ExtensionsController.defaultRepositoryUrl,
      );

      switch (decision) {
        case FirstRunDecision.nothing:
          _setState(
            state.copyWith(
              phase: FirstRunPhase.complete,
              shouldShow: false,
              items: const [],
            ),
          );
          _completeWaiters();
        case FirstRunDecision.markCompleteSilently:
          // Existing user: no popup, no downloads, just record completion
          // so later launches skip even this check's network-free probe
          // result. Fire-and-forget persistence; the decision stands even
          // if the write fails, because installed plugins re-prove it.
          unawaited(_persistence.markComplete());
          unawaited(_persistence.saveOnboardingComplete());
          _setState(
            state.copyWith(
              phase: FirstRunPhase.complete,
              shouldShow: false,
              items: const [],
              hasCompletedOnboarding: true,
            ),
          );
          _completeWaiters();
        case FirstRunDecision.runSetup:
        case FirstRunDecision.resumeSetup:
          final resume = decision == FirstRunDecision.resumeSetup;
          // Persist incomplete BEFORE showing/downloading: a kill, crash,
          // or flat battery mid-setup must resume next launch, not restart
          // as a fresh install or vanish.
          unawaited(
            _persistence.markIncomplete(
              failedPackages: persisted.failedPackages,
              plannedPackages: persisted.plannedPackages,
            ),
          );
          final waitForChoice =
              !kTvOnly && !resume && !persisted.hasCompletedOnboarding;
          _setState(
            state.copyWith(
              // Step 1 waits for Continue: NO auto-download before
              // the language/pack choice is confirmed.
              phase: waitForChoice
                  ? FirstRunPhase.idle
                  : FirstRunPhase.discovering,
              shouldShow: !_dismissedThisSession,
              isResume: resume,
              items: const [],
              onboardingStep: waitForChoice ? 1 : 2,
              hasCompletedOnboarding: kTvOnly || persisted.hasCompletedOnboarding,
              message: resume
                  ? 'Finishing your setup from last time.'
                  : 'Pick your language — Hindi core providers install first. '
                        'Extra packs are optional.',
            ),
          );
          if (!waitForChoice) {
            _runFuture = _runSetup();
            unawaited(_runFuture!);
          }
      }
      return decision;
    } catch (e) {
      // The check itself failing must never break home. Degrade to "do
      // nothing this launch"; installed plugins keep the app usable and
      // the next launch re-checks.
      if (kDebugMode) debugPrint('FirstRunSetup check failed: $e');
      _setState(
        state.copyWith(
          phase: FirstRunPhase.complete,
          shouldShow: false,
          items: const [],
        ),
      );
      _completeWaiters();
      return FirstRunDecision.nothing;
    }
  }

  /// Retry button: rediscover when offline, otherwise re-run failed items.
  Future<void> retry({bool showPopup = true}) async {
    try {
      if (state.phase == FirstRunPhase.offline) {
        _setState(
          state.copyWith(
            phase: FirstRunPhase.discovering,
            shouldShow: showPopup,
            clearMessage: true,
            repositoryStatus: FirstRunRepositoryStatus.unknown,
          ),
        );
        if (_completion.isCompleted) {
          _completion = Completer<FirstRunSetupState>();
        }
        _runFuture = _discoverAndInstall(retryFailedItems: true);
        await _runFuture;
      } else if (state.phase == FirstRunPhase.finished && state.hasFailures) {
        _setState(
          state.copyWith(
            phase: FirstRunPhase.installing,
            shouldShow: showPopup,
            clearMessage: true,
          ),
        );
        if (_completion.isCompleted) {
          _completion = Completer<FirstRunSetupState>();
        }
        final items = await _engine().run(state.items, retryFailed: true);
        await _finishRun(items);
      }
    } catch (e) {
      if (kDebugMode) debugPrint('FirstRunSetup retry failed: $e');
    }
  }

  /// Continue button: hides the popup. During installs the run keeps going
  /// in the background and still refreshes home when it lands. Offline or
  /// with failures, setup stays incomplete on disk and the next launch
  /// offers a resume — unless [dontShowAgain] is set, which records
  /// completion and ends the offers for good.
  /// Pinned-footer Continue / Start Watching (3.5.2 onboarding):
  /// step 1 -> start installs (step 2), step 2 -> guide (step 3,
  /// installs may finish in background), step 3 -> done forever.
  Future<void> continueOnboarding() async {
    if (state.hasCompletedOnboarding) {
      await dismiss();
      return;
    }
    switch (state.onboardingStep) {
      case 1:
        _setState(
          state.copyWith(
            onboardingStep: 2,
            phase: FirstRunPhase.discovering,
            clearMessage: true,
          ),
        );
        _runFuture = _runSetup();
        unawaited(_runFuture!);
      case 2:
        _setState(state.copyWith(onboardingStep: 3, clearMessage: true));
      default:
        await completeOnboarding();
    }
  }

  Future<void> completeOnboarding() async {
    await _persistence.saveOnboardingComplete();
    _setState(state.copyWith(hasCompletedOnboarding: true));
    await dismiss();
  }

  Future<void> dismiss({bool dontShowAgain = false}) async {
    _dismissedThisSession = true;
    _setState(state.copyWith(shouldShow: false));
    if (dontShowAgain) {
      await _persistence.markComplete();
      if (!state.isBusy) {
        _setState(state.copyWith(phase: FirstRunPhase.complete));
        _completeWaiters();
      }
    }
  }

  /// First-open language pick (3.4.5): persisted, becomes the preferred
  /// audio language (so Hindi/dual sources and tracks rank first), and
  /// steers which providers the curated core installs if discovery has
  /// not built the install list yet.
  Future<void> chooseLanguage(String code) async {
    final normalized = normalizeLanguageCode(code);
    final language = normalized.isEmpty ? code : normalized;
    _setState(state.copyWith(selectedLanguage: language, languagePicked: true));
    await _persistence.saveLanguage(language);
    try {
      await ref
          .read(settingsRepositoryProvider)
          .setPreferredAudioLanguage(language);
    } catch (_) {}
  }

  /// Opt-in extension pack toggle (3.4.5). Takes effect on the install
  /// list if discovery has not built it yet; after setup, packs install
  /// from Settings via [installPack]. Never forced.
  Future<void> setPackOptIn(String packId, bool optedIn) async {
    final packs = {...state.optedInPacks};
    if (optedIn) {
      packs.add(packId);
    } else {
      packs.remove(packId);
    }
    _setState(state.copyWith(optedInPacks: packs));
    await _persistence.savePacks(packs);
  }

  /// Installs one opt-in pack after setup (Settings > Extension packs).
  /// Reuses discovery + the setup engine and reports through the same
  /// popup state, so progress/failure rendering is identical. Never
  /// throws; a discovery failure lands in the offline state.
  Future<void> installPack(String packId) async {
    if (state.isBusy) return;
    try {
      final persisted = await _persistence.read();
      _setState(
        state.copyWith(
          selectedLanguage: persisted.selectedLanguage,
          languagePicked: persisted.languagePicked,
          optedInPacks: {...persisted.optedInPacks, packId},
          phase: FirstRunPhase.discovering,
          shouldShow: true,
          items: const [],
          clearMessage: true,
          onboardingStep: 2,
          hasCompletedOnboarding: true,
        ),
      );
      await _persistence.savePacks(state.optedInPacks);
      final probe = await _probe();
      _installedPackages = probe.installedPackages;
      final discovery = await (_discovererOverride?.call() ?? _discover())
          .timeout(const Duration(seconds: 60));
      final plugins = pluginsForPack(
        discovery.plugins,
        packId,
        alreadyPlanned: _installedPackages,
      );
      if (plugins.isEmpty) {
        _setState(
          state.copyWith(
            phase: FirstRunPhase.finished,
            repositoryStatus: FirstRunRepositoryStatus.reachable,
            items: const [],
            message: 'This pack is already installed.',
          ),
        );
        _completeWaiters();
        return;
      }
      final items = [
        for (final plugin in plugins)
          FirstRunItem(
            id: 'repo:${plugin.packageName}',
            packageName: plugin.packageName,
            name: plugin.name,
            source: FirstRunItemSource.repository,
            plugin: plugin,
          ),
      ];
      _setState(
        state.copyWith(
          phase: FirstRunPhase.installing,
          repositoryStatus: FirstRunRepositoryStatus.reachable,
          items: items,
        ),
      );
      final finished = await _engine().run(items);
      await _finishRun(finished);
    } catch (e) {
      if (kDebugMode) debugPrint('FirstRunSetup installPack failed: $e');
      await _finishOffline(_offlineMessage(e));
    }
  }

  // ---------------------------------------------------------------------------
  // Run
  // ---------------------------------------------------------------------------

  Future<void> _runSetup() async {
    try {
      // 1. Bundled plugin first, from local assets: a working source even
      //    if discovery then finds no network.
      if (includeBundledPlugin) {
        final bundled = FirstRunItem(
          id: 'bundled:$bundledPluginPackageName',
          packageName: bundledPluginPackageName,
          name: bundledPluginName,
          source: FirstRunItemSource.bundled,
          status: _installedPackages.contains(bundledPluginPackageName)
              ? FirstRunItemStatus.skipped
              : FirstRunItemStatus.pending,
        );
        _setState(state.copyWith(items: [bundled]));
        if (bundled.status == FirstRunItemStatus.pending) {
          final items = await _engine().run([bundled]);
          _setState(state.copyWith(items: items));
          if (items.first.status == FirstRunItemStatus.done) {
            _installedPackages = {
              ..._installedPackages,
              bundledPluginPackageName,
            };
          }
        }
      }
      // 2. Everything the default repository offers.
      await _discoverAndInstall();
    } catch (e) {
      // _discoverAndInstall handles its own failures; this is the last
      // guard so the run future can never surface an unhandled error.
      if (kDebugMode) debugPrint('FirstRunSetup run failed: $e');
      await _finishOffline('Setup hit a problem. You can retry.');
    }
  }

  Future<void> _discoverAndInstall({bool retryFailedItems = false}) async {
    _setState(
      state.copyWith(
        phase: FirstRunPhase.discovering,
        repositoryStatus: FirstRunRepositoryStatus.unknown,
      ),
    );
    // Automatic spaced retries before the offline dialog (3.2.3): one
    // transient failure must not stop hands-off setup. The popup stays
    // in its discovering state with an honest retry line; only the last
    // attempt's failure becomes Retry/Continue.
    final attempts = _discoveryRetryDelays.length + 1;
    FirstRunDiscovery? discovered;
    Object? lastError;
    for (var attempt = 1; attempt <= attempts; attempt++) {
      try {
        final result = await (_discovererOverride?.call() ?? _discover())
            .timeout(const Duration(seconds: 60));
        // Manifest reached but nothing could be listed because sub-repos
        // / plugin lists failed: unreachable, not an empty repository.
        // Finishing here would mark setup complete with only the bundled
        // plugin — the exact "1 of 1 ready" lie this state avoids. It
        // is retryable like any other discovery failure.
        if (result.plugins.isEmpty && result.partialFailures > 0) {
          throw const RepositoryException(
            RepositoryErrorCategory.offline,
            'Could not reach the plugin repository.',
          );
        }
        discovered = result;
        break;
      } catch (e) {
        lastError = e;
        if (kDebugMode) {
          debugPrint('FirstRunSetup discovery attempt $attempt failed: $e');
        }
        if (attempt >= attempts || _disposed) break;
        _setState(
          state.copyWith(
            phase: FirstRunPhase.discovering,
            message:
                'Connection hiccup — retrying setup '
                '(${attempt + 1} of $attempts)…',
          ),
        );
        final delay = _discoveryRetryDelays[attempt - 1];
        try {
          await (_sleeperOverride?.call(delay) ?? Future<void>.delayed(delay));
        } catch (_) {}
        if (_disposed) return;
      }
    }
    if (discovered == null) {
      await _finishOffline(_offlineMessage(lastError ?? 'offline'));
      return;
    }
    final discovery = discovered;

    final bundledReady = state.items.any(
      (i) => i.packageName == bundledPluginPackageName && i.status.isReady,
    );
    final hasBundledRow = state.items.any(
      (i) => i.source == FirstRunItemSource.bundled,
    );
    // Curated core first (3.4.5): Hindi/dual-audio providers for the
    // picked language install now; the rest of the repository is opt-in
    // packs, not a 66-extension wait. A resumed run also keeps whatever
    // its previous plan promised.
    final installList = firstOpenInstallList(
      discovery.plugins,
      language: state.selectedLanguage,
      optedInPacks: state.optedInPacks,
    );
    final planned = _plannedPackages.toSet();
    final seen = <String>{};
    final repoItems = <FirstRunItem>[];
    for (final plugin in [
      ...installList,
      for (final p in discovery.plugins)
        if (planned.contains(p.packageName) &&
            !installList.any((i) => i.packageName == p.packageName))
          p,
    ]) {
      if (!seen.add(plugin.packageName)) continue;
      // Bundled copy already ready: do not overwrite it from the repo in
      // this run. If the bundled install failed, the repo copy is a second
      // chance and stays in the list — except on an offline-retry, where
      // the bundled row itself is retried and running both copies of the
      // same package concurrently would race on one install directory.
      if (plugin.packageName == bundledPluginPackageName &&
          (bundledReady || (retryFailedItems && hasBundledRow))) {
        continue;
      }
      repoItems.add(
        FirstRunItem(
          id: 'repo:${plugin.packageName}',
          packageName: plugin.packageName,
          name: plugin.name,
          source: FirstRunItemSource.repository,
          plugin: plugin,
          status: _installedPackages.contains(plugin.packageName)
              ? FirstRunItemStatus.skipped
              : FirstRunItemStatus.pending,
        ),
      );
    }

    final items = [...state.items, ...repoItems];
    _setState(
      state.copyWith(
        phase: FirstRunPhase.installing,
        repositoryStatus: FirstRunRepositoryStatus.reachable,
        items: items,
        message: discovery.partialFailures > 0
            ? 'Some plugin lists could not be loaded; '
                  'installing the curated core that was found.'
            : 'Installing your curated core first. '
                  'More providers are optional packs in Settings.',
        clearMessage: false,
      ),
    );

    unawaited(
      _persistence.markIncomplete(
        plannedPackages: [for (final i in items) i.packageName],
      ),
    );
    final finished = await _engine().run(items, retryFailed: retryFailedItems);
    await _finishRun(finished);
  }

  Future<void> _finishRun(List<FirstRunItem> items) async {
    final failed = items
        .where((i) => i.status == FirstRunItemStatus.failed)
        .toList();
    if (failed.isEmpty) {
      await _persistence.markComplete();
      _setState(
        state.copyWith(
          phase: FirstRunPhase.finished,
          repositoryStatus: FirstRunRepositoryStatus.reachable,
          items: items,
          clearMessage: true,
        ),
      );
    } else {
      await _persistence.markIncomplete(
        failedPackages: [for (final i in failed) i.packageName],
        plannedPackages: [for (final i in items) i.packageName],
      );
      _setState(
        state.copyWith(
          phase: FirstRunPhase.finished,
          repositoryStatus: FirstRunRepositoryStatus.reachable,
          items: items,
          message:
              '${failed.length} plugin${failed.length == 1 ? '' : 's'} '
              'could not be installed. Retry, or continue and finish '
              'setup next time you open the app.',
        ),
      );
    }
    await _refreshAfterSetup();
    _completeWaiters();
  }

  /// Friendly offline-popup copy for a discovery failure, by category.
  /// Leads with what IS ready (the bundled plugin) so the state reads as
  /// "built-in ready + repository not reached", never as complete.
  String _offlineMessage(Object error) {
    final category = switch (error) {
      _OfflineException(:final error) => error?.category,
      RepositoryException(:final category) => category,
      TimeoutException() => RepositoryErrorCategory.timeout,
      _ => null,
    };
    final reason = switch (category) {
      RepositoryErrorCategory.timeout =>
        'Reaching the plugin repository took too long. '
            'Check your connection and retry.',
      RepositoryErrorCategory.server =>
        'The plugin repository server is having trouble right now. '
            'Retry in a little while.',
      RepositoryErrorCategory.notFound =>
        'The plugin repository could not be found. Retry, or add a '
            'repository manually in Settings.',
      _ =>
        'Could not reach the plugin repository. '
            'Check your connection and retry.',
    };
    return state.bundledReady
        ? 'The built-in plugin is ready. $reason'
        : reason;
  }

  Future<void> _finishOffline(String message) async {
    final failedPackages = [
      for (final i in state.items)
        if (i.status == FirstRunItemStatus.failed) i.packageName,
    ];
    await _persistence.markIncomplete(failedPackages: failedPackages);
    _setState(
      state.copyWith(
        phase: FirstRunPhase.offline,
        repositoryStatus: FirstRunRepositoryStatus.unreachable,
        message: message,
      ),
    );
    // The bundled plugin may have installed; make it usable right away.
    await _refreshAfterSetup();
    _completeWaiters();
  }

  void _completeWaiters() {
    if (!_completion.isCompleted) _completion.complete(state);
    try {
      _onCompleted?.call(state);
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // Effects (each guarded; none may throw into the run)
  // ---------------------------------------------------------------------------

  FirstRunSetupEngine _engine() {
    return FirstRunSetupEngine(
      installer: _installerOverride ?? _installOne,
      concurrency: 3,
      maxAttempts: 2,
      perAttemptTimeout: const Duration(seconds: 90),
      onItemChanged: (item) => _setState(state.withItem(item)),
    );
  }

  Future<FirstRunInstallOutcome> _installOne(
    FirstRunItem item,
    void Function(FirstRunItemStatus status) reportStatus,
  ) async {
    try {
      final controller = ref.read(extensionsControllerProvider.notifier);
      void onPhase(PluginInstallPhase phase) {
        reportStatus(
          phase == PluginInstallPhase.downloading
              ? FirstRunItemStatus.downloading
              : FirstRunItemStatus.installing,
        );
      }

      final PluginInstallResult result;
      if (item.source == FirstRunItemSource.bundled) {
        result = await controller.installBundledPlugin(
          manifestAsset: bundledPluginManifestAsset,
          jsAsset: bundledPluginJsAsset,
          onPhase: onPhase,
        );
      } else {
        final plugin = item.plugin;
        if (plugin == null) {
          return const FirstRunInstallOutcome.failure(
            'No download link for this plugin.',
          );
        }
        result = await controller.installPluginWithProgress(
          plugin,
          onPhase: onPhase,
          // The engine caps the whole attempt at 90s; the download itself
          // gets 60s so install + JS load still have room inside it.
          downloadTimeout: const Duration(seconds: 60),
        );
      }
      if (result.success) {
        _installedPackages = {..._installedPackages, item.packageName};
        return const FirstRunInstallOutcome.success();
      }
      return FirstRunInstallOutcome.failure(result.error ?? 'Download failed.');
    } catch (e) {
      if (kDebugMode) debugPrint('FirstRunSetup install ${item.id}: $e');
      return const FirstRunInstallOutcome.failure('Install failed.');
    }
  }

  /// Disk-truth probe: installed plugins straight from storage (not from
  /// controller state, which startup init may not have populated yet) and
  /// persisted repository URLs.
  Future<FirstRunProbe> _probe() async {
    if (_probeOverride != null) return _probeOverride();
    var installed = const <ExtensionPlugin>[];
    var repoUrls = const <String>[];
    try {
      installed = await ref
          .read(pluginStorageServiceProvider)
          .listInstalledPlugins()
          .timeout(const Duration(seconds: 15));
    } catch (e) {
      if (kDebugMode) debugPrint('FirstRunSetup probe installed: $e');
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      repoUrls =
          prefs.getStringList(ExtensionsController.repoUrlsKey) ?? const [];
    } catch (e) {
      if (kDebugMode) debugPrint('FirstRunSetup probe repos: $e');
    }
    return (
      realInstalledCount: countRealInstalledPlugins(installed),
      installedPackages: {
        for (final p in installed)
          if (!p.isDebug) p.packageName,
      },
      repoUrls: repoUrls,
    );
  }

  /// Fetches every plugin the default repository offers, following
  /// included (mega)repositories with cycle + depth guards. Mirrors
  /// `ExtensionsController.addRepository`'s recursion, but read-only: it
  /// does not mutate extensions state or persistence, so a failed
  /// discovery cannot leave the Extensions screen in an error state.
  ///
  /// Starts from the direct manifest URL — no shortener in the path, so a
  /// blocked/reset short link can no longer zero out first-run setup.
  /// Retry re-runs this, so it re-attempts the direct URL too.
  ///
  /// Throws [_OfflineException] only when the top-level repository itself
  /// is unreachable; sub-repository / plugin-list failures are counted as
  /// partial and everything found still installs.
  Future<FirstRunDiscovery> _discover() async {
    final service = ref.read(repositoryServiceProvider);
    final byPackage = <String, ExtensionPlugin>{};
    var partialFailures = 0;

    final queue = <({String url, int depth})>[
      (url: ExtensionsController.defaultRepositoryUrl, depth: 0),
    ];
    final visited = <String>{};

    while (queue.isNotEmpty) {
      final current = queue.removeAt(0);
      final canonical =
          DefaultRepository.canonicalUrl(current.url) ?? current.url;
      if (!visited.add(canonical)) continue;

      final result = await () async {
        try {
          final repo = await service
              .fetchRepository(canonical)
              .timeout(const Duration(seconds: 30));
          return (repo: repo, error: null as Object?);
        } catch (e) {
          if (kDebugMode) {
            debugPrint('FirstRunSetup fetchRepo $canonical: $e');
          }
          return (repo: null, error: e);
        }
      }();
      final repo = result.repo;
      if (repo == null) {
        if (current.depth == 0) {
          throw _OfflineException(
            result.error is RepositoryException
                ? result.error as RepositoryException
                : result.error is TimeoutException
                ? const RepositoryException(
                    RepositoryErrorCategory.timeout,
                    'Reaching the plugin repository took too long.',
                  )
                : null,
          );
        }
        partialFailures++;
        continue;
      }

      if (current.depth < 3) {
        for (final sub in repo.includedRepos) {
          queue.add((url: sub, depth: current.depth + 1));
        }
      }

      try {
        final detailed = await service
            .getRepoPluginsDetailed(repo)
            .timeout(const Duration(seconds: 30));
        partialFailures += detailed.failedLists;
        for (final plugin in detailed.plugins) {
          final existing = byPackage[plugin.packageName];
          if (existing == null || plugin.version > existing.version) {
            byPackage[plugin.packageName] = plugin;
          }
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint('FirstRunSetup getRepoPlugins ${repo.name}: $e');
        }
        partialFailures++;
      }
    }

    final plugins = byPackage.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return (plugins: plugins, partialFailures: partialFailures);
  }

  /// Makes freshly installed plugins visible everywhere: extensions state
  /// reloaded from disk, default repository persisted for the Extensions
  /// screen, providers synced into [ExtensionManager] (which drives
  /// active-provider selection), and home invalidated so it refetches with
  /// a real source. Every step guarded and time-capped.
  Future<void> _refreshAfterSetup() async {
    if (_skipRefresh) return;
    try {
      final extensions = ref.read(extensionsControllerProvider.notifier);
      try {
        await extensions.ensureInitialized().timeout(
          const Duration(seconds: 30),
        );
      } catch (_) {}
      try {
        // The default repository must exist in Settings > Repositories
        // even when setup ends offline — that is where manual retry
        // lives. Seeding is persistence-only (no network), so it runs
        // unconditionally; previously this step was skipped exactly in
        // the offline case that needed it.
        await extensions.seedDefaultRepository().timeout(
          const Duration(seconds: 10),
        );
        // Online but still showing the seeded placeholder (init ran
        // while offline earlier this session): expand it into the real
        // leaf repositories now. A container URL in the list can only
        // be the placeholder — a fetched container contributes leaves.
        if (state.phase != FirstRunPhase.offline) {
          final hasPlaceholder = ref
              .read(extensionsControllerProvider)
              .repositories
              .any((r) => r.url == ExtensionsController.defaultRepositoryUrl);
          if (hasPlaceholder) {
            await extensions
                .addRepository(ExtensionsController.defaultRepositoryUrl)
                .timeout(const Duration(seconds: 30));
          }
        }
      } catch (_) {}
      try {
        await extensions.loadInstalledPlugins().timeout(
          const Duration(seconds: 30),
        );
      } catch (_) {}
      try {
        final installed = ref
            .read(extensionsControllerProvider)
            .installedPlugins;
        await ref
            .read(extensionManagerProvider.notifier)
            .syncFromPlugins(installed)
            .timeout(const Duration(seconds: 30));
      } catch (_) {}
      try {
        ref.invalidate(homeDataProvider);
      } catch (_) {}
    } catch (e) {
      if (kDebugMode) debugPrint('FirstRunSetup refresh failed: $e');
    }
  }

  void _setState(FirstRunSetupState next) {
    if (_disposed) return;
    try {
      state = next;
    } catch (_) {
      // Provider disposed mid-run (app teardown): installs already landed
      // on disk; nothing else to do.
    }
  }
}
