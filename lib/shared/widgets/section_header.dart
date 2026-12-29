import 'package:flutter/material.dart';

import '../../core/config/app_flavor.dart';
import '../../core/theme/design_tokens.dart';
import 'glass_card.dart';

/// The 3.0 section header — one header language for every rail on
/// every screen.
///
/// Big bold Outfit title (poster: "Trending Now"), a short muted-sage
/// underline, and an optional trailing action (a glass "View All"
/// pill, a clear button, arrows). No gradient, no glow.
///
/// [StaggeredEntrance] is the cheap entrance used by rails: a one-shot
/// fade + rise + settle-scale, staggered by [YumeDesign.staggerStep]
/// per index and capped at [YumeDesign.staggerMaxItems] so long rails
/// stop animating after the first screenful. It is a single
/// [TweenAnimationBuilder] per item, it runs once, and it never
/// rebuilds the list.
class SectionHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool isLarge;

  const SectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.isLarge = false,
  });

  /// The glass "View All" pill used by rails (poster: top-right of
  /// the section). Kept here so every rail's trailing action looks
  /// identical.
  static Widget viewAllPill({
    required String label,
    required VoidCallback onTap,
  }) {
    return _ViewAllPill(label: label, onTap: onTap);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final titleWidget = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: isLarge
                ? YumeDesign.sectionTitleSizeLarge
                : YumeDesign.sectionTitleSize,
            fontWeight: FontWeight.w800,
            color: theme.colorScheme.onSurface,
            letterSpacing: -0.3,
            height: 1.15,
          ),
        ),
        const SizedBox(height: 6),
        Container(
          width: 30,
          height: 3,
          decoration: BoxDecoration(
            color: YumeDesign.accent,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 6),
          Text(
            subtitle!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: YumeDesign.captionSize,
              fontWeight: FontWeight.w500,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );

    final header = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(child: titleWidget),
        if (trailing != null) ...[const SizedBox(width: 12), trailing!],
      ],
    );

    if (onTap == null) return header;
    return GestureDetector(onTap: onTap, child: header);
  }
}

class _ViewAllPill extends StatelessWidget {
  final String label;
  final VoidCallback onTap;

  const _ViewAllPill({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final foreground = theme.colorScheme.onSurface.withValues(alpha: 0.9);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: YumeDesign.pillRadius,
        child: GlassSurface(
          borderRadius: YumeDesign.pillRadius,
          sigma: YumeDesign.glassSigmaSmall,
          shadow: false,
          fill: theme.brightness == Brightness.dark
              ? theme.colorScheme.onSurface.withValues(alpha: 0.08)
              : Colors.white.withValues(alpha: 0.72),
          fakeFill: theme.brightness == Brightness.dark
              ? YumeDesign.fakeGlassFill
              : Colors.white.withValues(alpha: 0.88),
          borderColor: theme.brightness == Brightness.dark
              ? Colors.white.withValues(alpha: 0.16)
              : Colors.black.withValues(alpha: 0.14),
          // 40 dp tall pill: the old 8 dp vertical padding made a
          // ~34 dp target, under every other header control.
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                fit: FlexFit.loose,
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: foreground,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.arrow_forward_ios_rounded,
                size: 11,
                color: foreground,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One-shot staggered entrance for rail items and section headers.
///
/// Fades in, rises 14 dp and settles from 0.97 scale over
/// [YumeDesign.entranceDuration] on [YumeDesign.curveEntrance],
/// delayed [index] × [YumeDesign.staggerStep], capped so items past
/// the eighth appear immediately. Cheap by design: one
/// [TweenAnimationBuilder] per item, no controller to dispose, no
/// rebuild after the entrance finishes. Honours the platform
/// reduce-motion setting by rendering the child at rest.
class StaggeredEntrance extends StatelessWidget {
  final int index;
  final Widget child;

  const StaggeredEntrance({
    super.key,
    required this.index,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    // TV: no staggered/heavy entrance — instant, compact, smooth.
    if (kTvOnly || MediaQuery.disableAnimationsOf(context)) return child;
    final capped = index.clamp(0, YumeDesign.staggerMaxItems);
    final delay = YumeDesign.staggerStep * capped;
    final total = YumeDesign.entranceDuration + delay;
    // Linear time base: `value` is elapsed/total, so the delay is a
    // real hold at the start rather than a slower animation. Easing
    // is applied to the post-delay progress below.
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: total,
      builder: (context, value, child) {
        final elapsed = value * total.inMilliseconds;
        final raw =
            ((elapsed - delay.inMilliseconds) /
                    YumeDesign.entranceDuration.inMilliseconds)
                .clamp(0.0, 1.0);
        final t = YumeDesign.curveEntrance.transform(raw);
        return Opacity(
          // Floor at 0.75: rail items recycle while scrolling and a
          // from-zero fade replayed as ghost/washed posters,
          // glaring on the light canvas.
          opacity: 0.75 + 0.25 * t,
          child: Transform.translate(
            offset: Offset(0, 8 * (1 - t)),
            child: Transform.scale(scale: 0.985 + 0.015 * t, child: child),
          ),
        );
      },
      child: child,
    );
  }
}
