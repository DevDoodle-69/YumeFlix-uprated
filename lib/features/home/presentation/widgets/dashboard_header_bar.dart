import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yumeflix/core/extensions/extension_manager.dart';
import 'package:yumeflix/core/providers/device_info_provider.dart';
import 'package:yumeflix/core/storage/settings_repository.dart';
import 'package:yumeflix/core/theme/design_tokens.dart';
import 'package:yumeflix/core/utils/layout_constants.dart';
import 'package:yumeflix/features/home/presentation/delegates/home_search_delegate.dart';
import 'package:yumeflix/features/home/presentation/home_provider.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';
import 'package:yumeflix/shared/widgets/cards_wrapper.dart';
import 'package:yumeflix/shared/widgets/glass_card.dart';
import 'package:yumeflix/shared/widgets/winter_wordmark.dart';

/// The widescreen (tablet / TV / desktop) home header, 3.0 layout:
///
/// Big YumeFlix branding grouped left with a safe margin (poster),
/// then hero prev/next glass circles, a glass search capsule, a
/// refresh circle and the glass provider pill top-right. It stays
/// fixed above the scroll view so search and the provider selector
/// are always one D-pad move up from the hero — the hero's
/// `onNavigateUp` lands on [searchFocusNode].
///
/// No fixed height: the row sizes to its tallest pill, so large text
/// scaling grows the bar instead of clipping it.
class DashboardHeaderBar extends ConsumerWidget {
  final FocusNode searchFocusNode;
  final VoidCallback onShowProviderSelector;

  /// Whether the YumeFlix wordmark is shown. Driven by home's
  /// scroll-direction detection: scroll down hides it (fade + slide
  /// up), scroll up / near the top returns it. The wordmark keeps
  /// its layout slot while hidden so nothing else in the row moves,
  /// and it is pointer/semantics-transparent while hidden. Search,
  /// the provider pill and the hero arrows are always visible and
  /// focusable — hiding the wordmark can never trap D-pad focus,
  /// because the wordmark itself is not a focus stop.
  final bool wordmarkVisible;

  /// Wordmark colour hook for the theme layer (see
  /// `HomeScreen.wordmarkColor`). Null keeps the theme colour.
  final Color? wordmarkColor;

  /// Called when the user taps the left arrow (hero previous).
  final VoidCallback? onPrevious;

  /// Called when the user taps the right arrow (hero next).
  final VoidCallback? onNext;

  /// Explicit TV focus graph nodes. Hero Watch UP lands on the
  /// extension dropdown; dropdown LEFT lands on refresh; refresh
  /// LEFT falls through to the shell rail; DOWN returns to Watch.
  final FocusNode? refreshFocusNode;
  final FocusNode? providerFocusNode;
  final FocusNode? heroWatchFocusNode;

  const DashboardHeaderBar({
    super.key,
    required this.searchFocusNode,
    required this.onShowProviderSelector,
    this.wordmarkVisible = true,
    this.wordmarkColor,
    this.onPrevious,
    this.onNext,
    this.refreshFocusNode,
    this.providerFocusNode,
    this.heroWatchFocusNode,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final activeProvider = ref.watch(activeProviderProvider);
    final isTv = ref.watch(deviceProfileProvider).asData?.value.isTv ?? false;
    final hasCarousel = onPrevious != null && onNext != null;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return Padding(
      padding: EdgeInsets.fromLTRB(
        isTv ? 0 : 8,
        isTv ? LayoutConstants.tvOverscanVertical : 10,
        isTv
            ? LayoutConstants.tvOverscanHorizontal
            : LayoutConstants.dashboardContentPadding,
        10,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Wordmark allocated first (measured, full width); the
          // provider pill name ellipsizes into what remains after
          // the fixed controls and a minimum search capsule. A
          // fixed 180 dp name cap overflowed narrower widescreen
          // widths with a long provider name.
          final wordmarkPainter = TextPainter(
            text: TextSpan(
              text: l10n.appTitle,
              style: const TextStyle(
                fontSize: YumeDesign.brandSizeLarge,
                fontFamily: YumeDesign.brandFontFamily,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
                height: 1.1,
              ),
            ),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
            maxLines: 1,
          )..layout();
          final wordmarkWidth = wordmarkPainter.width;
          wordmarkPainter.dispose();
          // Fixed: 28+44+8+44+16 gaps/arrows, 16+44+10 refresh,
          // pill chrome 79, search capsule minimum 96.
          final providerNameMaxWidth =
              (constraints.maxWidth - wordmarkWidth - 210 - 79 - 96).clamp(
                40.0,
                180.0,
              );
          return Row(
            children: [
              if (isTv) const Spacer(),
              // Branding, poster position: big, left, safe margin. Bare
              // text, no background/container; subtle shadow only.
              if (!isTv)
                Transform.translate(
                // A little left on TV, still inside overscan and
                // clear of the rail (content starts at 128).
                offset: Offset(isTv ? -16 : 0, 0),
                child: IgnorePointer(
                  ignoring: !wordmarkVisible,
                  child: ExcludeSemantics(
                    excluding: !wordmarkVisible,
                    child: AnimatedSlide(
                      offset: wordmarkVisible
                          ? Offset.zero
                          : const Offset(0, -0.45),
                      duration: reduceMotion
                          ? Duration.zero
                          : YumeDesign.durationMedium,
                      curve: YumeDesign.curveEmphasized,
                      child: AnimatedOpacity(
                        opacity: wordmarkVisible ? 1 : 0,
                        duration: reduceMotion
                            ? Duration.zero
                            : YumeDesign.durationMedium,
                        curve: YumeDesign.curveEmphasized,
                        child: WinterWordmark(
                          fontSize: YumeDesign.brandSizeLarge,
                          child: Text(
                            l10n.appTitle,
                            maxLines: 1,
                            // Never ellipsize the brand: it is a non-flex
                            // Row child (full intrinsic width); the search
                            // capsule and provider pill shrink instead.
                            softWrap: false,
                            overflow: TextOverflow.visible,
                            style: TextStyle(
                              fontSize: YumeDesign.brandSizeLarge,
                              fontFamily: YumeDesign.brandFontFamily,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.2,
                              color:
                                  wordmarkColor ?? theme.colorScheme.onSurface,
                              height: 1.1,
                              shadows: const [
                                Shadow(
                                  color: Colors.black54,
                                  blurRadius: 8,
                                  offset: Offset(0, 1),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),

              // Hero prev / next — glass circles. TV uses D-pad
              // LEFT/RIGHT on the hero itself; no row arrows there.
              if (!isTv) ...[
                GlassIconButton(
                  icon: Icons.arrow_back_ios_new_rounded,
                  size: 44,
                  tooltip: 'Previous',
                  enabled: hasCarousel,
                  onTap: onPrevious,
                ),
                const SizedBox(width: 8),
                GlassIconButton(
                  icon: Icons.arrow_forward_ios_rounded,
                  size: 44,
                  tooltip: 'Next',
                  enabled: hasCarousel,
                  onTap: onNext,
                ),
              ],
              const SizedBox(width: 16),

              // Glass search capsule (hidden on TV: sidebar search).
              if (!isTv)
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: CardsWrapper(
                        scaleFactor: 1.01,
                        focusNode: searchFocusNode,
                        onTap: () {
                          unawaited(
                            showSearch<void>(
                              context: context,
                              delegate: HomeSearchDelegate(),
                              useRootNavigator: true,
                              maintainState: true,
                            ),
                          );
                        },
                        borderRadius: YumeDesign.pillRadius,
                        child: GlassSurface(
                          borderRadius: YumeDesign.pillRadius,
                          sigma: YumeDesign.glassSigmaSmall,
                          shadow: false,
                          fill: theme.colorScheme.onSurface.withValues(
                            alpha: 0.08,
                          ),
                          fakeFill: YumeDesign.fakeGlassFill,
                          borderColor: Colors.white.withValues(alpha: 0.16),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 13,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.search_rounded,
                                size: 19,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  '${l10n.search}...',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              const SizedBox(width: 16),

              // Refresh — glass circle.
              GlassIconButton(
                icon: Icons.refresh_rounded,
                size: 44,
                tooltip: l10n.retry,
                focusNode: refreshFocusNode,
                onKeyEvent: (node, event) {
                  if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                    return KeyEventResult.ignored;
                  }
                  if (event.logicalKey == LogicalKeyboardKey.arrowRight &&
                      providerFocusNode?.context != null) {
                    providerFocusNode!.requestFocus();
                    return KeyEventResult.handled;
                  }
                  if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
                      heroWatchFocusNode?.context != null) {
                    heroWatchFocusNode!.requestFocus();
                    return KeyEventResult.handled;
                  }
                  // LEFT intentionally ignored: shell bridges to rail.
                  return KeyEventResult.ignored;
                },
                onTap: () => ref.read(homeDataProvider.notifier).fetch(),
              ),
              const SizedBox(width: 10),

              // Provider / extensions pill — glass, poster top-right.
              // A selector showing the active provider's name (which
              // may literally be "4K HD"), not a quality badge; the
              // chevron + tooltip/semantics say so.
              Tooltip(
                message: l10n.selectProvider,
                child: Semantics(
                  button: true,
                  label:
                      '${l10n.selectProvider}: ${activeProvider?.name ?? ref.read(settingsRepositoryProvider).cachedActiveProviderName ?? l10n.none}',
                  child: CardsWrapper(
                    scaleFactor: 1.06,
                    focusNode: providerFocusNode,
                    onKeyEvent: (node, event) {
                      if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                        return KeyEventResult.ignored;
                      }
                      if (event.logicalKey == LogicalKeyboardKey.arrowLeft &&
                          refreshFocusNode?.context != null) {
                        refreshFocusNode!.requestFocus();
                        return KeyEventResult.handled;
                      }
                      if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
                          heroWatchFocusNode?.context != null) {
                        heroWatchFocusNode!.requestFocus();
                        return KeyEventResult.handled;
                      }
                      return KeyEventResult.ignored;
                    },
                    onTap: onShowProviderSelector,
                    borderRadius: YumeDesign.pillRadius,
                    child: GlassSurface(
                      borderRadius: YumeDesign.pillRadius,
                      sigma: YumeDesign.glassSigmaSmall,
                      shadow: false,
                      fill: theme.colorScheme.onSurface.withValues(alpha: 0.08),
                      fakeFill: YumeDesign.fakeGlassFill,
                      borderColor: Colors.white.withValues(alpha: 0.16),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 13,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.extension_rounded,
                            color: theme.colorScheme.onSurface,
                            size: 17,
                          ),
                          const SizedBox(width: 8),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: providerNameMaxWidth,
                            ),
                            child: Text(
                              activeProvider?.name ??
                                  ref
                                      .read(settingsRepositoryProvider)
                                      .cachedActiveProviderName ??
                                  l10n.none,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: theme.colorScheme.onSurface,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                height: 1.15,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.keyboard_arrow_down_rounded,
                            color: theme.colorScheme.onSurface,
                            size: 18,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
