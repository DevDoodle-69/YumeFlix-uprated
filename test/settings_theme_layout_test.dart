import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/features/settings/presentation/widgets/settings_widgets.dart';

/// Regression test for the 3.0.1 Settings screenshot: "App Theme"
/// rendered vertically, one letter per line, because the
/// System/Dark/Light pills sat in a ListTile trailing slot and starved
/// the title of width — and tapping the row still opened the old
/// Choose Theme dialog.
///
/// The theme row is now label-on-top with a full-width segmented
/// control below it. This pumps that row (inside its group card, with
/// the rows that follow it) at a 360 dp phone width and pins the
/// geometry: wide horizontal label, three equal segments below it,
/// no overflow, and tapping a segment fires the callback with no
/// dialog anywhere.
void main() {
  testWidgets('theme row at 360dp: horizontal label, segments below, '
      'tap selects without a dialog', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final changes = <ThemeMode>[];
    var selected = ThemeMode.dark;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ListView(
              children: [
                SettingsGroup(
                  title: 'Appearance & Interface',
                  description: 'Theme, language and layout',
                  children: [
                    SettingsThemeTile(
                      subtitle: 'Appearance for the whole app',
                      selected: selected,
                      onChanged: (mode) {
                        changes.add(mode);
                        setState(() => selected = mode);
                      },
                    ),
                    SettingsTile(
                      icon: Icons.translate_rounded,
                      title: 'Language',
                      subtitle: 'English',
                      onTap: () {},
                    ),
                    SettingsTile(
                      icon: Icons.history_rounded,
                      title:
                          'A very long settings label that must wrap '
                          'at word boundaries',
                      subtitle:
                          'And a subtitle long enough to wrap onto '
                          'a second line instead of squeezing',
                      isLast: true,
                      trailing: Switch(value: true, onChanged: (_) {}),
                      onTap: () {},
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // The label is a horizontal line of text, not a vertical column
    // of single letters: wide, and one line tall.
    final labelSize = tester.getSize(find.text('App Theme'));
    expect(
      labelSize.width,
      greaterThan(60),
      reason:
          '"App Theme" must not be squeezed to ~1 character wide; '
          'got $labelSize',
    );
    expect(labelSize.height, lessThan(30));

    // All three segments are present, on one line below the label,
    // at equal widths.
    for (final label in ['System', 'Dark', 'Light']) {
      expect(find.text(label), findsOneWidget);
    }
    final labelCenter = tester.getCenter(find.text('App Theme'));
    final segmentCenters = [
      for (final label in ['System', 'Dark', 'Light'])
        tester.getCenter(find.text(label)),
    ];
    for (final center in segmentCenters) {
      expect(
        center.dy,
        greaterThan(labelCenter.dy + 20),
        reason: 'segments sit below the label, never overlapping it',
      );
    }
    expect(segmentCenters[0].dy, closeTo(segmentCenters[1].dy, 1));
    expect(segmentCenters[1].dy, closeTo(segmentCenters[2].dy, 1));
    final segmentGaps = [
      segmentCenters[1].dx - segmentCenters[0].dx,
      segmentCenters[2].dx - segmentCenters[1].dx,
    ];
    expect(segmentGaps[0], closeTo(segmentGaps[1], 2));
    expect(segmentGaps[0], greaterThan(70));

    // The long neighbouring row wrapped instead of overflowing.
    expect(tester.takeException(), isNull);

    // Tapping Light selects it inline — callback fires, no dialog.
    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();
    expect(changes, [ThemeMode.light]);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(Dialog), findsNothing);
    expect(tester.takeException(), isNull);

    // Tapping the label itself also opens nothing.
    await tester.tap(find.text('App Theme'));
    await tester.pumpAndSettle();
    expect(changes, [ThemeMode.light]);
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
