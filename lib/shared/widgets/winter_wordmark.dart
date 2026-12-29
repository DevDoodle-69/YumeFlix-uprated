import 'package:flutter/material.dart';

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
    if (!winterThemeActive(WinterThemeMode.auto, DateTime.now())) {
      return child;
    }
    // Hat width just under one em: brim spans the Y's top arms without
    // covering the letter. Bottom of the brim lands right at the cap
    // line, pompom hanging clear to the left.
    final hatWidth = fontSize * 0.92;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        Positioned(
          left: -fontSize * 0.28,
          top: -fontSize * 0.48,
          child: IgnorePointer(
            child: Transform.rotate(
              angle: -0.08,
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
