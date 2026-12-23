import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:yumeflix/core/theme/design_tokens.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';

/// Why home has nothing to show. The three cases must not read the
/// same: a provider that answered with no rows is not offline, and
/// neither is a provider/site failure.
enum HomeEmptyKind { empty, offline, error }

/// Centres [child] in the space *above* the floating dock and keeps
/// it scrollable when it does not fit.
///
/// [bottomPadding] is the dock clearance the caller computed (home
/// passes its `_homeBottomPadding`, which wraps
/// `CustomBottomNavBar.contentBottomPadding`). It is part of the
/// scroll padding and is subtracted from the centred area, so a
/// call-to-action at the bottom of the column can never sit under
/// the dock — previously these states centred against the full
/// viewport with a flat 24/32 dp pad, and on a phone the dock
/// covered the buttons and ate their taps.
class HomeCenteredScrollView extends StatelessWidget {
  final Widget child;

  /// Clearance reserved below the content (dock + breathing room).
  final double bottomPadding;
  final double horizontalPadding;
  final double topPadding;

  const HomeCenteredScrollView({
    super.key,
    required this.child,
    required this.bottomPadding,
    this.horizontalPadding = 24,
    this.topPadding = 32,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final minHeight = constraints.hasBoundedHeight
            ? math.max(0.0, constraints.maxHeight - topPadding - bottomPadding)
            : 0.0;
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            topPadding,
            horizontalPadding,
            bottomPadding,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minHeight),
            child: Center(child: child),
          ),
        );
      },
    );
  }
}

/// The home "nothing to show" state: empty provider, offline, or
/// load error. Always offers Retry and Set up extensions (plus
/// Downloads where the caller supplies it), so a blank home is
/// never a dead end. Rendered only when home genuinely has no
/// content — never over rails and never instead of the loading
/// skeleton.
class HomeEmptyState extends StatelessWidget {
  final HomeEmptyKind kind;

  /// Active provider name, named in the empty copy so the user can
  /// tell *which* provider returned nothing.
  final String? providerName;

  /// Raw error text, shown (selectable) for [HomeEmptyKind.error].
  final String? errorDetails;

  final VoidCallback onRetry;
  final VoidCallback onSetupExtensions;
  final VoidCallback? onGoToDownloads;

  /// Dock clearance; see [HomeCenteredScrollView].
  final double bottomPadding;

  /// D-pad/TV: land focus on Retry so the state is operable
  /// without a pointer.
  final bool autofocusRetry;

  const HomeEmptyState({
    super.key,
    required this.kind,
    required this.onRetry,
    required this.onSetupExtensions,
    required this.bottomPadding,
    this.providerName,
    this.errorDetails,
    this.onGoToDownloads,
    this.autofocusRetry = false,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);

    final (icon, title, body) = switch (kind) {
      HomeEmptyKind.empty => (
        Icons.movie_filter_outlined,
        providerName == null || providerName!.isEmpty
            ? 'No content yet'
            : '$providerName returned no content',
        'This provider loaded, but there are no rows to show. '
            'Try again, or set up a different extension.',
      ),
      HomeEmptyKind.offline => (
        Icons.wifi_off_rounded,
        l10n.noInternetConnection,
        l10n.checkConnectionOrDownloads,
      ),
      HomeEmptyKind.error => (
        Icons.cloud_off_rounded,
        l10n.siteNotReachable,
        l10n.tryVpnOrConnection,
      ),
    };

    return HomeCenteredScrollView(
      bottomPadding: bottomPadding,
      child: ConstrainedBox(
        // Cap the measure on widescreen/TV so title/body stay a
        // centred block instead of one very long line.
        constraints: const BoxConstraints(maxWidth: 560),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 72,
              color: kind == HomeEmptyKind.empty
                  ? theme.colorScheme.onSurfaceVariant
                  : theme.colorScheme.error,
            ),
            const SizedBox(height: 24),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              body,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (kind == HomeEmptyKind.error &&
                errorDetails != null &&
                errorDetails!.isNotEmpty) ...[
              const SizedBox(height: 24),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(YumeDesign.radiusControl),
                ),
                // Cap + internally scroll long error text: uncapped,
                // a long provider error pushed the buttons down and
                // the text ran under the floating dock. The outer
                // scroll view's dock-aware bottom padding still
                // guarantees the buttons can clear the dock.
                constraints: const BoxConstraints(maxHeight: 140),
                child: SingleChildScrollView(
                  child: SelectableText(
                    l10n.errorDetails(errorDetails!),
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 32),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              alignment: WrapAlignment.center,
              runAlignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  key: const ValueKey('home-empty-retry'),
                  autofocus: autofocusRetry,
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(
                    l10n.retry,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                  ),
                  style: FilledButton.styleFrom(
                    alignment: Alignment.center,
                    minimumSize: const Size(0, 48),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 14,
                    ),
                    shape: const RoundedRectangleBorder(
                      borderRadius: YumeDesign.pillRadius,
                    ),
                  ),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('home-empty-setup-extensions'),
                  onPressed: onSetupExtensions,
                  icon: const Icon(Icons.extension_rounded, size: 18),
                  label: Text(
                    l10n.extensionSetupAction,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                  ),
                  style: OutlinedButton.styleFrom(
                    alignment: Alignment.center,
                    minimumSize: const Size(0, 48),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 14,
                    ),
                    shape: const RoundedRectangleBorder(
                      borderRadius: YumeDesign.pillRadius,
                    ),
                  ),
                ),
                if (onGoToDownloads != null)
                  ElevatedButton.icon(
                    key: const ValueKey('home-empty-downloads'),
                    onPressed: onGoToDownloads,
                    icon: const Icon(
                      Icons.download_for_offline_rounded,
                      size: 18,
                    ),
                    label: Text(
                      l10n.goToDownloads,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: theme.colorScheme.secondaryContainer,
                      foregroundColor: theme.colorScheme.onSecondaryContainer,
                      alignment: Alignment.center,
                      minimumSize: const Size(0, 48),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 14,
                      ),
                      shape: const RoundedRectangleBorder(
                        borderRadius: YumeDesign.pillRadius,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
