import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Happy New Year 2027 welcome (3.5.15): one premium popup, shown once
/// during Jan 1–7 2027, then never again. Elegant dark glass card,
/// gold 2027, drawn sparkles (no emoji), smooth scale/fade entrance,
/// autofocused button for TV remote. Dismissing persists the flag.
class NewYearWelcome extends StatefulWidget {
  const NewYearWelcome({super.key, required this.child});

  final Widget child;

  static const String prefsKey = 'new_year_2027_welcome_shown';

  /// Welcome window: the first week of 2027.
  static bool inWindow(DateTime now) =>
      now.year == 2027 && now.month == 1 && now.day <= 7;

  @override
  State<NewYearWelcome> createState() => _NewYearWelcomeState();
}

class _NewYearWelcomeState extends State<NewYearWelcome>
    with SingleTickerProviderStateMixin {
  bool _show = false;
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 650),
  );
  late final Animation<double> _fade =
      CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic);
  late final Animation<double> _scale = Tween<double>(begin: 0.92, end: 1)
      .animate(CurvedAnimation(parent: _anim, curve: Curves.easeOutBack));

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    if (!NewYearWelcome.inWindow(DateTime.now())) return;
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(NewYearWelcome.prefsKey) == true) return;
    // Let Home settle first; the welcome glides in over it.
    await Future<void>.delayed(const Duration(milliseconds: 900));
    if (!mounted) return;
    setState(() => _show = true);
    _anim.forward();
  }

  Future<void> _dismiss() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(NewYearWelcome.prefsKey, true);
    await _anim.reverse();
    if (mounted) setState(() => _show = false);
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        if (_show)
          Positioned.fill(
            child: FadeTransition(
              opacity: _fade,
              child: ColoredBox(
                color: Colors.black.withValues(alpha: 0.55),
                child: Center(
                  child: ScaleTransition(
                    scale: _scale,
                    child: _card(context),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _card(BuildContext context) {
    final width = math.min(MediaQuery.sizeOf(context).width - 48, 420.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(28),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: Container(
          width: width,
          padding: const EdgeInsets.fromLTRB(32, 36, 32, 28),
          decoration: BoxDecoration(
            color: const Color(0xFF0B1118).withValues(alpha: 0.82),
            borderRadius: BorderRadius.circular(28),
            border: Border.all(
              color: const Color(0xFFF2C96D).withValues(alpha: 0.35),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                height: 34,
                child: CustomPaint(
                  size: Size(180, 34),
                  painter: _SparklesPainter(),
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                'HAPPY NEW YEAR',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Color(0xFFF2C96D),
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 4,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                '2027',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 64,
                  fontWeight: FontWeight.w800,
                  height: 1.05,
                  letterSpacing: 2,
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'Welcome to a new year of stories.\n'
                'May your watchlist be endless and every\n'
                'stream smooth. Thank you for watching\n'
                'with YumeFlix.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Color(0xFFC7D2DC),
                  fontSize: 15,
                  height: 1.55,
                ),
              ),
              const SizedBox(height: 26),
              FilledButton(
                autofocus: true,
                onPressed: _dismiss,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFF2C96D),
                  foregroundColor: const Color(0xFF1A1405),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 36,
                    vertical: 14,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(999),
                  ),
                  textStyle: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                child: const Text('Start Watching'),
              ),
              const SizedBox(height: 16),
              const Text(
                'Made with \u2665 by NZ R',
                style: TextStyle(color: Color(0xFF7E8B96), fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SparklesPainter extends CustomPainter {
  const _SparklesPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xFFF2C96D)
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    // Deterministic elegant sparkles: four-point stars + dots.
    for (final (fx, fy, r) in [
      (0.08, 0.55, 5.0),
      (0.28, 0.30, 7.0),
      (0.50, 0.55, 9.0),
      (0.72, 0.30, 7.0),
      (0.92, 0.55, 5.0),
    ]) {
      final c = Offset(size.width * fx, size.height * fy);
      canvas.drawLine(c - Offset(0, r), c + Offset(0, r), paint);
      canvas.drawLine(c - Offset(r * 0.7, 0), c + Offset(r * 0.7, 0), paint);
      canvas.drawCircle(c, 1.6, Paint()..color = const Color(0xFFF2C96D));
    }
  }

  @override
  bool shouldRepaint(_SparklesPainter oldDelegate) => false;
}
