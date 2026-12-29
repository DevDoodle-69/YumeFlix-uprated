import 'package:flutter/material.dart';

import '../../core/config/app_flavor.dart';
import '../../core/theme/winter_theme.dart';

/// Winter wordmark dressing (Dec 10–Jan 20 only): a small Santa hat
/// perched on the top-left arm of the Y. Nothing else — no snow caps
/// on the letters, no snowflake. Pointer-transparent, layout size
/// unchanged, hat scaled to the wordmark font size so phone (28) and
/// TV/dashboard (32) both stay proportionate and the Y stays readable.
class WinterWordmark extends StatelessWidget {
  const WinterWordmark({super.key, required this.child, this.fontSize = 28});

  final Widget child;

  /// Wordmark font size the hat scales against (28 phone, 32 TV).
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    if (kTvOnly || !winterThemeActive(WinterThemeMode.auto, DateTime.now())) {
      return child;
    }
    // Exact spec: hat width 1.44x cap-height (~28.8dp at 28pt),
    // height ~24.5dp, offset x -10dp / y -13.5dp, rotation 0,
    // pompom left, brim diagonal overlapping ~31% of the Y.
    final hatWidth = fontSize * 1.03;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        Positioned(
          left: -fontSize * 0.357,
          top: -fontSize * 0.482,
          child: IgnorePointer(
            child: Transform.rotate(
              angle: 0,
              child: Image.asset(
                'assets/images/santa_hat.png',
                width: hatWidth,
                filterQuality: FilterQuality.medium,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
