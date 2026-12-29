import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../../core/theme/design_tokens.dart';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:collection/collection.dart';

import '../downloaded_file_provider.dart';

import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/core/providers/device_info_provider.dart';
import 'package:yumeflix/core/storage/history_repository.dart';
import 'package:yumeflix/core/utils/layout_constants.dart';
import 'package:yumeflix/shared/widgets/custom_widgets.dart';

import '../details_controller.dart';

import 'package:yumeflix/core/extensions/extension_manager.dart';
import 'package:yumeflix/core/services/download_service.dart';

import '../download_launcher.dart';
import 'download_progress_dialog.dart';
import 'download_management_dialog.dart';
import 'episode_card.dart';
import '../../../../shared/focus/app_focus.dart';
import '../../../../shared/widgets/glass_card.dart';
import '../../../../shared/widgets/shimmer_placeholder.dart';

import 'package:yumeflix/core/providers/device_info_provider.dart';
import 'package:yumeflix/core/utils/responsive_breakpoints.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';

class DetailsSeasonListWrapper extends ConsumerWidget {
  const DetailsSeasonListWrapper({super.key, required this.itemUrl});
  final String itemUrl;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final seasonMap = ref.watch(
      detailsControllerProvider(itemUrl).select((s) => s.seasonMap),
    );
    if (seasonMap.keys.length <= 1) return const SizedBox.shrink();

    final selectedSeason = ref.watch(
      detailsControllerProvider(itemUrl).select((s) => s.selectedSeason),
    );
    final seasons = seasonMap.keys.toList()..sort();

    // 44, not 40: the language toggle's own padding+border+label
    // needs 43, so at 40 its label was squeezed/clipped.
    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: seasons.length,
        separatorBuilder: (_, _) =>
            const SizedBox(width: LayoutConstants.spacingXs),
        itemBuilder: (context, index) {
          final s = seasons[index];
          final isSelected = s == selectedSeason;
          return FilterChip(
            label: Text(
              AppLocalizations.of(context)!.seasonWithNumber(s),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            selected: isSelected,
            showCheckmark: false,
            onSelected: (_) => ref
                .read(detailsControllerProvider(itemUrl).notifier)
                .setSeason(s),
            shape: RoundedRectangleBorder(
              borderRadius: YumeDesign.pillRadius,
              side: BorderSide(
                color: isSelected
                    ? YumeDesign.accent
                    : (Theme.of(context).brightness == Brightness.dark
                          ? YumeDesign.glassBorder
                          : Theme.of(context).colorScheme.outlineVariant),
              ),
            ),
            backgroundColor: Theme.of(context).colorScheme.onSurface
                .withValues(alpha: 0.06),
            selectedColor: YumeDesign.accentFill,
            labelStyle: TextStyle(
              fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
              color: isSelected
                  ? YumeDesign.background
                  : Theme.of(context).colorScheme.onSurface,
            ),
          );
        },
      ),
    );
  }
}

class DetailsActionButtons extends HookConsumerWidget {
  final MultimediaItem item;
  final MultimediaItem? details;
  final String itemUrl;
  final bool vertical;

  const DetailsActionButtons({
    super.key,
    required this.item,
    required this.details,
    required this.itemUrl,
    this.vertical = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final historyRepo = ref.watch(historyRepositoryProvider);
    final targetEpisode = ref.watch(
      detailsControllerProvider(itemUrl).select((s) => s.targetEpisode),
    );
    final isLaunching = ref.watch(
      detailsControllerProvider(itemUrl).select((s) => s.isLaunching),
    );
    final isMovie = ref.watch(
      detailsControllerProvider(itemUrl).select((s) => s.isMovie),
    );
    final seasonMap = ref.watch(
      detailsControllerProvider(itemUrl).select((s) => s.seasonMap),
    );
    final isSingleSeason = seasonMap.keys.length <= 1;

    final playFocusNode = useFocusNode();
    final isTv = ref.watch(deviceProfileProvider).asData?.value.isTv ?? false;
    final isMobile = context.isMobile;

    // Material already pads the button 24 dp horizontally; this child
    // padding is only for height. At 16 it stacked to a 40 dp inset
    // each side and starved half-width labels into overflow.
    final btnPadding = EdgeInsets.symmetric(
      vertical: isMobile
          ? LayoutConstants.spacingSm
          : LayoutConstants.spacingMd,
      horizontal: 4,
    );

    final pos = targetEpisode != null
        ? historyRepo.getEpisodePosition(
            targetEpisode.url,
            mainUrl: item.url,
            season: targetEpisode.season,
            episode: targetEpisode.episode,
          )
        : historyRepo.getPosition(item.url);
    final dur = targetEpisode != null
        ? historyRepo.getEpisodeDuration(
            targetEpisode.url,
            mainUrl: item.url,
            season: targetEpisode.season,
            episode: targetEpisode.episode,
          )
        : historyRepo.getDuration(item.url);

    final l10n = AppLocalizations.of(context)!;
    final bool isResuming = pos > 5000;

    String playLabel = isResuming ? l10n.resume : l10n.play;
    if (targetEpisode != null && !isMovie) {
      if (isSingleSeason) {
        playLabel = l10n.playEpisodeOnly(playLabel, targetEpisode.episode);
      } else {
        playLabel = l10n.playEpisode(
          playLabel,
          targetEpisode.season,
          targetEpisode.episode,
        );
      }
    }

    final playBtn = CustomButton(
      isPrimary: true,
      // 10-foot contrast on TV: white on deep green, never pale
      // text on a bright fill.
      backgroundColor: isTv ? const Color(0xFF1E7E45) : null,
      foregroundColor: isTv ? Colors.white : null,
      focusNode: playFocusNode,
      autofocus: true,
      // 3.4.1: Resume/Play never sits disabled while details load —
      // the cached item handed in from home/search already carries
      // enough (url/episodes) to start; details refine it when they
      // arrive. Synopsis shimmer is cosmetic, not a gate.
      onPressed: () async {
        await ref
            .read(detailsControllerProvider(item.url).notifier)
            .handlePlayPress(context, details ?? item);

        // Phase 10 Fix: TV Focus restoration on return from player
        if (context.mounted && isTv) {
          playFocusNode.requestFocus();
        }
      },
      child: Padding(
        padding: btnPadding,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: isLaunching
              ? [
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: LayoutConstants.spacingXs),
                  Flexible(
                    fit: FlexFit.loose,
                    child: Text(
                      AppLocalizations.of(context)!.resolving,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ]
              : [
                  const Icon(Icons.play_arrow_rounded),
                  const SizedBox(width: LayoutConstants.spacingXs),
                  Flexible(
                    fit: FlexFit.loose,
                    child: Text(
                      playLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
        ),
      ),
    );

    // Download feature: single-target VOD content. A movie is one downloadable
    // title however many entries its provider puts in `episodes` - some return
    // none at all, some return one per mirror - so gate on the controller's
    // `isMovie` verdict as well as the one-episode series case. `details`
    // resolves a frame or more after the item is handed to us, so fall back to
    // whatever episodes the item already carries.
    final isLivestream = item.contentType == MultimediaContentType.livestream;
    final episodeList = details?.episodes ?? item.episodes;
    final showDownload =
        !isTv &&
        !isLivestream &&
        (isMovie || (episodeList != null && episodeList.length == 1));

    final episodeUrl =
        details?.episodes?.firstOrNull?.url ??
        item.episodes?.firstOrNull?.url ??
        item.url;
    final activeDownloads = ref.watch(activeDownloadsProvider);
    final isDownloading = activeDownloads.contains(episodeUrl);
    final progressMap = ref.watch(downloadProgressProvider);
    final downloadProgressData =
        progressMap[episodeUrl] ?? progressMap[item.url];
    final downloadProgress = downloadProgressData?.progress ?? 0.0;

    final downloadedFile = ref.watch(downloadedFilesProvider)[episodeUrl];

    // Check for downloaded file on load
    useEffect(() {
      if (details != null && !isDownloading) {
        Future.microtask(() {
          ref
              .read(downloadedFilesProvider.notifier)
              .checkFile(
                details!,
                episode: details?.episodes?.firstWhereOrNull(
                  (e) => e.url == episodeUrl,
                ),
              );
        });
      }
      return null;
    }, [details, episodeUrl, isDownloading]);

    final downloadBtn = !showDownload
        ? const SizedBox.shrink()
        : downloadedFile != null
        ? CustomButton(
            isPrimary: false,
            isOutlined: true,
            onPressed: () {
              DownloadManagementDialog.show(
                context,
                details ?? item,
                downloadedFile,
                episode: details?.episodes?.firstWhereOrNull(
                  (e) => e.url == episodeUrl,
                ),
              );
            },
            child: Padding(
              padding: btnPadding,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.download_done_sharp,
                    color: Theme.of(context).brightness == Brightness.dark
                        ? YumeDesign.accentLight
                        : Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: LayoutConstants.spacingXs),
                  Flexible(
                    fit: FlexFit.loose,
                    child: Text(
                      AppLocalizations.of(context)!.downloaded,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
            ),
          )
        : CustomButton(
            isPrimary: false,
            isOutlined: true,
            onPressed: isDownloading
                ? () => DownloadProgressDialog.show(
                    context,
                    details?.title ?? item.title,
                    episodeUrl,
                  )
                : () {
                    ref
                        .read(downloadLauncherProvider)
                        .launch(
                          context,
                          details ?? item,
                          episodeUrl: episodeUrl,
                        );
                  },
            child: Padding(
              padding: btnPadding,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: isDownloading
                    ? [
                        SizedBox(
                          width: 20,
                          height: 20,
                          child:
                              downloadProgressData?.status == TaskStatus.paused
                              ? Icon(
                                  Icons.pause_rounded,
                                  size: 18,
                                  color: Theme.of(context).colorScheme.primary,
                                )
                              : CircularProgressIndicator(
                                  value: downloadProgress > 0
                                      ? downloadProgress
                                      : null,
                                  strokeWidth: 2,
                                ),
                        ),
                        const SizedBox(width: LayoutConstants.spacingXs),
                        Flexible(
                          fit: FlexFit.loose,
                          child: Text(
                            downloadProgressData?.status == TaskStatus.paused
                                ? AppLocalizations.of(context)!.paused
                                : downloadProgress > 0
                                ? '${(downloadProgress * 100).toInt()}%'
                                : AppLocalizations.of(context)!.starting,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ]
                    : [
                        const Icon(Icons.download_rounded),
                        const SizedBox(width: LayoutConstants.spacingXs),
                        Flexible(
                          fit: FlexFit.loose,
                          child: Text(
                            AppLocalizations.of(context)!.download,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
              ),
            ),
          );

    Widget progressWidget = const SizedBox.shrink();
    if (pos > 0 && dur > 0 && !isLivestream) {
      final progress = (pos / dur).clamp(0.0, 1.0);
      progressWidget = Padding(
        // Flush with the action buttons below (was inset 8 dp).
        padding: const EdgeInsets.only(bottom: 16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: YumeDesign.pillRadius,
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 6,
                backgroundColor: Theme.of(context).colorScheme.onSurface
                    .withValues(alpha: 0.1),
                valueColor: AlwaysStoppedAnimation<Color>(
                  Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(
                  Icons.history_toggle_off_rounded,
                  size: 14,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    "${AppLocalizations.of(context)!.percentWatched((progress * 100).toInt())}${!isMovie && targetEpisode != null ? (isSingleSeason ? ' • E${targetEpisode.episode}' : ' • S${targetEpisode.season} E${targetEpisode.episode}') : ''}",
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.2,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    // Reserve Download slot while details load: Play must not snap
    // full->half width when Download appears (3.4.7).
    final reserveDownloadSlot =
        !isTv && !showDownload && details == null && !isLivestream;
    final actionRow = (showDownload || reserveDownloadSlot)
        ? IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: playBtn),
                const SizedBox(width: LayoutConstants.spacingSm),
                Expanded(
                  child: reserveDownloadSlot
                      ? ShimmerPlaceholder(borderRadius: 999)
                      : downloadBtn,
                ),
              ],
            ),
          )
        : playBtn;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [progressWidget, actionRow],
    );
  }
}

class SliverDetailsDesktopEpisodeGrid extends ConsumerWidget {
  final MultimediaItem parentItem;
  final String itemUrl;
  final bool isMovie;

  const SliverDetailsDesktopEpisodeGrid({
    super.key,
    required this.parentItem,
    required this.itemUrl,
    required this.isMovie,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (isMovie) return const SliverToBoxAdapter(child: SizedBox.shrink());

    final detailsState = ref.watch(detailsControllerProvider(itemUrl));
    var episodes = detailsState.seasonMap[detailsState.selectedSeason] ?? [];

    if (episodes.isEmpty) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }

    final hasDub = episodes.any((e) => e.dubStatus == DubStatus.dubbed);
    final hasSub = episodes.any((e) => e.dubStatus == DubStatus.subbed);
    final isMixed = hasDub && hasSub;

    // Apply Language Filter
    if (isMixed && detailsState.selectedDubStatus != DubStatus.none) {
      episodes = episodes
          .where((e) => e.dubStatus == detailsState.selectedDubStatus)
          .toList();
    }

    // Apply Batching (FIRST)
    const int batchSize = 20;
    final int start = detailsState.selectedRangeIndex * batchSize;
    final int end = (start + batchSize).clamp(0, episodes.length);
    List<Episode> displayedEpisodes = episodes.sublist(start, end);

    // Apply Sorting (SECOND - only on the batch)
    if (!detailsState.isAscending) {
      displayedEpisodes = displayedEpisodes.reversed.toList();
    }

    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: LayoutConstants.spacingMd),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 12,
              children: [
                Text(
                  AppLocalizations.of(context)!.episodes,
                  style: Theme.of(context).textTheme.headlineSmall
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
                DetailsEpisodeFilterBar(
                  itemUrl: itemUrl,
                  totalEpisodes: episodes.length,
                  batchSize: batchSize,
                ),
              ],
            ),
          ),
        ),
        SliverLayoutBuilder(
          builder: (context, constraints) {
            final double crossAxisExtent = constraints.crossAxisExtent;
            final int crossAxisCount =
                ResponsiveBreakpoints.gridColumnsForWidth(
                  crossAxisExtent,
                  minItemWidth: 480,
                  maxColumns: 5,
                );
            final int rowCount = (displayedEpisodes.length / crossAxisCount)
                .ceil();

            return SliverList.separated(
              itemCount: rowCount,
              separatorBuilder: (_, _) => const SizedBox(height: 16),
              itemBuilder: (context, rowIndex) {
                final int startIndex = rowIndex * crossAxisCount;
                final int endIndex = (startIndex + crossAxisCount).clamp(
                  0,
                  displayedEpisodes.length,
                );
                final rowEpisodes = displayedEpisodes.sublist(
                  startIndex,
                  endIndex,
                );

                return IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < crossAxisCount; i++)
                        Expanded(
                          child: Padding(
                            padding: EdgeInsets.only(
                              left: i == 0 ? 0 : 8,
                              right: i == crossAxisCount - 1 ? 0 : 8,
                            ),
                            child: i < rowEpisodes.length
                                ? EpisodeCard(
                                    episode: rowEpisodes[i],
                                    parentItem: parentItem,
                                  ) as Widget
                                : const SizedBox.shrink(),
                          ),
                        ),
                    ],
                  ),
                );
              },
            );
          },
        ),
      ],
    );
  }
}

class SliverDetailsEpisodeList extends ConsumerWidget {
  final MultimediaItem parentItem;
  final String itemUrl;
  final bool isMovie;

  const SliverDetailsEpisodeList({
    super.key,
    required this.parentItem,
    required this.itemUrl,
    required this.isMovie,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (isMovie) return const SliverToBoxAdapter(child: SizedBox.shrink());

    final detailsState = ref.watch(detailsControllerProvider(itemUrl));
    var episodes = detailsState.seasonMap[detailsState.selectedSeason] ?? [];

    if (episodes.isEmpty) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }

    final hasDub = episodes.any((e) => e.dubStatus == DubStatus.dubbed);
    final hasSub = episodes.any((e) => e.dubStatus == DubStatus.subbed);
    final isMixed = hasDub && hasSub;

    // Apply Language Filter
    if (isMixed && detailsState.selectedDubStatus != DubStatus.none) {
      episodes = episodes
          .where((e) => e.dubStatus == detailsState.selectedDubStatus)
          .toList();
    }

    // Apply Batching (FIRST)
    const int batchSize = 20;
    final int start = detailsState.selectedRangeIndex * batchSize;
    final int end = (start + batchSize).clamp(0, episodes.length);
    List<Episode> displayedEpisodes = episodes.sublist(start, end);

    // Apply Sorting (SECOND - only on the batch)
    if (!detailsState.isAscending) {
      displayedEpisodes = displayedEpisodes.reversed.toList();
    }

    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: LayoutConstants.spacingMd),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 12,
              children: [
                Text(
                  AppLocalizations.of(context)!.episodes,
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
                DetailsEpisodeFilterBar(
                  itemUrl: itemUrl,
                  totalEpisodes: episodes.length,
                  batchSize: batchSize,
                ),
              ],
            ),
          ),
        ),
        SliverList.separated(
          itemCount: displayedEpisodes.length,
          separatorBuilder: (_, _) => const SizedBox(height: 12),
          itemBuilder: (context, index) {
            final ep = displayedEpisodes[index];
            return EpisodeCard(episode: ep, parentItem: parentItem) as Widget;
          },
        ),
      ],
    );
  }
}

class DetailsEpisodeFilterBar extends ConsumerStatefulWidget {
  final String itemUrl;
  final int totalEpisodes;
  final int batchSize;

  const DetailsEpisodeFilterBar({
    super.key,
    required this.itemUrl,
    required this.totalEpisodes,
    required this.batchSize,
  });

  @override
  ConsumerState<DetailsEpisodeFilterBar> createState() =>
      _DetailsEpisodeFilterBarState();
}

class _DetailsEpisodeFilterBarState
    extends ConsumerState<DetailsEpisodeFilterBar> {
  final FocusNode _dropdownFocusNode = FocusNode();

  @override
  void dispose() {
    _dropdownFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final detailsState = ref.watch(detailsControllerProvider(widget.itemUrl));
    final int selectedIndex = detailsState.selectedRangeIndex;
    final bool isAscending = detailsState.isAscending;
    final DubStatus selectedDub = detailsState.selectedDubStatus;

    final allEpisodes =
        detailsState.seasonMap[detailsState.selectedSeason] ?? [];
    final hasDub = allEpisodes.any((e) => e.dubStatus == DubStatus.dubbed);
    final hasSub = allEpisodes.any((e) => e.dubStatus == DubStatus.subbed);
    final isMixed = hasDub && hasSub;

    final filteredEpisodes = (isMixed && selectedDub != DubStatus.none)
        ? allEpisodes.where((e) => e.dubStatus == selectedDub).toList()
        : allEpisodes;

    final int batchCount = (filteredEpisodes.length / widget.batchSize).ceil();

    return SizedBox(
      height: 40,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isMixed) ...[
            _buildLanguageToggle(context, selectedDub),
            const SizedBox(width: 8),
          ],
          if (filteredEpisodes.length > widget.batchSize) ...[
            ListenableBuilder(
              listenable: _dropdownFocusNode,
              builder: (context, _) {
                final isFocused = _dropdownFocusNode.hasFocus;
                final ringShown =
                    isFocused && showFocusIndicator(context, true);
                return Container(
                  // Border thickens 1 -> 2.5 on focus; padding gives
                  // the 1.5 back so the dropdown does not shift.
                  padding: EdgeInsets.symmetric(
                    horizontal: ringShown ? 10.5 : 12,
                  ),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.onSurface
                        .withValues(alpha: 0.06),
                    borderRadius: YumeDesign.pillRadius,
                    border: Border.all(
                      color: ringShown
                          ? AppFocus.ringColor(context)
                          : (Theme.of(context).brightness == Brightness.dark
                                ? YumeDesign.glassBorder
                                : Theme.of(context).colorScheme.outlineVariant),
                      width: ringShown ? AppFocus.ringWidth : 1,
                    ),
                  ),
                  child: Center(
                    child: DropdownButton<int>(
                      focusNode: _dropdownFocusNode,
                      value: selectedIndex,
                      dropdownColor: Theme.of(context)
                          .colorScheme
                          .surfaceContainerHigh,
                      underline: const SizedBox(),
                      elevation: 4,
                      borderRadius: BorderRadius.circular(
                        YumeDesign.radiusControl,
                      ),
                      style: Theme.of(context).textTheme.bodyMedium
                          ?.copyWith(fontWeight: FontWeight.bold),
                      icon: Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 20,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      items: List.generate(batchCount, (index) {
                        final start = index * widget.batchSize + 1;
                        final end = ((index + 1) * widget.batchSize).clamp(
                          1,
                          filteredEpisodes.length,
                        );
                        return DropdownMenuItem(
                          value: index,
                          child: Text("$start-$end"),
                        );
                      }),
                      onChanged: (val) {
                        if (val != null) {
                          ref
                              .read(
                                detailsControllerProvider(widget.itemUrl)
                                    .notifier,
                              )
                              .setRangeIndex(val);
                        }
                      },
                    ),
                  ),
                );
              },
            ),
            const SizedBox(width: 8),
          ],
          Material(
            color: Colors.transparent,
            child: Ink(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.onSurface
                    .withValues(alpha: 0.06),
                borderRadius: YumeDesign.pillRadius,
                border: Border.all(
                  color: Theme.of(context).brightness == Brightness.dark
                      ? YumeDesign.glassBorder
                      : Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
              child: InkWell(
                borderRadius: YumeDesign.pillRadius,
                onTap: () => ref
                    .read(detailsControllerProvider(widget.itemUrl).notifier)
                    .toggleSort(),
                // Fixed 44 dp slot with the icon dead centre (the old
                // horizontal-only padding left it top-aligned).
                child: SizedBox(
                  width: 44,
                  child: Center(
                    child: Icon(
                      Icons.swap_vert_rounded,
                      size: 22,
                      color: isAscending
                          ? (Theme.of(context).brightness == Brightness.dark
                                ? YumeDesign.accentLight
                                : Theme.of(context).colorScheme.primary)
                          : Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLanguageToggle(BuildContext context, DubStatus selected) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.06),
        borderRadius: YumeDesign.pillRadius,
        border: Border.all(
          color: Theme.of(context).brightness == Brightness.dark
              ? YumeDesign.glassBorder
              : Theme.of(context).colorScheme.outlineVariant,
        ),
      ),
      padding: const EdgeInsets.all(4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _LanguageButton(
            label: AppLocalizations.of(context)!.sub,
            isSelected: selected == DubStatus.subbed,
            onTap: () => ref
                .read(detailsControllerProvider(widget.itemUrl).notifier)
                .setDubStatus(DubStatus.subbed),
          ),
          const SizedBox(width: 4),
          _LanguageButton(
            label: AppLocalizations.of(context)!.dub,
            isSelected: selected == DubStatus.dubbed,
            onTap: () => ref
                .read(detailsControllerProvider(widget.itemUrl).notifier)
                .setDubStatus(DubStatus.dubbed),
          ),
        ],
      ),
    );
  }
}

class _LanguageButton extends StatefulWidget {
  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  const _LanguageButton({
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  @override
  State<_LanguageButton> createState() => _LanguageButtonState();
}

class _LanguageButtonState extends State<_LanguageButton> {
  bool _isFocused = false;

  @override
  Widget build(BuildContext context) {
    final showFocus = showFocusIndicator(context, _isFocused);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onFocusChange: (hasFocus) => setState(() => _isFocused = hasFocus),
        onTap: widget.onTap,
        borderRadius: YumeDesign.pillRadius,
        child: AnimatedContainer(
          duration: YumeDesign.durationMedium,
          curve: YumeDesign.curveEmphasized,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          decoration: BoxDecoration(
            color: widget.isSelected
                ? YumeDesign.accentFill
                : Colors.transparent,
            borderRadius: YumeDesign.pillRadius,
            border: Border.all(
              color: showFocus
                  ? AppFocus.ringColor(context)
                  : Colors.transparent,
              // Same width unfocused (transparent) so the toggle does
              // not grow when the ring arrives.
              width: AppFocus.ringWidth,
            ),
          ),
          child: Text(
            widget.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              // Near-black on the sage fill (white fails AA there).
              color: widget.isSelected
                  ? YumeDesign.background
                  : Theme.of(context).colorScheme.onSurfaceVariant,
              fontWeight: widget.isSelected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

class DetailsChip extends StatelessWidget {
  final String label;

  const DetailsChip({super.key, required this.label});

  @override
  Widget build(BuildContext context) {
    // 2.6.0: one chip language.
    return GlassChip(label: label);
  }
}

class DetailsProviderChip extends ConsumerWidget {
  final String providerName;

  const DetailsProviderChip({super.key, required this.providerName});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    bool isDebug = false;
    String displayName = providerName;
    try {
      final manager = ref.read(extensionManagerProvider.notifier);
      // An item can outlive the extension that produced it (library, history,
      // a deep link), so "no such provider" is an ordinary state, not an
      // error. firstWhere would throw StateError out of build on every frame
      // for those items; the try/catch below already swallowed it, but only
      // after paying for the throw and logging it once per rebuild.
      final p = manager.getAllProviders().firstWhereOrNull(
        (p) => p.packageName == providerName || p.name == providerName,
      );
      if (p != null) {
        displayName = p.name;
        isDebug = p.isDebug;
      }
    } catch (e) {
      if (kDebugMode) debugPrint('DetailsProviderChip.build: $e');
    }

    // 2.6.0: one chip language.
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        GlassChip.accent(
          displayName.toUpperCase(),
          icon: Icons.extension_rounded,
        ),
        if (isDebug) ...[
          const SizedBox(width: 6),
          const GlassChip(
            label: 'DEBUG',
            accent: YumeDesign.textMuted,
            filled: true,
          ),
        ],
      ],
    );
  }
}

/// Non-sliver desktop episode grid for use inside [DetailsDesktopHero]'s
/// [SingleChildScrollView]. Mirrors [SliverDetailsDesktopEpisodeGrid] but
/// uses [LayoutBuilder] + [Column] instead of sliver equivalents.
class DetailsDesktopEpisodeColumn extends ConsumerWidget {
  final MultimediaItem parentItem;
  final String itemUrl;
  final bool isMovie;

  const DetailsDesktopEpisodeColumn({
    super.key,
    required this.parentItem,
    required this.itemUrl,
    required this.isMovie,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (isMovie) return const SizedBox.shrink();

    final detailsState = ref.watch(detailsControllerProvider(itemUrl));
    var episodes = detailsState.seasonMap[detailsState.selectedSeason] ?? [];

    if (episodes.isEmpty) return const SizedBox.shrink();

    final hasDub = episodes.any((e) => e.dubStatus == DubStatus.dubbed);
    final hasSub = episodes.any((e) => e.dubStatus == DubStatus.subbed);
    final isMixed = hasDub && hasSub;

    // Apply Language Filter
    if (isMixed && detailsState.selectedDubStatus != DubStatus.none) {
      episodes = episodes
          .where((e) => e.dubStatus == detailsState.selectedDubStatus)
          .toList();
    }

    // Apply Batching (FIRST)
    const int batchSize = 20;
    final int start = detailsState.selectedRangeIndex * batchSize;
    final int end = (start + batchSize).clamp(0, episodes.length);
    List<Episode> displayedEpisodes = episodes.sublist(start, end);

    // Apply Sorting (SECOND - only on the batch)
    if (!detailsState.isAscending) {
      displayedEpisodes = displayedEpisodes.reversed.toList();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: LayoutConstants.spacingMd),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 12,
            children: [
              Text(
                AppLocalizations.of(context)!.episodes,
                style: Theme.of(context).textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              DetailsEpisodeFilterBar(
                itemUrl: itemUrl,
                totalEpisodes: episodes.length,
                batchSize: batchSize,
              ),
            ],
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final double crossAxisExtent = constraints.maxWidth;
            final int crossAxisCount =
                ResponsiveBreakpoints.gridColumnsForWidth(
                  crossAxisExtent,
                  minItemWidth: 480,
                  maxColumns: 5,
                );
            final int rowCount = (displayedEpisodes.length / crossAxisCount)
                .ceil();

            return Column(
              children: List.generate(rowCount, (rowIndex) {
                final int startIndex = rowIndex * crossAxisCount;
                final int endIndex = (startIndex + crossAxisCount).clamp(
                  0,
                  displayedEpisodes.length,
                );
                final rowEpisodes = displayedEpisodes.sublist(
                  startIndex,
                  endIndex,
                );

                return Padding(
                  padding: EdgeInsets.only(
                    bottom: rowIndex < rowCount - 1 ? 16 : 0,
                  ),
                  child: IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < crossAxisCount; i++)
                          Expanded(
                            child: Padding(
                              padding: EdgeInsets.only(
                                left: i == 0 ? 0 : 8,
                                right: i == crossAxisCount - 1 ? 0 : 8,
                              ),
                              child: i < rowEpisodes.length
                                  ? EpisodeCard(
                                      episode: rowEpisodes[i],
                                      parentItem: parentItem,
                                    ) as Widget
                                  : const SizedBox.shrink(),
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              }),
            );
          },
        ),
      ],
    );
  }
}
