import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../../core/theme/design_tokens.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yumeflix/core/utils/responsive_breakpoints.dart';

import 'package:yumeflix/core/extensions/extension_manager.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/core/router/app_router.dart';
import 'package:yumeflix/core/utils/image_fallbacks.dart';
import 'package:yumeflix/shared/widgets/desktop_scroll_wrapper.dart';
import 'package:yumeflix/shared/widgets/glass_card.dart';
import 'package:yumeflix/shared/widgets/multimedia_card.dart';

import 'stamp_in_label.dart';
import 'bouncy_entry_animation.dart';

class SearchResultSection extends ConsumerStatefulWidget {
  final String providerName;
  final String providerId;
  final List<MultimediaItem> results;
  final FocusNode? firstCardFocusNode;

  const SearchResultSection({
    super.key,
    required this.providerName,
    required this.providerId,
    required this.results,
    this.firstCardFocusNode,
  });

  @override
  ConsumerState<SearchResultSection> createState() =>
      _SearchResultSectionState();
}

class _SearchResultSectionState extends ConsumerState<SearchResultSection> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.results.isEmpty) return const SizedBox.shrink();
    // Dedupe duplicate cards from a provider (3.3.3 ghost-card fix):
    // same URL, or same title+year with no URL, renders once.
    final seenKeys = <String>{};
    final results = <MultimediaItem>[
      for (final r in widget.results)
        if (seenKeys.add(
          r.url.isNotEmpty ? r.url : '${r.title.toLowerCase()}|${r.year}',
        ))
          r,
    ];

    final isLarge = context.isTabletOrLarger;
    // Matching MediaHorizontalList/ContinueWatchingSection dimensions
    final double listHeight = isLarge ? 350.0 : 230.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header: section title + sage underline (SectionHeader language,
        // kept inline because StampInLabel animates the provider name).
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    StampInLabel(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              widget.providerName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: isLarge
                                    ? YumeDesign.sectionTitleSizeLarge
                                    : YumeDesign.sectionTitleSize,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.3,
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                            ),
                          ),
                          _buildDebugTag(context, ref),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    Container(
                      width: 30,
                      height: 3,
                      decoration: BoxDecoration(
                        color: YumeDesign.accent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        SizedBox(
          height: listHeight,
          child: DesktopScrollWrapper(
            controller: _scrollController,
            child: Builder(
              builder: (context) {
                final double cardWidth = isLarge ? 200.0 : 130.0;
                final double spacing = isLarge ? 24.0 : 12.0;

                return ListView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  scrollDirection: Axis.horizontal,
                  itemCount: results.length,
                  itemExtent: cardWidth + spacing,
                  clipBehavior: Clip.hardEdge,
                  itemBuilder: (context, rIndex) {
                    final item = results[rIndex];
                    final uniqueTag =
                        'search_${widget.providerId}_${item.url}_$rIndex';

                    return Padding(
                      padding: EdgeInsets.only(right: spacing),
                      child: BouncyEntryAnimation(
                        delay: Duration(milliseconds: rIndex * 50),
                        animateScale: false,
                        slideOffset: 12.0,
                        child: MultimediaCard(
                          key: ValueKey(item.url),
                          imageUrl: AppImageFallbacks.poster(
                            item.posterUrl,
                            label: item.title,
                          ),
                          title: item.title,
                          heroTag: uniqueTag,
                          rating: item.score,
                          year: item.year,
                          focusNode: rIndex == 0
                              ? widget.firstCardFocusNode
                              : null,
                          onTap: () => DetailsRoute(
                            $extra: DetailsRouteExtra(item: item),
                          ).push<void>(context),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDebugTag(BuildContext context, WidgetRef ref) {
    bool isDebug = false;
    try {
      final manager = ref.read(extensionManagerProvider.notifier);
      final p = manager.getAllProviders().firstWhere(
        (p) => p.packageName == widget.providerId,
      );
      if (p.isDebug) {
        isDebug = true;
      }
    } catch (e) {
      if (kDebugMode) debugPrint('SearchResultSection._buildDebugTag: $e');
    }

    if (!isDebug) return const SizedBox.shrink();

    return const Padding(
      padding: EdgeInsets.only(left: 8.0),
      child: GlassChip(
        label: 'DEBUG',
        accent: YumeDesign.textMuted,
        filled: true,
      ),
    );
  }
}
