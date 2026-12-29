import 'package:shared_preferences/shared_preferences.dart';

/// On-disk record of first-run setup, read back at every launch.
///
/// Replaces the old install-tutorial flag
/// (`home_extension_setup_guide_seen_v1`): the tutorial is gone, so what
/// needs persisting now is whether auto-setup finished, and if not, which
/// plugins were still failing when it stopped. The legacy key is still read
/// (never written by new code) because it is evidence of an existing user
/// for the fresh-vs-upgrade decision.
///
/// Every method is guarded: preference storage failing must degrade to
/// "unknown, decide from installed plugins" rather than crash first launch.
class FirstRunPersistedState {
  const FirstRunPersistedState({
    this.complete = false,
    this.incomplete = false,
    this.failedPackages = const [],
    this.plannedPackages = const [],
    this.legacyGuideSeen = false,
    this.selectedLanguage = 'hi',
    this.languagePicked = false,
    this.optedInPacks = const {},
    this.hasCompletedOnboarding = false,
  });

  /// Setup finished (or was silently completed / explicitly dismissed with
  /// "Don't show again"). The popup never shows again.
  final bool complete;

  /// A run started but did not finish cleanly (interrupted, offline, or
  /// failures remain). Next launch offers a resume.
  final bool incomplete;

  /// Package names that were failing when the last run ended.
  final List<String> failedPackages;

  /// Every package the last run planned to install (bundled + repository).
  /// Empty when discovery never succeeded. The resume decision compares
  /// this against what is actually installed now.
  final List<String> plannedPackages;

  /// The pre-3.0 tutorial was shown to this user.
  final bool legacyGuideSeen;

  /// First-open content language (3.4.5), Hindi until picked otherwise.
  final String selectedLanguage;
  final bool languagePicked;

  /// Opt-in extension packs (3.4.5).
  final Set<String> optedInPacks;
  final bool hasCompletedOnboarding;
}

class FirstRunSetupPersistence {
  const FirstRunSetupPersistence();

  static const String statusKey = 'first_run_setup_status_v1';
  static const String failedPackagesKey = 'first_run_setup_failed_v1';
  static const String plannedPackagesKey = 'first_run_setup_planned_v1';
  static const String completedAtKey = 'first_run_setup_completed_at_v1';
  static const String languageKey = 'first_run_content_language_v1';
  static const String languagePickedKey = 'first_run_language_picked_v1';
  static const String packsKey = 'first_run_opted_in_packs_v1';
  static const String onboardingKey = 'hasCompletedOnboarding';

  /// Pre-3.0 tutorial flag. Read-only now, for upgrade detection.
  static const String legacyGuideSeenKey = 'home_extension_setup_guide_seen_v1';

  static const String _complete = 'complete';
  static const String _incomplete = 'incomplete';

  Future<FirstRunPersistedState> read() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final status = prefs.getString(statusKey);
      return FirstRunPersistedState(
        complete: status == _complete,
        incomplete: status == _incomplete,
        failedPackages: prefs.getStringList(failedPackagesKey) ?? const [],
        plannedPackages: prefs.getStringList(plannedPackagesKey) ?? const [],
        legacyGuideSeen: prefs.getBool(legacyGuideSeenKey) ?? false,
        selectedLanguage: prefs.getString(languageKey) ?? 'hi',
        languagePicked: prefs.getBool(languagePickedKey) ?? false,
        optedInPacks: (prefs.getStringList(packsKey) ?? const []).toSet(),
        hasCompletedOnboarding: prefs.getBool(onboardingKey) ?? false,
      );
    } catch (_) {
      return const FirstRunPersistedState();
    }
  }

  /// Records that a run is in progress / ended with failures. Written when
  /// the popup first shows (so a kill mid-download resumes next launch) and
  /// again when a run ends with failures or offline.
  Future<void> markIncomplete({
    List<String> failedPackages = const [],
    List<String>? plannedPackages,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(statusKey, _incomplete);
      await prefs.setStringList(failedPackagesKey, failedPackages);
      // Null preserves the previously planned list (e.g. re-marking
      // incomplete at popup time, before rediscovery).
      if (plannedPackages != null) {
        await prefs.setStringList(plannedPackagesKey, plannedPackages);
      }
    } catch (_) {
      // Best effort: installed-plugin detection still prevents re-nagging
      // once anything actually installed.
    }
  }

  /// Records clean completion (all ready, silent upgrade completion, or an
  /// explicit "Don't show again").
  Future<void> markComplete() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(statusKey, _complete);
      await prefs.remove(failedPackagesKey);
      await prefs.remove(plannedPackagesKey);
      await prefs.setInt(completedAtKey, DateTime.now().millisecondsSinceEpoch);
    } catch (_) {
      // Best effort, as above.
    }
  }

  Future<void> saveLanguage(String code) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(languageKey, code);
      await prefs.setBool(languagePickedKey, true);
    } catch (_) {}
  }

  Future<void> savePacks(Set<String> packs) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(packsKey, packs.toList()..sort());
    } catch (_) {}
  }

  Future<void> saveOnboardingComplete() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(onboardingKey, true);
    } catch (_) {}
  }

  /// Forgets setup state entirely (settings reset / tests). The legacy
  /// tutorial key is left alone: it describes the past, not setup.
  Future<void> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(statusKey);
      await prefs.remove(failedPackagesKey);
      await prefs.remove(plannedPackagesKey);
      await prefs.remove(completedAtKey);
    } catch (_) {}
  }
}
