import 'package:flutter/material.dart';

/// How opaque the dissolve strip under a details screen's collapsed
/// bar should be at scroll [offset].
///
/// The strip only exists once the hero has (nearly) finished
/// collapsing — while the backdrop is still expanded it would wash
/// over artwork. It ramps in over the last [fadeHeight] of the
/// collapse, so by the time content starts sliding under the pinned
/// bar the strip is fully opaque at its top edge and section
/// headers ('Episodes', 'Synopsis') dissolve before they reach the
/// floating back/bookmark circles instead of sliding under/through
/// them half-readable.
double detailsBarFadeOpacity({
  required double offset,
  required double expandedHeight,
  required double collapsedHeight,
  double fadeHeight = DetailsCollapsedBarFade.height,
}) {
  final collapseEnd = expandedHeight - collapsedHeight;
  if (collapseEnd <= 0) return 1;
  return ((offset - (collapseEnd - fadeHeight)) / fadeHeight).clamp(0.0, 1.0);
}

/// Canvas-coloured dissolve strip pinned directly under a details
/// screen's collapsed app bar (the parent positions it; this only
/// paints). Pair it with an *opaque* app-bar background: the bar
/// occludes content in the button zone, this strip fades content
/// out on its way there, so nothing is ever half-clipped or
/// readable through the glass circles. Pointer-transparent.
///
/// The gradient has an opaque plateau, not a bare ramp: the old
/// 28 dp canvas-to-transparent ramp left the Play button's top edge
/// half-faded (readable, sliced) under the collapsed bar while
/// scrolling. 48 dp total, fully opaque for the first half, so a
/// button is gone before its top reaches the bar.
class DetailsCollapsedBarFade extends StatelessWidget {
  const DetailsCollapsedBarFade({
    super.key,
    required this.opacity,
    required this.color,
  });

  /// Strip height below the bar.
  static const double height = 48;

  /// Fraction of [height] that is fully opaque before dissolving.
  static const double plateauFraction = 0.68;

  /// 0 while the hero is expanded, 1 once collapsed. See
  /// [detailsBarFadeOpacity].
  final double opacity;

  /// The canvas colour content dissolves into (scaffold background).
  final Color color;

  @override
  Widget build(BuildContext context) {
    if (opacity <= 0) return const SizedBox.shrink();
    return IgnorePointer(
      child: Opacity(
        opacity: opacity,
        child: DecoratedBox(
          key: const ValueKey('details-collapsed-bar-fade'),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [color, color, color.withValues(alpha: 0)],
              stops: const [0.0, plateauFraction, 1.0],
            ),
          ),
          child: const SizedBox(height: height, width: double.infinity),
        ),
      ),
    );
  }
}
