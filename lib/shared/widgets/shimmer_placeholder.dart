import 'package:flutter/material.dart';
import 'package:shimmer/shimmer.dart';

import '../../core/theme/design_tokens.dart';

/// Loading placeholder in the 3.0 canvas tones: a charcoal-navy block
/// with a slow neutral sweep — no coloured shimmer, no glow. The
/// default corner radius is the poster-card radius so a shimmer rail
/// has exactly the silhouette of the rail it stands in for.
///
/// Honours reduce-motion: with animations disabled it renders as a
/// flat block instead of sweeping forever.
class ShimmerPlaceholder extends StatelessWidget {
  final double? width;
  final double? height;
  final ShapeBorder shapeBorder;

  ShimmerPlaceholder({
    super.key,
    this.width,
    this.height,
    double borderRadius = YumeDesign.radiusCard,
    ShapeBorder shapeBorder = const RoundedRectangleBorder(),
  }) : shapeBorder = borderRadius > 0
           ? RoundedRectangleBorder(
               borderRadius: BorderRadius.all(Radius.circular(borderRadius)),
             )
           : shapeBorder;

  ShimmerPlaceholder.rectangular({
    super.key,
    this.width,
    this.height,
    double borderRadius = 0,
  }) : shapeBorder = RoundedRectangleBorder(
         borderRadius: BorderRadius.all(Radius.circular(borderRadius)),
       );

  const ShimmerPlaceholder.circular({super.key, this.width, this.height})
    : shapeBorder = const CircleBorder();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final block = Container(
      width: width,
      height: height,
      decoration: ShapeDecoration(
        color: isDark ? YumeDesign.surfaceRaised : const Color(0xFFD9D0BF),
        shape: shapeBorder,
      ),
    );

    if (MediaQuery.disableAnimationsOf(context)) return block;

    return Shimmer.fromColors(
      // Light: warm mid-tone base on the cream canvas. grey300 ->
      // grey100 read as blank white cards (fan/search posters
      // 'missing' while merely loading on Undroid).
      baseColor: isDark ? YumeDesign.surface : const Color(0xFFD9D0BF),
      highlightColor: isDark
          ? YumeDesign.surfaceHighest
          : const Color(0xFFE9E1D1),
      period: const Duration(milliseconds: 1600),
      child: block,
    );
  }
}
