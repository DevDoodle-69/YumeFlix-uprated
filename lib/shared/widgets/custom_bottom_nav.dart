import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';

import '../../core/theme/design_tokens.dart';
import '../../core/theme/winter_theme.dart';
import '../focus/app_focus.dart';
import 'glass_card.dart';

/// The floating liquid-glass dock (phone only; TV/tablet get the
/// sidebar).
///
/// Glass: real clipped backdrop blur on capable phones, fake glass
/// (translucent fill + hairline + shadow, no saveLayer) on TV /
/// low-end via [GlassQualityScope] — the shell installs the scope
/// from the device profile, so this bar no longer defaults to real
/// blur on a low-end phone. Translucent canvas tint over a strong
/// dock-only blur (see [CustomBottomNavBar.fillAlphaDark] /
/// [CustomBottomNavBar.glassSigma]) so content scrolling underneath
/// shows as soft blurred colour shapes, never readable text, and a
/// soft black shadow. No specular top highlight: the white arc it
/// drew along the pill's top edge read as a glow. The active tab is
/// a sliding pill that morphs (spring travel + a brief stretch)
/// between destinations while the icon scales up on the same spring.
///
/// [compact] shrinks the dock while the user scrolls down a phone
/// feed and restores it on scroll up / at the top. It is driven by
/// the shell's scroll listener; the reserved bottom padding never
/// changes with it, so content does not jump, and every tab stays
/// tappable/focusable in both states (nothing is hidden, so D-pad or
/// switch-access focus can never be trapped by the shrink).
class CustomBottomNavBar extends StatelessWidget {
  final int currentIndex;
  final void Function(int) onTap;

  /// Compact (scrolled-down) form: shorter dock, slightly smaller
  /// icons. Phone-only behaviour, driven by the shell.
  final bool compact;

  const CustomBottomNavBar({
    super.key,
    required this.currentIndex,
    required this.onTap,
    this.compact = false,
  });

  /// Full (resting) dock height.
  static const double height = 62;

  /// Compact dock height while scrolling down.
  static const double compactHeight = 52;

  /// Horizontal margin between the dock and the screen edges.
  static const double horizontalMargin = 16;

  /// Dock surface opacity (3.2.1, user asked for a little
  /// transparency + blur glass). History: 0.46/0.62 at sigma 12 let
  /// Settings/Extensions text read *through* the dock, so it was
  /// raised to a near-opaque 0.97/0.98 — which killed the glass.
  /// The fix is pairing, not opacity alone: a translucent tint
  /// (~0.72) over a much stronger dock-only blur ([glassSigma] 22,
  /// vs the app-wide 12) plus a saturation lift. At sigma 22, 15 dp
  /// body text behind the dock is illegible shapes; posters show as
  /// soft colour. Fake glass has no blur to hide text, so it stays
  /// dense — only a hint of translucency there.
  static const double fillAlphaDark = 0.60; // matching floating glass (3.4.8)
  static const double fillAlphaLight = 0.84;
  static const double fakeFillAlphaDark = 0.94;
  static const double fakeFillAlphaLight = 0.96;

  /// Dock-only backdrop blur. Stronger than [YumeDesign.glassSigma]
  /// because the dock floats over scrolling text: this is what
  /// makes the translucent tint safe. Small clipped area, static,
  /// capable phones only (fake glass never pays it).
  static const double glassSigma = 22;

  /// Light theme gets a denser tint (0.84) + stronger blur: at
  /// 0.76/sigma-22 dark text on the cream canvas stayed partially
  /// legible through the dock on Undroid. Still clearly glass —
  /// colour shapes show, words do not.
  static const double glassSigmaLight = 28;

  /// Backdrop saturation lift so blurred artwork stays alive
  /// through the tint instead of greying out.
  static const double glassSaturation = 1.35;

  /// The dock's offset from the screen bottom: the full system
  /// gesture inset plus a 12 dp margin, so the pill always floats
  /// clear above the gesture bar instead of overlapping it (the old
  /// `viewPadding - 8` tucked its bottom edge into the gesture
  /// area). Call this with a context *above* the shell's injected
  /// bottom padding (the shell itself does); contexts inside the
  /// shell already carry the reserved inset in their MediaQuery
  /// padding (viewPadding itself is left untouched by the shell).
  static double bottomInsetFor(BuildContext context) =>
      MediaQuery.viewPaddingOf(context).bottom + 12;

  /// Total vertical space the dock reserves at the bottom of the
  /// screen: dock height + its bottom offset. The shell injects this
  /// into MediaQuery padding for every branch screen.
  static double reservedHeightFor(BuildContext context) =>
      height + bottomInsetFor(context);

  /// Bottom padding a scrollable should add so its last item can
  /// scroll fully clear of the dock, with breathing room. For use
  /// *inside* the shell, where MediaQuery bottom padding already
  /// includes [reservedHeightFor]; on screens without the dock
  /// (TV/widescreen) it degrades to the system inset plus breathing
  /// room. Other screens can adopt this instead of hard-coding a
  /// number that drifts from the dock's real size.
  static double contentBottomPadding(BuildContext context) {
    final padding = MediaQuery.paddingOf(context).bottom;
    // Inside the shell padding already includes the dock reserve
    // (system inset + reserved height, so always >= height + 12);
    // outside it padding is only the system inset and last rows
    // would slide under the floating dock, so reserve the dock
    // there. Never recompute the reserve from an inside-shell
    // context on top of the injected padding — that double-counted
    // the dock and left a dead band under every list.
    final phone = MediaQuery.sizeOf(context).shortestSide < 600;
    final base = !phone
        ? padding
        : padding >= height + 12
        ? padding
        : reservedHeightFor(context);
    return base + 32;
  }

  @override
  Widget build(BuildContext context) {
    final localizations = AppLocalizations.of(context)!;
    final destinations = <_BottomNavDestination>[
      _BottomNavDestination(
        icon: Icons.home_outlined,
        selectedIcon: Icons.home,
        label: localizations.home,
      ),
      _BottomNavDestination(
        icon: Icons.search_outlined,
        selectedIcon: Icons.search,
        label: localizations.search,
      ),
      _BottomNavDestination(
        icon: Icons.video_library_outlined,
        selectedIcon: Icons.video_library,
        label: localizations.library,
      ),
      _BottomNavDestination(
        icon: Icons.settings_outlined,
        selectedIcon: Icons.settings,
        label: localizations.settings,
      ),
    ];

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final count = destinations.length;
    final dockHeight = compact ? compactHeight : height;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final fullWidth = constraints.maxWidth.clamp(0.0, 420.0);
        // The tab Row sits inside the glass surface's 1 dp border, so
        // each cell is (fullWidth - 2) / count wide. Computing the pill
        // from the outer width drifted it right of its icon by up to
        // ~1.75 dp on the last tab.
        final cellWidth = (fullWidth - 2) / count;
        final winter = winterThemeActive(
          WinterThemeMode.auto,
          DateTime.now(),
        );
        return Align(
          alignment: Alignment.bottomCenter,
          heightFactor: 1,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // Bottom frozen fog (winter): soft icy gradient
              // rising behind the dock, posters melt into it.
              // Gradient only — no edge lines, no frame, and
              // IgnorePointer so scroll/taps pass through.
              if (winter)
                Positioned(
                  left: -CustomBottomNavBar.horizontalMargin,
                  right: -CustomBottomNavBar.horizontalMargin,
                  bottom: -24,
                  height: 150,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            const Color(0xFF8FD3FF).withValues(alpha: 0),
                            const Color(0xFF8FD3FF).withValues(
                              alpha: isDark ? 0.10 : 0.16,
                            ),
                            (isDark
                                    ? const Color(0xFF0A1118)
                                    : colorScheme.surface)
                                .withValues(alpha: isDark ? 0.72 : 0.55),
                          ],
                          stops: const [0, 0.55, 1],
                        ),
                      ),
                    ),
                  ),
                ),
              AnimatedContainer(
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 320),
            curve: YumeDesign.curveEmphasized,
            width: fullWidth,
            height: dockHeight,
            child: GlassSurface(
              borderRadius: BorderRadius.circular(dockHeight / 2),
              // No topHighlight: its white arc along the top edge
              // read as a glow over the pill.
              sigma: isDark ? glassSigma : glassSigmaLight,
              saturation: glassSaturation,
              // Liquid glass: translucent canvas tint over a strong
              // blur — content behind shows as soft colour shapes,
              // never readable text (see [fillAlphaDark]). Fake
              // glass (no blur to soften it) needs a denser fill.
              fill: isDark
                  ? Color.alphaBlend(
                      const Color(0xFF8FD3FF).withValues(
                        alpha: winter ? 0.10 : 0,
                      ),
                      YumeDesign.background.withValues(alpha: fillAlphaDark),
                    )
                  : colorScheme.surface.withValues(alpha: fillAlphaLight),
              fakeFill: isDark
                  ? YumeDesign.background.withValues(alpha: fakeFillAlphaDark)
                  : colorScheme.surface.withValues(alpha: fakeFillAlphaLight),
              // Neutral hairline, not white: a bright white border
              // plus the old top highlight was the glowing arc.
              borderColor: colorScheme.onSurface.withValues(
                alpha: isDark ? 0.14 : 0.18,
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // Sliding, morphing active pill. It travels on a
                  // spring curve and stretches slightly mid-flight
                  // (width overshoot keyed to the travel), then
                  // settles — the liquid part of the liquid glass.
                  // Balanced inset on every side (7 horizontal /
                  // 6 vertical) so the green pill sits centred in
                  // its cell with even breathing room, in both the
                  // full and compact dock heights.
                  AnimatedPositioned(
                    duration: reduceMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 420),
                    curve: YumeDesign.curveSpring,
                    left: cellWidth * currentIndex + 7,
                    top: 6,
                    bottom: 6,
                    width: cellWidth - 14,
                    child: _MorphingPill(
                      travelKey: currentIndex,
                      reduceMotion: reduceMotion,
                      color: isDark
                          ? YumeDesign.accentContainer.withValues(alpha: 0.92)
                          : colorScheme.primaryContainer,
                      borderColor: isDark
                          ? YumeDesign.accentLight.withValues(alpha: 0.20)
                          : colorScheme.primary.withValues(alpha: 0.18),
                    ),
                  ),
                  Row(
                    children: [
                      for (final (i, d) in destinations.indexed)
                        Expanded(
                          child: _NavTabCell(
                            destination: d,
                            isSelected: i == currentIndex,
                            compact: compact,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              onTap(i);
                            },
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The active-tab pill. Each time [travelKey] changes it briefly
/// stretches horizontally (scaleX 1 → 1.06 → 1) while the
/// [AnimatedPositioned] around it carries it to the new tab, so the
/// indicator reads as liquid rather than a sliding block. Transform
/// only; no layout, no blur animation.
class _MorphingPill extends StatelessWidget {
  final int travelKey;
  final bool reduceMotion;
  final Color color;
  final Color borderColor;

  const _MorphingPill({
    required this.travelKey,
    required this.reduceMotion,
    required this.color,
    required this.borderColor,
  });

  @override
  Widget build(BuildContext context) {
    final pill = Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: color,
        border: Border.all(color: borderColor, width: 1),
      ),
    );
    if (reduceMotion) return pill;
    return TweenAnimationBuilder<double>(
      // Restart the stretch whenever the destination changes.
      key: ValueKey<int>(travelKey),
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) {
        // sin arch: 0 at both ends, peak stretch mid-travel. Kept
        // small so the pill never bulges past its cell padding.
        final stretch = 1 + 0.06 * math.sin(t * math.pi);
        return Transform.scale(scaleX: stretch, child: child);
      },
      child: pill,
    );
  }
}

class _NavTabCell extends StatefulWidget {
  final _BottomNavDestination destination;
  final bool isSelected;
  final bool compact;
  final VoidCallback onTap;

  const _NavTabCell({
    required this.destination,
    required this.isSelected,
    required this.compact,
    required this.onTap,
  });

  @override
  State<_NavTabCell> createState() => _NavTabCellState();
}

class _NavTabCellState extends State<_NavTabCell> {
  bool _isFocused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    final icon = Icon(
      widget.isSelected
          ? widget.destination.selectedIcon
          : widget.destination.icon,
      color: widget.isSelected
          ? (isDark ? YumeDesign.accentLight : colorScheme.primary)
          // Stronger than onSurfaceVariant: the dock is translucent
          // now, so unselected icons sit over blurred artwork and
          // need the extra contrast to stay perfectly readable.
          : colorScheme.onSurface.withValues(alpha: 0.78),
      size: 24,
    );

    return Semantics(
      button: true,
      selected: widget.isSelected,
      label: widget.destination.label,
      child: Tooltip(
        message: widget.destination.label,
        child: Focus(
          onFocusChange: (focused) => setState(() => _isFocused = focused),
          child: AnimatedContainer(
            duration: AppFocus.duration,
            // A neutral ring, and none of it on a phone being tapped -
            // which is the only place this bar exists, so the accent
            // shadow that used to be here was a television cue on a
            // device with no remote.
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(26),
              // Same width in both states: a ring that only exists when
              // focused insets the centred icon by 2.5 dp on arrival.
              border:
                  AppFocus.border(
                    context,
                    focused: showFocusIndicator(context, _isFocused),
                  ) ??
                  Border.all(
                    color: Colors.transparent,
                    width: AppFocus.ringWidth,
                  ),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(26),
              focusColor: Colors.transparent,
              hoverColor: colorScheme.primary.withValues(alpha: 0.08),
              onTap: widget.onTap,
              child: Center(
                child: AnimatedScale(
                  scale:
                      (widget.isSelected ? 1.14 : 1.0) *
                      (widget.compact ? 0.92 : 1.0),
                  duration: reduceMotion
                      ? Duration.zero
                      : YumeDesign.durationMedium,
                  curve: YumeDesign.curveSpring,
                  child: AnimatedSwitcher(
                    duration: reduceMotion
                        ? Duration.zero
                        : YumeDesign.durationFast,
                    transitionBuilder: (child, animation) => ScaleTransition(
                      scale: animation,
                      child: FadeTransition(opacity: animation, child: child),
                    ),
                    child: KeyedSubtree(
                      key: ValueKey<bool>(widget.isSelected),
                      child: icon,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BottomNavDestination {
  final IconData icon;
  final IconData selectedIcon;
  final String label;

  const _BottomNavDestination({
    required this.icon,
    required this.selectedIcon,
    required this.label,
  });
}
