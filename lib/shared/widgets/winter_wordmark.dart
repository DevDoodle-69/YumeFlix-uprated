import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/winter_theme.dart';

/// Winter wordmark dressing (Dec 10–Jan 20 only): a drawn vector
/// Santa hat flopped over the Y plus subtle snow caps resting on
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
        const Positioned(
          left: -7,
          top: -13,
          child: IgnorePointer(
            child: CustomPaint(size: Size(34, 30), painter: _SantaHatPainter()),
          ),
        ),
        const Positioned(
          left: 18,
          right: 2,
          top: -3,
          height: 8,
          child: IgnorePointer(
            child: CustomPaint(painter: _SnowCapsPainter()),
          ),
        ),
      ],
    );
  }
}

class _SantaHatPainter extends CustomPainter {
  const _SantaHatPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final red = Paint()..color = const Color(0xFFD92323);
    final redDark = Paint()..color = const Color(0xFFB71C1C);
    final white = Paint()..color = Colors.white;
    // Floppy cone leaning left, tip drooping to the pompom.
    final cone = Path()
      ..moveTo(10, 24)
      ..quadraticBezierTo(9, 8, 20, 3)
      ..quadraticBezierTo(27, 0, 31, 7)
      ..quadraticBezierTo(27, 13, 30, 22)
      ..close();
    canvas.drawPath(cone, red);
    final shade = Path()
      ..moveTo(20, 3)
      ..quadraticBezierTo(27, 0, 31, 7)
      ..quadraticBezierTo(27, 13, 30, 22)
      ..lineTo(24, 22)
      ..quadraticBezierTo(22, 10, 20, 3)
      ..close();
    canvas.drawPath(shade, redDark);
    // Drooping tip tail to the left.
    final tail = Path()
      ..moveTo(12, 10)
      ..quadraticBezierTo(3, 12, 4, 21)
      ..quadraticBezierTo(8, 19, 11, 17)
      ..close();
    canvas.drawPath(tail, red);
    // White brim, slightly tilted.
    canvas.save();
    canvas.translate(20, 24);
    canvas.rotate(-0.10);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(-12, -4, 24, 8),
        const Radius.circular(4),
      ),
      white,
    );
    canvas.restore();
    // Pompom.
    canvas.drawCircle(const Offset(4, 23), 4.2, white);
    canvas.drawCircle(
      const Offset(2.8, 21.8),
      1.4,
      Paint()..color = const Color(0xFFE8F2FA),
    );
  }

  @override
  bool shouldRepaint(_SantaHatPainter oldDelegate) => false;
}

class _SnowCapsPainter extends CustomPainter {
  const _SnowCapsPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.92);
    // Subtle caps at letter-top fractions, varied widths.
    for (final (fraction, width) in [
      (0.06, 13.0),
      (0.30, 16.0),
      (0.52, 12.0),
      (0.72, 15.0),
      (0.92, 10.0),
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
    final c = Offset(size.width * 0.97, 2);
    final stroke = Paint()
      ..color = const Color(0xFFBFE6FF)
      ..strokeWidth = 1
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 3; i++) {
      final a = i * math.pi / 3;
      canvas.drawLine(
        c - Offset(math.cos(a), math.sin(a)) * 3.4,
        c + Offset(math.cos(a), math.sin(a)) * 3.4,
        stroke,
      );
    }
  }

  @override
  bool shouldRepaint(_SnowCapsPainter oldDelegate) => false;
}
