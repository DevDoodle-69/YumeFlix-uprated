import '../../../shared/widgets/artwork_image.dart';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter/services.dart';

import '../../../core/router/app_router.dart';
import '../../../core/services/notification_service.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../shared/widgets/thumbnail_error_placeholder.dart';
import '../../../core/utils/image_fallbacks.dart';
import '../../../core/utils/image_utils.dart';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:yumeflix/core/utils/layout_constants.dart';
import 'package:yumeflix/core/utils/responsive_breakpoints.dart';
import 'package:yumeflix/core/providers/device_info_provider.dart';

import '../../library/presentation/library_provider.dart';
import '../../library/presentation/library_state.dart';

import '../../player/domain/back_navigation.dart';
import '../../player/presentation/player_platform_service.dart';
import '../../player/domain/stream_resolver.dart' show friendlyStreamDetail;
import 'details_controller.dart';
import 'playback_launcher.dart';
import "widgets/details_collapsed_bar_fade.dart";
import "widgets/details_layout_widgets.dart";
import "widgets/details_desktop_hero.dart";
import "widgets/premium_details_widgets.dart";
import "../../../shared/widgets/expandable_text.dart";
import "../../../shared/widgets/loading_indicator.dart";
import "../../../shared/widgets/section_header.dart";
import "../../../core/theme/design_tokens.dart";
import "../../../shared/widgets/glass_card.dart";
import "../../../shared/widgets/shimmer_placeholder.dart";
import "../../../shared/widgets/custom_bottom_nav.dart";

import 'package:yumeflix/l10n/generated/app_localizations.dart';

class DetailsScreen extends ConsumerStatefulWidget {
  final MultimediaItem item;
  final bool autoPlay;

  const DetailsScreen({super.key, required this.item, this.autoPlay = false});

  @override
  ConsumerState<DetailsScreen> createState() => _DetailsScreenState();
}

class _DetailsScreenState extends ConsumerState<DetailsScreen> {
  bool _didTriggerAutoPlay = false;
  bool _didPrewarm = false;

  /// Mobile scroll position, only to drive the dissolve strip under
  /// the collapsed bar (see [DetailsCollapsedBarFade]). A notifier
  /// so scrolling rebuilds the strip, not the whole page.
  final ScrollController _mobileScrollController = ScrollController();
  final ValueNotifier<double> _barFadeOpacity = ValueNotifier<double>(0);

  void _onMobileScroll() {
    if (!_mobileScrollController.hasClients) return;
    final opacity = detailsBarFadeOpacity(
      offset: _mobileScrollController.offset,
      expandedHeight: LayoutConstants.detailsExpandedHeightMobile,
      collapsedHeight: MediaQuery.paddingOf(context).top + kToolbarHeight,
    );
    if (opacity != _barFadeOpacity.value) {
      _barFadeOpacity.value = opacity;
    }
  }

  /// One press, one pop: an echoed TV Back (or a double-tapped back arrow)
  /// during the exit transition used to pop this route and then the shell
  /// under it, closing the app. See [LeaveOnceGuard].
  final LeaveOnceGuard _leaveGuard = LeaveOnceGuard();
  bool _allowPop = false;

  void _popOnce() {
    if (!_leaveGuard.tryLeave()) return;
    // Self-reset (3.1.3): if the pop did not actually leave this route
    // (wedged transition after player return), the latch must not make
    // Back dead forever — hand the claim back while still current.
    Future<void>.delayed(const Duration(milliseconds: 900), () {
      if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
        _leaveGuard.reset();
        if (_allowPop) setState(() => _allowPop = false);
      }
    });
    // PopScope(canPop:false) also blocks imperative Navigator.pop();
    // lift the gate first, then pop next frame (3.4.7 stuck-detail fix).
    if (!_allowPop) setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final navigator = Navigator.of(context);
      if (navigator.canPop()) {
        navigator.pop();
      } else {
      // Never exit the app from details (3.1.1: back after player landed
      // on launcher). Root/deep-linked details goes home instead.
        context.go('/home');
      }
    });
  }

  Widget _guardedBack(Widget child) => PopScope(
    canPop: _allowPop,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _popOnce();
    },
    child: child,
  );

  Future<void> _copyAnimeTitle(BuildContext context, String title) async {
    await Clipboard.setData(ClipboardData(text: title));
    await HapticFeedback.selectionClick();

    if (!context.mounted) {
      return;
    }

    ref
        .read(notificationServiceProvider)
        .showSuccess(
          'Copied to clipboard',
          title: title,
          icon: Icons.content_copy_rounded,
          duration: const Duration(milliseconds: 2200),
        );
  }

  @override
  void initState() {
    super.initState();
    _mobileScrollController.addListener(_onMobileScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref
          .read(detailsControllerProvider(widget.item.url).notifier)
          .loadDetails(widget.item, autoPlay: widget.autoPlay);
    });
  }

  @override
  void dispose() {
    _mobileScrollController.removeListener(_onMobileScroll);
    _mobileScrollController.dispose();
    _barFadeOpacity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) assertPhonePortrait(context);
    });
    // Pre-warm playback once details land: resolve sources and probe the
    // top hosts in the background so Play skips the plugin round trip.
    // Best-effort and single-flight in the launcher; never blocks the UI.
    ref.listen(detailsControllerProvider(widget.item.url), (prev, next) {
      if (_didPrewarm || !next.details.hasValue) return;
      _didPrewarm = true;
      ref.read(playbackLauncherProvider).prewarmForDetails(widget.item.url);
    });
    ref.listen(detailsControllerProvider(widget.item.url), (prev, next) {
      if (!widget.autoPlay || _didTriggerAutoPlay) return;
      final prevState = prev ?? const DetailsState();
      final nextState = next;
      if (prevState.details.isLoading != true || !nextState.details.hasValue) {
        return;
      }
      final item = nextState.details.value!;
      _didTriggerAutoPlay = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        ref
            .read(detailsControllerProvider(widget.item.url).notifier)
            .handlePlayPress(context, item);
      });
    });
    final isBookmarked = ref.watch(
      libraryProvider.select(
        (state) =>
            state is LibrarySuccess &&
            state.items.any((i) => i.url == widget.item.url),
      ),
    );
    final libraryNotifier = ref.read(libraryProvider.notifier);
    final isLarge = context.isTabletOrLarger;
    final isTv = ref.watch(deviceProfileProvider).asData?.value.isTv ?? false;

    final detailsAsync = ref.watch(
      detailsControllerProvider(widget.item.url).select((s) => s.details),
    );
    final details = detailsAsync.value;
    final isMovie = ref.watch(
      detailsControllerProvider(widget.item.url).select((s) => s.isMovie),
    );
    final item = details ?? widget.item;
    final selectedEpisodeCount = ref.watch(
      detailsControllerProvider(widget.item.url)
          .select((state) => state.selectedEpisodeKeys.length),
    );

    final l10n = AppLocalizations.of(context)!;

    // ── Desktop / TV: Immersive hero layout ──
    if (isLarge) {
      return _guardedBack(
        _buildDesktopLayout(
          context,
          item,
          details,
          detailsAsync,
          isMovie,
          isBookmarked,
          libraryNotifier,
          l10n,
          selectedEpisodeCount,
        ),
      );
    }

    // ── Mobile: SliverAppBar-based layout (unchanged) ──
    return _guardedBack(
      Scaffold(
        bottomNavigationBar: selectedEpisodeCount == 0
            ? null
            : _buildEpisodeSelectionBar(context, selectedEpisodeCount),
        body: Stack(
          children: [
            CustomScrollView(
              // Preserve scroll across player push/pop and rebuilds.
              key: PageStorageKey('details-${item.url}'),
              controller: _mobileScrollController,
              slivers: [
                SliverAppBar(
                  pinned: true,
                  expandedHeight: LayoutConstants.detailsExpandedHeightMobile,
                  stretch: true,
                  // Opaque canvas backing, hidden behind the backdrop
                  // while expanded. It must not be transparent:
                  // FlexibleSpaceBar fades its background (backdrop +
                  // collapse wash) to zero over the last toolbar-height
                  // of the collapse, so a transparent bar let section
                  // headers ('Synopsis', 'Episodes') slide visibly
                  // under/through the floating glass back/bookmark
                  // circles, half-obscured. The canvas colour matches
                  // the wash the backdrop melts into, so the handover
                  // is seamless and no strip shows over the artwork;
                  // the dissolve strip below the bar (Stack overlay)
                  // softens the bar's bottom edge over scrolling
                  // content.
                  backgroundColor: Theme.of(context).scaffoldBackgroundColor,
                  elevation: 0,
                  scrolledUnderElevation: 0,
                  surfaceTintColor: Colors.transparent,
                  shadowColor: Colors.transparent,
                  flexibleSpace: FlexibleSpaceBar(
                    stretchModes: const [
                      StretchMode.zoomBackground,
                      StretchMode.blurBackground,
                    ],
                    background: Stack(
                      fit: StackFit.expand,
                      children: [
                        Hero(
                          tag: 'banner_${item.url}',
                          child: ArtworkImage(
                            imageUrl:
                                AppImageFallbacks.optional(item.bannerUrl) ??
                                AppImageFallbacks.poster(
                                  item.posterUrl,
                                  label: item.title,
                                ) ??
                                '',
                            fit: BoxFit.cover,
                            alignment: Alignment.topCenter,
                            // Bound decoded bitmap; plugin backdrops are often at
                            // source resolution. Without this, 4K-source posters
                            // burn ~33 MB per detail page.
                            //
                            // The box is the window width by the sliver's expanded
                            // extent — the same constant handed to `expandedHeight`
                            // above, which is what FlexibleSpaceBar lays the
                            // background out at (`settings.maxExtent`). Not read
                            // from a LayoutBuilder here on purpose: with
                            // StretchMode.zoomBackground the background grows with
                            // an overscroll bounce, so constraints here change every
                            // frame of the stretch and the decode bound would churn
                            // the image cache with them.
                            memCacheWidth: ImageUtils.coverDecodeWidth(
                              context,
                              width: MediaQuery.sizeOf(context).width,
                              height:
                                  LayoutConstants.detailsExpandedHeightMobile,
                              sourceAspectRatio: ImageUtils.backdropAspectRatio,
                            ),
                            // Coherent shimmer in canvas tones while the
                            // backdrop loads, not a flat divider-colour
                            // slab that read as an empty black hero.
                            placeholder: (context) =>
                                ShimmerPlaceholder(borderRadius: 0),
                            errorWidget: (context) => ThumbnailErrorPlaceholder(
                              label: item.title,
                              isBackdrop: true,
                            ),
                          ),
                        ),
                        // Top shade so the glass back/bookmark pills read over
                        // bright artwork, then the backdrop melts into the
                        // canvas (dark) / scaffold (light) with no seam.
                        if (Theme.of(context).brightness ==
                            Brightness.dark) ...[
                          // Bottom melt first, then a feathered top shade
                          // confined to the pill strip: stretching the top
                          // scrim over the full hero darkened the whole
                          // top third into a visible band.
                          const DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: YumeDesign.heroBottomScrim,
                            ),
                          ),
                          const Positioned(
                            top: 0,
                            left: 0,
                            right: 0,
                            height: 168,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: YumeDesign.heroTopScrim,
                              ),
                            ),
                          ),
                        ] else
                          Container(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.black.withValues(alpha: 0.18),
                                  Colors.transparent,
                                  Colors.black.withValues(alpha: 0.35),
                                  Theme.of(context).scaffoldBackgroundColor,
                                ],
                                stops: const [0.0, 0.28, 0.8, 1.0],
                              ),
                            ),
                          ),
                        // Collapse fade: as the hero shrinks to the pinned
                        // toolbar, wash the backdrop out to the canvas so
                        // the remaining strip is not a hard-edged slice of
                        // artwork behind the pills. A canvas-coloured
                        // overlay (not Opacity) keeps this a plain fill.
                        Builder(
                          builder: (context) {
                            final settings = context
                                .dependOnInheritedWidgetOfExactType<
                                  FlexibleSpaceBarSettings
                                >();
                            if (settings == null) {
                              return const SizedBox.shrink();
                            }
                            final span =
                                settings.maxExtent - settings.minExtent;
                            final t = span <= 0
                                ? 1.0
                                : ((settings.currentExtent -
                                              settings.minExtent) /
                                          span)
                                      .clamp(0.0, 1.0);
                            final wash = (1 - ((t - 0.12) / 0.88)).clamp(
                              0.0,
                              1.0,
                            );
                            if (wash <= 0) return const SizedBox.shrink();
                            return ColoredBox(
                              color: Theme.of(context).scaffoldBackgroundColor
                                  .withValues(alpha: wash),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                  // Mobile: back/bookmark excluded from D-pad traversal.
                  // Users navigate back via hardware Back key on TV remotes.
                  leading: Focus(
                    descendantsAreTraversable: false,
                    child: Padding(
                      // 12 dp left, matching the bookmark's 12 dp right
                      // gap; 7+42+7 fills the 56 dp bar exactly.
                      padding: const EdgeInsets.fromLTRB(10, 5, 0, 5),
                      // Plain 48dp IconButton, same handler as system
                      // Back: glass button tap was dead on device (3.4.8).
                      child: IconButton(
                        icon: const Icon(Icons.arrow_back_rounded),
                        tooltip: MaterialLocalizations.of(context)
                            .backButtonTooltip,
                        onPressed: _popOnce,
                        style: IconButton.styleFrom(
                          minimumSize: const Size(48, 48),
                          backgroundColor: Colors.black.withValues(alpha: 0.32),
                          foregroundColor: Colors.white,
                        ),
                      ),
                    ),
                  ),
                  actions: [
                    if (!isTv)
                      Focus(
                        descendantsAreTraversable: false,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 7),
                          child: GlassIconButton(
                            onArtwork: true,
                            icon: isBookmarked
                                ? Icons.bookmark_rounded
                                : Icons.bookmark_border_rounded,
                            highlighted: isBookmarked,
                            onTap: () {
                              if (isBookmarked) {
                                libraryNotifier.removeItem(item.url);
                              } else {
                                libraryNotifier.addItem(item);
                              }
                            },
                          ),
                        ),
                      ),
                    if (!isTv) const SizedBox(width: 12),
                  ],
                ),
                ..._buildMobileSlivers(
                  context,
                  item,
                  details,
                  detailsAsync,
                  isMovie,
                  l10n,
                ),
              ],
            ),
            // Dissolve strip under the collapsed bar: section headers
            // fade into the canvas before reaching the floating
            // circles. Painted over the scroll view but below the
            // bar's bottom edge, so it never washes the buttons.
            Positioned(
              top: MediaQuery.paddingOf(context).top + kToolbarHeight,
              left: 0,
              right: 0,
              child: ValueListenableBuilder<double>(
                valueListenable: _barFadeOpacity,
                builder: (context, opacity, _) => DetailsCollapsedBarFade(
                  opacity: opacity,
                  color: Theme.of(context).scaffoldBackgroundColor,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEpisodeSelectionBar(BuildContext context, int selectedCount) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final controller = ref.read(
      detailsControllerProvider(widget.item.url).notifier,
    );

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: GlassSurface(
          borderRadius: YumeDesign.panelRadius,
          fill: theme.brightness == Brightness.dark
              ? YumeDesign.glassFillStrong
              : colors.surfaceContainerHigh,
          fakeFill: theme.brightness == Brightness.dark
              ? YumeDesign.fakeGlassFillStrong
              : colors.surfaceContainerHigh,
          borderColor: theme.brightness == Brightness.dark
              ? YumeDesign.glassBorder
              : colors.outlineVariant,
          child: Material(
            type: MaterialType.transparency,
            clipBehavior: Clip.antiAlias,
            borderRadius: YumeDesign.panelRadius,
            child: ConstrainedBox(
              // Minimum, not fixed: at large text scales the fixed
              // 112 clipped the action row.
              constraints: const BoxConstraints(minHeight: 112),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    Widget actionButton({
                      required String label,
                      required IconData icon,
                      required VoidCallback onPressed,
                      required bool outlined,
                    }) {
                      final style = outlined
                          ? OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(48),
                              visualDensity: VisualDensity.compact,
                            )
                          : FilledButton.styleFrom(
                              minimumSize: const Size.fromHeight(48),
                              visualDensity: VisualDensity.compact,
                            );

                      if (outlined) {
                        return OutlinedButton.icon(
                          onPressed: onPressed,
                          icon: Icon(icon, size: 21),
                          label: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          style: style,
                        );
                      }

                      return FilledButton.icon(
                        onPressed: onPressed,
                        icon: Icon(icon, size: 21),
                        label: Text(label),
                        style: style,
                      );
                    }

                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.checklist_rounded,
                              color: colors.primary,
                              size: 22,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                '$selectedCount selected',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Cancel selection',
                              visualDensity: VisualDensity.compact,
                              onPressed: controller.clearEpisodeSelection,
                              icon: const Icon(Icons.close_rounded),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Expanded(
                              child: actionButton(
                                label: 'Watched',
                                icon: Icons.visibility_rounded,
                                outlined: false,
                                onPressed: () async {
                                  await controller.setSelectedEpisodesWatched(
                                    widget.item.url,
                                    true,
                                  );
                                },
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: actionButton(
                                label: 'Unwatched',
                                icon: Icons.visibility_off_rounded,
                                outlined: true,
                                onPressed: () async {
                                  await controller.setSelectedEpisodesWatched(
                                    widget.item.url,
                                    false,
                                  );
                                },
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton.filledTonal(
                              tooltip: 'Select all episodes',
                              onPressed: controller.selectAllEpisodes,
                              icon: const Icon(Icons.select_all_rounded),
                              style: IconButton.styleFrom(
                                minimumSize: const Size(48, 48),
                                maximumSize: const Size(48, 48),
                              ),
                            ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────
  //  DESKTOP / TV  — Immersive hero layout
  // ─────────────────────────────────────────────────────────────────

  Widget _buildDesktopLayout(
    BuildContext context,
    MultimediaItem item,
    MultimediaItem? details,
    AsyncValue<MultimediaItem?> detailsState,
    bool isMovie,
    bool isBookmarked,
    dynamic libraryNotifier,
    AppLocalizations l10n,
    int selectedEpisodeCount,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final textColor = Theme.of(context).colorScheme.onSurface;
    final isTv = ref.watch(deviceProfileProvider).asData?.value.isTv ?? false;

    return Scaffold(
      bottomNavigationBar: selectedEpisodeCount == 0
          ? null
          : _buildEpisodeSelectionBar(context, selectedEpisodeCount),
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        // Back button — D-pad reachable (Up from Play). An IconButton
        // (not GlassIconButton) so the theme's AppFocus ring applies;
        // the fill/border are the glass tokens.
        leading: Padding(
          // 12 dp left to match the bookmark's right gap.
          padding: const EdgeInsets.fromLTRB(12, 8, 0, 8),
          child: IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: _popOnce,
            style: IconButton.styleFrom(
              backgroundColor: isDark
                  ? YumeDesign.fakeGlassFill
                  : Colors.white54,
              foregroundColor: textColor,
              side: BorderSide(
                color: isDark ? YumeDesign.glassBorder : Colors.white24,
              ),
            ),
          ),
        ),
        actions: [
          // Bookmarks are a phone-only feature; TV keeps the hero focused on playback.
          if (!isTv)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: IconButton(
                icon: Icon(
                  isBookmarked
                      ? Icons.bookmark_rounded
                      : Icons.bookmark_border_rounded,
                  color: isBookmarked
                      ? (isDark
                            ? YumeDesign.accentLight
                            : Theme.of(context).colorScheme.primary)
                      : textColor,
                ),
                onPressed: () {
                  if (isBookmarked) {
                    libraryNotifier.removeItem(item.url);
                  } else {
                    libraryNotifier.addItem(item);
                  }
                },
                style: IconButton.styleFrom(
                  backgroundColor: isDark
                      ? YumeDesign.fakeGlassFill
                      : Colors.white54,
                  foregroundColor: textColor,
                  side: BorderSide(
                    color: isDark ? YumeDesign.glassBorder : Colors.white24,
                  ),
                ),
              ),
            ),
          if (!isTv) const SizedBox(width: 12),
        ],
      ),
      body: DetailsDesktopHero(
        displayItem: item,
        baseItem: widget.item,
        details: details,
        detailsState: detailsState,
        isMovie: isMovie,
        itemUrl: widget.item.url,
        child: _buildDesktopContentBelow(
          context,
          item,
          details,
          detailsState,
          isMovie,
          l10n,
        ),
      ),
    );
  }

  /// Content rendered below the hero section: season chips, episodes,
  /// cast, trailers, and recommendations.
  Widget _buildDesktopContentBelow(
    BuildContext context,
    MultimediaItem item,
    MultimediaItem? details,
    AsyncValue<MultimediaItem?> detailsState,
    bool isMovie,
    AppLocalizations l10n,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Loading / Error / Season chips
        if (detailsState is AsyncLoading)
          const Center(child: AppLoadingIndicator())
        else if (detailsState is AsyncError)
          Row(
            children: [
              Expanded(
                child: Text(
                  'Could not load details.',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
              TextButton(
                onPressed: () => ref
                    .read(detailsControllerProvider(widget.item.url).notifier)
                    .loadDetails(widget.item, force: true),
                child: const Text('Retry'),
              ),
            ],
          )
        else if (!isMovie && details?.episodes != null)
          DetailsSeasonListWrapper(itemUrl: widget.item.url),

        const SizedBox(height: 16),

        // Episode grid (non-sliver version)
        DetailsDesktopEpisodeColumn(
          parentItem: item,
          itemUrl: widget.item.url,
          isMovie: isMovie,
        ),

        const SizedBox(height: YumeDesign.sectionGap),

        // Cast
        if (item.cast != null && item.cast!.isNotEmpty) ...[
          CastCarousel(cast: item.cast!),
        ],

        // Trailers
        if (item.trailers != null && item.trailers!.isNotEmpty) ...[
          const SizedBox(height: YumeDesign.sectionGap),
          TrailersSection(trailers: item.trailers!),
        ],

        // Recommendations
        if (item.recommendations != null &&
            item.recommendations!.isNotEmpty) ...[
          const SizedBox(height: YumeDesign.sectionGap),
          RecommendationsCarousel(
            items: item.recommendations!,
            onItemTap: (rec) {
              DetailsRoute($extra: DetailsRouteExtra(item: rec))
                  .push<void>(context);
            },
          ),
        ],

        const SizedBox(height: 24),
      ],
    );
  }

  /// Mobile title with an explicit colour: inheriting the ambient
  /// default left it near-black on the dark canvas while details
  /// loaded (the faint "ghost title" in the loading frames).
  Widget _mobileTitle(BuildContext context, String title) {
    // Long single words ('Wrestlepalooza') beside the poster broke
    // mid-word at display size; shrink by length so words stay whole.
    final longest = title
        .split(RegExp(r'\s+'))
        .fold(0, (a, w) => w.length > a ? w.length : a);
    final size = longest > 13
        ? 26.0
        : longest > 10
        ? 30.0
        : title.length > 24
        ? 32.0
        : YumeDesign.displaySize;
    return Text(
      title,
      maxLines: 3,
      softWrap: true,
      style: TextStyle(
        fontSize: size,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.5,
        height: 1.08,
        color: Theme.of(context).colorScheme.onSurface,
      ),
    );
  }

  List<Widget> _buildMobileSlivers(
    BuildContext context,
    MultimediaItem item,
    MultimediaItem? details,
    AsyncValue<MultimediaItem?> detailsState,
    bool isMovie,
    AppLocalizations l10n,
  ) {
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Hero(
                    tag: 'poster_${item.url}',
                    child: Container(
                      decoration: BoxDecoration(
                        borderRadius: YumeDesign.cardRadius,
                        border: Border.all(
                          color: Theme.of(context).brightness == Brightness.dark
                              ? YumeDesign.glassBorder
                              : Colors.black.withValues(alpha: 0.14),
                        ),
                        boxShadow: YumeDesign.glassShadow(blur: 16, y: 8),
                      ),
                      child: ClipRRect(
                        borderRadius: YumeDesign.cardRadius,
                        child: ArtworkImage(
                          imageUrl:
                              AppImageFallbacks.poster(
                                item.posterUrl,
                                label: item.title,
                              ) ??
                              '',
                          width: 100,
                          height: 150,
                          fit: BoxFit.cover,
                          placeholder: (context) => ShimmerPlaceholder(
                            width: 100,
                            height: 150,
                            borderRadius: 0,
                          ),
                          errorWidget: (context) =>
                              ThumbnailErrorPlaceholder(label: item.title),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onLongPress: () =>
                              _copyAnimeTitle(context, item.title),
                          // Explicit onSurface colour and the title
                          // itself as the logo placeholder: the logo
                          // used to load over nothing (and dark logo
                          // artwork rendered near-black on the canvas),
                          // leaving a faint ghost title while details
                          // loaded. The real title is always readable;
                          // the logo cross-fades in over it.
                          child:
                              (item.logoUrl != null &&
                                  item.logoUrl!.trim().isNotEmpty)
                              ? ArtworkImage(
                                  imageUrl: item.logoUrl!,
                                  height: 50,
                                  fit: BoxFit.contain,
                                  alignment: Alignment.centerLeft,
                                  // No title under the loading logo:
                                  // the cross-fade doubled/ghosted
                                  // both. Clean shimmer, then logo.
                                  placeholder: (context) =>
                                      ShimmerPlaceholder.rectangular(
                                        width: 180,
                                        height: 50,
                                        borderRadius: 10,
                                      ),
                                  errorWidget: (context) =>
                                      _mobileTitle(context, item.title),
                                )
                              : _mobileTitle(context, item.title),
                        ),
                        const SizedBox(height: 8),
                        MetadataBar(
                          item: item,
                          isLoading: detailsState is AsyncLoading,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              DetailsActionButtons(
                item: widget.item,
                details: details,
                itemUrl: widget.item.url,
              ),
              if (item.nextAiring != null) ...[
                const SizedBox(height: 16),
                NextAiringWidget(nextAiring: item.nextAiring!),
              ],
              const SizedBox(height: 24),
              SectionHeader(title: l10n.synopsis),
              const SizedBox(height: 8),
              if (detailsState is AsyncLoading && item.description == null) ...[
                ShimmerPlaceholder.rectangular(
                  width: MediaQuery.sizeOf(context).width * 0.82,
                  height: 14,
                  borderRadius: YumeDesign.radiusPill,
                ),
                const SizedBox(height: 8),
                ShimmerPlaceholder.rectangular(
                  width: MediaQuery.sizeOf(context).width * 0.64,
                  height: 14,
                  borderRadius: YumeDesign.radiusPill,
                ),
              ] else
                ExpandableText(
                  text: item.description ?? l10n.noDescription,
                  maxLines: 4,
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: Theme.of(context).textTheme.bodyMedium?.color,
                    height: 1.5,
                  ),
                ),
              const SizedBox(height: YumeDesign.sectionGap),
              if (detailsState is AsyncLoading)
                const Center(child: AppLoadingIndicator())
              else if (detailsState is AsyncError)
                GlassSurface(
                  borderRadius: YumeDesign.cardRadius,
                  padding: const EdgeInsets.all(16),
                  fill: Theme.of(context).colorScheme.error
                      .withValues(alpha: 0.12),
                  fakeFill: Color.alphaBlend(
                    Theme.of(context).colorScheme.error.withValues(alpha: 0.16),
                    YumeDesign.fakeGlassFillStrong,
                  ),
                  borderColor: Theme.of(context).colorScheme.error
                      .withValues(alpha: 0.4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        size: 20,
                        color: Theme.of(context).colorScheme.error,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          AppLocalizations.of(context)!.errorPrefix(
                            friendlyStreamDetail(detailsState.error.toString())
                                    .isEmpty
                                ? 'Could not load details.'
                                : friendlyStreamDetail(
                                    detailsState.error.toString(),
                                  ),
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () => ref
                            .read(
                              detailsControllerProvider(widget.item.url)
                                  .notifier,
                            )
                            .loadDetails(widget.item, force: true),
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                )
              else if (!isMovie && details?.episodes != null)
                DetailsSeasonListWrapper(itemUrl: widget.item.url),
            ],
          ),
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16.0),
        sliver: SliverDetailsEpisodeList(
          parentItem: item,
          itemUrl: widget.item.url,
          isMovie: isMovie,
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (item.cast != null && item.cast!.isNotEmpty) ...[
                const SizedBox(height: 16),
                CastCarousel(cast: item.cast!),
              ] else if (detailsState is AsyncLoading) ...[
                // Skeleton where cast will land — the body must
                // never read as blank while details enrich.
                const SizedBox(height: 16),
                Row(
                  children: [
                    for (var i = 0; i < 4; i++) ...[
                      const ShimmerPlaceholder.circular(width: 56, height: 56),
                      const SizedBox(width: 14),
                    ],
                  ],
                ),
              ],
              if (item.trailers != null && item.trailers!.isNotEmpty) ...[
                const SizedBox(height: YumeDesign.sectionGap),
                TrailersSection(trailers: item.trailers!),
              ],
              if (item.recommendations != null &&
                  item.recommendations!.isNotEmpty) ...[
                const SizedBox(height: YumeDesign.sectionGap),
                RecommendationsCarousel(
                  items: item.recommendations!,
                  onItemTap: (rec) {
                    DetailsRoute($extra: DetailsRouteExtra(item: rec))
                        .push<void>(context);
                  },
                ),
              ],
              SizedBox(
                height: CustomBottomNavBar.contentBottomPadding(context),
              ),
            ],
          ),
        ),
      ),
    ];
  }
}
