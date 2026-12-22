import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/features/player/domain/back_navigation.dart';
import 'package:yumeflix/features/sources/presentation/plugin_sources_sheet.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';

void main() {
  group('LeaveOnceGuard', () {
    test('first claim wins, echoed deliveries are dropped', () {
      final guard = LeaveOnceGuard();
      expect(guard.isLeaving, isFalse);
      expect(guard.tryLeave(), isTrue);
      expect(guard.isLeaving, isTrue);
      // Key event + popRoute, a bouncing remote, an impatient second press
      // into a slow exit transition: all the same leave.
      expect(guard.tryLeave(), isFalse);
      expect(guard.tryLeave(), isFalse);
    });

    test('reset hands the claim back for a leave that never happened', () {
      final guard = LeaveOnceGuard();
      expect(guard.tryLeave(), isTrue);
      guard.reset();
      expect(guard.isLeaving, isFalse);
      expect(guard.tryLeave(), isTrue);
    });
  });

  testWidgets(
    'no-sources sheet: echoed Back pops the sheet once, not the route '
    'under it, and the empty state offers a focused way out',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final target = MultimediaItem(
        title: 'Nothing Found',
        url: '',
        posterUrl: '',
        // No TMDB id: the sheet settles on its empty state without ever
        // reaching a scraper, which is the state Back must escape from.
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (detailsContext) => Scaffold(
                        body: TextButton(
                          onPressed: () =>
                              PluginSourcesSheet.open(detailsContext, target),
                          child: const Text('DETAILS'),
                        ),
                      ),
                    ),
                  ),
                  child: const Text('HOME'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('HOME'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('DETAILS'));
      await tester.pumpAndSettle();

      // Empty state: a real, autofocused way out for the D-pad.
      final context = tester.element(find.byType(PluginSourcesSheet));
      final goBack = find.text(AppLocalizations.of(context)!.goBack);
      expect(goBack, findsOneWidget);
      // The focused node lives inside the Go Back FilledButton (its
      // internal Focus widget is what primaryFocus points at).
      final focusContext = FocusManager.instance.primaryFocus?.context;
      expect(focusContext, isNotNull);
      expect(
        focusContext!.findAncestorWidgetOfExactType<FilledButton>(),
        isNotNull,
      );

      // One Back press delivered twice, with no frame for the exit
      // transition to finish in between. The second delivery must not pop
      // DETAILS underneath the sheet.
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      navigator.maybePop();
      navigator.maybePop();
      await tester.pumpAndSettle();

      expect(find.byType(PluginSourcesSheet), findsNothing);
      expect(find.text('DETAILS'), findsOneWidget);
      expect(find.text('HOME'), findsNothing);
      expect(tester.takeException(), isNull);

      // And a deliberate Back from details still goes home.
      navigator.maybePop();
      await tester.pumpAndSettle();
      expect(find.text('HOME'), findsOneWidget);
    },
  );
}
