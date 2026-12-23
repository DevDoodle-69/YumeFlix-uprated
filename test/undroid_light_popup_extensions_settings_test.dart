import 'package:flutter/material.dart';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/extensions/base_provider.dart';
import 'package:yumeflix/core/extensions/extension_manager.dart';
import 'package:yumeflix/core/extensions/models/extension_plugin.dart';
import 'package:yumeflix/core/extensions/models/extension_repository.dart';
import 'package:yumeflix/features/details/presentation/widgets/details_collapsed_bar_fade.dart';
import 'package:yumeflix/shared/widgets/custom_bottom_nav.dart';
import 'package:yumeflix/core/storage/settings_repository.dart';
import 'package:yumeflix/core/storage/storage_service.dart';
import 'package:yumeflix/core/theme/app_theme.dart';
import 'package:yumeflix/features/extensions/providers/extensions_controller.dart';
import 'package:yumeflix/features/extensions/screens/extensions_screen.dart';
import 'package:yumeflix/features/first_run/first_run.dart';
import 'package:yumeflix/features/settings/presentation/app_version_provider.dart';
import 'package:yumeflix/features/settings/presentation/cache_provider.dart';
import 'package:yumeflix/features/settings/presentation/settings_screen.dart';
import 'package:yumeflix/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';

/// Undroid findings 5, 6, 8, 9: light-theme wordmark/status bar,
/// setup-popup translucency + offline honesty, extensions title
/// truncation, settings sticky-header fade.

class _FakeExtensionsController extends ExtensionsController {
  _FakeExtensionsController(this._state);
  final ExtensionsState _state;

  @override
  ExtensionsState build() => _state;

  @override
  Future<void> ensureInitialized() async {}
}

class _FakeExtensionManager extends ExtensionManager {
  @override
  List<NovaFlixProvider> build() => const [];

  @override
  Future<List<PluginSettingDefinition>> getSettingsForPlugin(
    ExtensionPlugin plugin,
  ) async => const [];
}

class _FakeSettingsRepository extends SettingsRepository {
  _FakeSettingsRepository() : super(StorageService());

  @override
  String? getThemeMode() => 'light';
  @override
  bool isWatchHistoryEnabled() => true;
  @override
  String getDefaultHomeScreen() => '/home';
  @override
  bool isGithubProxyEnabled() => false;
  @override
  bool isAlwaysOnTop() => false;
  @override
  String getTitlePosition() => 'below';
  @override
  String? getDownloadDirectory() => null;
  @override
  int getDownloadConcurrency() => 3;
  @override
  int getDownloadChunks() => 1;
  @override
  String getTmdbApiKey() => '';
  @override
  String getPreferredAudioLanguage() => 'all';
  @override
  bool? getFullScreenMode() => false;
}

ExtensionPlugin _movieSubLk({int version = 1}) => ExtensionPlugin(
  packageName: 'moviesublk',
  name: 'MovieSubLK',
  repositoryId: 'bundled',
  sourceUrl: 'assets/moviesublk.sky',
  version: version,
  description: 'Movies with Sinhala subtitles',
  authors: const ['NZ R'],
  languages: const ['si'],
  manifest: const {'hasSettings': true},
);

void main() {
  group('finding 5: light theme wordmark + status bar', () {
    test('status bar icons follow theme brightness', () {
      expect(
        AppTheme.systemOverlayStyleFor(Brightness.light)
            .statusBarIconBrightness,
        Brightness.dark,
        reason: 'dark icons on the cream canvas',
      );
      expect(
        AppTheme.systemOverlayStyleFor(Brightness.dark).statusBarIconBrightness,
        Brightness.light,
        reason: 'light icons on the dark canvas (unchanged)',
      );
      expect(
        AppTheme.createLightTheme(null)
            .appBarTheme
            .systemOverlayStyle
            ?.statusBarIconBrightness,
        Brightness.dark,
      );
      expect(
        AppTheme.createDarkTheme(null)
            .appBarTheme
            .systemOverlayStyle
            ?.statusBarIconBrightness,
        Brightness.light,
      );
    });

    test('empty/no-hero home is never "over hero"', () {
      // The bug: scroll-only check, initialised true, never updated
      // when there is nothing to scroll.
      expect(
        AppTheme.topBarOverHeroArtwork(
          hasHeroContent: false,
          offset: 0,
          heroHeight: 560,
        ),
        isFalse,
      );
      expect(
        AppTheme.topBarOverHeroArtwork(
          hasHeroContent: true,
          offset: 0,
          heroHeight: 560,
        ),
        isTrue,
      );
      expect(
        AppTheme.topBarOverHeroArtwork(
          hasHeroContent: true,
          offset: 900,
          heroHeight: 560,
        ),
        isFalse,
      );
    });

    test('wordmark is theme-coloured off artwork, white on it', () {
      final light = AppTheme.createLightTheme(null).colorScheme;
      expect(
        AppTheme.wordmarkColor(light, overHeroArtwork: false),
        light.onSurface,
      );
      expect(
        AppTheme.wordmarkColor(light, overHeroArtwork: false),
        isNot(Colors.white),
      );
      expect(
        AppTheme.wordmarkColor(light, overHeroArtwork: true),
        Colors.white,
      );
    });

    testWidgets('app bar carries the overlay style into the tree', (
      tester,
    ) async {
      for (final (theme, expected) in [
        (AppTheme.createLightTheme(null), Brightness.dark),
        (AppTheme.createDarkTheme(null), Brightness.light),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(appBar: AppBar(title: const Text('T'))),
          ),
        );
        // ThemeData lerps between pumps; let it land.
        await tester.pumpAndSettle();
        final region = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
          find
              .descendant(
                of: find.byType(AppBar),
                matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
              )
              .first,
        );
        expect(region.value.statusBarIconBrightness, expected);
      }
    });
  });

  group('finding 6: setup popup opacity + offline honesty', () {
    Future<void> pumpSheet(WidgetTester tester, FirstRunSetupState state) {
      return tester.pumpWidget(
        ProviderScope(
          overrides: [
            firstRunSetupProvider.overrideWith(
              () => FirstRunSetupController(
                initialState: state,
                skipRefresh: true,
              ),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.createLightTheme(null),
            home: const Scaffold(body: Center(child: FirstRunSetupSheet())),
          ),
        ),
      );
    }

    testWidgets('offline: bundled ready + unreachable + Retry, no fake 100%', (
      tester,
    ) async {
      await pumpSheet(
        tester,
        const FirstRunSetupState(
          phase: FirstRunPhase.offline,
          shouldShow: true,
          repositoryStatus: FirstRunRepositoryStatus.unreachable,
          items: [
            FirstRunItem(
              id: 'bundled:moviesublk',
              packageName: 'moviesublk',
              name: 'MovieSubLK',
              source: FirstRunItemSource.bundled,
              status: FirstRunItemStatus.done,
            ),
          ],
        ),
      );
      await tester.pump();

      expect(find.text('100%'), findsNothing);
      expect(find.textContaining('1 of 1'), findsNothing);
      expect(find.textContaining('ready to watch'), findsOneWidget);
      expect(find.textContaining('repository unreachable'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWidgets('discovering: no counts/percent, indeterminate bar', (
      tester,
    ) async {
      await pumpSheet(
        tester,
        const FirstRunSetupState(
          phase: FirstRunPhase.discovering,
          shouldShow: true,
          items: [
            FirstRunItem(
              id: 'bundled:moviesublk',
              packageName: 'moviesublk',
              name: 'MovieSubLK',
              source: FirstRunItemSource.bundled,
              status: FirstRunItemStatus.done,
            ),
          ],
        ),
      );
      await tester.pump();

      expect(find.textContaining('1 of 1'), findsNothing);
      expect(find.text('100%'), findsNothing);
      expect(find.textContaining('finding more plugins'), findsOneWidget);
      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value, isNull, reason: 'progressIsIndeterminate');
    });

    testWidgets('popup surface is near-opaque in light theme', (tester) async {
      await pumpSheet(
        tester,
        const FirstRunSetupState(
          phase: FirstRunPhase.installing,
          shouldShow: true,
          items: [
            FirstRunItem(
              id: 'bundled:moviesublk',
              packageName: 'moviesublk',
              name: 'MovieSubLK',
              source: FirstRunItemSource.bundled,
              status: FirstRunItemStatus.downloading,
            ),
          ],
        ),
      );
      await tester.pump();

      final fills = tester
          .widgetList<ColoredBox>(
            find.descendant(
              of: find.byType(FirstRunSetupSheet),
              matching: find.byType(ColoredBox),
            ),
          )
          .map((b) => b.color)
          .toList();
      expect(
        fills.any((c) => c.a >= FirstRunSetupSheet.surfaceAlphaLight),
        isTrue,
        reason: 'home text must not bleed through; fills: $fills',
      );
      expect(FirstRunSetupSheet.scrimColor.a, greaterThanOrEqualTo(0.7));
    });
  });

  group('finding 8: extensions row title', () {
    testWidgets('MovieSubLK is not truncated at phone width', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final plugin = _movieSubLk();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            extensionsControllerProvider.overrideWith(
              () => _FakeExtensionsController(
                ExtensionsSuccess(
                  installedPlugins: [plugin],
                  repositories: const [],
                  availablePlugins: const {},
                  // Worst case trailing row: update + settings + delete.
                  availableUpdates: {'moviesublk': _movieSubLk(version: 2)},
                ),
              ),
            ),
            extensionManagerProvider.overrideWith(
              () => _FakeExtensionManager(),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.createLightTheme(null),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: const ExtensionsScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      final title = find.text('MovieSubLK');
      expect(title, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(title);
      // Layout must allocate the title real width (the bug starved it
      // to ~60dp, rendering "Movie…"); test font metrics differ from
      // Outfit, so assert allocated width, not glyph fit.
      expect(paragraph.constraints.maxWidth, greaterThan(110));
      // The Installed chip still exists — in the subtitle meta line.
      expect(find.text('Installed'), findsWidgets);
    });
  });

  group('finding 9: settings sticky-header fade', () {
    testWidgets('gradient scrim sits under the app bar, pointer-free', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsRepositoryProvider.overrideWithValue(
              _FakeSettingsRepository(),
            ),
            cacheSizeProvider.overrideWith((ref) async => 2048),
            appVersionProvider.overrideWith((ref) async => '3.0.2 +3002'),
          ],
          child: MaterialApp(
            theme: AppTheme.createLightTheme(null),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: const SettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final fade = find.byKey(const ValueKey('settings-header-fade'));
      expect(fade, findsOneWidget);
      final box = tester.widget<DecoratedBox>(fade);
      final gradient =
          (box.decoration as BoxDecoration).gradient! as LinearGradient;
      expect(gradient.colors.first.a, 1);
      expect(gradient.colors.last.a, 0);
      // Opaque plateau, not a bare ramp: the ramp alone left row
      // text half-visible under the title. First half fully opaque.
      expect(gradient.stops, [0.0, 0.78, 1.0]); // 3.0.9 longer opaque plateau
      expect(gradient.colors[1].a, 1);
      expect(
        find.ancestor(of: fade, matching: find.byType(IgnorePointer)),
        findsWidgets,
      );
      // It hugs the top of the body, directly under the sticky bar.
      final listTop = tester.getTopLeft(find.byType(ListView)).dy;
      expect(tester.getTopLeft(fade).dy, listTop);
      expect(tester.getSize(fade).height, 96);
      // The bar itself is opaque now (body-top colour), so nothing
      // scrolls readable under the Settings title.
      final appBar = tester.widget<AppBar>(find.byType(AppBar));
      expect(appBar.backgroundColor, isNot(Colors.transparent));
      expect(appBar.backgroundColor!.a, 1);
      // At rest the fade is off — the first group title sits inside
      // the fade zone and must not be washed. Scrolling turns it on.
      Opacity fadeOpacity() => tester.widget<Opacity>(
        find.ancestor(of: fade, matching: find.byType(Opacity)).first,
      );
      expect(fadeOpacity().opacity, 0);
      await tester.drag(find.byType(ListView), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(fadeOpacity().opacity, 1);
    });
  });

  group('layout fixes: status backdrop, details fade, dock clearance', () {
    test('status icons are light over hero artwork in both themes', () {
      // Light theme + hero at top: light icons (dark ones vanished
      // on the hero gradient); scrolled past / no hero: dark icons.
      expect(
        AppTheme.systemOverlayStyleForBackdrop(
          Brightness.light,
          overHeroArtwork: true,
        ).statusBarIconBrightness,
        Brightness.light,
      );
      expect(
        AppTheme.systemOverlayStyleForBackdrop(
          Brightness.light,
          overHeroArtwork: false,
        ).statusBarIconBrightness,
        Brightness.dark,
      );
      // Dark theme unchanged either way.
      for (final overHero in [true, false]) {
        expect(
          AppTheme.systemOverlayStyleForBackdrop(
            Brightness.dark,
            overHeroArtwork: overHero,
          ).statusBarIconBrightness,
          Brightness.light,
        );
      }
    });

    test('details bar fade ramps in only as collapse completes', () {
      double opacity(double offset) => detailsBarFadeOpacity(
        offset: offset,
        expandedHeight: 400,
        collapsedHeight: 80,
      );
      expect(opacity(0), 0, reason: 'hero expanded: no wash over artwork');
      expect(opacity(272), 0, reason: 'collapse end is 320; ramp is last 48');
      expect(opacity(296), closeTo(0.5, 0.001));
      expect(opacity(320), 1, reason: 'collapsed: fully dissolving');
      expect(opacity(900), 1, reason: 'stays on while content scrolls under');
    });

    testWidgets('details fade strip paints canvas-to-transparent', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  top: 80,
                  left: 0,
                  right: 0,
                  child: DetailsCollapsedBarFade(
                    opacity: 1,
                    color: Color(0xFF101010),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      final fade = find.byKey(const ValueKey('details-collapsed-bar-fade'));
      expect(fade, findsOneWidget);
      expect(tester.getSize(fade).height, DetailsCollapsedBarFade.height);
      final gradient =
          (tester.widget<DecoratedBox>(fade).decoration as BoxDecoration)
                  .gradient!
              as LinearGradient;
      expect(gradient.colors.first.a, 1);
      expect(gradient.colors.last.a, 0);
    });

    testWidgets('Add Repo clears the dock at max scroll', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      // Shell-like MediaQuery: system nav inset 48 (3-button bar)
      // puts the dock top 102 dp above the screen bottom, and the
      // shell injects system + reserved (150) as bottom padding.
      // The old flat 100 dp list padding left Add Repo half under
      // the dock in exactly this configuration.
      const dockTopFromBottom = 102.0;
      final repos = [
        for (var i = 0; i < 8; i++)
          ExtensionRepository(
            name: 'Repo $i',
            url: 'https://example.com/repo$i.json',
            pluginLists: const [],
          ),
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            extensionsControllerProvider.overrideWith(
              () => _FakeExtensionsController(
                ExtensionsSuccess(
                  installedPlugins: const [],
                  repositories: repos,
                  availablePlugins: const {},
                  availableUpdates: const {},
                ),
              ),
            ),
            extensionManagerProvider.overrideWith(
              () => _FakeExtensionManager(),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.createLightTheme(null),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  padding: const EdgeInsets.only(bottom: 150),
                  viewPadding: const EdgeInsets.only(bottom: 150),
                ),
                child: const ExtensionsScreen(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Repositories'));
      await tester.pumpAndSettle();

      // The repositories list carries dock-aware bottom padding.
      final list = tester.widget<ListView>(
        find
            .descendant(
              of: find.byType(TabBarView),
              matching: find.byType(ListView),
            )
            .last,
      );
      expect(
        (list.padding! as EdgeInsets).bottom,
        greaterThan(dockTopFromBottom),
        reason: 'padding must exceed the dock top edge, not a flat 100',
      );
      expect(
        (list.padding! as EdgeInsets).bottom,
        150 + 32, // contentBottomPadding: injected padding + breathing room
      );
      expect(CustomBottomNavBar.height, 62);

      await tester.scrollUntilVisible(
        find.text('Add Repo'),
        200,
        scrollable: find
            .descendant(
              of: find.byType(TabBarView),
              matching: find.byType(Scrollable),
            )
            .last,
      );
      await tester.pumpAndSettle();
      // Fully above the dock zone, so visible and tappable.
      expect(
        tester.getBottomLeft(find.text('Add Repo')).dy,
        lessThan(800 - dockTopFromBottom),
      );
    });
  });

  group('settings buttons: text centred, consistent heights', () {
    testWidgets('segmented pill label group is centred in its segment', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createLightTheme(null),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: SettingsSegmentedPills<ThemeMode>(
                selected: ThemeMode.dark,
                onChanged: (_) {},
                options: const [
                  (
                    value: ThemeMode.system,
                    label: 'System',
                    icon: Icons.brightness_auto_rounded,
                  ),
                  (
                    value: ThemeMode.dark,
                    label: 'Dark',
                    icon: Icons.dark_mode_rounded,
                  ),
                  (
                    value: ThemeMode.light,
                    label: 'Light',
                    icon: Icons.light_mode_rounded,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Track 56 = 48 dp segment + 4 dp padding each side.
      expect(
        tester.getSize(find.byType(SettingsSegmentedPills<ThemeMode>)).height,
        56,
      );
      final segment = find.ancestor(
        of: find.text('Dark'),
        matching: find.byType(InkWell),
      );
      expect(tester.getSize(segment).height, 48);
      // Icon+label group centred as a unit in the segment.
      final groupLeft = tester
          .getTopLeft(find.byIcon(Icons.dark_mode_rounded))
          .dx;
      final groupRight = tester.getTopRight(find.text('Dark')).dx;
      final segmentRect = tester.getRect(segment);
      expect((groupLeft + groupRight) / 2, closeTo(segmentRect.center.dx, 1.5));
      expect(
        tester.getCenter(find.text('Dark')).dy,
        closeTo(segmentRect.center.dy, 1.5),
      );
    });

    testWidgets('material buttons centre text at 48 dp minimum height', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createLightTheme(null),
          home: Scaffold(
            body: Column(
              children: [
                SizedBox(
                  width: 320,
                  child: FilledButton.icon(
                    onPressed: () {},
                    icon: const Icon(Icons.check_rounded),
                    label: const Text('Save'),
                  ),
                ),
                SizedBox(
                  width: 320,
                  child: TextButton(
                    onPressed: () {},
                    child: const Text('Cancel'),
                  ),
                ),
                IconButton(
                  onPressed: () {},
                  icon: const Icon(Icons.delete_outline),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      for (final label in ['Save', 'Cancel']) {
        final button = find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate(
            (w) => w is FilledButton || w is TextButton,
          ),
        );
        expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
        expect(
          tester.getCenter(find.text(label)).dx,
          closeTo(tester.getCenter(button).dx, 14),
          reason: '$label centred (icon+label group for .icon buttons)',
        );
        expect(
          tester.getCenter(find.text(label)).dy,
          closeTo(tester.getCenter(button).dy, 1.5),
        );
      }
      final iconButton = find.byType(IconButton);
      expect(tester.getSize(iconButton), const Size(48, 48));
    });
  });
}
