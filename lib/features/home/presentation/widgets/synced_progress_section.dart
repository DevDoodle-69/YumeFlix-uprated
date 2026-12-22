import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:yumeflix/core/utils/responsive_breakpoints.dart';
import 'package:yumeflix/core/utils/layout_constants.dart';
import 'package:yumeflix/features/tracking/domain/sync_progress_item.dart';
import 'package:yumeflix/shared/widgets/desktop_scroll_wrapper.dart';
import 'package:yumeflix/shared/widgets/section_header.dart';

import 'package:yumeflix/core/theme/design_tokens.dart';

import 'synced_progress_card.dart';

class SyncedProgressSection extends ConsumerStatefulWidget {
  final String title;
  final List<SyncProgressItem> items;
  final void Function(SyncProgressItem) onItemTap;

  const SyncedProgressSection({
    super.key,
    required this.title,
    required this.items,
    required this.onItemTap,
  });

  @override
  ConsumerState<SyncedProgressSection> createState() =>
      _SyncedProgressSectionState();
}

class _SyncedProgressSectionState extends ConsumerState<SyncedProgressSection> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();

    final isLarge = context.isTabletOrLarger;
    final double width = isLarge ? 360.0 : 280.0;
    // Grow with text scaling (capped) rather than clipping card text.
    final textScale = MediaQuery.textScalerOf(context)
        .scale(1)
        .clamp(1.0, 1.35);
    final double listHeight = (isLarge ? 200.0 : 150.0) * textScale;
    final double inset = isLarge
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
          child: SectionHeader(title: widget.title, isLarge: isLarge),
        ),
        SizedBox(
          height: listHeight,
          child: DesktopScrollWrapper(
            controller: _scrollController,
            showButtons: isLarge,
            child: ListView.builder(
              controller: _scrollController,
              // Same as ContinueWatchingSection above it: no vertical padding,
              // and Clip.none so the card's focus ring and shadow survive.
              clipBehavior: Clip.none,
              padding: EdgeInsets.symmetric(horizontal: inset),
              scrollDirection: Axis.horizontal,
              itemCount: widget.items.length,
              itemExtent: width + (isLarge ? 24.0 : 12.0),
              itemBuilder: (context, index) {
                final item = widget.items[index];
                return Padding(
                  padding: EdgeInsets.only(right: isLarge ? 24.0 : 12.0),
                  child: StaggeredEntrance(
                    index: index,
                    child: SyncedProgressCard(
                      key: ValueKey(
                        '${item.tmdbId}_${item.imdbId}_${item.title}',
                      ),
                      item: item,
                      width: width,
                      isLarge: isLarge,
                      onTap: () => widget.onItemTap(item),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}
