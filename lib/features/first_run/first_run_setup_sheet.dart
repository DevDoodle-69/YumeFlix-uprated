import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/app_flavor.dart';
import '../../core/curation/curated_core.dart';
import '../../core/utils/layout_constants.dart';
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
      onContinue: () => unawaited(controller.continueOnboarding()),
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
          insetPadding: EdgeInsets.symmetric(
            horizontal: kTvOnly ? LayoutConstants.tvOverscanHorizontal : 16,
            vertical: kTvOnly ? LayoutConstants.tvOverscanVertical : 16,
          ),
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
  final FocusNode _continueFocusNode = FocusNode(
    debugLabel: 'first-run-continue',
  );
  bool _continueFocused = false;

  FirstRunSetupState get state => widget.state;
  bool get useBlur => widget.useBlur;
  VoidCallback get onRetry => widget.onRetry;
  VoidCallback get onContinue => widget.onContinue;
  VoidCallback get onDontShowAgain => widget.onDontShowAgain;
  ValueChanged<String> get onChooseLanguage => widget.onChooseLanguage;
  void Function(String, bool) get onTogglePack => widget.onTogglePack;

  @override
  void initState() {
    super.initState();
    _requestContinueFocus();
  }

  @override
  void didUpdateWidget(covariant _FirstRunSetupSheetBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state.onboardingStep != widget.state.onboardingStep ||
        oldWidget.state.hasCompletedOnboarding !=
            widget.state.hasCompletedOnboarding) {
      _requestContinueFocus();
    }
  }

  void _requestContinueFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _continueFocusNode.context != null) {
        _continueFocusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _continueFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final size = MediaQuery.sizeOf(context);
    final isLarge = size.width >= 840;
    final maxWidth = isLarge ? 680.0 : 540.0;
    final padding = isLarge ? 28.0 : 20.0;
    final radius = BorderRadius.circular(isLarge ? 28 : 24);
    final step = state.hasCompletedOnboarding ? 2 : state.onboardingStep;
    final isOffline =
        state.phase == FirstRunPhase.offline || state.repositoryUnreachable;
    final title = switch (step) {
      1 => 'Welcome to YumeFlix',
      3 => 'How to Use',
      _ when isOffline => 'You are offline',
      _ when state.phase == FirstRunPhase.finished && state.hasFailures =>
        'Almost ready',
      _ when state.phase == FirstRunPhase.finished => 'You are ready to watch',
      _ => state.isResume ? 'Finishing setup' : 'Setting up YumeFlix',
    };
    final showRetry =
        step == 2 &&
        (isOffline ||
            (state.phase == FirstRunPhase.finished && state.hasFailures));
    final continueLabel = switch (step) {
      3 => 'Start Watching',
      2 when state.isBusy && !state.hasCompletedOnboarding => 'Continue',
      _ => 'Continue',
    };

    final scrollContent = SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(padding, padding, padding, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                step == 3
                    ? Icons.play_circle_rounded
                    : isOffline
                    ? Icons.cloud_off_rounded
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
              if (!state.hasCompletedOnboarding)
                Text(
                  'Step $step of 3',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: colors.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          if (step == 1) ..._stepOne(context, theme, colors),
          if (step == 2)
            ..._stepTwo(context, theme, colors, size, isLarge, isOffline),
          if (step == 3) ..._stepThree(context, theme, colors),
        ],
      ),
    );

    // Pinned footer: Continue always visible, never overlapping the
    // scrolling list, never auto-closing (no auto-dismiss timer).
    final footer = Padding(
      padding: EdgeInsets.fromLTRB(padding, 10, padding, padding),
      child: FocusTraversalGroup(
        child: Wrap(
          spacing: 10,
          runSpacing: 10,
          alignment: WrapAlignment.end,
          children: [
            if (showRetry)
              TextButton(
                onPressed: onDontShowAgain,
                style: _buttonStyle(context, isLarge),
                child: const Text("Don't show again"),
              ),
            if (showRetry)
              OutlinedButton.icon(
                onPressed: onRetry,
                style: _buttonStyle(context, isLarge),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Retry'),
              ),
            Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: (node, event) {
                if (event is KeyDownEvent &&
                    (event.logicalKey == LogicalKeyboardKey.select ||
                        event.logicalKey == LogicalKeyboardKey.enter ||
                        event.logicalKey == LogicalKeyboardKey.space ||
                        event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
                  onContinue();
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: AnimatedScale(
                scale: _continueFocused ? 1.06 : 1,
                duration: const Duration(milliseconds: 150),
                child: FilledButton(
                  key: const ValueKey('first-run-continue-button'),
                  focusNode: _continueFocusNode,
                  autofocus: true,
                  onFocusChange: (focused) {
                    if (mounted && _continueFocused != focused) {
                      setState(() => _continueFocused = focused);
                    }
                  },
                  onPressed: onContinue,
                  style: _buttonStyle(context, isLarge),
                  child: Text(continueLabel),
                ),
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
    // Non-dismissible outside tap / system back; zero edge lines:
    // no border frame on the sheet, ever.
    return PopScope(
      canPop: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: maxWidth,
          maxHeight: size.height * 0.92,
        ),
        child: Container(
          margin: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: radius,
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
            child: ColoredBox(
              color: fill,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(child: scrollContent),
                  footer,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _stepOne(
    BuildContext context,
    ThemeData theme,
    ColorScheme colors,
  ) {
    return [
      Text(
        'Pick your language and optional packs. Nothing downloads '
        '${kTvOnly ? 'until you press OK on Continue.' : 'until you tap Continue.'}',
        style: theme.textTheme.bodyMedium?.copyWith(
          color: colors.onSurfaceVariant,
          height: 1.35,
        ),
      ),
      const SizedBox(height: 18),
      Text(
        'Your language',
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
      const SizedBox(height: 4),
      Text(
        'Hindi core providers install first. Change it any time in Settings.',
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
              onSelected: (_) => onChooseLanguage(language.code),
            ),
        ],
      ),
      const SizedBox(height: 18),
      Text(
        'Optional packs',
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
      const SizedBox(height: 4),
      Text(
        'Not needed to start watching. Add them now or later in Settings.',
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
              onSelected: (selected) => onTogglePack(pack.id, selected),
            ),
        ],
      ),
    ];
  }

  List<Widget> _stepTwo(
    BuildContext context,
    ThemeData theme,
    ColorScheme colors,
    Size size,
    bool isLarge,
    bool isOffline,
  ) {
    final bundledReadyName = state.bundledReady
        ? state.items
              .firstWhere(
                (i) =>
                    i.source == FirstRunItemSource.bundled && i.status.isReady,
              )
              .name
        : null;
    final subtitle =
        state.message ??
        (isOffline
            ? "We couldn't reach the plugin repository. "
                  'Check your connection and try again.'
            : switch (state.phase) {
                FirstRunPhase.finished when !state.hasFailures =>
                  'All plugins installed.',
                _ => 'Downloading your plugins. This happens once.',
              });
    final indeterminate = state.progressIsIndeterminate;
    final showCounts =
        state.totalIsKnown || state.phase == FirstRunPhase.finished;
    return [
      Text(
        subtitle,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: colors.onSurfaceVariant,
          height: 1.35,
        ),
      ),
      const SizedBox(height: 16),
      if (isOffline)
        Row(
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
                    ? '$bundledReadyName ready · repository unreachable'
                    : 'Repository unreachable',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        )
      else ...[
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
        Text(
          !showCounts || state.totalCount == 0
              ? 'Preparing...'
              : '${state.readyCount} of ${state.totalCount} plugins ready'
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
      if (state.items.isNotEmpty) ...[
        const SizedBox(height: 14),
        for (final item in state.items) _ItemRow(item: item, isLarge: isLarge),
      ],
    ];
  }

  List<Widget> _stepThree(
    BuildContext context,
    ThemeData theme,
    ColorScheme colors,
  ) {
    Widget guide(IconData icon, String title, String body) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 24, color: colors.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    body,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return [
      guide(
        Icons.hub_rounded,
        '50+ platforms in one app',
        'Movies, series and anime from 50+ provider platforms, '
            'including Hindi dubbed and dual-audio sources.',
      ),
      guide(
        Icons.search_rounded,
        'Search is at the bottom',
        '${kTvOnly ? 'Use Search on the left rail and type any title. ' : 'Tap Search in the bottom bar and type any title. '}'
            'Results appear as you type.',
      ),
      guide(
        Icons.swap_horiz_rounded,
        'Switch providers anytime',
        '${kTvOnly ? 'Press UP to the provider pill, then OK to switch ' : 'Tap the provider pill at the top of Home to switch '}'
            'platforms. If one source fails, pick another server '
            'from the list — the app never forces a broken one.',
      ),
      guide(
        Icons.play_arrow_rounded,
        'Watch',
        '${kTvOnly ? 'Press OK on Watch to start playback, ' : 'Tap the hero artwork to open details, Watch starts playback, '}'
            'episodes, audio and subtitle tracks.',
      ),
      guide(
        Icons.tv_rounded,
        'TV remote ready',
        'On Android TV use the D-pad to move, OK to select, '
            'and Back to return. Every screen is remote friendly.',
      ),
      guide(
        Icons.notifications_rounded,
        'New release alerts',
        'Turn on release notifications in Settings to get new '
            'movie and series alerts with cover and description.',
      ),
    ];
  }

  ButtonStyle _buttonStyle(BuildContext context, bool isLarge) {
    return ButtonStyle(
      alignment: Alignment.center,
      minimumSize: WidgetStatePropertyAll(Size(0, isLarge ? 56 : 48)),
      padding: WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: isLarge ? 26 : 20, vertical: 12),
      ),
      side: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.focused)) {
          return const BorderSide(
            color: Colors.white,
            width: 2.5,
            strokeAlign: BorderSide.strokeAlignOutside,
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
