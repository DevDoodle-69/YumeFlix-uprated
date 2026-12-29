import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/design_tokens.dart';
import '../focus/app_focus.dart';

/// The 3.0 glass primitives. One glass language for the whole app,
/// centralised here because real glass is expensive:
///
/// A [BackdropFilter] forces a saveLayer and re-blurs everything under
/// it whenever that content moves, so the rules are: small clipped
/// areas only (pills, chips, panels — never a full-screen backdrop),
/// a static sigma in the 8–14 range that is never animated, and a
/// fake-glass fallback (translucent dark fill + 1 dp light hairline +
/// soft black shadow, no blur at all) wherever the GPU cannot afford
/// the real thing.
///
/// Which one renders is decided by [GlassQualityScope]: install it
/// near the root (home already does, from the device profile) with
/// [GlassQuality.fake] on TV and low-end devices and
/// [GlassQuality.real] elsewhere. Without a scope the default is real
/// glass, so a widget pumped on its own behaves as before. Any single
/// surface can override with its `quality` parameter.
///
/// * [GlassSurface] — the one implementation everything else is built
///   on. Decoration only: no navigation, no focus handling, no data.
/// * [GlassCard] — a glass panel over artwork.
/// * [GlassChip] — the single chip language: icon + label in a pill.
/// * [GlassIconButton] — the single round icon-button language.
/// Whether a rating is worth showing. Providers report an unrated /
/// unreleased title as 0.0 (or omit the score), and a "star 0.0" chip
/// reads as a real, terrible rating — so null, zero, negative and
/// non-finite ratings render no chip anywhere.
bool isDisplayableRating(double? rating) =>
    rating != null && rating.isFinite && rating > 0;

/// String form of [isDisplayableRating] for providers that carry the
/// rating as text (e.g. an add-on's `imdbRating: "0.0"`).
bool isDisplayableRatingText(String? rating) =>
    isDisplayableRating(double.tryParse(rating?.trim() ?? ''));

/// The one rating format everywhere: one decimal, e.g. "7.6" —
/// rendered with the star as ★ 7.6. Providers hand back "7.600",
/// "7.6/10", "76%"-style strings and raw doubles; normalising at
/// the chip means no surface can show a different shape. Returns
/// null for a rating that should not be shown at all.
String? formatRating(Object? rating) {
  final value = switch (rating) {
    final num n => n.toDouble(),
    final String s => double.tryParse(s.trim().split('/').first.trim()),
    _ => null,
  };
  if (!isDisplayableRating(value)) return null;
  return value!.toStringAsFixed(1);
}

/// Standard saturation colour matrix (luma weights 0.2126/0.7152/0.0722).
List<double> _saturationMatrix(double s) {
  const r = 0.2126, g = 0.7152, b = 0.0722;
  return [
    r + (1 - r) * s, g - g * s, b - b * s, 0, 0, //
    r - r * s, g + (1 - g) * s, b - b * s, 0, 0, //
    r - r * s, g - g * s, b + (1 - b) * s, 0, 0, //
    0, 0, 0, 1, 0,
  ];
}

enum GlassQuality {
  /// BackdropFilter blur at a static sigma.
  real,

  /// Translucent fill + hairline + shadow. No saveLayer, no blur.
  fake,
}

/// Publishes the [GlassQuality] for a subtree.
///
/// The decision belongs to whoever knows the device: home reads
/// `deviceProfileProvider` and installs fake glass when the profile
/// says TV or low-tier. TODO(coordinator): install this once at the
/// app root (main.dart / app_scaffold, outside slice C ownership) so
/// details/explore get the TV fallback too; until then they default
/// to real glass in small areas only.
class GlassQualityScope extends InheritedWidget {
  final GlassQuality quality;

  const GlassQualityScope({
    super.key,
    required this.quality,
    required super.child,
  });

  static GlassQuality of(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<GlassQualityScope>();
    return scope?.quality ?? GlassQuality.real;
  }

  @override
  bool updateShouldNotify(GlassQualityScope oldWidget) =>
      quality != oldWidget.quality;
}

/// The one glass surface. [fill] is the real-glass tint;
/// [fakeFill] is used instead when the resolved quality is fake
/// (defaults to a translucent canvas tint dark enough for white text
/// over bright artwork). The border is always the 1 dp light
/// hairline — over a varied backdrop it is what makes glass read.
class GlassSurface extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final BorderRadius borderRadius;
  final Color? fill;
  final Color? fakeFill;
  final Color? borderColor;
  final double borderWidth;
  final double sigma;
  final bool shadow;
  final GlassQuality? quality;

  /// Backdrop colour saturation multiplier for real glass (1 = none).
  /// A slight boost is what makes frosted glass read as glass rather
  /// than grey fog: colours behind stay alive through the blur.
  /// Ignored on fake glass (no backdrop to saturate).
  final double saturation;

  /// A 1 dp specular highlight along the top edge, fading out toward
  /// the corners — the "liquid glass" catch-light. Used by the
  /// floating bottom dock; off everywhere else.
  final bool topHighlight;

  const GlassSurface({
    super.key,
    required this.child,
    this.padding,
    this.borderRadius = YumeDesign.cardRadius,
    this.fill,
    this.fakeFill,
    this.borderColor,
    this.borderWidth = 1,
    this.sigma = YumeDesign.glassSigma,
    this.shadow = true,
    this.quality,
    this.topHighlight = false,
    this.saturation = 1.0,
  });

  @override
  Widget build(BuildContext context) {
    final resolved = quality ?? GlassQualityScope.of(context);
    final isFake = resolved == GlassQuality.fake;

    final panel = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: isFake
            ? (fakeFill ?? YumeDesign.fakeGlassFill)
            : (fill ?? YumeDesign.glassFill),
        borderRadius: borderRadius,
        border: Border.all(
          color: borderColor ?? YumeDesign.glassBorder,
          width: borderWidth,
        ),
        boxShadow: shadow ? YumeDesign.glassShadow() : null,
      ),
      child: child,
    );

    final content = topHighlight
        ? Stack(
            children: [
              panel,
              Positioned(
                top: 0,
                left: 28,
                right: 28,
                height: 1,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          Colors.white.withValues(alpha: 0),
                          Colors.white.withValues(alpha: 0.38),
                          Colors.white.withValues(alpha: 0),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          )
        : panel;

    if (isFake) {
      return ClipRRect(borderRadius: borderRadius, child: content);
    }
    // Clip first, then blur: the filter only ever touches this
    // surface's own small rect, never the screen behind it at large.
    final blur = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma);
    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter(
        filter: saturation == 1.0
            ? blur
            : ui.ImageFilter.compose(
                outer: ui.ColorFilter.matrix(_saturationMatrix(saturation)),
                inner: blur,
              ),
        child: content,
      ),
    );
  }
}

/// Backdrop blur for dialogs/toasts that respects [GlassQualityScope]:
/// real blur on capable devices, plain child (fake glass) on TV/low-end,
/// where a full-screen saveLayer is a frame-dropper.
class GlassBackdrop extends StatelessWidget {
  final Widget child;
  final double sigma;
  const GlassBackdrop({
    super.key,
    required this.child,
    this.sigma = YumeDesign.glassSigma,
  });

  @override
  Widget build(BuildContext context) {
    if (GlassQualityScope.of(context) == GlassQuality.fake) return child;
    return BackdropFilter(
      filter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
      child: child,
    );
  }
}

/// A glass panel over artwork: neutral translucent fill, hairline
/// border, gentle black shadow. Used for panels and docks, never as
/// a full-screen backdrop, and never with a coloured tint or halo.
class GlassCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final BorderRadius? borderRadius;
  final Color? fill;

  /// Fake-glass fill override (no-blur path). Theme-aware panels whose
  /// text follows the theme must set this: the default dark canvas tint
  /// under light-theme text is unreadable (search empty state, 3.2.3).
  final Color? fakeFill;
  final double sigma;
  final bool showTopHighlight;
  final VoidCallback? onTap;
  final GlassQuality? quality;

  const GlassCard({
    super.key,
    required this.child,
    this.padding,
    this.borderRadius,
    this.fill,
    this.fakeFill,
    this.sigma = YumeDesign.glassSigma,
    // Kept for call-site compatibility; glass is flat neutral, there
    // is no top-highlight wash.
    this.showTopHighlight = false,
    this.onTap,
    this.quality,
  });

  @override
  Widget build(BuildContext context) {
    final radius = borderRadius ?? YumeDesign.cardRadius;
    final content = GlassSurface(
      padding: padding,
      borderRadius: radius,
      fill: fill,
      fakeFill: fakeFill,
      sigma: sigma,
      quality: quality,
      child: child,
    );

    if (onTap == null) return content;
    return Material(
      color: Colors.transparent,
      child: InkWell(onTap: onTap, borderRadius: radius, child: content),
    );
  }
}

/// One chip language for the whole app: a glass pill with an optional
/// leading icon. Used for ratings, years, durations, types, providers
/// and filter states — everywhere a small labelled badge used to be a
/// one-off [Container]. The optional [accent] is the single muted
/// sage accent, used sparingly (the poster's outlined "MOVIE" badge);
/// the default is plain white on neutral glass.
class GlassChip extends StatelessWidget {
  final String label;
  final IconData? icon;
  final Color? accent;
  final bool filled;
  final TextStyle? labelStyle;
  final EdgeInsetsGeometry? padding;
  final GlassQuality? quality;

  const GlassChip({
    super.key,
    required this.label,
    this.icon,
    this.accent,
    this.filled = false,
    this.labelStyle,
    this.padding,
    this.quality,
  });

  /// Accent chip: the muted sage accent as an outlined glass badge,
  /// like the "MOVIE" badge in the key art. Use for the one leading
  /// chip in a row (type, provider).
  factory GlassChip.accent(
    String label, {
    Key? key,
    IconData? icon,
    Color accent = YumeDesign.accentLight,
  }) {
    return GlassChip(
      key: key,
      label: label,
      icon: icon,
      accent: accent,
      filled: true,
    );
  }

  /// A rating chip: ★ + one-decimal value (★ 7.6), in neutral
  /// glass. No amber, no coloured badge. The value is normalised
  /// through [formatRating], so "7.600" and "7.6/10" render the
  /// same as 7.6 everywhere. A non-positive / unparseable value
  /// renders nothing — the central guard, so no call site can show
  /// "star 0.0" by forgetting its own check.
  factory GlassChip.rating(String value, {Key? key}) {
    return GlassChip(
      key: key,
      label: formatRating(value) ?? value,
      icon: Icons.star_rounded,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (icon == Icons.star_rounded && formatRating(label) == null) {
      return const SizedBox.shrink();
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    // Pale sage (accentLight) text on cream was invisible in light theme
    // (MOVIE pill); use the deeper accent there.
    final tint = accent == null
        ? Colors.white
        : (isDark ? accent! : YumeDesign.accent);
    return GlassSurface(
      borderRadius: YumeDesign.pillRadius,
      sigma: YumeDesign.glassSigmaSmall,
      shadow: false,
      quality: quality,
      fill: filled
          ? tint.withValues(alpha: isDark ? 0.16 : 0.14)
          : Colors.black.withValues(alpha: 0.32),
      fakeFill: filled
          ? Color.alphaBlend(
              tint.withValues(alpha: 0.22),
              YumeDesign.fakeGlassFillStrong,
            )
          : YumeDesign.fakeGlassFillStrong,
      borderColor: filled
          ? tint.withValues(alpha: 0.55)
          : Colors.white.withValues(alpha: 0.24),
      padding:
          padding ?? const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: tint),
            const SizedBox(width: 4),
          ],
          // Loose fit: cap the label at the space available (so it
          // ellipsizes) without stretching the pill to fill it.
          Flexible(
            fit: FlexFit.loose,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style:
                  labelStyle ??
                  TextStyle(
                    color: filled ? tint : Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The single round icon-button language for header bars: a glass
/// circle with a centred icon (the poster's search pill). Replaces
/// the assorted `CircleAvatar` + `surfaceContainerHighest` buttons
/// that used to differ per screen.
class GlassIconButton extends StatefulWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;
  final bool highlighted;
  final double size;

  /// When false the button renders dimmed and does not respond to taps
  /// (e.g. carousel arrows with no carousel loaded yet).
  final bool enabled;

  final GlassQuality? quality;

  /// True when the button floats over artwork (details backdrop)
  /// rather than over the scaffold: the glass goes dark and the icon
  /// white in *both* themes. Without this, light theme rendered a
  /// dark icon on a near-transparent white fill over a dark backdrop
  /// (and on fake glass, a dark icon on the dark fake fill).
  final bool onArtwork;
  final FocusNode? focusNode;
  final FocusOnKeyEventCallback? onKeyEvent;

  const GlassIconButton({
    super.key,
    required this.icon,
    this.onTap,
    this.tooltip,
    this.highlighted = false,
    this.size = 40,
    this.enabled = true,
    this.quality,
    this.onArtwork = false,
    this.focusNode,
    this.onKeyEvent,
  });

  @override
  State<GlassIconButton> createState() => _GlassIconButtonState();
}

class _GlassIconButtonState extends State<GlassIconButton> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final size = widget.size;
    final highlighted = widget.highlighted;
    final quality = widget.quality;
    final showFocus = showFocusIndicator(context, _focused);
    final radius = BorderRadius.circular(size / 2);
    // The focus ring thickens the border from 1 to 2.5 dp. Shrink the
    // inner box by the same amount so the button's outer size — and
    // every neighbour in the header row — stays exactly where it was;
    // only the ring grows, inward.
    final borderWidth = showFocus ? AppFocus.ringWidth : 1.0;
    final innerSize = size + 2 - borderWidth * 2;
    final button = GlassSurface(
      borderRadius: radius,
      sigma: YumeDesign.glassSigmaSmall,
      shadow: false,
      quality: quality,
      fill: highlighted
          ? theme.colorScheme.primary.withValues(alpha: 0.85)
          : widget.onArtwork
          ? Colors.black.withValues(alpha: 0.32)
          : theme.colorScheme.onSurface.withValues(alpha: 0.10),
      fakeFill: highlighted
          ? theme.colorScheme.primary.withValues(alpha: 0.9)
          : YumeDesign.fakeGlassFill,
      borderColor: showFocus
          ? AppFocus.ringColor(context)
          : highlighted
          ? theme.colorScheme.primary
          : Colors.white.withValues(alpha: 0.20),
      borderWidth: borderWidth,
      child: SizedBox(
        width: innerSize,
        height: innerSize,
        child: Icon(
          widget.icon,
          size: 19,
          color: highlighted
              ? theme.colorScheme.onPrimary
              : widget.onArtwork
              ? Colors.white
              : theme.colorScheme.onSurface,
        ),
      ),
    );

    final tappable = Focus(
      // InkWell.onKeyEvent is not in Flutter 3.47.5 (CI); the key
      // handler lives on a non-focusable ancestor instead. Events
      // bubble from the focused InkWell to here.
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: widget.onKeyEvent,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          focusNode: widget.focusNode,
          customBorder: const CircleBorder(),
          onTap: widget.enabled ? widget.onTap : null,
          onFocusChange: (focused) => setState(() => _focused = focused),
          child: Opacity(
            opacity: widget.enabled ? 1.0 : 0.35,
            child: AnimatedScale(
              scale: showFocus ? 1.08 : 1.0,
              duration: YumeDesign.durationFast,
              curve: YumeDesign.curveEmphasized,
              child: button,
            ),
          ),
        ),
      ),
    );

    if (widget.tooltip == null) return tappable;
    return Tooltip(message: widget.tooltip!, child: tappable);
  }
}
