import '../../core/extensions/models/extension_plugin.dart';

/// First-run auto-setup state model (YumeFlix 3.0).
///
/// Pure data + pure decision logic: no I/O, no Riverpod, no widgets, so the
/// state machine and the fresh-vs-upgrade rules are unit-testable without a
/// network, a platform channel, or a widget tree. The controller
/// (`first_run_setup_controller.dart`) owns the effects; the engine
/// (`first_run_setup_engine.dart`) owns concurrency/retry/timeout.

/// Where one setup item came from.
enum FirstRunItemSource {
  /// Shipped inside the APK (MovieSubLK). Installed from local assets, so it
  /// works with no network at all.
  bundled,

  /// Downloaded from the default repository (`universe`, alias `yumeflix`).
  repository,
}

/// Lifecycle of a single plugin inside the setup run.
enum FirstRunItemStatus {
  pending,
  downloading,
  installing,
  done,
  failed,

  /// Already installed before this run (resume), or a duplicate of the
  /// bundled plugin. Counts as ready for progress purposes.
  skipped,
}

extension FirstRunItemStatusX on FirstRunItemStatus {
  bool get isTerminal =>
      this == FirstRunItemStatus.done ||
      this == FirstRunItemStatus.failed ||
      this == FirstRunItemStatus.skipped;

  bool get isReady =>
      this == FirstRunItemStatus.done || this == FirstRunItemStatus.skipped;

  bool get isActive =>
      this == FirstRunItemStatus.downloading ||
      this == FirstRunItemStatus.installing;

  String get label => switch (this) {
    FirstRunItemStatus.pending => 'Waiting',
    FirstRunItemStatus.downloading => 'Downloading',
    FirstRunItemStatus.installing => 'Installing',
    FirstRunItemStatus.done => 'Ready',
    FirstRunItemStatus.failed => 'Failed',
    FirstRunItemStatus.skipped => 'Already installed',
  };
}

/// One plugin the setup run is responsible for.
class FirstRunItem {
  const FirstRunItem({
    required this.id,
    required this.packageName,
    required this.name,
    required this.source,
    this.plugin,
    this.status = FirstRunItemStatus.pending,
    this.attempts = 0,
    this.error,
  });

  /// Stable row identity. The bundled item and a repository item for the
  /// same package must not collide, hence source-prefixed.
  final String id;
  final String packageName;
  final String name;
  final FirstRunItemSource source;

  /// The repository plugin to download. Null for the bundled item, which is
  /// installed from assets instead of a URL.
  final ExtensionPlugin? plugin;

  final FirstRunItemStatus status;

  /// How many install attempts have been started (1 + automatic retry).
  final int attempts;

  /// Short, user-safe failure reason. Never a raw stack trace.
  final String? error;

  FirstRunItem copyWith({
    FirstRunItemStatus? status,
    int? attempts,
    String? error,
    bool clearError = false,
  }) {
    return FirstRunItem(
      id: id,
      packageName: packageName,
      name: name,
      source: source,
      plugin: plugin,
      status: status ?? this.status,
      attempts: attempts ?? this.attempts,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// Overall phase of the setup run, as the popup presents it.
enum FirstRunPhase {
  /// Nothing decided yet (before the post-frame check).
  idle,

  /// Reading persistence + installed plugins to decide fresh vs upgrade.
  checking,

  /// Fetching the default repository's plugin list.
  discovering,

  /// Downloading/installing items.
  installing,

  /// The repository could not be reached. Bundled plugin may still be ready.
  /// The popup offers Retry / Continue; setup stays incomplete on disk.
  offline,

  /// The run ended. Check [FirstRunSetupState.failedCount]: zero means every
  /// plugin is ready; non-zero means Retry is offered and setup stays
  /// incomplete on disk so the next launch offers a resume.
  finished,

  /// Setup is complete (or was completed silently for an upgrading user) and
  /// the popup must never show again.
  complete,
}

/// Whether the default repository has been reached in this run.
///
/// Distinct from [FirstRunPhase] because "bundled plugin ready" and
/// "repository plugins known" are separate facts: offline, the item list
/// contains only the bundled plugin, and rendering that as "1 of 1 ·
/// 100% ready" claims a completeness setup does not have. The sheet
/// renders [unreachable] as its own state (built-in ready + repository
/// not reached + Retry), never as finished progress.
enum FirstRunRepositoryStatus {
  /// Discovery has not completed yet (checking/discovering, or a retry
  /// is in flight). The total plugin count is not known.
  unknown,

  /// The repository manifest was fetched; the item list is the full set.
  reachable,

  /// Discovery failed (offline/timeout/server). Only bundled/already
  /// installed items are known; more plugins exist but could not be
  /// listed. Setup stays incomplete and Retry re-attempts discovery.
  unreachable,
}

/// What the launch-time check decided to do.
enum FirstRunDecision {
  /// Fresh install (or an install with no usable plugins): show the popup
  /// and auto-download everything.
  runSetup,

  /// A previous run was interrupted or left failures: show the popup again
  /// and finish the job, skipping what is already installed.
  resumeSetup,

  /// Existing user with plugins (or a deliberate custom setup): mark setup
  /// complete on disk and never show the popup. Nothing is downloaded.
  markCompleteSilently,

  /// Setup already completed on a previous launch. Do nothing.
  nothing,
}

/// Immutable snapshot the popup renders.
class FirstRunSetupState {
  const FirstRunSetupState({
    this.phase = FirstRunPhase.idle,
    this.items = const [],
    this.shouldShow = false,
    this.message,
    this.isResume = false,
    this.repositoryStatus = FirstRunRepositoryStatus.unknown,
    this.selectedLanguage = 'hi',
    this.languagePicked = false,
    this.optedInPacks = const {},
    this.onboardingStep = 1,
    this.hasCompletedOnboarding = false,
  });

  final FirstRunPhase phase;
  final List<FirstRunItem> items;

  /// Whether the popup should currently be on screen. Kept in state (rather
  /// than derived from [phase]) so "Continue in background" can hide the
  /// popup while installs keep running.
  final bool shouldShow;

  /// Optional human line under the title (offline reason, partial discovery).
  final String? message;

  /// True when this run is resuming an interrupted/failed earlier run.
  final bool isResume;

  /// Whether the default repository has been reached this run. See
  /// [FirstRunRepositoryStatus]. Defaults to
  /// [FirstRunRepositoryStatus.unknown] so existing constructions keep
  /// compiling and behaving as before.
  final FirstRunRepositoryStatus repositoryStatus;

  /// Content language picked at first open (3.4.5). Hindi by default:
  /// the curated core installs Hindi/dual-audio providers first and the
  /// pick also becomes the preferred audio language. Persisted.
  final String selectedLanguage;

  /// Whether the viewer has actually made the pick (vs the Hindi
  /// default). The sheet keeps offering the choice until they do.
  final bool languagePicked;

  /// Extension packs the viewer opted into (3.4.5). Empty by default:
  /// first open installs the curated core only, never all 66.
  final Set<String> optedInPacks;

  /// Onboarding step 1 language/packs, 2 install progress, 3 guide.
  final int onboardingStep;
  final bool hasCompletedOnboarding;

  bool get repositoryReachable =>
      repositoryStatus == FirstRunRepositoryStatus.reachable;
  bool get repositoryUnreachable =>
      repositoryStatus == FirstRunRepositoryStatus.unreachable;

  /// The bundled (built-in) plugin is installed/ready, regardless of the
  /// repository. Offline this is the honest headline: something works,
  /// setup is not complete.
  bool get bundledReady => items.any(
    (i) => i.source == FirstRunItemSource.bundled && i.status.isReady,
  );

  /// Known repository items only (excludes the bundled row). Zero while
  /// [repositoryUnreachable] means "not listed yet", not "none exist" —
  /// check [repositoryStatus] before rendering counts.
  int get repositoryTotalCount =>
      items.where((i) => i.source == FirstRunItemSource.repository).length;
  int get repositoryReadyCount => items
      .where(
        (i) => i.source == FirstRunItemSource.repository && i.status.isReady,
      )
      .length;

  /// True only when the full plugin set is known: discovery succeeded, or
  /// a previous run already completed. While false the sheet must not
  /// render "X of Y ready" / a percentage as if Y were the whole job;
  /// render the bundled-ready + repository state instead.
  bool get totalIsKnown =>
      repositoryReachable || phase == FirstRunPhase.complete;

  /// True when the bar has no honest determinate value (total unknown).
  bool get progressIsIndeterminate =>
      phase == FirstRunPhase.checking ||
      phase == FirstRunPhase.discovering ||
      repositoryUnreachable;

  int get totalCount => items.length;
  int get readyCount => items.where((i) => i.status.isReady).length;
  int get failedCount =>
      items.where((i) => i.status == FirstRunItemStatus.failed).length;
  int get settledCount => items.where((i) => i.status.isTerminal).length;
  bool get hasFailures => failedCount > 0;
  bool get isBusy =>
      phase == FirstRunPhase.checking ||
      phase == FirstRunPhase.discovering ||
      phase == FirstRunPhase.installing;

  /// 0..1 for the overall bar. Counts settled items (ready + failed) so the
  /// bar always reaches 100% when the run ends, even with failures; the
  /// counts beside it say how many actually succeeded. Before the item list
  /// is known (checking/discovering with no items yet) this is 0 and the
  /// popup shows an indeterminate bar instead.
  ///
  /// While discovery is still pending or has failed, discovery itself
  /// counts as one unsettled unit of work, so a lone ready bundled plugin
  /// can never read as 100%: offline is "built-in ready, repository not
  /// reached", not "1 of 1 ready".
  double get progress {
    final discoveryPending =
        !repositoryReachable &&
        (phase == FirstRunPhase.discovering || phase == FirstRunPhase.offline);
    if (items.isEmpty) {
      return phase == FirstRunPhase.finished && !discoveryPending ? 1 : 0;
    }
    return settledCount / (items.length + (discoveryPending ? 1 : 0));
  }

  int get progressPercent => (progress * 100).round();

  FirstRunSetupState copyWith({
    FirstRunPhase? phase,
    List<FirstRunItem>? items,
    bool? shouldShow,
    String? message,
    bool clearMessage = false,
    bool? isResume,
    FirstRunRepositoryStatus? repositoryStatus,
    String? selectedLanguage,
    bool? languagePicked,
    Set<String>? optedInPacks,
    int? onboardingStep,
    bool? hasCompletedOnboarding,
  }) {
    return FirstRunSetupState(
      phase: phase ?? this.phase,
      items: items ?? this.items,
      shouldShow: shouldShow ?? this.shouldShow,
      message: clearMessage ? null : (message ?? this.message),
      isResume: isResume ?? this.isResume,
      repositoryStatus: repositoryStatus ?? this.repositoryStatus,
      selectedLanguage: selectedLanguage ?? this.selectedLanguage,
      languagePicked: languagePicked ?? this.languagePicked,
      optedInPacks: optedInPacks ?? this.optedInPacks,
      onboardingStep: onboardingStep ?? this.onboardingStep,
      hasCompletedOnboarding:
          hasCompletedOnboarding ?? this.hasCompletedOnboarding,
    );
  }

  /// Returns a copy with one item replaced (matched by [FirstRunItem.id]).
  FirstRunSetupState withItem(FirstRunItem updated) {
    return copyWith(
      items: [for (final item in items) item.id == updated.id ? updated : item],
    );
  }
}

/// Counts installed plugins that prove this is an existing, working install.
///
/// Dev asset plugins (`.debug`) do not count: they only load when the
/// developer setting is on, so a fresh install with that setting flipped
/// must still get real setup.
int countRealInstalledPlugins(Iterable<ExtensionPlugin> installed) =>
    installed.where((p) => !p.isDebug).length;

/// The fresh-vs-upgrade decision. Pure, so every row is unit-tested.
///
/// Rules, in order:
/// 1. Setup already persisted complete -> [FirstRunDecision.nothing].
/// 2. A previous 3.0 setup run persisted incomplete -> resume, unless
///    every planned package is now installed (the user finished by hand),
///    which completes silently. An incomplete record can only exist if
///    setup actually started on this install, so it outranks the upgrade
///    rule below: a run interrupted after installing 3 of 20 plugins must
///    offer to finish, not silently abandon the other 17. An empty planned
///    list means discovery never succeeded (offline first launch), which
///    also resumes.
/// 3. Any real plugin already installed -> existing user, mark complete
///    silently. Never re-download, never show the popup. This is the
///    important upgrade guarantee.
/// 4. The user saw the old tutorial AND added a non-default repository but
///    installed nothing -> a deliberate custom setup; respect it silently.
///    (A repository list containing only the default repository — in any
///    of its forms: alias, legacy shortcode, or the direct manifest URL
///    now seeded on fresh installs even while offline — does NOT count:
///    first run auto-adds it for discovery, and the fresh install may
///    already have it persisted by the time this check runs, so treating
///    it as "existing user" would suppress setup on exactly the installs
///    that need it.)
/// 5. Otherwise -> fresh: run setup. This includes upgraders who saw the
///    tutorial but never installed anything; the app has no sources for
///    them, so auto-setup is the help they need.
FirstRunDecision decideFirstRun({
  required bool persistedComplete,
  required bool persistedIncomplete,
  required List<String> persistedPlannedPackages,
  required int realInstalledCount,
  required Set<String> installedPackages,
  required bool legacyGuideSeen,
  required List<String> persistedRepoUrls,
  required String defaultRepositoryShortcode,
  required String defaultRepositoryAlias,
  String defaultRepositoryUrl = '',
}) {
  if (persistedComplete) return FirstRunDecision.nothing;
  if (persistedIncomplete) {
    final allPlannedInstalled =
        persistedPlannedPackages.isNotEmpty &&
        persistedPlannedPackages.every(installedPackages.contains);
    return allPlannedInstalled
        ? FirstRunDecision.markCompleteSilently
        : FirstRunDecision.resumeSetup;
  }
  if (realInstalledCount > 0) return FirstRunDecision.markCompleteSilently;

  final defaultKeys = {
    defaultRepositoryShortcode.trim().toLowerCase(),
    defaultRepositoryAlias.trim().toLowerCase(),
    if (defaultRepositoryUrl.trim().isNotEmpty)
      defaultRepositoryUrl.trim().toLowerCase(),
    // Legacy short-link forms of the default repository.
    'https://cutt.ly/sky-${defaultRepositoryShortcode.trim().toLowerCase()}',
    'cutt.ly/sky-${defaultRepositoryShortcode.trim().toLowerCase()}',
  };
  final hasCustomRepo = persistedRepoUrls.any(
    (url) => !defaultKeys.contains(url.trim().toLowerCase()),
  );
  if (legacyGuideSeen && hasCustomRepo) {
    return FirstRunDecision.markCompleteSilently;
  }
  return FirstRunDecision.runSetup;
}
