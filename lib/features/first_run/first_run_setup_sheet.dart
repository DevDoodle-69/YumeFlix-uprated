import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
            const Positioned.fill(child: ColoredBox(color: Color(0x8C000000))),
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
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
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
  return decision;
}

class _FirstRunSetupSheetBody extends StatefulWidget {
  const _FirstRunSetupSheetBody({
    required this.state,
    required this.useBlur,
    required this.onRetry,
    required this.onContinue,
    required this.onDontShowAgain,
  });

  final FirstRunSetupState state;
  final bool useBlur;
  final VoidCallback onRetry;
  final VoidCallback onContinue;
  final VoidCallback onDontShowAgain;

  @override
  State<_FirstRunSetupSheetBody> createState() =>
      _FirstRunSetupSheetBodyState();
}

class _FirstRunSetupSheetBodyState extends State<_FirstRunSetupSheetBody> {
  Timer? _autoDismissTimer;
  bool _autoDismissArmed = false;

  @override
  void didUpdateWidget(_FirstRunSetupSheetBody oldWidget) {
    super.didUpdateWidget(oldWidget);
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

    final title = switch (state.phase) {
      FirstRunPhase.offline => 'You are offline',
      FirstRunPhase.finished when state.hasFailures => 'Almost ready',
      FirstRunPhase.finished => 'You are ready to watch',
      _ => state.isResume ? 'Finishing setup' : 'Setting up YumeFlix',
    };
    final subtitle =
        state.message ??
        switch (state.phase) {
          FirstRunPhase.checking ||
          FirstRunPhase.discovering => 'Finding your plugins...',
          FirstRunPhase.installing =>
            'Downloading your plugins. This happens once.',
          FirstRunPhase.finished when !state.hasFailures =>
            'All plugins installed.',
          _ => 'Downloading your plugins. This happens once.',
        };

    final showRetry =
        state.phase == FirstRunPhase.offline ||
        (state.phase == FirstRunPhase.finished && state.hasFailures);
    final showDontShowAgain = showRetry;
    final continueLabel = switch (state.phase) {
      FirstRunPhase.installing ||
      FirstRunPhase.discovering ||
      FirstRunPhase.checking => 'Continue in background',
      _ => 'Continue',
    };
    final indeterminate =
        state.phase == FirstRunPhase.checking ||
        state.phase == FirstRunPhase.discovering;

    final content = Padding(
      padding: EdgeInsets.all(padding),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                state.phase == FirstRunPhase.offline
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
          const SizedBox(height: 18),
          // Overall progress. Semantics live region so screen readers hear
          // progress without stealing D-pad focus.
          Semantics(
            liveRegion: true,
            label: indeterminate
                ? 'Preparing setup'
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
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        state.totalCount == 0
                            ? 'Preparing...'
                            : '${state.readyCount} of ${state.totalCount} '
                                  'plugins ready'
                                  '${state.hasFailures ? ' · ${state.failedCount} failed' : ''}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (!indeterminate)
                      Text(
                        '${state.progressPercent}%',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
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
    );

    final isDark = theme.brightness == Brightness.dark;
    final fill = colors.surface.withValues(alpha: isDark ? 0.72 : 0.82);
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
                  color: colors.surface.withValues(alpha: isDark ? 0.94 : 0.97),
                  child: content,
                ),
        ),
      ),
    );
  }

  ButtonStyle _buttonStyle(bool isLarge) {
    return ButtonStyle(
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
