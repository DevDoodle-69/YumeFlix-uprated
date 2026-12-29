import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/features/details/presentation/widgets/info_back_button.dart';

void main() {
  testWidgets('3.5.1 back arrow tap passes through snow overlay layer',
      (t) async {
    var taps = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) {},
          child: Stack(
            fit: StackFit.expand,
            children: [
              Scaffold(
                body: Stack(
                  children: [
                    const Positioned.fill(child: ColoredBox(color: Colors.black)),
                    InfoBackButton(onPressed: () => taps++),
                  ],
                ),
              ),
              // Snow paint layer exactly as WinterSnowOverlay builds it.
              const Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(painter: _DotPainter()),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await t.tap(find.byKey(InfoBackButton.buttonKey));
    await t.pump();
    expect(taps, 1);
  });

  test('3.5.1 snow overlay stable structure, soft flakes, no tick rebuild',
      () {
    final s = File('lib/shared/widgets/winter_snow_overlay.dart')
        .readAsStringSync();
    // Never bare-child when suppressed (re-parented Navigator).
    expect(s, isNot(contains('if (!active) return widget.child')));
    expect(s, contains('IgnorePointer'));
    // No frame-rate setState rebuild churn.
    expect(s, isNot(contains('if (mounted) setState')));
    expect(s, contains('repaint: _controller'));
    // Soft round flakes only: no crystal/branch spawn, no sparkle crosses.
    expect(s, contains('const shape = _FlakeShape.round'));
    expect(s, isNot(contains('_FlakeShape.branch')));
    expect(s, isNot(contains('_FlakeShape.crystal')));
    expect(s, isNot(contains('Sparkle glints')));
  });

  test('3.5.1 home scroll preserved across hero rotation', () {
    final s = File('lib/features/home/presentation/home_screen.dart')
        .readAsStringSync();
    expect(s, contains("PageStorageKey<String>('home-scroll')"));
  });
}

class _DotPainter extends CustomPainter {
  const _DotPainter();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawCircle(const Offset(30, 30), 4, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_DotPainter oldDelegate) => false;
}
