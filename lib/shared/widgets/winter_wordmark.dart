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
    // Small hat tilted on the Y's top-left corner only (reference
    // match): brim touches the left arm, pompom hangs clear to the
    // left, the letter stays fully readable.
    final hatWidth = fontSize * 0.68;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        Positioned(
          left: -fontSize * 0.40,
          top: -fontSize * 0.42,
          child: IgnorePointer(
            child: Transform.rotate(
              angle: -0.16,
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
