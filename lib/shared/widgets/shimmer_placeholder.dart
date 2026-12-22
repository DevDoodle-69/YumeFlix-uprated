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
        color: isDark ? YumeDesign.surfaceRaised : Colors.grey[300],
        shape: shapeBorder,
      ),
    );

    if (MediaQuery.disableAnimationsOf(context)) return block;

    return Shimmer.fromColors(
      baseColor: isDark ? YumeDesign.surface : Colors.grey[300]!,
      highlightColor: isDark ? YumeDesign.surfaceHighest : Colors.grey[100]!,
      period: const Duration(milliseconds: 1600),
      child: block,
    );
  }
}
