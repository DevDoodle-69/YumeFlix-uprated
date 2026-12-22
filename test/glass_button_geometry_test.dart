import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/shared/focus/app_focus.dart';
import 'package:yumeflix/shared/widgets/glass_card.dart';

Widget _app(Widget child) {
  return MaterialApp(
    home: FocusVisibilityScope(
      child: Scaffold(body: Center(child: child)),
    ),
  );
}

void main() {
  testWidgets('GlassIconButton keeps its layout size and icon centre when the '
      'focus ring thickens', (tester) async {
    await tester.pumpWidget(
      _app(GlassIconButton(icon: Icons.arrow_back_rounded, onTap: () {})),
    );

    final button = find.byType(GlassIconButton);
    final icon = find.byIcon(Icons.arrow_back_rounded);
    final sizeBefore = tester.getSize(button);
    final centreBefore = tester.getCenter(icon);

    // Tab both moves focus onto the button and flips the focus
    // indicator visible, so the 2.5 dp ring is actually drawn.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();

    expect(tester.getSize(button), sizeBefore);
    expect(tester.getCenter(icon), centreBefore);
  });

  testWidgets('GlassChip truncates a long label inside a narrow slot', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        const SizedBox(
          width: 120,
          child: GlassChip(
            label: 'A very long provider name that cannot fit',
            icon: Icons.extension_rounded,
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(GlassChip)).width,
      lessThanOrEqualTo(120),
    );
  });
}
