import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/core/extensions/base_provider.dart';
import 'package:yumeflix/core/extensions/extension_manager.dart';
import 'package:yumeflix/core/extensions/models/extension_plugin.dart';
import 'package:yumeflix/core/extensions/models/extension_repository.dart';
import 'package:yumeflix/core/storage/settings_repository.dart';
import 'package:yumeflix/core/storage/storage_service.dart';
import 'package:yumeflix/core/theme/app_theme.dart';
import 'package:yumeflix/features/details/presentation/widgets/details_collapsed_bar_fade.dart';
import 'package:yumeflix/features/extensions/providers/extensions_controller.dart';
import 'package:yumeflix/features/extensions/screens/extensions_screen.dart';
import 'package:yumeflix/features/home/presentation/home_screen.dart';
import 'package:yumeflix/features/home/presentation/widgets/dashboard_header_bar.dart';
import 'package:yumeflix/features/home/presentation/widgets/home_empty_state.dart';
import 'package:yumeflix/features/settings/presentation/app_version_provider.dart';
import 'package:yumeflix/features/settings/presentation/cache_provider.dart';
import 'package:yumeflix/features/settings/presentation/settings_screen.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';
import 'package:yumeflix/shared/widgets/custom_bottom_nav.dart';
import 'package:yumeflix/shared/widgets/glass_card.dart';

/// 3.0.5 layout/clipping regressions (Undroid retest):
/// wordmark truncation, scrolled-home fade, dock translucency,
/// settings/extensions sticky-header half-clipped rows, details
/// Play clipping, extension/repository name truncation and the
/// buried built-in MovieSubLK.

class _FakeProvider extends NovaFlixProvider {
  _FakeProvider(this._name);
  final String _name;
  @override
  String get packageName => 'fake';
  @override
  String get name => _name;
  @override
  String get mainUrl => '';
  @override
  String get version => '1';
  @override
  List<String> get languages => const ['en'];
  @override
  Set<ProviderType> get supportedTypes => {ProviderType.movie};
  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async => const [];
  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => {};
  @override
  Future<MultimediaItem> getDetails(String url) => throw UnimplementedError();
  @override
  Future<List<StreamResult>> loadStreams(String url) async => const [];
}

class _FakeActiveProvider extends ActiveProvider {
  _FakeActiveProvider(this._provider);
  final NovaFlixProvider _provider;
  @override
  NovaFlixProvider? build() => _provider;
}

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
  String? getThemeMode() => 'dark';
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

ExtensionPlugin _plugin({
  required String name,
  required String packageName,
  String repositoryId = 'repo',
}) => ExtensionPlugin(
  packageName: packageName,
  name: name,
  repositoryId: repositoryId,
  sourceUrl: 'https://example.com/$packageName.sky',
  version: 1,
  description: 'desc',
  authors: const ['NZ R'],
  languages: const ['en'],
  manifest: const {},
);

Widget _app(Widget home, {Brightness brightness = Brightness.dark}) {
  return MaterialApp(
    theme: brightness == Brightness.dark
        ? AppTheme.createDarkTheme(null)
        : AppTheme.createLightTheme(null),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    home: home,
  );
}

void main() {
  group('issue 4: wordmark never truncates, pill shrinks', () {
    test('pill allocation leaves the wordmark its full width', () {
      // 360 dp phone, 16 dp insets: 328 available.
      final pill = homeProviderPillMaxWidth(
        availableWidth: 328,
        wordmarkWidth: 140,
      );
      expect(pill, 176); // no duplicate top Search circle anymore
      expect(140 + 12 + pill, lessThanOrEqualTo(328));
      // 320 dp phone.
      expect(
        homeProviderPillMaxWidth(availableWidth: 288, wordmarkWidth: 140),
        136,
      );
      // Ceiling on wide bars, floor on absurdly narrow ones.
      expect(
        homeProviderPillMaxWidth(availableWidth: 900, wordmarkWidth: 140),
        208,
      );
      expect(
        homeProviderPillMaxWidth(availableWidth: 200, wordmarkWidth: 140),
        64,
      );
    });

    testWidgets('dashboard header at narrow width keeps full YumeFlix', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeProviderProvider.overrideWith(
              () => _FakeActiveProvider(
                _FakeProvider('VegaMovies & Rare Long Provider Name'),
              ),
            ),
          ],
          child: _app(
            Scaffold(
              body: DashboardHeaderBar(
                searchFocusNode: FocusNode(),
                onShowProviderSelector: () {},
                onPrevious: () {},
                onNext: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      final wordmark = find.text('YumeFlix');
      expect(wordmark, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(wordmark);
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(tester.widget<Text>(wordmark).overflow, TextOverflow.visible);
    });
  });

  group('issue 5: scrolled-home fade zone', () {
    test('fade is off over the hero, on past it (any wordmark state)', () {
      expect(homeScrolledTopFadeOpacity(0, 560), 0);
      expect(homeScrolledTopFadeOpacity(463, 560), 0);
      expect(homeScrolledTopFadeOpacity(464, 560), 1);
      expect(homeScrolledTopFadeOpacity(2000, 560), 1);
    });
  });

  group('issue 6: dock opacity + error clearance', () {
    testWidgets('dock surface is translucent glass in both themes', (
      tester,
    ) async {
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          _app(
            Scaffold(
              bottomNavigationBar: CustomBottomNavBar(
                currentIndex: 0,
                onTap: (_) {},
              ),
            ),
            brightness: brightness,
          ),
        );
        await tester.pump();
        final surface = tester.widget<GlassSurface>(
          find.descendant(
            of: find.byType(CustomBottomNavBar),
            matching: find.byType(GlassSurface),
          ),
        );
        // 3.2.1 glass: translucent real fill, dense fake fill,
        // strong dock-only blur keeps behind-text unreadable.
        expect(surface.fill!.a, inInclusiveRange(0.65, 0.85));
        expect(surface.fakeFill!.a, greaterThanOrEqualTo(0.92));
        expect(surface.sigma, greaterThanOrEqualTo(18));
      }
      expect(CustomBottomNavBar.fillAlphaDark, inInclusiveRange(0.65, 0.80));
      expect(CustomBottomNavBar.fillAlphaLight, inInclusiveRange(0.65, 0.85));
    });

    testWidgets('long error text is capped, buttons stay clear', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: HomeEmptyState(
              kind: HomeEmptyKind.error,
              providerName: 'MovieSubLK',
              errorDetails: List.filled(60, 'provider error line').join('\n'),
              onRetry: () {},
              onSetupExtensions: () {},
              bottomPadding: 120,
            ),
          ),
        ),
      );
      await tester.pump();
      final box = tester.widget<Container>(
        find.ancestor(
          of: find.byType(SelectableText),
          matching: find.byType(Container),
        ),
      );
      expect(box.constraints!.maxHeight, 140);
      final retry = find.byKey(const ValueKey('home-empty-retry'));
      expect(retry, findsOneWidget);
      // Above the dock zone (dock top is ~74 dp from the bottom).
      expect(tester.getBottomLeft(retry).dy, lessThan(700 - 74));
    });
  });

  group('issue 7: settings/extensions sticky headers', () {
    testWidgets('settings fade is fully on after a 10 dp scroll', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsRepositoryProvider.overrideWithValue(
              _FakeSettingsRepository(),
            ),
            cacheSizeProvider.overrideWith((ref) async => 2048),
            appVersionProvider.overrideWith((ref) async => '3.0.5'),
          ],
          child: _app(const SettingsScreen()),
        ),
      );
      await tester.pumpAndSettle();
      final fade = find.byKey(const ValueKey('settings-header-fade'));
      expect(fade, findsOneWidget);
      expect(tester.getSize(fade).height, 96);
      final gradient =
          (tester.widget<DecoratedBox>(fade).decoration as BoxDecoration)
                  .gradient!
              as LinearGradient;
      expect(gradient.stops, [0.0, 0.78, 1.0]); // 3.0.9 longer opaque plateau
      expect(gradient.colors[0].a, 1);
      expect(gradient.colors[1].a, 1);
      expect(gradient.colors[2].a, 0);
      final appBar = tester.widget<AppBar>(find.byType(AppBar));
      expect(appBar.backgroundColor!.a, 1);

      Opacity fadeOpacity() => tester.widget<Opacity>(
        find.ancestor(of: fade, matching: find.byType(Opacity)).first,
      );
      expect(fadeOpacity().opacity, 0, reason: 'off at rest');
      final list = tester.widget<ListView>(find.byType(ListView));
      // Dock-aware bottom padding (floor 124 without injected inset).
      expect((list.padding! as EdgeInsets).bottom, greaterThanOrEqualTo(124));
      list.controller!.jumpTo(10);
      await tester.pump();
      expect(
        fadeOpacity().opacity,
        1,
        reason:
            'a row 10 dp under the bar must not sit behind a '
            'half-opacity fade (the half-clipped row)',
      );
    });

    testWidgets('extensions fade turns on when a tab list scrolls', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final plugins = [
        for (var i = 0; i < 12; i++)
          _plugin(name: 'Provider $i', packageName: 'p$i'),
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            extensionsControllerProvider.overrideWith(
              () => _FakeExtensionsController(
                ExtensionsSuccess(
                  installedPlugins: plugins,
                  repositories: const [],
                  availablePlugins: const {},
                  availableUpdates: const {},
                ),
              ),
            ),
            extensionManagerProvider.overrideWith(
              () => _FakeExtensionManager(),
            ),
          ],
          child: _app(const ExtensionsScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      final fade = find.byKey(const ValueKey('extensions-header-fade'));
      expect(fade, findsOneWidget);
      final gradient =
          (tester.widget<DecoratedBox>(fade).decoration as BoxDecoration)
                  .gradient!
              as LinearGradient;
      expect(gradient.stops, [0.0, 0.78, 1.0]); // 3.0.9 longer opaque plateau
      expect(gradient.colors[1].a, 1);
      final appBar = tester.widget<AppBar>(find.byType(AppBar));
      expect(appBar.backgroundColor!.a, 1);

      Opacity fadeOpacity() => tester.widget<Opacity>(
        find.ancestor(of: fade, matching: find.byType(Opacity)).first,
      );
      expect(fadeOpacity().opacity, 0, reason: 'off at rest');
      await tester.drag(find.byType(ListView).first, const Offset(0, -160));
      await tester.pump();
      expect(fadeOpacity().opacity, 1);
    });
  });

  group('issue 8: details collapsed-bar fade', () {
    testWidgets('plateau gradient, 48 dp tall', (tester) async {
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
      expect(tester.getSize(fade).height, 48);
      final gradient =
          (tester.widget<DecoratedBox>(fade).decoration as BoxDecoration)
                  .gradient!
              as LinearGradient;
      expect(gradient.stops, [0.0, 0.68, 1.0]);
      expect(gradient.colors[1].a, 1);
      expect(gradient.colors.last.a, 0);
    });
  });

  group('issue 9: extension names + built-in MovieSubLK', () {
    testWidgets(
      'MovieSubLK is first in Installed with full name + Built-in chip; '
      'long names wrap instead of truncating',
      (tester) async {
        tester.view.physicalSize = const Size(360, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final movieSubLk = _plugin(
          name: 'MovieSubLK',
          packageName: 'com.moviesublk.yumeflix',
          repositoryId: 'Bundled',
        );
        final vega = _plugin(name: 'VegaMovies & Rare', packageName: 'vega');
        final others = [
          for (var i = 0; i < 6; i++)
            _plugin(name: 'Provider $i', packageName: 'p$i'),
        ];
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              extensionsControllerProvider.overrideWith(
                () => _FakeExtensionsController(
                  ExtensionsSuccess(
                    installedPlugins: [...others, vega, movieSubLk],
                    repositories: [
                      ExtensionRepository(
                        name: 'raw.githubusercontent.com/example/yumeflix-repo.json',
                        url: 'https://raw.githubusercontent.com/example/yumeflix-repo.json',
                        pluginLists: const [],
                      ),
                    ],
                    // Catalog contains the others but NOT the bundled
                    // plugin — the old partition buried it below.
                    availablePlugins: {
                      'repo': [...others, vega],
                    },
                    availableUpdates: const {},
                  ),
                ),
              ),
              extensionManagerProvider.overrideWith(
                () => _FakeExtensionManager(),
              ),
            ],
            child: _app(const ExtensionsScreen()),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));

        final title = find.text('MovieSubLK');
        expect(title, findsOneWidget);
        expect(
          tester.renderObject<RenderParagraph>(title).didExceedMaxLines,
          isFalse,
        );
        expect(find.text('Built-in'), findsOneWidget);
        // First installed row: above every other provider row.
        for (final other in ['Provider 0', 'VegaMovies & Rare']) {
          expect(
            tester.getTopLeft(title).dy,
            lessThan(tester.getTopLeft(find.text(other)).dy),
            reason: 'MovieSubLK must be locatable at the top',
          );
        }
        // Not in the "not in repositories" section.
        expect(find.textContaining('not in repositories'), findsNothing);

        final vegaTitle = find.text('VegaMovies & Rare');
        expect(vegaTitle, findsOneWidget);
        expect(tester.widget<Text>(vegaTitle).maxLines, 2);
        expect(
          tester.renderObject<RenderParagraph>(vegaTitle).didExceedMaxLines,
          isFalse,
          reason: 'two lines: full name, no VegaMovies & R…',
        );
      },
    );

    testWidgets('repository host/path name gets two lines', (tester) async {
      tester.view.physicalSize = const Size(360, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const repoName = 'raw.githubusercontent.com/example/yumeflix-repo.json';
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            extensionsControllerProvider.overrideWith(
              () => _FakeExtensionsController(
                ExtensionsSuccess(
                  installedPlugins: const [],
                  repositories: [
                    ExtensionRepository(
                      name: repoName,
                      url: 'https://$repoName',
                      pluginLists: const [],
                    ),
                  ],
                  availablePlugins: const {},
                  availableUpdates: const {},
                ),
              ),
            ),
            extensionManagerProvider.overrideWith(
              () => _FakeExtensionManager(),
            ),
          ],
          child: _app(const ExtensionsScreen()),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Repositories'));
      await tester.pumpAndSettle();
      final title = find.text(repoName);
      expect(title, findsOneWidget);
      expect(tester.widget<Text>(title).maxLines, 2);
      // Test-font glyphs are far wider than Outfit, so assert the
      // allocated width (two full lines of it) rather than glyph fit.
      expect(
        tester.renderObject<RenderParagraph>(title).constraints.maxWidth,
        greaterThan(240),
      );
    });
  });
}
