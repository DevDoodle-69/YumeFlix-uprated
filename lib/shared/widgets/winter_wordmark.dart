import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/winter_theme.dart';

/// Winter wordmark dressing (Dec 10–Jan 20 only): the Santa hat artwork flopped over the Y plus subtle snow caps resting on
/// the letters. No emoji, no image asset — one tiny CustomPaint,
/// pointer-transparent, layout size unchanged.
class WinterWordmark extends StatelessWidget {
  const WinterWordmark({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!winterThemeActive(WinterThemeMode.auto, DateTime.now())) {
      return child;
    }
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        Positioned(
          left: -11,
          top: -17,
          child: IgnorePointer(
            child: Transform.rotate(
              angle: -0.08,
              child: Image.asset(
                'assets/images/santa_hat.png',
                width: 38,
                filterQuality: FilterQuality.medium,
              ),
            ),
          ),
        ),
        const Positioned(
          left: 18,
          right: 2,
          top: -4,
          height: 10,
          child: IgnorePointer(
            child: CustomPaint(painter: _SnowCapsPainter()),
          ),
        ),
      ],
    );
  }
}

class _SnowCapsPainter extends CustomPainter {
  const _SnowCapsPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.92);
    // Subtle caps at letter-top fractions, varied widths.
    for (final (fraction, width) in [
      (0.04, 15.0),
      (0.22, 18.0),
      (0.40, 14.0),
      (0.58, 17.0),
      (0.76, 14.0),
      (0.90, 12.0),
    ]) {
      final cx = size.width * fraction;
      final cap = Path()
        ..moveTo(cx - width / 2, 6)
        ..quadraticBezierTo(cx - width / 4, 0.5, cx, 1.5)
        ..quadraticBezierTo(cx + width / 4, 0.5, cx + width / 2, 6)
        ..quadraticBezierTo(cx, 8, cx - width / 2, 6)
        ..close();
      canvas.drawPath(cap, paint);
    }
    // One tiny crystal sparkle near the end, drawn not typed.
    final c = Offset(size.width * 0.985, 0);
    final stroke = Paint()
      ..color = const Color(0xFFBFE6FF)
      ..strokeWidth = 1
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 3; i++) {
      final a = i * math.pi / 3;
      canvas.drawLine(
        c - Offset(math.cos(a), math.sin(a)) * 4.6,
        c + Offset(math.cos(a), math.sin(a)) * 4.6,
        stroke,
      );
    }
  }

  @override
  bool shouldRepaint(_SnowCapsPainter oldDelegate) => false;
}
