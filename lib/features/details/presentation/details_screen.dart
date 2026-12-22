import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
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
import 'details_controller.dart';
import 'playback_launcher.dart';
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

  /// One press, one pop: an echoed TV Back (or a double-tapped back arrow)
  /// during the exit transition used to pop this route and then the shell
  /// under it, closing the app. See [LeaveOnceGuard].
  final LeaveOnceGuard _leaveGuard = LeaveOnceGuard();

  void _popOnce() {
    if (!_leaveGuard.tryLeave()) return;
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
    } else {
      // Deep-linked straight here: Back leaves the app, as it would have
      // without the PopScope. (context.pop() throws in this state.)
      SystemNavigator.pop();
    }
  }

  Widget _guardedBack(Widget child) => PopScope(
    canPop: false,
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
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref
          .read(detailsControllerProvider(widget.item.url).notifier)
          .loadDetails(widget.item, autoPlay: widget.autoPlay);
    });
  }

  @override
  Widget build(BuildContext context) {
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
        body: CustomScrollView(
          slivers: [
            SliverAppBar(
              pinned: true,
              expandedHeight: LayoutConstants.detailsExpandedHeightMobile,
              stretch: true,
              // No bar, no band: the backdrop runs to the top edge and
              // only the glass back/bookmark pills float over it. A
              // scaffold-coloured pinned bar left a hard-edged dark
              // strip over the artwork (and over scrolling content
              // once collapsed).
              backgroundColor: Colors.transparent,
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
                      child: CachedNetworkImage(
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
                          height: LayoutConstants.detailsExpandedHeightMobile,
                          sourceAspectRatio: ImageUtils.backdropAspectRatio,
                        ),
                        fadeInDuration: const Duration(milliseconds: 300),
                        // Coherent shimmer in canvas tones while the
                        // backdrop loads, not a flat divider-colour
                        // slab that read as an empty black hero.
                        placeholder: (context, url) =>
                            ShimmerPlaceholder(borderRadius: 0),
                        errorWidget: (_, _, _) => ThumbnailErrorPlaceholder(
                          label: item.title,
                          isBackdrop: true,
                        ),
                      ),
                    ),
                    // Top shade so the glass back/bookmark pills read over
                    // bright artwork, then the backdrop melts into the
                    // canvas (dark) / scaffold (light) with no seam.
                    if (Theme.of(context).brightness == Brightness.dark) ...[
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
                        final span = settings.maxExtent - settings.minExtent;
                        final t = span <= 0
                            ? 1.0
                            : ((settings.currentExtent - settings.minExtent) /
                                      span)
                                  .clamp(0.0, 1.0);
                        final wash = (1 - ((t - 0.12) / 0.88)).clamp(0.0, 1.0);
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
                  padding: const EdgeInsets.fromLTRB(12, 7, 0, 7),
                  child: GlassIconButton(
                    onArtwork: true,
                    icon: Icons.arrow_back_rounded,
                    tooltip: MaterialLocalizations.of(context)
                        .backButtonTooltip,
                    onTap: _popOnce,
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
          Text(
            "Error: ${detailsState.error}",
            style: TextStyle(color: Theme.of(context).colorScheme.error),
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
    return Text(
      title,
      style: TextStyle(
        fontSize: YumeDesign.displaySize,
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
                              : Colors.transparent,
                        ),
                        boxShadow: YumeDesign.glassShadow(blur: 16, y: 8),
                      ),
                      child: ClipRRect(
                        borderRadius: YumeDesign.cardRadius,
                        child: CachedNetworkImage(
                          imageUrl:
                              AppImageFallbacks.poster(
                                item.posterUrl,
                                label: item.title,
                              ) ??
                              '',
                          width: 100,
                          height: 150,
                          fit: BoxFit.cover,
                          fadeInDuration: const Duration(milliseconds: 300),
                          placeholder: (_, _) => ShimmerPlaceholder(
                            width: 100,
                            height: 150,
                            borderRadius: 0,
                          ),
                          errorWidget: (_, _, _) =>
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
                          child: item.logoUrl != null
                              ? CachedNetworkImage(
                                  imageUrl: item.logoUrl!,
                                  height: 50,
                                  fit: BoxFit.contain,
                                  alignment: Alignment.centerLeft,
                                  fadeInDuration: const Duration(
                                    milliseconds: 300,
                                  ),
                                  placeholder: (_, _) =>
                                      _mobileTitle(context, item.title),
                                  errorWidget: (_, _, _) =>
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
                          AppLocalizations.of(context)!
                              .errorPrefix(detailsState.error.toString()),
                        ),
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
