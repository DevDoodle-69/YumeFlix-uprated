/// First-run auto-setup (YumeFlix 3.0): on first open, phone and TV, the
/// bundled plugin installs from assets and every plugin from the default
/// repository downloads automatically behind a live-progress glass popup,
/// replacing the old install tutorial.
///
/// Integration (coordinator, in home):
/// 1. Post-frame: `unawaited(ref.read(firstRunSetupProvider.notifier)
///    .checkAndStart())` — never blocks the first frame.
/// 2. Stack [FirstRunSetupOverlay] over the home body, or call
///    [showFirstRunSetupIfNeeded] instead of the overlay.
/// 3. Completion refresh (extensions state, provider sync, home
///    invalidation) is handled inside the controller; observe it via
///    `waitForCompletion()` / `setOnCompleted(...)` if home needs to react.
library;

export 'first_run_setup_controller.dart';
export 'first_run_setup_engine.dart';
export 'first_run_setup_persistence.dart';
export 'first_run_setup_sheet.dart';
export 'first_run_setup_state.dart';
