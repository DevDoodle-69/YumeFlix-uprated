import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/curation/curated_core.dart';
import 'first_run_setup_controller.dart';
import 'first_run_setup_state.dart';

/// Glass popup for first-run auto-setup: live per-plugin progress, overall
/// bar, Retry / Continue, D-pad friendly on TV, responsive phone -> TV,
/// and text-scaling safe (no fixed text heights; the list scrolls).
///
/// Self-contained glass (small-area [BackdropFilter] over the sheet only,
/// never full-screen) so this slice does not depend on the shared glass
/// widgets; set [useBlur] false for the fake-glass fallback (solid
/// translucent fill) on very low-end TV boxes — the coordinator can wire
/// that to the device profile or swap in the shared glass card later.
///
/// Strings are English literals for now: adding l10n keys across every
/// locale is coordinator-owned; the copy is centralised here for that pass.
class FirstRunSetupSheet extends ConsumerWidget {
  const FirstRunSetupSheet({super.key, this.useBlur = true});

  final bool useBlur;

  /// Popup surface opacity. Was 0.72 dark / 0.82 light: home text bled
  /// through the blur and collided with the popup's own text on the
  /// Undroid pass. Near-opaque now — the blur + hairline border still
  /// read as glass, but nothing behind it is legible. No glow.
  static const double surfaceAlphaDark = 1.0;
  static const double surfaceAlphaLight = 1.0;

  /// Fake-glass (no blur) fill: a touch more opaque again, since there
  /// is no blur to soften what is behind it.
  static const double fakeSurfaceAlphaDark = 1.0;
  static const double fakeSurfaceAlphaLight = 1.0;

  /// Dim behind the popup (overlay + dialog barrier). Was 55% black;
  /// 70% so the home screen recedes instead of competing.
  static const Color scrimColor = Color(0xB3000000);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final setup = ref.watch(firstRunSetupProvider);
    final controller = ref.read(firstRunSetupProvider.notifier);
    return _FirstRunSetupSheetBody(
      state: setup,
      useBlur: useBlur,
      onRetry: () => unawaited(controller.retry()),
      onContinue: () => unawaited(controller.dismiss()),
      onDontShowAgain: () => unawaited(controller.dismiss(dontShowAgain: true)),
      onChooseLanguage: (code) => unawaited(controller.chooseLanguage(code)),
      onTogglePack: (id, optedIn) =>
          unawaited(controller.setPackOptIn(id, optedIn)),
    );
  }
}

/// Overlay variant for stacking over home: renders nothing until setup
/// decides the popup should show. Pair with a post-frame
/// `ref.read(firstRunSetupProvider.notifier).checkAndStart()`.
class FirstRunSetupOverlay extends ConsumerWidget {
  const FirstRunSetupOverlay({super.key, this.useBlur = true});

  final bool useBlur;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shouldShow = ref.watch(
      firstRunSetupProvider.select((s) => s.shouldShow),
    );
    if (!shouldShow) return const SizedBox.shrink();
    return Positioned.fill(
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          children: [
            const Positioned.fill(
              child: ColoredBox(color: FirstRunSetupSheet.scrimColor),
            ),
            Center(child: FirstRunSetupSheet(useBlur: useBlur)),
          ],
        ),
      ),
    );
  }
}

/// Dialog variant: starts the check and, only if setup needs the popup,
/// shows it as a modal dialog that closes itself when dismissed/finished.
/// Returns the decision so the caller can log/branch. Never throws.
Future<FirstRunDecision> showFirstRunSetupIfNeeded(
  BuildContext context,
  WidgetRef ref, {
  bool useBlur = true,
}) async {
  final controller = ref.read(firstRunSetupProvider.notifier);
  final decision = await controller.checkAndStart();
  if (decision != FirstRunDecision.runSetup &&
      decision != FirstRunDecision.resumeSetup) {
    return decision;
  }
  if (!context.mounted) return decision;
  await _showSetupDialog(context, ref, useBlur: useBlur);
  return decision;
}

/// Explicit resume from the empty-home "Finish setup" action (3.2.3):
/// restarts an incomplete setup and shows the live-progress popup.
/// Never throws.
Future<void> resumeFirstRunSetupWithPopup(
  BuildContext context,
  WidgetRef ref, {
  bool useBlur = true,
}) async {
  final controller = ref.read(firstRunSetupProvider.notifier);
  final running = controller.resumeIncompleteSetup(forceShow: true);
  // Let the resume flip shouldShow before deciding to open the dialog,
  // so it cannot open onto a not-yet-showing state and close itself.
  await Future<void>.delayed(Duration.zero);
  if (!context.mounted) return;
  if (ref.read(firstRunSetupProvider).shouldShow) {
    await _showSetupDialog(context, ref, useBlur: useBlur);
  }
  await running;
}

Future<void> _showSetupDialog(
  BuildContext context,
  WidgetRef ref, {
  required bool useBlur,
}) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    barrierColor: FirstRunSetupSheet.scrimColor,
    builder: (dialogContext) => Consumer(
      builder: (consumerContext, consumerRef, _) {
        final shouldShow = consumerRef.watch(
          firstRunSetupProvider.select((s) => s.shouldShow),
        );
        if (!shouldShow) {
          // Dismissed (Continue / Don't show again): close the dialog on
          // the next frame, never during build.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (dialogContext.mounted && Navigator.of(dialogContext).canPop()) {
              Navigator.of(dialogContext).pop();
            }
          });
          return const SizedBox.shrink();
        }
        return Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          insetPadding: const EdgeInsets.all(16),
          child: FirstRunSetupSheet(useBlur: useBlur),
        );
      },
    ),
  );
}

class _FirstRunSetupSheetBody extends StatefulWidget {
  const _FirstRunSetupSheetBody({
    required this.state,
    required this.useBlur,
    required this.onRetry,
    required this.onContinue,
    required this.onDontShowAgain,
    required this.onChooseLanguage,
    required this.onTogglePack,
  });

  final FirstRunSetupState state;
  final bool useBlur;
  final VoidCallback onRetry;
  final VoidCallback onContinue;
  final VoidCallback onDontShowAgain;
  final ValueChanged<String> onChooseLanguage;
  final void Function(String packId, bool optedIn) onTogglePack;

  @override
  State<_FirstRunSetupSheetBody> createState() =>
      _FirstRunSetupSheetBodyState();
}

class _FirstRunSetupSheetBodyState extends State<_FirstRunSetupSheetBody> {
  Timer? _autoDismissTimer;
  bool _autoDismissArmed = false;

  @override
  void initState() {
    super.initState();
    // Downloads can finish before the popup's first frame (fast
    // network / resume with everything already installed): the sheet
    // then first builds already finished, and didUpdateWidget never
    // fires — arm here too so the brief completion state still
    // auto-dismisses instead of sticking.
    _armAutoDismissIfFinished();
  }

  @override
  void didUpdateWidget(_FirstRunSetupSheetBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    _armAutoDismissIfFinished();
  }

  void _armAutoDismissIfFinished() {
    // Clean finish: give the success state a moment on screen, then get
    // out of the way. Any failure keeps the popup up for Retry/Continue.
    final state = widget.state;
    if (!_autoDismissArmed &&
        state.phase == FirstRunPhase.finished &&
        !state.hasFailures &&
        state.shouldShow) {
      _autoDismissArmed = true;
      _autoDismissTimer = Timer(const Duration(milliseconds: 2600), () {
        if (mounted) widget.onContinue();
      });
    }
  }

  @override
  void dispose() {
    _autoDismissTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final size = MediaQuery.sizeOf(context);
    final textScaler = MediaQuery.textScalerOf(context);
    // TV / large screen: wider sheet, larger type and touch targets.
    // Width-based (not platform-based) so tablets and desktop windows get
    // the same treatment; text scaling is honoured by the theme sizes.
    final isLarge = size.width >= 840;
    final maxWidth = isLarge ? 640.0 : 520.0;
    final padding = isLarge ? 28.0 : 20.0;
    final radius = BorderRadius.circular(isLarge ? 28 : 24);

    // Consume the engine's repository status as well as the phase:
    // unreachable is unreachable even if a future phase presents it
    // differently, and neither may render as completed progress.
    final isOffline =
        state.phase == FirstRunPhase.offline || state.repositoryUnreachable;
    final title = switch (state.phase) {
      _ when isOffline => 'You are offline',
      FirstRunPhase.finished when state.hasFailures => 'Almost ready',
      FirstRunPhase.finished => 'You are ready to watch',
      _ => state.isResume ? 'Finishing setup' : 'Setting up YumeFlix',
    };
    // Offline honesty: the repository was never reached, so there is
    // no honest percentage or "N of N ready" to show — the old render
    // showed the bundled plugin alone as "1 of 1 · 100%", implying
    // setup had completed. Say what is actually true instead: the
    // bundled plugin (if it landed) is ready, the repository could
    // not be reached, and Retry is right there.
    final bundledReadyName = state.bundledReady
        ? state.items
              .firstWhere(
                (i) =>
                    i.source == FirstRunItemSource.bundled && i.status.isReady,
              )
              .name
        : null;
    final offlineLine = bundledReadyName != null
        ? '$bundledReadyName is ready to watch. '
              "We couldn't reach the plugin repository for the rest."
        : "We couldn't reach the plugin repository. "
              'Check your connection and try again.';
    final subtitle =
        state.message ??
        (isOffline
            ? offlineLine
            : switch (state.phase) {
                FirstRunPhase.checking ||
                FirstRunPhase.discovering => 'Finding your plugins...',
                FirstRunPhase.installing =>
                  'Downloading your plugins. This happens once.',
                FirstRunPhase.finished when !state.hasFailures =>
                  'All plugins installed.',
                _ => 'Downloading your plugins. This happens once.',
              });

    final showRetry =
        isOffline ||
        (state.phase == FirstRunPhase.finished && state.hasFailures);
    final showDontShowAgain = showRetry;
    final continueLabel = switch (state.phase) {
      FirstRunPhase.installing ||
      FirstRunPhase.discovering ||
      FirstRunPhase.checking => 'Continue in background',
      _ => 'Continue',
    };
    // State API: indeterminate bar while the total is not honestly
    // known (checking/discovering/unreachable), and no "X of Y" or
    // percent until totalIsKnown. Finished is terminal — its counts
    // describe the settled set even if a legacy state never recorded
    // repository status.
    final indeterminate = state.progressIsIndeterminate;
    final showCounts =
        state.totalIsKnown || state.phase == FirstRunPhase.finished;
    final preparingLine = bundledReadyName != null
        ? '$bundledReadyName ready · finding more plugins...'
        : 'Preparing...';

    // Scrollable: language + pack pickers (3.4.5) make the sheet taller
    // than small/landscape screens; overflow must never clip controls.
    final content = SingleChildScrollView(
      child: Padding(
        padding: EdgeInsets.all(padding),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  isOffline
                      ? Icons.cloud_off_rounded
                      : state.phase == FirstRunPhase.finished &&
                            !state.hasFailures
                      ? Icons.check_circle_rounded
                      : Icons.extension_rounded,
                  size: isLarge ? 34 : 28,
                  color: colors.primary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    style:
                        (isLarge
                                ? theme.textTheme.headlineSmall
                                : theme.textTheme.titleLarge)
                            ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              subtitle,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
                height: 1.35,
              ),
            ),
            if (state.phase != FirstRunPhase.finished &&
                state.phase != FirstRunPhase.complete) ...[
              const SizedBox(height: 16),
              Text(
                'Your language',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Hindi core providers install first. '
                'Change it any time in Settings.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final language in kContentLanguages)
                    ChoiceChip(
                      label: Text(
                        language.code == 'all'
                            ? language.label
                            : '${language.label} · ${language.nativeLabel}',
                      ),
                      selected: state.selectedLanguage == language.code,
                      onSelected: (_) => widget.onChooseLanguage(language.code),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                'Optional packs',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Not needed to start watching. Add them now or later '
                'in Settings.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final pack in kExtensionPacks)
                    FilterChip(
                      label: Text(pack.label),
                      selected: state.optedInPacks.contains(pack.id),
                      onSelected: (selected) =>
                          widget.onTogglePack(pack.id, selected),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 18),
            // Overall progress. Semantics live region so screen readers hear
            // progress without stealing D-pad focus.
            if (isOffline)
              // No bar, no percent, no counts: none of them would be
              // true. The item rows below still show the bundled
              // plugin's real state.
              Semantics(
                liveRegion: true,
                label: offlineLine,
                child: Row(
                  children: [
                    Icon(
                      Icons.cloud_off_rounded,
                      size: 18,
                      color: colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        bundledReadyName != null
                            ? '$bundledReadyName ready · '
                                  'repository unreachable'
                            : 'Repository unreachable',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else
              Semantics(
                liveRegion: true,
                label: !showCounts
                    ? preparingLine
                    : 'Setup ${state.progressPercent} percent, '
                          '${state.readyCount} of ${state.totalCount} plugins ready',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: LinearProgressIndicator(
                        value: indeterminate ? null : state.progress,
                        minHeight: isLarge ? 8 : 6,
                        backgroundColor: colors.surfaceContainerHighest,
                        color: colors.primary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    // One single line for count + percent (3.3.3): two
                    // separate Texts in a Row garbled/overlapped on device
                    // at large text scale. Tabular figures stop jitter.
                    Text(
                      !showCounts || state.totalCount == 0
                          ? preparingLine
                          : '${state.readyCount} of ${state.totalCount} '
                                'plugins ready'
                                '${state.hasFailures ? ' · ${state.failedCount} failed' : ''}'
                                '${indeterminate ? '' : ' · ${state.progressPercent}%'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            if (state.items.isNotEmpty) ...[
              const SizedBox(height: 14),
              Flexible(
                child: ConstrainedBox(
                  // Cap the list so the sheet fits phone landscape and TV
                  // overscan; rows scroll (D-pad scrolls via focus).
                  constraints: BoxConstraints(
                    maxHeight:
                        (size.height * 0.42).clamp(140.0, 420.0) /
                        textScaler.scale(1).clamp(1.0, 1.6),
                  ),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: state.items.length,
                    itemBuilder: (context, index) =>
                        _ItemRow(item: state.items[index], isLarge: isLarge),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 18),
            FocusTraversalGroup(
              child: Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.end,
                children: [
                  if (showDontShowAgain)
                    TextButton(
                      onPressed: widget.onDontShowAgain,
                      style: _buttonStyle(isLarge),
                      child: const Text("Don't show again"),
                    ),
                  if (showRetry)
                    OutlinedButton.icon(
                      onPressed: widget.onRetry,
                      style: _buttonStyle(isLarge),
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Retry'),
                    ),
                  FilledButton(
                    // Autofocus the primary action so a TV remote lands
                    // somewhere useful immediately.
                    autofocus: true,
                    onPressed: widget.onContinue,
                    style: _buttonStyle(isLarge),
                    child: Text(continueLabel),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    final isDark = theme.brightness == Brightness.dark;
    final fill = colors.surface.withValues(
      alpha: isDark
          ? FirstRunSetupSheet.surfaceAlphaDark
          : FirstRunSetupSheet.surfaceAlphaLight,
    );
    final border = Border.all(
      color: colors.outlineVariant.withValues(alpha: 0.55),
    );

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: maxWidth,
        maxHeight: size.height * 0.9,
      ),
      child: Container(
        margin: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          borderRadius: radius,
          border: border,
          boxShadow: const [
            BoxShadow(
              color: Color(0x59000000),
              blurRadius: 32,
              offset: Offset(0, 12),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: widget.useBlur
              ? BackdropFilter(
                  filter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                  child: ColoredBox(color: fill, child: content),
                )
              : ColoredBox(
                  color: colors.surface.withValues(
                    alpha: isDark
                        ? FirstRunSetupSheet.fakeSurfaceAlphaDark
                        : FirstRunSetupSheet.fakeSurfaceAlphaLight,
                  ),
                  child: content,
                ),
        ),
      ),
    );
  }

  ButtonStyle _buttonStyle(bool isLarge) {
    return ButtonStyle(
      // Label (and Retry's icon+label group) centred; all three
      // actions share one height so the row lines up.
      alignment: Alignment.center,
      minimumSize: WidgetStatePropertyAll(Size(0, isLarge ? 56 : 48)),
      padding: WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: isLarge ? 26 : 20, vertical: 12),
      ),
      // Visible D-pad focus ring on every button, filled or not.
      side: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.focused)) {
          return BorderSide(
            color: Theme.of(context).colorScheme.primary,
            width: 2.5,
          );
        }
        return null;
      }),
    );
  }
}

class _ItemRow extends StatelessWidget {
  const _ItemRow({required this.item, required this.isLarge});

  final FirstRunItem item;
  final bool isLarge;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final iconSize = isLarge ? 26.0 : 22.0;

    final Widget leading = switch (item.status) {
      FirstRunItemStatus.downloading ||
      FirstRunItemStatus.installing => SizedBox(
        width: iconSize,
        height: iconSize,
        child: CircularProgressIndicator(
          strokeWidth: 2.5,
          color: colors.primary,
        ),
      ),
      FirstRunItemStatus.done => Icon(
        Icons.check_circle_rounded,
        size: iconSize,
        color: colors.primary,
      ),
      FirstRunItemStatus.skipped => Icon(
        Icons.check_circle_outline_rounded,
        size: iconSize,
        color: colors.onSurfaceVariant,
      ),
      FirstRunItemStatus.failed => Icon(
        Icons.error_outline_rounded,
        size: iconSize,
        color: colors.error,
      ),
      FirstRunItemStatus.pending => Icon(
        Icons.radio_button_unchecked_rounded,
        size: iconSize,
        color: colors.onSurfaceVariant,
      ),
    };

    final statusText = item.status == FirstRunItemStatus.failed
        ? (item.error ?? item.status.label)
        : item.source == FirstRunItemSource.bundled && item.status.isReady
        ? 'Built-in · ${item.status.label}'
        : item.status.label;

    return Padding(
      padding: EdgeInsets.symmetric(vertical: isLarge ? 9 : 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 1), child: leading),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      (isLarge
                              ? theme.textTheme.titleMedium
                              : theme.textTheme.bodyLarge)
                          ?.copyWith(fontWeight: FontWeight.w600),
                ),
                Text(
                  statusText,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: item.status == FirstRunItemStatus.failed
                        ? colors.error
                        : colors.onSurfaceVariant,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
