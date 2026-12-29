import 'dart:async';

import '../../../shared/widgets/artwork_image.dart';
import '../../../shared/widgets/winter_wordmark.dart';

import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:yumeflix/core/config/app_flavor.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/core/extensions/base_provider.dart';
import 'package:yumeflix/core/extensions/extension_manager.dart';
import 'package:yumeflix/core/storage/settings_repository.dart';
import 'package:yumeflix/core/extensions/models/extension_plugin.dart';
import 'package:yumeflix/core/providers/device_info_provider.dart';
import 'package:yumeflix/core/router/app_router.dart';
import 'package:yumeflix/core/theme/app_theme.dart';
import 'package:yumeflix/core/theme/design_tokens.dart';
import 'package:yumeflix/core/utils/image_utils.dart';
import 'package:yumeflix/core/utils/layout_constants.dart';
import 'package:yumeflix/core/utils/responsive_breakpoints.dart';
import 'package:yumeflix/features/explore/presentation/view_all_screen.dart';
import 'package:yumeflix/features/extensions/providers/extensions_controller.dart';
import 'package:yumeflix/features/first_run/first_run.dart';
import 'package:yumeflix/features/explore/presentation/widgets/media_horizontal_list.dart';
import 'package:yumeflix/features/home/presentation/widgets/continue_watching_section.dart';
import 'package:yumeflix/features/home/presentation/widgets/dashboard_header_bar.dart';
import 'package:yumeflix/features/home/presentation/widgets/home_empty_state.dart';
import 'package:yumeflix/features/home/presentation/widgets/home_fan_trio.dart';
import 'package:yumeflix/features/home/presentation/widgets/synced_progress_section.dart';
import 'package:yumeflix/features/library/presentation/history_provider.dart';
import 'package:yumeflix/features/search/presentation/search_provider.dart';
import 'package:yumeflix/features/settings/presentation/general_settings_provider.dart';
import 'package:yumeflix/features/tracking/data/sync_manager.dart';
import 'package:yumeflix/features/tracking/domain/sync_progress_item.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';
import 'package:yumeflix/shared/focus/app_focus.dart';
import 'package:yumeflix/shared/widgets/cards_wrapper.dart';
import 'package:yumeflix/shared/widgets/custom_bottom_nav.dart';
import 'package:yumeflix/shared/widgets/custom_widgets.dart';
import 'package:yumeflix/shared/widgets/desktop_scroll_wrapper.dart';
import 'package:yumeflix/shared/widgets/glass_card.dart';
import 'package:yumeflix/shared/widgets/section_header.dart';
import 'package:yumeflix/shared/widgets/shimmer_placeholder.dart';

import 'home_provider.dart';
import 'home_state.dart';

/// Home, 3.0 visual rewrite (slice C).
///
/// Poster layout: full-bleed hero artwork, big YumeFlix branding
/// top-left, glass search + provider pills top-right, display title
/// and glass meta badges grouped left over the art, animated dots,
/// then clean poster rails on the charcoal-navy canvas. The fanned/
/// tilted poster treatment from the key art is used only for the
/// phone/tablet-portrait featured row and the no-provider empty
/// state, where nothing has to be D-pad navigated card-by-card;
/// normal rails stay clean for TV.
///
/// Data and navigation are unchanged: same providers, same routes,
/// same callbacks. The old install-extension tutorial dialog is gone
/// — first run is the auto-download popup's job (see
/// [onFirstRunSetup]).
class HomeScreen extends ConsumerStatefulWidget {
  /// First-run setup hook.
  ///
  /// TODO(coordinator): wire the first-run auto-setup here —
  /// `lib/features/first_run/first_run.dart` documents the exact
  /// integration: post-frame
  /// `ref.read(firstRunSetupProvider.notifier).checkAndStart()` plus
  /// `FirstRunSetupOverlay` stacked over the home body (or
  /// `showFirstRunSetupIfNeeded`). This callback is called once,
  /// post-frame, when home first mounts, and is the natural trigger
  /// point. The old step-by-step install tutorial that used to live
  /// in this file was removed for 3.0 and must not come back; the
  /// no-provider state below only offers Select Provider /
  /// Extensions actions.
  final VoidCallback? onFirstRunSetup;

  /// Wordmark colour hook for the theme layer.
  ///
  /// The wordmark widget lives here (phone overlay bar +
  /// [DashboardHeaderBar]), but its legibility rules belong to the
  /// theme work: when this is non-null it overrides the built-in
  /// choice (white over hero artwork, theme colour over scrolled
  /// content) in both bars. Null keeps the current behaviour.
  final Color? wordmarkColor;

  const HomeScreen({super.key, this.onFirstRunSetup, this.wordmarkColor});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

/// Hides the platform scrollbar — replaced by a gradient edge hint.
class _NoScrollbarBehavior extends ScrollBehavior {
  const _NoScrollbarBehavior();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child;
  }
}

/// Scroll-direction state for the home wordmark.
///
/// The wordmark is the only part of the top bar that comes and goes:
/// scrolling down fades/slides it away, scrolling up brings it back,
/// and the glass search button + provider pill never move. Direction
/// is decided from *accumulated* travel with hysteresis — 48 dp of
/// downward travel hides it, 32 dp upward shows it again — so a
/// finger resting on the list, rubber-banding, or small D-pad focus
/// nudges cannot flicker it. Near the top (offset <= 80) it is always
/// shown, whatever the accumulated direction was. Pure and
/// synchronous so the behaviour is unit-testable without a scrollable.
@visibleForTesting
class WordmarkScrollVisibility {
  bool _visible = true;
  double? _lastOffset;
  double _accumulated = 0;

  bool get visible => _visible;

  /// Feeds the latest scroll [offset]; returns the (possibly new)
  /// visibility.
  bool update(double offset) {
    final last = _lastOffset;
    _lastOffset = offset;
    if (offset <= 80) {
      _accumulated = 0;
      _visible = true;
      return _visible;
    }
    if (last == null) return _visible;
    final delta = offset - last;
    if (delta == 0) return _visible;
    // A direction change restarts the accumulation from this delta
    // alone; travel in the same direction keeps adding up.
    if ((_accumulated > 0) != (delta > 0)) {
      _accumulated = delta;
    } else {
      _accumulated += delta;
    }
    if (_accumulated > 48) {
      _visible = false;
    } else if (_accumulated < -32) {
      _visible = true;
    }
    return _visible;
  }
}

/// Whether the phone top bar still sits over hero artwork at scroll
/// [offset] (hero [heroHeight] tall). The bar's wordmark is white
/// over artwork in both themes and theme-coloured over scrolled
/// content — in light theme the old always-onSurface wordmark was
/// dark text over a dark poster, and a fixed white one would vanish
/// over the light canvas when it returns on scroll-up. The 96 dp
/// margin is the top bar's own height plus breathing room, so the
/// colour flips as the artwork leaves from under the bar.
@visibleForTesting
bool homeTopBarOverHero(double offset, double heroHeight) =>
    offset < heroHeight - 96;

/// Opacity of the scrolled-home fade zone under the floating top
/// controls. It exists whenever the bar is past the hero —
/// including while the wordmark is hidden by scroll direction.
/// The previous version keyed it to wordmark visibility, so during
/// a downward scroll (wordmark hidden, the common case) there was
/// no fade at all: the search/provider pills floated straight over
/// the fan poster and 'View All', and the 'Trending' heading was
/// sliced half-readable as it passed under them. At the top
/// (over hero) it is 0 — no permanent band behind the wordmark.
@visibleForTesting
double homeScrolledTopFadeOpacity(double offset, double heroHeight) =>
    homeTopBarOverHero(offset, heroHeight) ? 0 : 1;

/// Max width the phone provider pill may take in a top bar
/// [availableWidth] wide whose wordmark needs [wordmarkWidth].
///
/// The wordmark is allocated its full intrinsic width FIRST and
/// the pill shrinks/ellipsizes into what is left. The old layout
/// did the opposite — wordmark in an [Expanded], pill sized to its
/// (capped) content — so a long provider name starved the wordmark
/// to 'Yume…' at phone width in both themes. Fixed cost: the 12 dp
/// minimum gap between wordmark and pill (the duplicate top Search
/// circle that used to sit between them is gone — the dock has
/// Search). The pill keeps a 64 dp floor (icon + chevron + a few
/// glyphs) and a 208 dp ceiling.
@visibleForTesting
double homeProviderPillMaxWidth({
  required double availableWidth,
  required double wordmarkWidth,
}) {
  const fixedCosts = 12;
  return (availableWidth - wordmarkWidth - fixedCosts).clamp(64.0, 208.0);
}

/// Opacity of the phone hero title block at scroll [offset].
///
/// The title is bottom-anchored inside the hero, so scrolling up
/// carries it straight into the floating search/provider controls —
/// on Undroid "RAY GUNN" collided with the search circle and pill.
/// The block therefore fades out as its top edge approaches the
/// controls zone (status inset + 10 padding + 44 control height)
/// and is fully gone before it can touch them. Pure for testing.
@visibleForTesting
double heroTitleOpacity({
  required double offset,
  required double heroHeight,
  required double topInset,
}) {
  // Title block: bottom-anchored 34 dp above the hero's bottom edge,
  // at most ~150 dp tall (two title lines + badge row).
  final titleTopOnScreen = heroHeight - 34 - 150 - offset;
  final controlsBottom = topInset + 54;
  return ((titleTopOnScreen - (controlsBottom + 10)) / 80).clamp(0.0, 1.0);
}

/// Whether a successful home load has anything at all to render:
/// any non-empty provider rail, or the local continue-watching /
/// synced rows. A provider can answer successfully with an empty
/// map (or only empty rails) — that used to render a scroll view
/// containing nothing but padding, i.e. a silent blank home. The
/// empty state is shown exactly when this is false, and never
/// while loading (the skeleton owns that) or over real content.
@visibleForTesting
bool homeHasVisibleContent({
  required Map<String, List<MultimediaItem>> data,
  required bool hasContinueWatching,
  required bool hasSyncedProgress,
}) {
  if (hasContinueWatching || hasSyncedProgress) return true;
  return data.values.any((rail) => rail.isNotEmpty);
}

/// Lays a hero title out on word boundaries: at most three lines, the
/// font auto-shrunk (down to [minFontSize]) until the longest single
/// word fits [maxWidth] and the whole title fits two lines.
///
/// This replaces a plain `Text(maxLines: 2)`, which breaks a word
/// that is wider than the line mid-word ("UNACCUSTOME / D EARTH").
/// Here lines are built greedily from whole words and rendered as
/// single-line texts, so a mid-word break is impossible; ellipsis is
/// only reachable at the shrink floor, when even the smallest size
/// cannot fit a word (or the title needs a third line, whose words
/// are folded into line two and ellipsized there).
@visibleForTesting
({double fontSize, List<String> lines}) layoutHeroTitle({
  required String title,
  required double maxWidth,
  required double baseFontSize,
  required double minFontSize,
  required TextStyle style,
  required TextScaler textScaler,
}) {
  final words = title
      .trim()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.isEmpty || maxWidth <= 0) {
    return (fontSize: baseFontSize, lines: const <String>[]);
  }

  double measure(String text, double fontSize) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: style.copyWith(fontSize: fontSize),
      ),
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  List<String> greedyLines(double fontSize) {
    final lines = <String>[];
    var current = words.first;
    for (final word in words.skip(1)) {
      final candidate = '$current $word';
      if (measure(candidate, fontSize) <= maxWidth) {
        current = candidate;
      } else {
        lines.add(current);
        current = word;
      }
    }
    lines.add(current);
    return lines;
  }

  bool fits(double fontSize) {
    // Every word must fit on its own line (no mid-word break), and
    // the greedy wrap must fit the two-line budget.
    for (final word in words) {
      if (measure(word, fontSize) > maxWidth) return false;
    }
    return greedyLines(fontSize).length <= 2;
  }

  var fontSize = baseFontSize;
  if (!fits(fontSize)) {
    // Shrink in 1 dp steps to the floor. Titles are short and this
    // runs once per slide change, so the simple loop is fine and
    // lands on the largest size that fits.
    while (fontSize > minFontSize && !fits(fontSize)) {
      fontSize = math.max(minFontSize, fontSize - 1);
    }
  }

  var lines = greedyLines(fontSize);
  if (lines.length > 2) {
    // At the shrink floor with a very long title: fold overflow
    // into line two; the single-line Text ellipsizes it there.
    // Two lines max keeps long names cinematic, never a paragraph.
    lines = [lines[0], lines.skip(1).join(' ')];
  }
  return (fontSize: fontSize, lines: lines);
}

/// Startup skeleton gate timing (3.0.7).
///
/// Research pattern (Nielsen response-time limits; skeleton-screen
/// practice at Netflix/YouTube/Spotify): a skeleton that flashes for
/// <300 ms reads as instability, and one that shimmers forever reads
/// as broken. So: once shown, the skeleton stays at least
/// [minDisplay]; content reveals as soon as it is ready after that,
/// waiting a little longer only for the first hero artwork so the
/// reveal is a finished hero, not a blank block — capped at
/// [artworkCap] so slow artwork never holds the whole home hostage.
/// Cached content (stale-while-revalidate) bypasses the gate
/// entirely: returning users see their home instantly.
@visibleForTesting
abstract final class HomeStartupGate {
  static const Duration minDisplay = Duration(milliseconds: 450);
  static const Duration artworkCap = Duration(milliseconds: 1400);
  static const Duration revealFade = Duration(milliseconds: 350);

  /// Whether the skeleton may give way to [state] yet.
  static bool canReveal({
    required HomeState state,
    required bool minDisplayElapsed,
    required bool heroArtworkReady,
    required bool artworkCapElapsed,
    required bool hasHero,
  }) {
    if (!minDisplayElapsed) return false;
    return switch (state) {
      HomeLoading() => false,
      // Success waits for the hero art (or the cap) so the first
      // thing seen is the finished hero, never an error/blank flash.
      HomeSuccess() => !hasHero || heroArtworkReady || artworkCapElapsed,
      // Terminal states reveal as soon as the anti-flash minimum
      // passes — honest error/empty with Retry, never Restart App.
      _ => true,
    };
  }
}

class _HomeScreenState extends ConsumerState<HomeScreen>
    with AutomaticKeepAliveClientMixin {
  final ScrollController _scrollController = ScrollController();
  final WordmarkScrollVisibility _wordmarkLogic = WordmarkScrollVisibility();
  final ValueNotifier<bool> _wordmarkVisible = ValueNotifier<bool>(true);
  final ValueNotifier<bool> _topBarOverHero = ValueNotifier<bool>(true);
  // Starts shown: at rest (before any scroll) the first rail already
  // sits in the dock zone, and the fade is what stops its cards and
  // ratings reading through the translucent dock. The scroll/metrics
  // listeners turn it off at max scroll (last section clear above
  // the dock) and when nothing can scroll.
  final ValueNotifier<bool> _showBottomFade = ValueNotifier(true);
  final FocusNode _searchFocusNode = FocusNode();
  final FocusNode _refreshFocusNode = FocusNode(debugLabel: 'tv-refresh');
  final FocusNode _providerFocusNode = FocusNode(debugLabel: 'tv-provider');
  final FocusNode _heroWatchFocusNode = FocusNode(debugLabel: 'tv-hero-watch');
  final GlobalKey<_HomeHeroState> _heroKey = GlobalKey<_HomeHeroState>();

  // Startup skeleton gate (see HomeStartupGate). [_gateBypassed] is
  // decided on the first build: content already present then can
  // only be cached/prefetched, and cached content shows instantly.
  bool _gateDecided = false;
  bool _gateBypassed = false;
  bool _minDisplayElapsed = false;
  bool _artworkCapElapsed = false;
  bool _heroArtworkReady = false;
  bool _precacheStarted = false;
  Timer? _minDisplayTimer;
  Timer? _artworkCapTimer;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _minDisplayTimer = Timer(HomeStartupGate.minDisplay, () {
      if (mounted) setState(() => _minDisplayElapsed = true);
    });
    _artworkCapTimer = Timer(HomeStartupGate.artworkCap, () {
      if (mounted) setState(() => _artworkCapElapsed = true);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onFirstRunSetup?.call();
    });
  }

  /// Preloads the first hero backdrop so the skeleton reveals onto
  /// finished artwork. Failure still counts as ready — the hero
  /// placeholder surface is a fine reveal, an error view is not.
  void _precacheFirstHero(List<MultimediaItem> heroItems) {
    if (_precacheStarted || heroItems.isEmpty) return;
    _precacheStarted = true;
    final url = artworkUrlCandidates(heroItems.first.backdropImageUrl);
    if (url.isEmpty) {
      _heroArtworkReady = true;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      precacheImage(
        CachedNetworkImageProvider(url.first, headers: ArtworkImage.headers),
        context,
        onError: (_, _) {
          if (mounted && !_heroArtworkReady) {
            setState(() => _heroArtworkReady = true);
          }
        },
      ).then((_) {
        if (mounted && !_heroArtworkReady) {
          setState(() => _heroArtworkReady = true);
        }
      });
    });
  }

  /// Skeleton until the gate opens, then a crossfade to the real
  /// body. Skeleton geometry mirrors the real layout (hero, fan,
  /// rails), so the reveal has no layout jump.
  Widget _startupGate({
    required HomeState state,
    required List<MultimediaItem> heroItems,
    required bool isWidescreen,
    required Widget child,
  }) {
    if (!_gateDecided) {
      _gateDecided = true;
      _gateBypassed = state is HomeSuccess;
    }
    if (state is HomeSuccess) _precacheFirstHero(heroItems);
    final revealed =
        kTvOnly ||
        _gateBypassed ||
        HomeStartupGate.canReveal(
          state: state,
          minDisplayElapsed: _minDisplayElapsed,
          heroArtworkReady: _heroArtworkReady,
          artworkCapElapsed: _artworkCapElapsed,
          hasHero: heroItems.isNotEmpty,
        );
    final showSkeleton = !revealed || state is HomeLoading;
    return AnimatedSwitcher(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : HomeStartupGate.revealFade,
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      child: showSkeleton
          ? KeyedSubtree(
              key: const ValueKey('home-startup-skeleton'),
              child: _buildLoadingSkeleton(context, isWidescreen: isWidescreen),
            )
          : KeyedSubtree(key: const ValueKey('home-content'), child: child),
    );
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;

    final maxScroll = _scrollController.position.maxScrollExtent;
    final currentScroll = _scrollController.offset;
    final showFade = maxScroll > 0 && currentScroll < maxScroll - 10;
    if (showFade != _showBottomFade.value) {
      _showBottomFade.value = showFade;
    }

    // Wordmark hide/show by scroll direction (both form factors: the
    // phone overlay bar and the widescreen dashboard header). The
    // hysteresis lives in [WordmarkScrollVisibility]; this only
    // publishes changes, so the header rebuilds on flips, not frames.
    final visible = _wordmarkLogic.update(currentScroll);
    if (visible != _wordmarkVisible.value) {
      _wordmarkVisible.value = visible;
    }
    final overHero = homeTopBarOverHero(
      currentScroll,
      _heroHeight(
        MediaQuery.sizeOf(context),
        isLarge: false,
        dpr: MediaQuery.devicePixelRatioOf(context),
      ),
    );
    if (overHero != _topBarOverHero.value) {
      _topBarOverHero.value = overHero;
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _wordmarkVisible.dispose();
    _topBarOverHero.dispose();
    _showBottomFade.dispose();
    _searchFocusNode.dispose();
    _refreshFocusNode.dispose();
    _providerFocusNode.dispose();
    _heroWatchFocusNode.dispose();
    _minDisplayTimer?.cancel();
    _artworkCapTimer?.cancel();
    super.dispose();
  }

  /// Hero items: Trending first (as before), else the first section.
  List<MultimediaItem> _heroItems(HomeState state) {
    if (state is! HomeSuccess || state.data.isEmpty) return const [];
    final trending = state.data['Trending'];
    final source = (trending != null && trending.isNotEmpty)
        ? trending
        : state.data.values.first;
    // Skip items with no artwork at all: rotating onto one showed a
    // blank/black hero with only title + dots.
    return source
        .where((i) => artworkUrlCandidates(i.backdropImageUrl).isNotEmpty)
        .take(7)
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final homeDataAsync = ref.watch(homeDataProvider);
    ref.listen(activeProviderProvider, (previous, next) {
      if (previous?.packageName == next?.packageName) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scrollController.hasClients) {
          _scrollController.jumpTo(0);
        }
      });
    });
    final history = ref.watch(watchHistoryProvider);
    final syncedProgressAsync = ref.watch(syncedProgressProvider);
    final generalSettings = ref.watch(generalSettingsProvider);
    final l10n = AppLocalizations.of(context)!;

    final profile = ref.watch(deviceProfileProvider).asData?.value;
    // Matches AppScaffold's sidebar decision even when this context's
    // width is narrowed by the sidebar. A television needs no clause
    // of its own: isLargeScreen already ORs in DeviceProfile.isTv.
    final isWidescreen =
        profile?.isLargeScreen == true || context.isTabletOrLarger;
    final isTv = profile?.isTv == true;

    // Glass quality is decided here, from the device profile: real
    // backdrop blur on capable phones/tablets/desktops, fake glass
    // (translucent fill + hairline, no saveLayer) on TV and low-end.
    // While the profile is still loading, default to fake — swapping
    // fake->real once is invisible, the reverse would pop.
    final glassQuality = (profile == null || isTv || profile.isLowEnd)
        ? GlassQuality.fake
        : GlassQuality.real;

    final heroItems = _heroItems(homeDataAsync);
    final hasHero = heroItems.length > 1;

    final Widget scaffold;
    if (isWidescreen) {
      final header = ValueListenableBuilder<bool>(
        valueListenable: _wordmarkVisible,
        builder: (context, wordmarkVisible, _) => DashboardHeaderBar(
          searchFocusNode: _searchFocusNode,
          refreshFocusNode: _refreshFocusNode,
          providerFocusNode: _providerFocusNode,
          heroWatchFocusNode: _heroWatchFocusNode,
          wordmarkVisible: true, // TV/widescreen: pinned, never vanishes
          wordmarkColor: widget.wordmarkColor,
          onShowProviderSelector: () => _showProviderSelector(context),
          onPrevious: hasHero ? () => _heroKey.currentState?.previous() : null,
          onNext: hasHero ? () => _heroKey.currentState?.next() : null,
        ),
      );
      final body = _startupGate(
        state: homeDataAsync,
        heroItems: heroItems,
        isWidescreen: true,
        child: _buildBody(
          context,
          homeDataAsync,
          heroItems,
          history,
          generalSettings.watchHistoryEnabled,
          syncedProgressAsync,
          isWidescreen: true,
          isTv: isTv,
          animateArtwork: true,
        ),
      );
      scaffold = Scaffold(
        backgroundColor: Colors.transparent,
        // TV: header floats over the full-bleed hero (wordmark pinned,
        // controls inside overscan) instead of reserving a dead band
        // above a rounded panel. Tablet/desktop keep the column.
        body: isTv
            ? Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(child: body),
                  const Positioned(
                    left: -128,
                    right: 0,
                    top: 0,
                    height: 132,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Color(0x99000000), Color(0x00000000)],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(left: 0, right: 0, top: 0, child: header),
                ],
              )
            : Column(
                children: [
                  header,
                  Expanded(child: body),
                ],
              ),
      );
    } else {
      // Phone: hero art runs full-bleed under a background-less top
      // bar (bare wordmark + glass search/provider pills, poster
      // position). The wordmark hides on scroll down and returns on
      // scroll up; search/provider never leave the screen.
      scaffold = Scaffold(
        extendBodyBehindAppBar: true,
        backgroundColor: Colors.transparent,
        body: Stack(
          children: [
            _startupGate(
              state: homeDataAsync,
              heroItems: heroItems,
              isWidescreen: false,
              child: _buildBody(
                context,
                homeDataAsync,
                heroItems,
                history,
                generalSettings.watchHistoryEnabled,
                syncedProgressAsync,
                isWidescreen: false,
                isTv: false,
                animateArtwork: true,
              ),
            ),
            // Edge-to-edge (3.4.8): NO full-width top overlay at all.
            // Feed runs y0 behind transparent status bar; only the
            // floating provider pill floats over posters.
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: _buildPhoneTopBar(
                context,
                l10n,
                hasHeroContent: heroItems.isNotEmpty,
              ),
            ),
          ],
        ),
      );
    }

    // Status-bar icons follow the backdrop, not just the theme: on
    // the phone the hero artwork (with its dark top shade) runs
    // under the status bar at the top, so light icons there even in
    // light theme — the theme's dark icons vanished on the hero
    // gradient. Scrolled past the hero, or with no hero content, or
    // on widescreen (fixed header above the scroll view, canvas
    // behind the status bar), the theme's own icons return. Reuses
    // the wordmark's over-hero signal; dark theme is light icons in
    // both states, so it never flips.
    return ValueListenableBuilder<bool>(
      valueListenable: _topBarOverHero,
      builder: (context, scrollOverHero, child) {
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: AppTheme.systemOverlayStyleForBackdrop(
            Theme.of(context).brightness,
            overHeroArtwork:
                !isWidescreen && scrollOverHero && heroItems.isNotEmpty,
          ),
          child: child!,
        );
      },
      child: GlassQualityScope(quality: glassQuality, child: scaffold),
    );
  }

  /// Phone top bar: NO background at all — no blur layer, no tint,
  /// no feather band, no container. The 3.0.1 bar stacked two
  /// clipped BackdropFilters plus tint gradients over the hero and
  /// their edges read as a hard horizontal band slicing the poster.
  ///
  /// Glass lives only on the two controls (search circle + provider
  /// pill, small clipped areas as before); the YumeFlix wordmark is
  /// bare text with a subtle shadow. Scrolling down fades/slides the
  /// wordmark away and scrolling up returns it (see
  /// [WordmarkScrollVisibility]); search and the pill are always
  /// visible and never move, because the wordmark keeps its layout
  /// slot while hidden — no jump, and the hidden wordmark is
  /// pointer- and semantics-transparent. The bar is an overlay, so
  /// content scrolls beneath the two glass controls only.
  Widget _buildPhoneTopBar(
    BuildContext context,
    AppLocalizations l10n, {
    required bool hasHeroContent,
  }) {
    final theme = Theme.of(context);
    final topInset = MediaQuery.paddingOf(context).top;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return Padding(
      padding: EdgeInsets.fromLTRB(
        YumeDesign.pageInset,
        topInset + 10,
        YumeDesign.pageInset,
        10,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // The wordmark is measured and allocated its FULL width
          // first; the provider pill gets what is left and
          // ellipsizes its own name (see homeProviderPillMaxWidth).
          // The old Expanded wordmark + content-sized pill inverted
          // that priority and truncated the brand to 'Yume…'.
          final wordmarkPainter = TextPainter(
            text: TextSpan(
              text: l10n.appTitle,
              style: const TextStyle(
                fontSize: YumeDesign.brandSize,
                fontFamily: YumeDesign.brandFontFamily,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
                height: 1.1,
              ),
            ),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
            maxLines: 1,
          )..layout();
          final wordmarkWidth = wordmarkPainter.width.ceilToDouble() + 2;
          wordmarkPainter.dispose();
          final pillMaxWidth = homeProviderPillMaxWidth(
            availableWidth: constraints.maxWidth,
            wordmarkWidth: wordmarkWidth,
          );
          return Row(
            children: [
              SizedBox(
                width: wordmarkWidth,
                child: ValueListenableBuilder<bool>(
                  valueListenable: _wordmarkVisible,
                  builder: (context, visible, child) {
                    return IgnorePointer(
                      ignoring: !visible,
                      child: ExcludeSemantics(
                        excluding: !visible,
                        child: AnimatedSlide(
                          offset: visible
                              ? Offset.zero
                              : const Offset(0, -0.45),
                          duration: reduceMotion
                              ? Duration.zero
                              : YumeDesign.durationMedium,
                          curve: YumeDesign.curveEmphasized,
                          child: AnimatedOpacity(
                            opacity: visible ? 1 : 0,
                            duration: reduceMotion
                                ? Duration.zero
                                : YumeDesign.durationMedium,
                            curve: YumeDesign.curveEmphasized,
                            child: child,
                          ),
                        ),
                      ),
                    );
                  },
                  // White over hero artwork and over the dark scrim
                  // that replaces it once scrolled past the hero, in
                  // both themes (light theme's onSurface is
                  // near-black — illegible on either).
                  child: ValueListenableBuilder<bool>(
                    valueListenable: _topBarOverHero,
                    builder: (context, scrollOverHero, _) {
                      // No hero artwork (empty/offline home) at the
                      // top means the wordmark sits on plain canvas
                      // with no scrim yet: never white there.
                      final overHero =
                          !scrollOverHero || (scrollOverHero && hasHeroContent);
                      return AnimatedDefaultTextStyle(
                        duration: reduceMotion
                            ? Duration.zero
                            : YumeDesign.durationMedium,
                        curve: YumeDesign.curveEmphasized,
                        style: TextStyle(
                          fontSize: YumeDesign.brandSize,
                          fontFamily: YumeDesign.brandFontFamily,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.2,
                          color:
                              widget.wordmarkColor ??
                              (overHero
                                  ? Colors.white
                                  : theme.colorScheme.onSurface),
                          height: 1.1,
                          shadows: overHero
                              ? const [
                                  Shadow(
                                    color: Colors.black54,
                                    blurRadius: 8,
                                    offset: Offset(0, 1),
                                  ),
                                ]
                              : const [],
                        ),
                        child: WinterWordmark(
                          fontSize: YumeDesign.brandSize,
                          child: Text(
                            l10n.appTitle,
                            maxLines: 1,
                            // Never ellipsize the brand: its slot is
                            // measured to fit (see LayoutBuilder above).
                            softWrap: false,
                            overflow: TextOverflow.visible,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              const Spacer(),
              // No top Search on phone: the bottom dock already has
              // Search, and a second one up here was a duplicate.
              // Widescreen/TV keep the dashboard search capsule
              // (no dock there; it is the D-pad search stop).
              _buildProviderPill(context, l10n, maxWidth: pillMaxWidth),
            ],
          );
        },
      ),
    );
  }

  /// Glass provider pill: extension icon + active provider name +
  /// chevron. This is a provider *selector*, not a quality badge —
  /// "4K HD" on the user's phone is literally that provider's name
  /// (see `preferred4kHdProviderId`), so with MovieSubLK active the
  /// pill correctly reads "MovieSubLK". The chevron, tooltip and
  /// semantics label make the selector affordance explicit so the
  /// name does not read as a broken badge. Tap opens the provider
  /// picker; CardsWrapper keeps it D-pad focusable.
  Widget _buildProviderPill(
    BuildContext context,
    AppLocalizations l10n, {
    required double maxWidth,
  }) {
    return Consumer(
      builder: (context, ref, _) {
        final activeProvider = ref.watch(activeProviderProvider);
        final isDebug = activeProvider?.isDebug ?? false;
        // Pill chrome: 28 padding + 17 icon + 7 gap + 4 gap + 18
        // chevron (+ debug badge). The name ellipsizes into the
        // rest of [maxWidth] — the pill shrinks, never the wordmark.
        final nameMaxWidth = math.max(24.0, maxWidth - 56 - (isDebug ? 48 : 0));
        return Tooltip(
          message: l10n.selectProvider,
          child: Semantics(
            button: true,
            label:
                '${l10n.selectProvider}: ${activeProvider?.name ?? ref.read(settingsRepositoryProvider).cachedActiveProviderName ?? l10n.none}',
            child: CardsWrapper(
              scaleFactor: 1.02,
              onTap: () => _showProviderSelector(context),
              borderRadius: YumeDesign.pillRadius,
              child: GlassSurface(
                borderRadius: YumeDesign.pillRadius,
                sigma: YumeDesign.glassSigmaSmall,
                shadow: true,
                fill: const Color(0xFF0E161D).withValues(alpha: 0.60),
                fakeFill: YumeDesign.fakeGlassFillStrong,
                borderColor: Colors.white.withValues(alpha: 0.14),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 13,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.extension_rounded,
                      color: Colors.white,
                      size: 15,
                    ),
                    const SizedBox(width: 5),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: nameMaxWidth),
                      child: Text(
                        activeProvider?.name ??
                            ref
                                .read(settingsRepositoryProvider)
                                .cachedActiveProviderName ??
                            l10n.none,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          height: 1.15,
                        ),
                      ),
                    ),
                    if (isDebug) ...[
                      const SizedBox(width: 7),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: YumeDesign.textMuted,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          l10n.debug,
                          style: const TextStyle(
                            fontSize: 9,
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(width: 2),
                    const Icon(
                      Icons.keyboard_arrow_down_rounded,
                      color: Colors.white,
                      size: 16,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Opaque canvas shell for one home section.
  ///
  /// Sections scroll in flow, so layout never overlaps — the
  /// text-on-text seen while scrolling was *paint* overflow: rails
  /// use `Clip.none` (focus rings/shadows), entrances translate
  /// items 14 dp down, fan cards are rotated, and every section
  /// background was transparent, so overflow from one section
  /// painted straight over the next section's header/poster titles.
  /// Painting each section on the exact canvas colour means a
  /// section repaints its own ground over any overflow from the
  /// section above it. [bottomReserve] additionally reserves real
  /// layout height under a rail for title text that grows with the
  /// user's text scaling (the rail's fixed 40 dp title strip does
  /// not), so titles end inside their section at any scale.
  Widget _sectionShell(
    BuildContext context,
    Widget child, {
    double bottomReserve = 0,
  }) {
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: bottomReserve > 0
          ? Padding(
              padding: EdgeInsets.only(bottom: bottomReserve),
              child: child,
            )
          : child,
    );
  }

  /// Extra layout height a poster rail needs under its title strip
  /// at the current text scaling, plus breathing room for entrance
  /// translation / focus-ring paint.
  double _railBottomReserve(BuildContext context) {
    final textScale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6);
    return 8 + (textScale - 1) * 44;
  }

  /// Bottom scroll padding so the last section can scroll fully
  /// clear of the floating dock (+ safe area), with real breathing
  /// room above the dock — not just touching it.
  /// Reserve exactly the floating dock's real height (62 dp pill +
  /// system gesture inset + 12 dp float margin) plus 24 dp of
  /// breathing room above it. Do not derive this from the shell's
  /// injected MediaQuery padding: that padding already contains the
  /// system inset *and* the full dock reserve, so adding breathing
  /// room to it double-counted the inset and pushed first-Home
  /// actions into/behind the dock on shorter phones (3.5.3).
  /// Widescreen/TV has no dock, so it only needs breathing room.
  double _homeBottomPadding(
    BuildContext context, {
    required bool isWidescreen,
  }) {
    if (isWidescreen) {
      return LayoutConstants.tvOverscanVertical + 16;
    }
    return CustomBottomNavBar.reservedHeightFor(context) + 24;
  }

  Widget _buildBody(
    BuildContext context,
    HomeState state,
    List<MultimediaItem> heroItems,
    List<dynamic> history,
    bool watchHistoryEnabled,
    AsyncValue<List<SyncProgressItem>> syncedProgressAsync, {
    required bool isWidescreen,
    required bool isTv,
    required bool animateArtwork,
  }) {
    final l10n = AppLocalizations.of(context)!;
    final isResolving = ref.watch(providerResolutionLoadingProvider);
    // Phone content clears the overlay top bar when there is no hero
    // art to run underneath it.
    final topClearance = isWidescreen
        ? 0.0
        : MediaQuery.paddingOf(context).top + 68;

    if (isResolving) {
      return _buildLoadingSkeleton(context, isWidescreen: isWidescreen);
    }

    final activeProvider = ref.watch(activeProviderProvider);
    if (activeProvider == null) {
      return Padding(
        padding: EdgeInsets.only(top: topClearance),
        child: _buildNoProviderState(context, l10n, isWidescreen: isWidescreen),
      );
    }

    // A provider that answered with no rows (empty map / only empty
    // rails) and no local rows to fall back on: show the empty
    // state with Retry + Set up extensions instead of the silent
    // blank scroll view this used to fall through to. Loading
    // keeps the skeleton; real content never sees this.
    if (state is HomeSuccess &&
        !homeHasVisibleContent(
          data: state.data,
          hasContinueWatching: watchHistoryEnabled && history.isNotEmpty,
          hasSyncedProgress:
              syncedProgressAsync.asData?.value.isNotEmpty == true,
        )) {
      return Padding(
        padding: EdgeInsets.only(top: topClearance),
        child: HomeEmptyState(
          kind: HomeEmptyKind.empty,
          providerName: activeProvider.name,
          onRetry: () => ref.read(homeDataProvider.notifier).fetch(),
          onSetupExtensions: () => const ExtensionsRoute().push<void>(context),
          bottomPadding: _homeBottomPadding(
            context,
            isWidescreen: isWidescreen,
          ),
          autofocusRetry: isWidescreen,
        ),
      );
    }

    return switch (state) {
      HomeLoading() => _buildLoadingSkeleton(
        context,
        isWidescreen: isWidescreen,
      ),
      HomeNoProvider() => Padding(
        padding: EdgeInsets.only(top: topClearance),
        child: _buildNoProviderState(context, l10n, isWidescreen: isWidescreen),
      ),
      HomeOffline() => Padding(
        padding: EdgeInsets.only(top: topClearance),
        child: HomeEmptyState(
          kind: HomeEmptyKind.offline,
          providerName: activeProvider.name,
          onRetry: () => ref.read(homeDataProvider.notifier).fetch(),
          onSetupExtensions: () => const ExtensionsRoute().push<void>(context),
          onGoToDownloads: isTv
              ? null
              : () => const LibraryRoute().push<void>(context),
          bottomPadding: _homeBottomPadding(
            context,
            isWidescreen: isWidescreen,
          ),
          autofocusRetry: isWidescreen,
        ),
      ),
      HomeError(:final message) => Padding(
        padding: EdgeInsets.only(top: topClearance),
        child: HomeEmptyState(
          kind: HomeEmptyKind.error,
          providerName: activeProvider.name,
          errorDetails: message,
          onRetry: () => ref.read(homeDataProvider.notifier).fetch(),
          onSetupExtensions: () => const ExtensionsRoute().push<void>(context),
          onGoToDownloads: isTv
              ? null
              : () => const LibraryRoute().push<void>(context),
          bottomPadding: _homeBottomPadding(
            context,
            isWidescreen: isWidescreen,
          ),
          autofocusRetry: isWidescreen,
        ),
      ),
      HomeSuccess(:final data) => _withGradientEdgeHint(
        RefreshIndicator(
          onRefresh: () async => ref.read(homeDataProvider.notifier).fetch(),
          child: CustomScrollView(
            // Preserve scroll across hero rotation / overlay rebuilds
            // (3.5.1: position reset while hero auto-advanced).
            key: kTvOnly ? null : const PageStorageKey<String>('home-scroll'),
            controller: _scrollController,
            // Pre-build rails below the fold so a fast scroll (or held
            // D-pad) never builds + decodes posters in the visible frame.
            scrollCacheExtent: ScrollCacheExtent.pixels(kTvOnly ? 320 : 900),
            slivers: [
              if (heroItems.isNotEmpty)
                SliverToBoxAdapter(
                  child: _HomeHero(
                    key: _heroKey,
                    items: heroItems,
                    scrollController: _scrollController,
                    isLarge: isWidescreen,
                    autofocus: isTv,
                    watchFocusNode: _heroWatchFocusNode,
                    isTv: isTv,
                    animateArtwork: animateArtwork,
                    // Widescreen only: phone has no top Search (the
                    // dock has it), so the node is unattached there.
                    onNavigateUp: () {
                      final target = isTv
                          ? _providerFocusNode
                          : _searchFocusNode;
                      if (target.context != null) target.requestFocus();
                    },
                    onTap: (item) {
                      DetailsRoute($extra: DetailsRouteExtra(item: item))
                          .push<void>(context);
                    },
                    onWatch: (item) {
                      DetailsRoute(
                        $extra: DetailsRouteExtra(item: item, autoPlay: true),
                      ).push<void>(context);
                    },
                  ),
                )
              else if (!isWidescreen)
                SliverPadding(padding: EdgeInsets.only(top: topClearance)),

              // Trending: fanned featured row on phone/tablet portrait
              // (poster), clean rail on widescreen/TV where D-pad
              // traversal must stay a straight line.
              if (data['Trending']?.isNotEmpty == true)
                SliverToBoxAdapter(
                  child: _sectionShell(
                    context,
                    isWidescreen
                        ? MediaHorizontalList(
                            title: 'Trending',
                            mediaList: data['Trending']!,
                            category: ViewAllCategory.providerContent,
                            showViewAll: true,
                            heroTagPrefix: 'home',
                            onTap: (item) {
                              DetailsRoute(
                                $extra: DetailsRouteExtra(item: item),
                              ).push<void>(context);
                            },
                          )
                        : _FeaturedFan(
                            title: 'Trending',
                            items: data['Trending']!,
                            onTap: (item) {
                              DetailsRoute(
                                $extra: DetailsRouteExtra(item: item),
                              ).push<void>(context);
                            },
                            onViewAll: () {
                              ViewAllRoute(
                                $extra: ViewAllRouteExtra(
                                  title: 'Trending',
                                  initialMediaList: data['Trending']!,
                                  category: ViewAllCategory.providerContent,
                                  onTap: (item) {
                                    DetailsRoute(
                                      $extra: DetailsRouteExtra(item: item),
                                    ).push<void>(context);
                                  },
                                ),
                              ).push<void>(context);
                            },
                          ),
                    bottomReserve: isWidescreen
                        ? _railBottomReserve(context)
                        : 8,
                  ),
                ),

              if (watchHistoryEnabled && history.isNotEmpty)
                SliverToBoxAdapter(
                  child: _sectionShell(
                    context,
                    ContinueWatchingSection(
                      title: l10n.continueWatching,
                      items: history.cast<HistoryItem>(),
                    ),
                  ),
                ),

              if (syncedProgressAsync.asData?.value.isNotEmpty == true)
                SliverToBoxAdapter(
                  child: _sectionShell(
                    context,
                    SyncedProgressSection(
                      title: 'Synced from Trakt',
                      items: syncedProgressAsync.asData!.value,
                      onItemTap: (item) {
                        ref.read(searchQueryProvider.notifier).set(item.title);
                        const SearchRoute().go(context);
                      },
                    ),
                    bottomReserve: _railBottomReserve(context),
                  ),
                ),

              SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final filteredEntries = data.entries
                        .where((e) => e.key != 'Trending' && e.value.isNotEmpty)
                        .toList();
                    if (index >= filteredEntries.length) return null;
                    final entry = filteredEntries[index];
                    return _sectionShell(
                      context,
                      MediaHorizontalList(
                        title: entry.key,
                        mediaList: entry.value,
                        category: ViewAllCategory.providerContent,
                        showViewAll: true,
                        onTap: (item) {
                          DetailsRoute($extra: DetailsRouteExtra(item: item))
                              .push<void>(context);
                        },
                        heroTagPrefix: 'home',
                      ),
                      bottomReserve: _railBottomReserve(context),
                    );
                  },
                  childCount: data.entries
                      .where((e) => e.key != 'Trending' && e.value.isNotEmpty)
                      .length,
                ),
              ),

              SliverToBoxAdapter(
                child: ColoredBox(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  child: SizedBox(
                    height: _homeBottomPadding(
                      context,
                      isWidescreen: isWidescreen,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    };
  }

  Widget _withGradientEdgeHint(Widget scrollView) {
    // The fade must cover the whole dock zone, not just the bottom
    // 40 dp: the dock floats [CustomBottomNavBar.height] tall above
    // its bottom inset, and rail cards/ratings were readable through
    // its translucent glass at rest and mid-scroll. Inside the shell
    // MediaQuery bottom padding already includes the dock's reserved
    // height, so padding + 36 starts the dissolve above the dock's
    // top edge and reaches opaque canvas before it — content fades
    // out *before* the dock instead of showing through it. On
    // widescreen/TV (no dock, no injected padding) this is a plain
    // ~36 dp edge hint. The bottom scroll padding
    // ([_homeBottomPadding]) still guarantees the last section can
    // scroll fully clear of the dock at max scroll, where the fade
    // turns off.
    final fadeHeight = MediaQuery.paddingOf(context).bottom + 36;
    return NotificationListener<Notification>(
      // Metrics notifications fire on first layout, before any
      // scroll: they are what turns the initially-shown fade off
      // when the content cannot scroll (or is already at its end).
      // Deferred to post-frame — metrics are dispatched during
      // layout, where rebuilding the fade would be illegal.
      onNotification: (notification) {
        final metrics = switch (notification) {
          ScrollMetricsNotification(:final metrics) => metrics,
          ScrollNotification(:final metrics) => metrics,
          _ => null,
        };
        if (metrics != null && metrics.axis == Axis.vertical) {
          final show =
              metrics.maxScrollExtent > 0 &&
              metrics.pixels < metrics.maxScrollExtent - 10;
          if (show != _showBottomFade.value) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && show != _showBottomFade.value) {
                _showBottomFade.value = show;
              }
            });
          }
        }
        return false;
      },
      child: Stack(
        children: [
          ScrollConfiguration(
            behavior: const _NoScrollbarBehavior(),
            child: scrollView,
          ),
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            height: fadeHeight,
            child: ValueListenableBuilder<bool>(
              valueListenable: _showBottomFade,
              builder: (context, show, _) {
                if (!show) return const SizedBox.shrink();
                // Exact canvas, not colorScheme.surface: the lighter
                // surface colour read as a visible band washed over
                // the Continue Watching card bottom. The ramp reaches
                // opaque at 40% of the strip — at/above the dock's
                // top edge for both gesture and 3-button insets — and
                // stays opaque under the dock, so nothing readable
                // survives into the glass.
                final surfaceColor = Theme.of(context).scaffoldBackgroundColor;
                return IgnorePointer(
                  child: DecoratedBox(
                    key: const ValueKey('home-dock-fade'),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          surfaceColor.withValues(alpha: 0.0),
                          surfaceColor,
                          surfaceColor,
                        ],
                        stops: const [0.0, 0.4, 1.0],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// No-provider empty state. No install tutorial (3.0 first run is
  /// the auto-download popup); just the fanned glass placeholder
  /// cards from the key art and the two real actions.
  Widget _buildNoProviderState(
    BuildContext context,
    AppLocalizations l10n, {
    bool isWidescreen = false,
  }) {
    final theme = Theme.of(context);
    // Incomplete first-run setup (offline first launch) gets the
    // prominent action (3.2.3): provider None with only Select
    // Provider / Extensions left the user hunting after Continue.
    // Finish setup resumes auto-setup with its live-progress popup.
    final setup = ref.watch(firstRunSetupProvider);
    final setupIncomplete =
        setup.phase == FirstRunPhase.offline ||
        (setup.phase == FirstRunPhase.finished && setup.hasFailures);
    // Centred above the floating dock (exact dock clearance as
    // bottom padding). On shorter phones the old tall column made
    // Finish setup / Select provider start underneath the dock and
    // required a scroll before either action was fully visible, so
    // compact the artwork/spacing and keep the two primary actions
    // side-by-side in one row (3.5.3).
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = !isWidescreen && constraints.maxHeight < 720;
        final finishButton = FilledButton.icon(
          key: const ValueKey('home-no-provider-finish-setup'),
          autofocus: isWidescreen,
          onPressed: () =>
              unawaited(resumeFirstRunSetupWithPopup(context, ref)),
          icon: const Icon(Icons.download_rounded, size: 18),
          label: const Text(
            'Finish setup',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
          ),
          style: FilledButton.styleFrom(
            alignment: Alignment.center,
            minimumSize: const Size(0, 48),
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 12 : 24,
              vertical: 14,
            ),
            shape: const RoundedRectangleBorder(
              borderRadius: YumeDesign.pillRadius,
            ),
          ),
        );
        final selectButton = FilledButton.icon(
          key: const ValueKey('home-no-provider-select'),
          autofocus: isWidescreen && !setupIncomplete,
          onPressed: () => _showProviderSelector(context),
          icon: const Icon(Icons.extension_rounded, size: 18),
          label: Text(
            l10n.selectProvider,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
          ),
          style: FilledButton.styleFrom(
            alignment: Alignment.center,
            minimumSize: const Size(0, 48),
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 12 : 24,
              vertical: 14,
            ),
            shape: const RoundedRectangleBorder(
              borderRadius: YumeDesign.pillRadius,
            ),
          ),
        );
        final extensionsButton = OutlinedButton.icon(
          key: const ValueKey('home-no-provider-setup-extensions'),
          onPressed: () => const ExtensionsRoute().push<void>(context),
          icon: const Icon(Icons.extension_rounded, size: 18),
          label: Text(
            l10n.extensionSetupAction,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
          ),
          style: OutlinedButton.styleFrom(
            alignment: Alignment.center,
            minimumSize: const Size(0, 48),
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 12 : 24,
              vertical: 14,
            ),
            shape: const RoundedRectangleBorder(
              borderRadius: YumeDesign.pillRadius,
            ),
          ),
        );

        return HomeCenteredScrollView(
          bottomPadding: _homeBottomPadding(
            context,
            isWidescreen: isWidescreen,
          ),
          topPadding: compact ? 8 : 32,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _FannedGlassPlaceholders(height: compact ? 132 : 196),
                SizedBox(height: compact ? 16 : 28),
                Text(
                  l10n.selectProviderToStart,
                  textAlign: TextAlign.center,
                  style: compact
                      ? theme.textTheme.titleLarge
                      : theme.textTheme.headlineMedium,
                ),
                SizedBox(height: compact ? 8 : 10),
                Text(
                  isWidescreen ? l10n.selectProvider : l10n.tapExtensionIcon,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium,
                ),
                SizedBox(height: compact ? 16 : 24),
                Row(
                  children: [
                    if (setupIncomplete) ...[
                      Expanded(child: finishButton),
                      const SizedBox(width: 12),
                      Expanded(child: selectButton),
                    ] else ...[
                      Expanded(child: selectButton),
                      const SizedBox(width: 12),
                      Expanded(child: extensionsButton),
                    ],
                  ],
                ),
                if (setupIncomplete) ...[
                  const SizedBox(height: 12),
                  SizedBox(width: double.infinity, child: extensionsButton),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  void _showProviderSelector(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final extManager = ref.read(extensionManagerProvider.notifier);
    final activeProvider = ref.read(activeProviderProvider);
    final providers = List<NovaFlixProvider>.from(extManager.getAllProviders())
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

    if (providers.isEmpty) {
      showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.noPluginsInstalled),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.extension_off_rounded,
                size: 56,
                color: Theme.of(context).colorScheme.primary
                    .withValues(alpha: 0.6),
              ),
              const SizedBox(height: 16),
              Text(
                l10n.noPluginsMessage,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n.close),
            ),
            FilledButton.icon(
              icon: const Icon(Icons.extension, size: 18),
              label: Text(
                l10n.goToExtensions,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
              ),
              style: FilledButton.styleFrom(
                alignment: Alignment.center,
                minimumSize: const Size(0, 44),
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 12,
                ),
              ),
              onPressed: () {
                Navigator.pop(context);
                const ExtensionsRoute().push<void>(context);
              },
            ),
          ],
        ),
      );
      return;
    }

    showProviderSelectorDialog(
      context,
      providers: providers,
      activeProvider: activeProvider,
    ).whenComplete(() {
      // BACK / OK / Close all restore focus to the dropdown pill.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _providerFocusNode.context != null) {
          _providerFocusNode.requestFocus();
        }
      });
    });
  }

  /// Full home skeleton: hero, fanned Trending trio (phone) and
  /// poster rails, in the exact silhouettes the real sections will
  /// occupy, so nothing jumps when data lands. Used for both the
  /// provider-resolving state (previously a bare spinner) and the
  /// home-data loading state.
  Widget _buildLoadingSkeleton(
    BuildContext context, {
    required bool isWidescreen,
  }) {
    if (kTvOnly) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 20),
            Text(
              'Loading movies and series...',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      );
    }
    return _withGradientEdgeHint(
      CustomScrollView(
        // No shared controller: the reveal crossfade keeps skeleton
        // and content alive together briefly, and one controller
        // attached to two scroll views throws.
        physics: const NeverScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
            child: _buildHeroShimmer(context, isWidescreen: isWidescreen),
          ),
          if (!isWidescreen)
            SliverToBoxAdapter(child: _buildFanShimmer(context)),
          SliverToBoxAdapter(child: _buildListShimmer(context)),
          SliverToBoxAdapter(child: _buildListShimmer(context)),
          SliverToBoxAdapter(child: _buildListShimmer(context)),
          SliverToBoxAdapter(
            child: ColoredBox(
              color: Theme.of(context).scaffoldBackgroundColor,
              child: SizedBox(
                height: _homeBottomPadding(context, isWidescreen: isWidescreen),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeroShimmer(BuildContext context, {required bool isWidescreen}) {
    final size = MediaQuery.sizeOf(context);
    final heroHeight = _heroHeight(
      size,
      isLarge: isWidescreen,
      dpr: MediaQuery.devicePixelRatioOf(context),
    );
    final canvas = Theme.of(context).scaffoldBackgroundColor;
    final inset = kTvOnly
        ? 16.0
        : isWidescreen
        ? LayoutConstants.dashboardContentPadding
        : YumeDesign.pageInset;

    // Artwork block with the same bottom melt as the real hero, plus
    // title / badge / dots placeholders grouped left, so the loaded
    // hero replaces it without a layout shift.
    final hero = SizedBox(
      height: heroHeight,
      width: double.infinity,
      child: ClipRRect(
        borderRadius: isWidescreen && !kTvOnly
            ? YumeDesign.panelRadius
            : BorderRadius.zero,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ShimmerPlaceholder.rectangular(
              width: double.infinity,
              height: heroHeight,
              borderRadius: 0,
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              bottom: -8,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        canvas.withValues(alpha: 0),
                        canvas.withValues(alpha: 0.55),
                        canvas,
                        canvas,
                      ],
                      // Opaque well before the edge + overscan past
                      // the clip, like the real hero — no hairline
                      // when data lands.
                      stops: const [0.45, 0.78, 0.90, 1.0],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: inset,
              bottom: 34,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  ShimmerPlaceholder.rectangular(
                    width: size.width * 0.52,
                    height: 38,
                    borderRadius: 8,
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      ShimmerPlaceholder.rectangular(
                        width: 76,
                        height: 24,
                        borderRadius: 999,
                      ),
                      const SizedBox(width: 8),
                      ShimmerPlaceholder.rectangular(
                        width: 58,
                        height: 24,
                        borderRadius: 999,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Positioned(
              left: inset,
              bottom: 14,
              child: Row(
                children: [
                  for (var i = 0; i < 5; i++) ...[
                    if (i > 0) const SizedBox(width: 6),
                    Container(
                      width: i == 0 ? 30 : 9,
                      height: 6,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(
                          alpha: i == 0 ? 0.5 : 0.22,
                        ),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );

    if (!isWidescreen) {
      // Same 18 dp canvas overlap strip as the real hero, so the
      // seam is covered in the loading state too.
      return Stack(
        clipBehavior: Clip.none,
        children: [
          hero,
          Positioned(
            left: 0,
            right: 0,
            bottom: -18,
            height: 21,
            child: IgnorePointer(child: ColoredBox(color: canvas)),
          ),
        ],
      );
    }
    if (kTvOnly) {
      return Transform.translate(
        offset: const Offset(-LayoutConstants.tvContentLeftInset, 0),
        child: OverflowBox(
          alignment: Alignment.centerLeft,
          minWidth: size.width,
          maxWidth: size.width,
          child: SizedBox(width: size.width, child: hero),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        LayoutConstants.dashboardContentPadding,
        4,
        LayoutConstants.dashboardContentPadding,
        0,
      ),
      child: hero,
    );
  }

  /// Fanned-trio skeleton matching [HomeFanTrio]'s geometry: header
  /// line, then three tilted poster blocks, centre raised.
  Widget _buildFanShimmer(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final cardWidth = (width * 0.36).clamp(124.0, 176.0);
    final cardHeight = cardWidth * 1.5;
    final centreX = (width - cardWidth) / 2;

    Widget card(double left, double top, double angle) {
      return Positioned(
        left: left,
        top: top,
        width: cardWidth,
        height: cardHeight,
        child: Transform.rotate(
          angle: angle,
          child: ShimmerPlaceholder(
            width: cardWidth,
            height: cardHeight,
            borderRadius: 18,
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            YumeDesign.pageInset,
            YumeDesign.sectionGap,
            YumeDesign.pageInset,
            YumeDesign.space6,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              ShimmerPlaceholder.rectangular(
                width: 150,
                height: 26,
                borderRadius: 6,
              ),
              ShimmerPlaceholder.rectangular(
                width: 92,
                height: 34,
                borderRadius: 999,
              ),
            ],
          ),
        ),
        SizedBox(
          height: cardHeight + 44,
          width: width,
          child: Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              card(centreX - cardWidth * 0.72, 26, -0.10),
              card(centreX + cardWidth * 0.72, 26, 0.10),
              card(centreX, 0, 0.02),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildListShimmer(BuildContext context) {
    final isDesktop = context.isDesktop;
    final cardWidth = isDesktop ? 200.0 : 130.0;
    final imageHeight = cardWidth / (2 / 3);
    final inset = isDesktop
        ? LayoutConstants.dashboardContentPadding
        : YumeDesign.pageInset;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            inset,
            YumeDesign.sectionGap,
            inset,
            YumeDesign.space6,
          ),
          child: ShimmerPlaceholder.rectangular(
            width: 170,
            height: 26,
            borderRadius: 6,
          ),
        ),
        SizedBox(
          height: imageHeight,
          child: ListView.separated(
            padding: EdgeInsets.symmetric(horizontal: inset),
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: 8,
            separatorBuilder: (_, _) =>
                SizedBox(width: isDesktop ? 16 : YumeDesign.railGap),
            itemBuilder: (context, index) {
              return ShimmerPlaceholder(width: cardWidth, height: imageHeight);
            },
          ),
        ),
      ],
    );
  }
}

/// Snaps a logical size to whole physical pixels at [dpr].
///
/// The hero bottom hairline (still visible on the user's device in
/// 3.0.5, a 1-physical-pixel lighter row exactly at the hero/canvas
/// boundary) is fractional-pixel antialiasing: the raw hero height
/// (64% of screen height) almost never lands on a physical pixel,
/// so the bottom melt gradient's last row blended with the artwork
/// layer beneath it inside the clip, and the canvas strip below
/// blended at its own fractional top edge. Snapping the hero height
/// makes the boundary a whole physical row at rest; the melt also
/// overscans past the clip and the canvas strip overlaps the last
/// rows (see _HomeHeroState.build), so fractional scroll offsets
/// blend canvas over canvas only.
@visibleForTesting
double snapToPhysicalPixels(double value, double dpr) {
  if (dpr <= 0) return value;
  return (value * dpr).round() / dpr;
}

/// Hero height per form factor, snapped to physical pixels.
/// Phone portrait gets the poster's tall full-bleed art; landscape
/// and TV keep enough of the first rail in view to invite
/// scrolling/D-pad down.
@visibleForTesting
double homeHeroHeight(Size size, {required bool isLarge, double dpr = 1}) {
  final raw = isLarge
      ? (size.height * 0.74).clamp(360.0, 660.0)
      : size.width > size.height
      // Phone landscape: the hero is the screen, title over art.
      ? (size.height * 0.96).clamp(300.0, 440.0)
      // Phone portrait, capped so on short screens the Trending
      // header + fan peek above the dock at rest instead of the
      // first section starting clipped underneath it.
      : (size.height * 0.68).clamp(440.0, 700.0).clamp(0.0, size.height - 250);
  return snapToPhysicalPixels(raw, dpr);
}

double _heroHeight(Size size, {required bool isLarge, double dpr = 1}) =>
    homeHeroHeight(size, isLarge: isLarge, dpr: dpr);

// ── Hero carousel ─────────────────────────────────────────────────────

class _HeroUpIntent extends Intent {
  const _HeroUpIntent();
}

class _HeroPrevIntent extends Intent {
  const _HeroPrevIntent();
}

class _HeroNextIntent extends Intent {
  const _HeroNextIntent();
}

/// Full-bleed hero carousel (poster): backdrop art with left/bottom/
/// top scrims, display title + glass meta badges grouped left,
/// animated dots, subtle Ken Burns drift and crossfade between
/// slides.
///
/// Motion/perf rules: the Ken Burns scale runs only on capable
/// devices ([animateArtwork], i.e. real-glass quality) and never
/// under reduce-motion; auto-advance pauses while the hero is
/// D-pad focused, hovered, being touched, scrolled off screen, or
/// the app is backgrounded. One focus stop for the whole hero:
/// Left/Right change slide, Up goes to search, Select opens details.
class _HomeHero extends StatefulWidget {
  final List<MultimediaItem> items;
  final ScrollController scrollController;
  final bool isLarge;
  final bool autofocus;
  final FocusNode? watchFocusNode;
  final bool isTv;
  final bool animateArtwork;
  final VoidCallback onNavigateUp;
  final void Function(MultimediaItem item) onTap;
  final void Function(MultimediaItem item) onWatch;

  const _HomeHero({
    super.key,
    required this.items,
    required this.scrollController,
    required this.isLarge,
    required this.autofocus,
    this.watchFocusNode,
    this.isTv = false,
    required this.animateArtwork,
    required this.onNavigateUp,
    required this.onTap,
    required this.onWatch,
  });

  @override
  State<_HomeHero> createState() => _HomeHeroState();
}

class _HomeHeroState extends State<_HomeHero>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  int _index = 0;
  int? _previousIndex;
  bool _focused = false;
  bool _hovered = false;
  bool _pointerDown = false;
  bool _visible = true;
  bool _resumed = true;
  Timer? _timer;
  final Map<String, Future<void>> _precacheFutures = {};
  bool _advancePending = false;
  final FocusNode _heroContainerNode = FocusNode(
    debugLabel: 'hero-container-skip',
    canRequestFocus: false,
    skipTraversal: true,
  );

  late final AnimationController _crossfade = AnimationController(
    vsync: this,
    // TV: little fade only.
    duration: widget.isTv
        ? const Duration(milliseconds: 250)
        : YumeDesign.heroCrossfadeDuration,
  );
  late final AnimationController _kenBurns = AnimationController(
    vsync: this,
    duration: YumeDesign.heroHoldDuration,
  );

  bool get _reduceMotion =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  bool get _canAutoAdvance =>
      widget.items.length > 1 &&
      !_focused &&
      !_hovered &&
      !_pointerDown &&
      _visible &&
      _resumed &&
      !_reduceMotion;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.scrollController.addListener(_onParentScroll);
    _crossfade.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) {
        setState(() => _previousIndex = null);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncAutoAdvance();
      _precacheArtwork();
    });
  }

  /// Preloads every hero slide's backdrop (headers included, same
  /// provider the ArtworkImage primary path uses) so rotation never
  /// lands on a blank/black backdrop while the next image loads.
  void _precacheArtwork() {
    if (!mounted) return;
    // TV low-end: only current + next slide precache, never all
    // backdrops at once (decode/network overload -> frame drops).
    final itemsToPrecache = kTvOnly && widget.items.length > 2
        ? [widget.items[_index], widget.items[(_index + 1) % widget.items.length]]
        : widget.items;
    for (final item in itemsToPrecache) {
      // Preload the exact candidate the artwork loader will try
      // first, plus the poster fallback, so a slide never lands on
      // a blank/washed frame while its backdrop is still loading.
      final urls = <String>{
        ...artworkUrlCandidates(item.backdropImageUrl).take(1),
        ...artworkUrlCandidates(item.posterImageUrl).take(1),
      };
      for (final url in urls) {
        // Track completion: auto-advance waits for the next backdrop
        // to be decoded, so rotation never hard-cuts to a blank or
        // half-loaded frame.
        _precacheFutures[url] = precacheImage(
          CachedNetworkImageProvider(url, headers: ArtworkImage.headers),
          context,
          onError: (_, _) {},
        ).catchError((_) {});
      }
    }
  }

  @override
  void didUpdateWidget(covariant _HomeHero oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_index >= widget.items.length) {
      _index = widget.items.isEmpty ? 0 : widget.items.length - 1;
      _previousIndex = null;
    }
    if (oldWidget.items.length != widget.items.length) {
      _syncAutoAdvance();
    }
    if (!identical(oldWidget.items, widget.items)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _precacheArtwork());
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.scrollController.removeListener(_onParentScroll);
    WidgetsBinding.instance.removeObserver(this);
    _crossfade.dispose();
    _kenBurns.dispose();
    _heroContainerNode.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (resumed != _resumed) {
      _resumed = resumed;
      _syncAutoAdvance();
    }
  }

  void _onParentScroll() {
    if (!widget.scrollController.hasClients) return;
    final height = _heroHeight(
      MediaQuery.sizeOf(context),
      isLarge: widget.isLarge,
      dpr: MediaQuery.devicePixelRatioOf(context),
    );
    final visible = widget.scrollController.offset < height * 0.65;
    if (visible != _visible) {
      _visible = visible;
      _syncAutoAdvance();
    }
  }

  /// (Re)arms the auto-advance timer and the Ken Burns drift, or
  /// parks both when any pause condition holds.
  void _syncAutoAdvance() {
    _timer?.cancel();
    _timer = null;
    if (!_canAutoAdvance) {
      _kenBurns.stop();
      return;
    }
    _timer = Timer(YumeDesign.heroHoldDuration, next);
    if (widget.animateArtwork) {
      if (_kenBurns.status != AnimationStatus.forward) {
        _kenBurns.forward();
      }
    }
  }

  void _goTo(int index) {
    if (widget.items.length <= 1 || index == _index || !mounted) return;
    setState(() {
      _previousIndex = _index;
      _index = index;
    });
    if (_reduceMotion) {
      _previousIndex = null;
      _crossfade.value = 1;
    } else {
      _crossfade.forward(from: 0);
    }
    _kenBurns.reset();
    _syncAutoAdvance();
  }

  void next({bool manual = false}) {
    if (widget.items.isEmpty || _advancePending) return;
    if (manual) {
      _goTo((_index + 1) % widget.items.length);
      return;
    }
    final target = (_index + 1) % widget.items.length;
    final candidates = artworkUrlCandidates(
      widget.items[target].backdropImageUrl,
    );
    final pending = candidates.isEmpty
        ? null
        : _precacheFutures[candidates.first];
    if (pending == null) {
      _goTo(target);
      return;
    }
    // Preload gate: hold the current slide until the next backdrop
    // is decoded (max 2s, then advance anyway — poster fallback and
    // dark backing carry it). Pause conditions re-checked on land.
    _advancePending = true;
    pending.timeout(const Duration(seconds: 2), onTimeout: () {}).whenComplete(
      () {
        _advancePending = false;
        if (!mounted || _index == target) return;
        if (!_canAutoAdvance && !_pointerDown) {
          // Focus/hover/background pause landed meanwhile: stay.
          if (_focused || _hovered || !_resumed || !_visible) return;
        }
        _goTo(target);
      },
    );
  }

  void previous() {
    if (widget.items.isEmpty) return;
    _goTo((_index - 1 + widget.items.length) % widget.items.length);
  }

  void _activate() {
    if (widget.items.isEmpty) return;
    widget.onTap(widget.items[_index]);
  }

  String _typeLabel(MultimediaItem item, AppLocalizations l10n) {
    return switch (item.contentType) {
      MultimediaContentType.movie => l10n.movies,
      MultimediaContentType.series => l10n.series,
      MultimediaContentType.anime => l10n.anime,
      MultimediaContentType.livestream => l10n.liveStreams,
      MultimediaContentType.other => l10n.movies,
    }.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final size = MediaQuery.sizeOf(context);
    final height = _heroHeight(
      size,
      isLarge: widget.isLarge,
      dpr: MediaQuery.devicePixelRatioOf(context),
    );
    final inset = widget.isTv
        ? 16.0
        : widget.isLarge
        ? LayoutConstants.dashboardContentPadding
        : YumeDesign.pageInset;
    final item = widget.items[_index];
    final canvas = Theme.of(context).scaffoldBackgroundColor;
    final isLightHero = Theme.of(context).brightness == Brightness.light;
    // Phone-only parallax (see artwork layer): never on TV /
    // widescreen, never under reduce-motion, only where the device
    // already qualified for artwork animation.
    final parallax = !widget.isLarge && widget.animateArtwork && !_reduceMotion;

    // Seam fix (3.0.1): a strip of un-scrimmed poster leaked below
    // the hero's bottom gradient, above Trending. The artwork layer
    // is scaled past the hero box by the Ken Burns drift (up to
    // 1.07x) and the crossfade (up to 1.04x) inside a
    // RepaintBoundary + Opacity layer stack, and the sliver viewport
    // does not clip per-sliver paint overflow — so scaled artwork
    // rows painted below the hero's layout box, through the
    // transparent background of the next section, with no scrim over
    // them (the bottom scrim ended at the hero's bottom edge and
    // only reached full opacity on its very last pixel row).
    // Belt and braces now: an explicit hard ClipRect around the
    // whole hero, a canvas backing, artwork overscan so no
    // transform/rounding can expose an edge, and a bottom gradient
    // that reaches fully opaque canvas well before the bottom edge
    // and stays opaque to it.
    //
    // Hairline root cause (the thin line above Trending that
    // survived 3.0.1): at fractional scroll offsets the hero's hard
    // clip edge lands mid-physical-pixel, so that row antialiases
    // the gradient's last rows against whatever is below — and
    // below was a transparent section, so nothing repainted canvas
    // over the seam. The phone hero therefore also paints an 18 dp
    // opaque canvas strip *below* its layout box (see [framed]),
    // overlapping the next section's top padding (28 dp, so it can
    // never reach its header text), and each section below now sits
    // on its own opaque canvas shell. The seam row is canvas over
    // canvas at every offset.
    final hero = SizedBox(
      height: height,
      width: double.infinity,
      child: ClipRect(
        clipBehavior: Clip.hardEdge,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Dark cinematic backing, never the (light-theme) canvas:
            // a loading/failed backdrop must read as a dark panel,
            // not a blank washed-white frame (Spider-Man slide).
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFF16202B), Color(0xFF0B1116)],
                ),
              ),
            ),
            // Artwork: previous slide fading/scaling out under the
            // current one fading in. RepaintBoundary so the crossfade
            // never repaints the rails below. Overscanned so no
            // transform/rounding can expose an edge; the ClipRect
            // above trims it to the hero box. On capable phones the
            // artwork also parallaxes: a cheap Transform.translate
            // from the scroll offset (artwork drifts down at 15% of
            // scroll speed, capped inside the 28 dp overscan), inside
            // the RepaintBoundary so scrolling repaints nothing else.
            // Static on TV/widescreen and under reduce-motion.
            Positioned(
              left: -2,
              top: parallax ? -28 : -2,
              right: -2,
              bottom: parallax ? -28 : -2,
              child: RepaintBoundary(
                child: parallax
                    ? AnimatedBuilder(
                        animation: widget.scrollController,
                        builder: (context, child) {
                          final offset = widget.scrollController.hasClients
                              ? widget.scrollController.offset
                              : 0.0;
                          final dy = (offset * 0.15).clamp(0.0, 24.0);
                          return Transform.translate(
                            offset: Offset(0, dy),
                            child: child,
                          );
                        },
                        child: _artworkStack(context, item, height),
                      )
                    : _artworkStack(context, item, height),
              ),
            ),

            // Scrims: left for the title block, top for branding/pills,
            // bottom melting into the canvas.
            const Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(gradient: YumeDesign.heroLeftScrim),
                ),
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: height * 0.32,
              child: const IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(gradient: YumeDesign.heroTopScrim),
                ),
              ),
            ),
            // Neutral cinematic vignette: edges fall off to a whisper
            // of black, centre untouched. Static gradient, no glow,
            // no colour.
            const Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: Alignment(0, -0.15),
                      radius: 1.15,
                      colors: [Colors.transparent, Color(0x2E000000)],
                      stops: [0.62, 1.0],
                    ),
                  ),
                ),
              ),
            ),
            // Bottom melt: full-height multi-stop gradient into the
            // exact canvas colour the sections below sit on, fully
            // opaque from 90% down. It overscans 8 dp past the
            // hero's bottom clip edge: a gradient box ending exactly
            // at the (fractional) boundary antialiases its last row
            // against the artwork beneath it — the 1 px lighter
            // hairline on device. Overscanned, the clip trims solid
            // canvas and there is no gradient edge to blend.
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              bottom: -8,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        canvas.withValues(alpha: 0),
                        canvas.withValues(alpha: 0.08),
                        canvas.withValues(alpha: 0.22),
                        canvas.withValues(alpha: 0.40),
                        canvas.withValues(alpha: 0.60),
                        canvas.withValues(alpha: 0.78),
                        canvas.withValues(alpha: 0.90),
                        canvas.withValues(alpha: 0.97),
                        canvas,
                        canvas,
                      ],
                      // Light canvas is near-white: the dark-theme
                      // melt schedule washed the artwork (and the
                      // white title over it) out by mid-hero.
                      // Light melts later and faster at the foot.
                      stops: isLightHero
                          ? const [
                              0.58,
                              0.68,
                              0.76,
                              0.82,
                              0.87,
                              0.91,
                              0.94,
                              0.97,
                              0.99,
                              1.0,
                            ]
                          : const [
                              0.36,
                              0.50,
                              0.62,
                              0.72,
                              0.80,
                              0.86,
                              0.90,
                              0.94,
                              0.97,
                              1.0,
                            ],
                    ),
                  ),
                ),
              ),
            ),

            // Title legibility shade: a neutral black gradient
            // peaking behind the title/badges and fading out before
            // the bottom edge, so the white title reads in light
            // theme too (where the melt below fades to a light
            // canvas and washed the title out) without leaving a
            // dark band above the first section. In dark theme it
            // just deepens the existing melt.
            Positioned(
              left: 0,
              right: 0,
              bottom: -8,
              height: height * (isLightHero ? 0.62 : 0.52) + 8,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      // Light peak 0.66 black (was 0.35): white
                      // title/meta/buttons over a light melt were
                      // white-on-white on Undroid. The shade, not
                      // the text colour, carries legibility — the
                      // hero stays a dark cinematic panel in both
                      // themes, melting to canvas only at the foot.
                      colors: isLightHero
                          ? const [
                              Colors.transparent,
                              Color(0x66000000),
                              Color(0xA8000000),
                              Color(0x80000000),
                              Color(0x33000000),
                              Colors.transparent,
                            ]
                          : const [
                              Colors.transparent,
                              Color(0x40000000),
                              Color(0x59000000),
                              Color(0x33000000),
                              Color(0x14000000),
                              Colors.transparent,
                            ],
                      stops: const [0.0, 0.38, 0.58, 0.78, 0.92, 1.0],
                    ),
                  ),
                ),
              ),
            ),

            // Title block, grouped left (poster). Title + badges move
            // as one unit, sequenced on the artwork crossfade clock:
            // the outgoing block fades/slides out in the first 35%
            // and only then does the incoming block fade/rise in, so
            // two titles are never readable at once (the old
            // AnimatedSwitcher crossfaded both simultaneously and
            // they overlapped illegibly). No fixed height: the block
            // sizes to its text, and AnimatedSize eases the height
            // change when a 1-line title follows a 2-line one.
            Positioned(
              left: inset,
              right: widget.isTv ? LayoutConstants.tvOverscanHorizontal : inset,
              bottom: widget.isTv ? 54 : 34,
              // Fade out before the scrolling title can collide
              // with the floating search/provider controls
              // (phone only; widescreen has a real header).
              child: AnimatedBuilder(
                animation: widget.scrollController,
                builder: (context, child) {
                  if (widget.isLarge) return child!;
                  final offset = widget.scrollController.hasClients
                      ? widget.scrollController.offset
                      : 0.0;
                  final opacity = heroTitleOpacity(
                    offset: offset,
                    heroHeight: height,
                    topInset: MediaQuery.paddingOf(context).top,
                  );
                  return IgnorePointer(
                    ignoring: opacity < 0.05,
                    child: Opacity(opacity: opacity, child: child),
                  );
                },
                child: Builder(
                  builder: (context) {
                    // Built once here, not per crossfade frame: the
                    // title layout measures text with a TextPainter.
                    final currentBlock = _titleBlock(context, item, size);
                    final previousBlock = _previousIndex == null
                        ? null
                        : _titleBlock(
                            context,
                            widget.items[_previousIndex!],
                            size,
                          );
                    return SizedBox(
                      height: widget.isLarge ? 300 : 252,
                      child: Align(
                        alignment: Alignment.bottomLeft,
                        child: AnimatedBuilder(
                          animation: _crossfade,
                          builder: (context, _) {
                            if (previousBlock == null || _reduceMotion) {
                              return currentBlock;
                            }
                            final t = _crossfade.value;
                            // Outgoing: gone by t=0.35, easing in (fast finish).
                            final outT = Curves.easeIn.transform(
                              (t / 0.25).clamp(0.0, 1.0),
                            );
                            // Incoming: starts at t=0.30 (outgoing already
                            // ~85% faded), eases out to rest.
                            final inT = t <= 0.25
                                ? 0.0
                                : YumeDesign.curveEntrance.transform(
                                    ((t - 0.25) / 0.50).clamp(0.0, 1.0),
                                  );
                            return Stack(
                              alignment: Alignment.bottomLeft,
                              children: [
                                IgnorePointer(
                                  child: Opacity(
                                    opacity: 1 - outT,
                                    child: Transform.translate(
                                      offset: Offset(0, -10 * outT),
                                      child: previousBlock,
                                    ),
                                  ),
                                ),
                                Opacity(
                                  opacity: inT,
                                  child: Transform.translate(
                                    offset: Offset(0, 14 * (1 - inT)),
                                    child: currentBlock,
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),

            // Animated dots, bottom-left under the badges (poster).
            if (widget.items.length > 1)
              Positioned(
                // Hit padding grew (3/6 -> 6/14) for a usable touch
                // target; the offsets shrink by the same amounts so
                // the dots themselves do not move.
                left: inset - 3,
                bottom: widget.isTv ? 18 : 6,
                child: Row(
                  children: [
                    for (var i = 0; i < widget.items.length; i++)
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _goTo(i),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 14,
                          ),
                          child: AnimatedContainer(
                            // Same clock/curve as the slide crossfade:
                            // width and colour morph together with
                            // the artwork/title instead of snapping
                            // ahead of them. Total row width is
                            // constant (one 30 dp pill + 9 dp dots),
                            // so neighbouring dots glide, never jump.
                            duration: _reduceMotion
                                ? Duration.zero
                                : Duration(milliseconds: 300),
                            curve: Curves.easeOutBack,
                            width: i == _index ? 24 : 6,
                            height: 4,
                            decoration: BoxDecoration(
                              color: i == _index
                                  ? Colors.white
                                  : Colors.white.withValues(alpha: 0.38),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );

    // Widescreen hero is a rounded panel inset from the rails'
    // margin; phone hero runs edge-to-edge under the top bar, with
    // an 18 dp opaque canvas strip painted below its layout box,
    // overlapping the next section's top padding — the seam
    // insurance described above. IgnorePointer: it must never eat
    // a tap meant for the section below.
    final framed = widget.isTv
        // True full-bleed: artwork extends left under the rail to the
        // physical edge and right to the edge; only foreground text /
        // buttons (positioned inside) respect overscan. No rounded
        // panel, no border, no outer margin.
        ? Transform.translate(
            offset: const Offset(-LayoutConstants.tvContentLeftInset, 0),
            child: OverflowBox(
              alignment: Alignment.centerLeft,
              minWidth: MediaQuery.sizeOf(context).width,
              maxWidth: MediaQuery.sizeOf(context).width,
              child: SizedBox(
                width: MediaQuery.sizeOf(context).width,
                child: hero,
              ),
            ),
          )
        : widget.isLarge
        ? Padding(
            padding: const EdgeInsets.fromLTRB(
              LayoutConstants.dashboardContentPadding,
              4,
              LayoutConstants.dashboardContentPadding,
              0,
            ),
            child: Container(
              foregroundDecoration: BoxDecoration(
                borderRadius: YumeDesign.panelRadius,
                border: Border.all(
                  color: showFocusIndicator(context, _focused)
                      ? Colors.white
                      : YumeDesign.hairline,
                  width: showFocusIndicator(context, _focused) ? 2.5 : 1,
                ),
              ),
              child: ClipRRect(
                borderRadius: YumeDesign.panelRadius,
                child: hero,
              ),
            ),
          )
        : Stack(
            clipBehavior: Clip.none,
            children: [
              hero,
              // Overlaps the hero's last 3 dp as well as the 18 dp
              // below it: its top edge then antialiases against the
              // melt's solid canvas (invisible), and the boundary
              // rows are repainted opaque canvas after the hero, at
              // any fractional scroll offset. 3 dp stays clear of
              // the dots (visual bottom ~20 dp).
              Positioned(
                left: 0,
                right: 0,
                bottom: -18,
                height: 21,
                child: IgnorePointer(child: ColoredBox(color: canvas)),
              ),
            ],
          );

    return FocusableActionDetector(
      autofocus: widget.autofocus && !widget.isTv,
      focusNode: widget.isTv ? _heroContainerNode : null,
      mouseCursor: SystemMouseCursors.click,
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.arrowUp): _HeroUpIntent(),
        SingleActivator(LogicalKeyboardKey.arrowLeft): _HeroPrevIntent(),
        SingleActivator(LogicalKeyboardKey.arrowRight): _HeroNextIntent(),
      },
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            _activate();
            return null;
          },
        ),
        _HeroUpIntent: CallbackAction<_HeroUpIntent>(
          onInvoke: (_) {
            widget.onNavigateUp();
            return null;
          },
        ),
        _HeroPrevIntent: CallbackAction<_HeroPrevIntent>(
          onInvoke: (_) {
            previous();
            return null;
          },
        ),
        _HeroNextIntent: CallbackAction<_HeroNextIntent>(
          onInvoke: (_) {
            next(manual: true);
            return null;
          },
        ),
      },
      onShowFocusHighlight: (focused) {
        setState(() => _focused = focused);
        _syncAutoAdvance();
      },
      onShowHoverHighlight: (hovered) {
        _hovered = hovered;
        _syncAutoAdvance();
      },
      child: Listener(
        onPointerDown: (_) {
          _pointerDown = true;
          _syncAutoAdvance();
        },
        onPointerUp: (_) {
          _pointerDown = false;
          _syncAutoAdvance();
        },
        onPointerCancel: (_) {
          _pointerDown = false;
          _syncAutoAdvance();
        },
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: _activate,
          onHorizontalDragEnd: (details) {
            final velocity = details.primaryVelocity ?? 0;
            if (velocity < -300) {
              next(manual: true);
            } else if (velocity > 300) {
              previous();
            }
          },
          child: framed,
        ),
      ),
    );
  }

  /// Previous slide fading/scaling out under the current one
  /// fading in, driven by the shared crossfade controller.
  Widget _artworkStack(
    BuildContext context,
    MultimediaItem item,
    double height,
  ) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_previousIndex != null)
          AnimatedBuilder(
            key: ValueKey(
              'hero-prev-${widget.items[_previousIndex!].url}-$_previousIndex',
            ),
            animation: _crossfade,
            builder: (context, _) {
              final t = Curves.easeInOutCubic.transform(_crossfade.value);
              return Opacity(
                opacity: 1,
                child: Transform.scale(
                  scale: 1.0,
                  child: _artwork(
                    context,
                    widget.items[_previousIndex!],
                    height,
                  ),
                ),
              );
            },
          ),
        AnimatedBuilder(
          key: ValueKey('hero-cur-${item.url}-$_index'),
          animation: Listenable.merge([_crossfade, _kenBurns]),
          builder: (context, _) {
            final t = _previousIndex == null
                ? 1.0
                : YumeDesign.curveEmphasized.transform(_crossfade.value);
            // Ken Burns: 1.0 -> 1.07 across the hold. A Transform on
            // the image only; no blur, no layout.
            final drift = widget.animateArtwork && !_reduceMotion
                ? 1.0 + 0.07 * _kenBurns.value
                : 1.0;
            return Opacity(
              opacity: t,
              child: Transform.scale(
                scale: drift * (1.05 - 0.05 * t),
                child: _artwork(context, item, height),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _artwork(BuildContext context, MultimediaItem item, double height) {
    final width = MediaQuery.sizeOf(context).width;
    return ArtworkImage(
      imageUrl: item.backdropImageUrl,
      fit: BoxFit.cover,
      width: double.infinity,
      height: height,
      memCacheWidth: () {
        final w = ImageUtils.coverDecodeWidth(
          context,
          width: width,
          height: height,
          sourceAspectRatio: ImageUtils.backdropAspectRatio,
        );
        if (w == null) return null;
        return kTvOnly && w > 1280 ? 1280 : w;
      }(),
      // Transparent: opaque placeholder covered previous slide and
      // read as image-not-changing during crossfade (3.4.8). The
      // dark backing gradient behind the stack carries the frame
      // while loading; on error fall back to the poster art.
      placeholder: (context) => const SizedBox.expand(),
      errorWidget: (context) =>
          item.posterImageUrl.isEmpty ||
              item.posterImageUrl == item.backdropImageUrl
          ? const SizedBox.expand()
          : ArtworkImage(
              imageUrl: item.posterImageUrl,
              fit: BoxFit.cover,
              width: double.infinity,
              height: height,
              placeholder: (_) => const SizedBox.expand(),
              errorWidget: (_) => const SizedBox.expand(),
            ),
    );
  }

  Widget _titleBlock(BuildContext context, MultimediaItem item, Size size) {
    final l10n = AppLocalizations.of(context)!;
    final rawBase = widget.isLarge
        ? YumeDesign.heroTitleSizeLarge
        : (size.width < 380 ? 36.0 : YumeDesign.heroTitleSize);
    // Smart length tiers: long names start smaller so they settle
    // into two balanced lines instead of a tall paragraph block.
    final titleLen = item.title.trim().length;
    final baseSize =
        rawBase *
        0.92 *
        (titleLen > 42
            ? 0.68
            : titleLen > 30
            ? 0.78
            : titleLen > 22
            ? 0.88
            : 1.0);
    final maxWidth = size.width * (widget.isLarge ? 0.62 : 0.88);
    // Measure with the same style the Text renders with (family from
    // the theme, so the painter and the paragraph agree), then lay
    // the title out on word boundaries with auto-shrink — never a
    // mid-word break. See [layoutHeroTitle].
    final style = TextStyle(
      fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
      fontWeight: FontWeight.w800,
      letterSpacing: -0.5,
      height: 1.04,
      color: Colors.white,
      shadows: const [
        Shadow(color: Colors.black87, blurRadius: 12, offset: Offset(0, 2)),
      ],
    );
    final layout = layoutHeroTitle(
      title: item.title.toUpperCase(),
      maxWidth: maxWidth,
      baseFontSize: baseSize,
      minFontSize: widget.isLarge ? 22 : 16,
      style: style,
      textScaler: MediaQuery.textScalerOf(context),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final line in layout.lines)
                Text(
                  line,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: style.copyWith(fontSize: layout.fontSize),
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            GlassChip.accent(_typeLabel(item, l10n)),
            if (item.year != null)
              GlassChip(
                label: item.year.toString(),
                icon: Icons.calendar_today_rounded,
              ),
            if (item.score != null && item.score! > 0)
              GlassChip.rating(item.score!.toStringAsFixed(1)),
            if (item.duration != null && item.duration! > 0)
              GlassChip(
                label: _formatDuration(item.duration!),
                icon: Icons.schedule_rounded,
              ),
          ],
        ),
        const SizedBox(height: 14),
        // Watch only: tapping the hero artwork itself opens
        // details (_activate), so an Info button is redundant.
        Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (node, event) {
            if (!widget.isTv ||
                (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
              return KeyEventResult.ignored;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
              widget.onNavigateUp();
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
              previous();
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
              next(manual: true);
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: FilledButton.icon(
            key: const ValueKey('hero-watch-button'),
            focusNode: widget.watchFocusNode,
            autofocus: widget.isTv,
            onPressed: () => widget.onWatch(item),
            icon: const Icon(Icons.play_arrow_rounded, size: 20),
            label: Text(l10n.watch),
            style: ButtonStyle(
              backgroundColor: const WidgetStatePropertyAll(Colors.white),
              foregroundColor: const WidgetStatePropertyAll(Colors.black),
              minimumSize: const WidgetStatePropertyAll(Size(0, 44)),
              padding: const WidgetStatePropertyAll(
                EdgeInsets.symmetric(horizontal: 20),
              ),
              shape: WidgetStatePropertyAll(
                RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              side: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.focused)
                    ? const BorderSide(
                        color: Colors.white,
                        width: 2.5,
                        strokeAlign: BorderSide.strokeAlignOutside,
                      )
                    : BorderSide.none,
              ),
            ),
          ),
        ),
      ],
    );
  }

  String _formatDuration(int minutes) {
    final h = minutes ~/ 60;
    final m = minutes % 60;
    if (h > 0) return m > 0 ? '${h}h ${m}m' : '${h}h';
    return '${m}m';
  }
}

// ── Featured fan (phone / tablet portrait) ────────────────────────────

/// The poster's fanned, tilted poster trio — used only here, as the
/// phone/tablet-portrait Trending feature, where the three cards are
/// large tap targets and nothing is D-pad traversed card-by-card.
/// Widescreen/TV gets a clean Trending rail instead (see _buildBody),
/// and every other rail stays a clean rail everywhere: tilt is a
/// showcase treatment, not a browsing one.
class _FeaturedFan extends ConsumerWidget {
  final String title;
  final List<MultimediaItem> items;
  final void Function(MultimediaItem item) onTap;
  final VoidCallback onViewAll;

  const _FeaturedFan({
    required this.title,
    required this.items,
    required this.onTap,
    required this.onViewAll,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final titleInside =
        ref.watch(generalSettingsProvider.select((s) => s.titlePosition)) ==
        'inside';
    // Prefer titles the hero is not already showing; fall back to the
    // first three when the section is short.
    final fanItems = (items.length >= 6 ? items.skip(3) : items)
        .take(3)
        .toList();
    if (fanItems.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            YumeDesign.pageInset,
            YumeDesign.sectionGap,
            YumeDesign.pageInset,
            YumeDesign.space6,
          ),
          child: SectionHeader(
            title: title,
            trailing: SectionHeader.viewAllPill(
              label: l10n.viewAll,
              onTap: onViewAll,
            ),
          ),
        ),
        // Poster-only fanned trio: no title text on or under the
        // cards, every card opens its own title on tap, swipe
        // rotates the centre card. See HomeFanTrio for why the old
        // stack geometry made the side cards untappable.
        HomeFanTrio(
          items: fanItems,
          onTap: onTap,
          showTitleOnCard: titleInside,
        ),
      ],
    );
  }
}

/// Three tilted glass placeholder cards for the no-provider state —
/// the fan treatment with no artwork to show yet. Pure decoration.
class _FannedGlassPlaceholders extends StatelessWidget {
  final double height;

  const _FannedGlassPlaceholders({this.height = 196});

  @override
  Widget build(BuildContext context) {
    final scale = height / 196;
    Widget panel(double angle, double drop, IconData icon) {
      return Transform.translate(
        offset: Offset(0, drop),
        child: Transform.rotate(
          angle: angle,
          child: GlassSurface(
            borderRadius: YumeDesign.cardRadius,
            padding: EdgeInsets.zero,
            child: SizedBox(
              width: 104 * scale,
              height: 156 * scale,
              child: Icon(
                icon,
                size: 34 * scale,
                color: Colors.white.withValues(alpha: 0.55),
              ),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      height: height,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.topCenter,
        children: [
          Positioned(
            left: 0,
            child: panel(-0.12, 22 * scale, Icons.movie_outlined),
          ),
          Positioned(
            right: 0,
            child: panel(0.12, 22 * scale, Icons.live_tv_outlined),
          ),
          panel(0.02, 0, Icons.extension_outlined),
        ],
      ),
    );
  }
}

// ── Provider selector dialog ──────────────────────────────────────────

/// Opens the provider picker. Public only so a widget test can drive
/// the dialog through a pop mid-transition; [_HomeScreenState] is the
/// caller that matters and resolves the provider list first.
@visibleForTesting
Future<void> showProviderSelectorDialog(
  BuildContext context, {
  required List<NovaFlixProvider> providers,
  required NovaFlixProvider? activeProvider,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _ProviderSelectorDialog(
      providers: providers,
      activeProvider: activeProvider,
    ),
  );
}

/// The dialog owns its scroll controllers so they live exactly as
/// long as its element tree.
class _ProviderSelectorDialog extends StatefulWidget {
  final List<NovaFlixProvider> providers;
  final NovaFlixProvider? activeProvider;

  const _ProviderSelectorDialog({
    required this.providers,
    required this.activeProvider,
  });

  @override
  State<_ProviderSelectorDialog> createState() =>
      _ProviderSelectorDialogState();
}

class _ProviderSelectorDialogState extends State<_ProviderSelectorDialog> {
  final ScrollController _scrollController = ScrollController();
  final ScrollController _chipsScrollController = ScrollController();
  final FocusNode _activeProviderFocusNode = FocusNode(
    debugLabel: 'tv-active-provider',
  );
  bool _didInitialScroll = false;

  /// Whether the filter-chip row can still scroll each way; drives
  /// the fade edges so a half-visible chip (Anime at phone width)
  /// reads as "scroll for more", never as clipped content.
  bool _chipsCanScrollLeft = false;
  bool _chipsCanScrollRight = false;

  @override
  void initState() {
    super.initState();
    _chipsScrollController.addListener(_syncChipFades);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncChipFades());
  }

  void _syncChipFades() {
    if (!mounted || !_chipsScrollController.hasClients) return;
    final position = _chipsScrollController.position;
    final left = position.pixels > 1;
    final right = position.pixels < position.maxScrollExtent - 1;
    if (left != _chipsCanScrollLeft || right != _chipsCanScrollRight) {
      setState(() {
        _chipsCanScrollLeft = left;
        _chipsCanScrollRight = right;
      });
    }
  }

  @override
  void dispose() {
    _chipsScrollController.removeListener(_syncChipFades);
    _activeProviderFocusNode.dispose();
    _scrollController.dispose();
    _chipsScrollController.dispose();
    super.dispose();
  }

  String _getLocalizedType(ProviderType type, AppLocalizations l10n) {
    switch (type) {
      case ProviderType.movie:
        return l10n.movies;
      case ProviderType.series:
        return l10n.series;
      case ProviderType.anime:
        return l10n.anime;
      case ProviderType.livestream:
        return l10n.liveStreams;
      case ProviderType.other:
        return l10n.unknown;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final providers = widget.providers;
    final activeProvider = widget.activeProvider;

    return AlertDialog(
      title: Text(l10n.selectProvider),
      // Phone-width margin so the dialog never touches the screen
      // edges; content/actions keep their own padding below.
      insetPadding: EdgeInsets.symmetric(
        horizontal: kTvOnly ? LayoutConstants.tvOverscanHorizontal : 16,
        vertical: kTvOnly ? LayoutConstants.tvOverscanVertical : 24,
      ),
      contentPadding: const EdgeInsets.fromLTRB(0, 20, 0, 0),
      // Close is a pinned footer, separate from the scrolling
      // provider list: AlertDialog actions never scroll with the
      // content, and the padding keeps it clear of the last row.
      actionsPadding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      content: SizedBox(
        width: 600,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Consumer(
              builder: (context, ref, _) {
                final currentFilter = ref.watch(homeFilterProvider);
                final dialogColor =
                    Theme.of(context).dialogTheme.backgroundColor ??
                    Theme.of(context).colorScheme.surface;
                Widget fadeEdge({required bool left}) {
                  return Positioned(
                    left: left ? 0 : null,
                    right: left ? null : 0,
                    top: 0,
                    bottom: 0,
                    width: 28,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: left
                                ? Alignment.centerLeft
                                : Alignment.centerRight,
                            end: left
                                ? Alignment.centerRight
                                : Alignment.centerLeft,
                            colors: [
                              dialogColor,
                              dialogColor.withValues(alpha: 0),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }

                // Horizontally scrollable chips with fade edges:
                // Anime (and any later chip) scrolls fully into
                // view — end padding clears the fade — instead of
                // sitting clipped at the dialog edge.
                return Stack(
                  children: [
                    DesktopScrollWrapper(
                      controller: _chipsScrollController,
                      isCompact: true,
                      child: SingleChildScrollView(
                        controller: _chipsScrollController,
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(16, 8, 24, 8),
                        child: Row(
                          children: [
                            FilterChip(
                              label: Text(
                                l10n.all,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              selected: currentFilter == null,
                              onSelected: (_) => ref
                                  .read(homeFilterProvider.notifier)
                                  .setFilter(null),
                            ),
                            const SizedBox(width: 8),
                            ...ProviderType.values
                                .where((t) => t != ProviderType.other)
                                .map((type) {
                                  return Padding(
                                    padding: const EdgeInsets.only(right: 8),
                                    child: FilterChip(
                                      label: Text(
                                        _getLocalizedType(type, l10n),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      selected: currentFilter == type,
                                      onSelected: (_) => ref
                                          .read(homeFilterProvider.notifier)
                                          .setFilter(type),
                                    ),
                                  );
                                }),
                          ],
                        ),
                      ),
                    ),
                    if (_chipsCanScrollLeft) fadeEdge(left: true),
                    if (_chipsCanScrollRight) fadeEdge(left: false),
                  ],
                );
              },
            ),
            // Inset hairline: a full-width divider ran into the
            // dialog's rounded corners and read as a curved
            // overlapping line.
            const Divider(height: 1, indent: 16, endIndent: 16),
            Flexible(
              child: Consumer(
                builder: (context, ref, _) {
                  final filter = ref.watch(homeFilterProvider);
                  final extensionsState = ref.watch(
                    extensionsControllerProvider,
                  );
                  final installedPlugins = extensionsState.installedPlugins;

                  final filteredProviders = filter == null
                      ? providers
                      : providers
                            .where((p) => p.supportedTypes.contains(filter))
                            .toList();

                  int targetIndex = -1;
                  if (activeProvider == null) {
                    if (filter == null) targetIndex = 0;
                  } else {
                    final idx = filteredProviders.indexWhere(
                      (p) => p.packageName == activeProvider.packageName,
                    );
                    if (idx != -1) {
                      targetIndex = filter == null ? idx + 1 : idx;
                    } else {
                      targetIndex = 0;
                    }
                  }
                  if (targetIndex == -1) targetIndex = 0;

                  if (!_didInitialScroll) {
                    _didInitialScroll = true;
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (_scrollController.hasClients) {
                        final itemTop = targetIndex * 56.0;
                        final viewportHeight =
                            _scrollController.position.viewportDimension;
                        const itemHeight = 56.0;
                        final offset =
                            itemTop - (viewportHeight / 2) + (itemHeight / 2);
                        final maxScroll =
                            _scrollController.position.maxScrollExtent;
                        _scrollController.jumpTo(offset.clamp(0.0, maxScroll));
                      }
                      if (_activeProviderFocusNode.context != null) {
                        _activeProviderFocusNode.requestFocus();
                      }
                    });
                  }

                  return RadioGroup<String?>(
                    groupValue: activeProvider?.packageName,
                    onChanged: (val) {
                      final selected = val == null
                          ? null
                          : providers.firstWhere((p) => p.packageName == val);
                      ref.read(activeProviderProvider.notifier).set(selected);
                      Navigator.pop(context);
                      ref.invalidate(homeDataProvider);
                    },
                    child: Material(
                      color: Colors.transparent,
                      clipBehavior: Clip.hardEdge,
                      child: ListView.builder(
                        controller: _scrollController,
                        shrinkWrap: true,
                        padding: EdgeInsets.zero,
                        itemCount:
                            (filter == null ? 1 : 0) + filteredProviders.length,
                        itemBuilder: (context, index) {
                          if (filter == null && index == 0) {
                            return SizedBox(
                              height: 56.0,
                              child: Center(
                                child: ListTile(
                                  title: Text(l10n.none),
                                  leading: const Radio<String?>(value: null),
                                  autofocus: index == targetIndex,
                                  focusNode: index == targetIndex
                                      ? _activeProviderFocusNode
                                      : null,
                                  onTap: () {
                                    ref
                                        .read(activeProviderProvider.notifier)
                                        .set(null);
                                    Navigator.pop(context);
                                    ref.invalidate(homeDataProvider);
                                  },
                                ),
                              ),
                            );
                          }

                          final p =
                              filteredProviders[filter == null
                                  ? index - 1
                                  : index];
                          final isDebug = p.isDebug;
                          final isSubprovider = p.packageName.contains('::');
                          String pluginTag = '';
                          if (isSubprovider) {
                            final parentPackageName = p.packageName.substring(
                              0,
                              p.packageName.indexOf('::'),
                            );
                            final plugin = installedPlugins
                                .cast<ExtensionPlugin?>()
                                .firstWhere(
                                  (pl) => pl?.packageName == parentPackageName,
                                  orElse: () => null,
                                );
                            pluginTag = plugin?.name ?? parentPackageName;
                          }

                          return SizedBox(
                            height: 56.0,
                            child: Center(
                              child: ListTile(
                                autofocus: index == targetIndex,
                                focusNode: index == targetIndex
                                    ? _activeProviderFocusNode
                                    : null,
                                title: Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        p.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    if (isSubprovider) ...[
                                      const SizedBox(width: 8),
                                      Container(
                                        constraints: const BoxConstraints(
                                          maxWidth: 120,
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .secondaryContainer,
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                        ),
                                        child: Text(
                                          pluginTag,
                                          style: TextStyle(
                                            fontSize: 10,
                                            color: Theme.of(context)
                                                .colorScheme
                                                .onSecondaryContainer,
                                            fontWeight: FontWeight.w500,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                    if (isDebug) ...[
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 4,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: YumeDesign.textMuted,
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                        ),
                                        child: Text(
                                          l10n.debug,
                                          style: const TextStyle(
                                            fontSize: 10,
                                            color: Colors.white,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                leading: Radio<String?>(value: p.packageName),
                                onTap: () {
                                  ref
                                      .read(activeProviderProvider.notifier)
                                      .set(p);
                                  Navigator.pop(context);
                                  ref.invalidate(homeDataProvider);
                                },
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        CustomButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.close),
        ),
      ],
    );
  }
}
