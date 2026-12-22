import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/theme/design_tokens.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../search_provider.dart';

/// Search did not produce a verdict: the providers could not be
/// reached, some/all of them failed, or there is no provider to
/// search at all. This is deliberately *not* the no-results state —
/// "No results found" is only honest when at least one provider
/// answered and none of the answering providers matched, with no
/// failures hiding a possible match.
class SearchFailureState extends StatelessWidget {
  final SearchFailureKind kind;

  /// Providers that threw, out of [totalProviderCount] searched.
  final int failedProviderCount;
  final int totalProviderCount;

  /// Re-runs the current query.
  final VoidCallback onRetry;

  /// Opens extension setup; offered when there is nothing to
  /// search with (and as an escape hatch on failure).
  final VoidCallback? onSetupExtensions;

  /// Clearance reserved below the card so it centres above the
  /// floating dock instead of under it. Callers pass
  /// `CustomBottomNavBar.contentBottomPadding(context)`.
  final double bottomPadding;

  const SearchFailureState({
    super.key,
    required this.kind,
    required this.onRetry,
    this.failedProviderCount = 0,
    this.totalProviderCount = 0,
    this.onSetupExtensions,
    this.bottomPadding = 24,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);

    final (icon, title, body) = switch (kind) {
      SearchFailureKind.offline => (
        Icons.wifi_off_rounded,
        l10n.noInternetConnection,
        'Search could not reach your providers. '
            'Check your connection, then try again.',
      ),
      SearchFailureKind.error => (
        Icons.cloud_off_rounded,
        'Search could not reach your providers',
        totalProviderCount > 0 &&
                failedProviderCount > 0 &&
                failedProviderCount < totalProviderCount
            ? '$failedProviderCount of $totalProviderCount providers '
                  'failed, so this is not a real "no results". '
                  'Try again in a moment.'
            : 'Every provider failed to answer, so this is not a '
                  'real "no results". Try again in a moment.',
      ),
      SearchFailureKind.noProviders => (
        Icons.extension_off_rounded,
        'No providers to search',
        'No extension is set up for this search yet. '
            'Set up extensions, then try again.',
      ),
    };

    return LayoutBuilder(
      builder: (context, constraints) {
        final minHeight = constraints.hasBoundedHeight
            ? math.max(0.0, constraints.maxHeight - 24 - bottomPadding)
            : 0.0;
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(24, 24, 24, bottomPadding),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minHeight),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Icon(
                      icon,
                      size: 56,
                      color: kind == SearchFailureKind.noProviders
                          ? theme.colorScheme.onSurfaceVariant
                          : theme.colorScheme.error,
                    ),
                    const SizedBox(height: 20),
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      body,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 24),
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      alignment: WrapAlignment.center,
                      runAlignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        FilledButton.icon(
                          key: const ValueKey('search-failure-retry'),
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
                        if (onSetupExtensions != null)
                          OutlinedButton.icon(
                            key: const ValueKey(
                              'search-failure-setup-extensions',
                            ),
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
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
