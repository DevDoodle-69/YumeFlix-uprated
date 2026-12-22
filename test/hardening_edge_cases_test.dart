import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/features/home/presentation/home_screen.dart';
import 'package:yumeflix/features/home/presentation/widgets/home_fan_trio.dart';
import 'package:yumeflix/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:yumeflix/shared/widgets/glass_card.dart';

/// 3.0.2 hardening pass: the edge cases a manual device test would
/// catch first — 320 dp width, large text scaling, light theme, and
/// glass controls floating over artwork.
void main() {
  group('homeTopBarOverHero', () {
    test('white wordmark while artwork is under the bar', () {
      expect(homeTopBarOverHero(0, 560), isTrue);
      expect(homeTopBarOverHero(400, 560), isTrue);
    });

    test('theme colour once scrolled past the hero', () {
      expect(homeTopBarOverHero(464, 560), isFalse);
      expect(homeTopBarOverHero(900, 560), isFalse);
    });
  });

  for (final dark in [true, false]) {
    for (final scale in [1.0, 1.6, 2.0]) {
      testWidgets(
        'settings group at 320dp, dark=$dark, textScale=$scale: no overflow',
        (tester) async {
          tester.view.physicalSize = const Size(320, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            MaterialApp(
              theme: dark
                  ? ThemeData.dark(useMaterial3: true)
                  : ThemeData.light(useMaterial3: true),
              home: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                child: Scaffold(
                  body: ListView(
                    children: [
                      SettingsGroup(
                        title: 'Appearance & Interface',
                        description: 'Theme, language and layout',
                        children: [
                          SettingsThemeTile(
                            subtitle: 'Appearance for the whole app',
                            selected: ThemeMode.system,
                            onChanged: (_) {},
                          ),
                          SettingsTile(
                            icon: Icons.translate_rounded,
                            title: 'Default Home Screen',
                            subtitle: 'Home',
                            trailing: Switch(value: true, onChanged: (_) {}),
                            onTap: () {},
                            isLast: true,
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
        },
      );
    }
  }

  testWidgets('fan trio at 320dp: side cards still open their titles', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    MultimediaItem item(String title) => MultimediaItem(
      title: title,
      url: 'https://example.com/$title',
      posterUrl: '',
    );
    final tapped = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeFanTrio(
            items: [item('Alpha'), item('Bravo'), item('Charlie')],
            onTap: (i) => tapped.add(i.title),
            posterBuilder: (context, i) => ColoredBox(
              color: Colors.blueGrey,
              child: Center(child: Text(i.title)),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final size = tester.getSize(find.byType(HomeFanTrio));
    // Exposed left edge = Charlie (wrapped), exposed right = Bravo;
    // centre at rest = Alpha. Every tap opens exactly that card.
    await tester.tapAt(Offset(24, size.height / 2));
    await tester.pumpAndSettle();
    await tester.tapAt(Offset(size.width - 24, size.height / 2));
    await tester.pumpAndSettle();
    expect(tapped, ['Charlie', 'Bravo']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('GlassIconButton onArtwork: white icon in light theme', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(useMaterial3: true),
        home: Scaffold(
          body: GlassIconButton(
            icon: Icons.arrow_back_rounded,
            onArtwork: true,
            onTap: () {},
          ),
        ),
      ),
    );
    final icon = tester.widget<Icon>(find.byIcon(Icons.arrow_back_rounded));
    expect(icon.color, Colors.white);
    expect(tester.takeException(), isNull);
  });
}
