import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/features/home/presentation/widgets/home_fan_trio.dart';

/// Regression test for the 3.0.0 fan bug: the side cards did not open
/// on tap, only the centre card did (the old stack was one card wide
/// and the side cards painted — but could not be hit-tested — outside
/// its bounds). A clean tap on ANY card must open that card's title
/// directly; a swipe rotates the centre card without opening anything;
/// and no title text is rendered under (or, in below mode, on) cards.
void main() {
  MultimediaItem item(String title, {double? score}) => MultimediaItem(
    title: title,
    url: 'https://example.com/$title',
    posterUrl: 'https://example.com/$title.jpg',
    score: score,
  );

  final items = [item('Alpha'), item('Bravo'), item('Charlie')];

  Future<List<MultimediaItem>> pumpFan(
    WidgetTester tester, [
    List<MultimediaItem>? fanItems,
  ]) async {
    final opened = <MultimediaItem>[];
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeFanTrio(
            items: fanItems ?? items,
            onTap: opened.add,
            // No network posters in tests; a plain block per card.
            posterBuilder: (context, item) => const ColoredBox(
              color: Colors.blueGrey,
              child: SizedBox.expand(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return opened;
  }

  // Centre starts as items[0]; left is items[2], right is items[1].
  testWidgets('tapping the left card opens the left title', (tester) async {
    final opened = await pumpFan(tester);
    await tester.tap(find.byKey(const ValueKey('home-fan-card-left')));
    await tester.pumpAndSettle();
    expect(opened.map((i) => i.title), ['Charlie']);
  });

  testWidgets('tapping the right card opens the right title', (tester) async {
    final opened = await pumpFan(tester);
    await tester.tap(find.byKey(const ValueKey('home-fan-card-right')));
    await tester.pumpAndSettle();
    expect(opened.map((i) => i.title), ['Bravo']);
  });

  testWidgets('tapping the centre card opens the centre title', (tester) async {
    final opened = await pumpFan(tester);
    await tester.tap(find.byKey(const ValueKey('home-fan-card-centre')));
    await tester.pumpAndSettle();
    expect(opened.map((i) => i.title), ['Alpha']);
  });

  testWidgets('tapping the exposed edge of a side card opens it', (
    tester,
  ) async {
    final opened = await pumpFan(tester);
    // A point near the far left edge of the fan — well outside the
    // centre card, in the region that was dead in 3.0.0.
    final fanRect = tester.getRect(find.byType(HomeFanTrio));
    await tester.tapAt(Offset(fanRect.left + 26, fanRect.center.dy));
    await tester.pumpAndSettle();
    expect(opened.map((i) => i.title), ['Charlie']);
  });

  testWidgets('no title text is rendered under the cards', (tester) async {
    await pumpFan(tester);
    for (final title in ['Alpha', 'Bravo', 'Charlie']) {
      expect(find.text(title), findsNothing);
    }
  });

  testWidgets('swipe rotates the centre card without opening a title', (
    tester,
  ) async {
    final opened = await pumpFan(tester);
    await tester.fling(
      find.byKey(const ValueKey('home-fan-card-centre')),
      const Offset(-220, 0),
      900,
    );
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
    // After swiping left, Bravo is the centre card and opens on tap.
    await tester.tap(find.byKey(const ValueKey('home-fan-card-centre')));
    await tester.pumpAndSettle();
    expect(opened.map((i) => i.title), ['Bravo']);
  });

  testWidgets('a tap landing mid-rotation opens nothing, then the '
      'settled card opens its own title', (tester) async {
    final opened = await pumpFan(tester);
    await tester.fling(
      find.byKey(const ValueKey('home-fan-card-centre')),
      const Offset(-220, 0),
      900,
    );
    // Mid-settle: cards are still moving, so the card painted under
    // the finger is not the card there at release. The tap must not
    // open whichever title happens to slide underneath it.
    await tester.pump(const Duration(milliseconds: 100));
    final fanRect = tester.getRect(find.byType(HomeFanTrio));
    await tester.tapAt(fanRect.center);
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
    // Once settled, the centre card (Bravo after the swipe) opens.
    await tester.tap(find.byKey(const ValueKey('home-fan-card-centre')));
    await tester.pumpAndSettle();
    expect(opened.map((i) => i.title), ['Bravo']);
  });

  testWidgets('a tap held from mid-rotation past the settle still '
      'opens nothing', (tester) async {
    final opened = await pumpFan(tester);
    await tester.fling(
      find.byKey(const ValueKey('home-fan-card-centre')),
      const Offset(-220, 0),
      900,
    );
    await tester.pump(const Duration(milliseconds: 100));
    final fanRect = tester.getRect(find.byType(HomeFanTrio));
    final gesture = await tester.startGesture(fanRect.center);
    await tester.pumpAndSettle();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
  });

  testWidgets('a 0.0 rating chip is not rendered on a fan card', (
    tester,
  ) async {
    await pumpFan(tester, [
      item('Alpha', score: 8.5),
      item('Bravo', score: 0.0),
      item('Charlie'),
    ]);
    expect(find.text('8.5'), findsOneWidget);
    expect(find.text('0.0'), findsNothing);
  });
}
