import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:yumeflix/core/utils/responsive_breakpoints.dart';
import 'package:yumeflix/core/utils/layout_constants.dart';

import 'package:yumeflix/features/home/presentation/widgets/continue_watching_card.dart';
import 'package:yumeflix/features/library/presentation/history_provider.dart';
import 'package:yumeflix/shared/widgets/desktop_scroll_wrapper.dart';
import 'package:yumeflix/shared/widgets/section_header.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';
import 'package:yumeflix/core/services/notification_service.dart';
import 'package:yumeflix/core/theme/design_tokens.dart';

class ContinueWatchingSection extends ConsumerStatefulWidget {
  final String title;
  final List<HistoryItem> items;

  const ContinueWatchingSection({
    super.key,
    required this.title,
    required this.items,
  });

  @override
  ConsumerState<ContinueWatchingSection> createState() =>
      _ContinueWatchingSectionState();
}

class _ContinueWatchingSectionState
    extends ConsumerState<ContinueWatchingSection> {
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
    // The card lays its text out inside this height; grow the rail
    // with the user's text scaling (capped) instead of clipping it.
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
          // The same header inset MediaHorizontalList uses, so Continue
          // Watching keeps the vertical rhythm of the rows underneath it
          // instead of carrying numbers of its own. This used to take a
          // `topPadding` override that home_screen set to 0 on widescreen,
          // which is how the title ended up flush against the carousel.
          padding: EdgeInsets.fromLTRB(
            inset,
            YumeDesign.sectionGap,
            inset,
            YumeDesign.space6,
          ),
          child: StaggeredEntrance(
            index: 0,
            child: SectionHeader(
              title: widget.title,
              isLarge: isLarge,
              trailing: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: YumeDesign.pillRadius,
                  hoverColor: Theme.of(context).colorScheme.error
                      .withValues(alpha: 0.12),
                  onTap: () {
                    final l10n = AppLocalizations.of(context)!;
                    showDialog<void>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: Text(l10n.clearAllHistory),
                        content: Text(l10n.confirmClearHistory),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(context),
                            child: Text(l10n.cancel),
                          ),
                          TextButton(
                            onPressed: () {
                              ref
                                  .read(watchHistoryProvider.notifier)
                                  .clearAllHistory();
                              Navigator.pop(context);
                              ref
                                  .read(notificationServiceProvider)
                                  .showSuccess(
                                    l10n.watchHistoryCleared,
                                    title: 'Watch History',
                                    icon: Icons.delete_sweep_rounded,
                                  );
                            },
                            child: Text(
                              l10n.clearAll,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.onSurface
                          .withValues(alpha: 0.08),
                      borderRadius: YumeDesign.pillRadius,
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.14),
                        width: 1,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.delete_outline_rounded,
                          size: 16,
                          color: Theme.of(context).colorScheme.error,
                        ),
                        const SizedBox(width: 8),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 160),
                          child: Text(
                            AppLocalizations.of(context)!.clearAll,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              height: 1.15,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        SizedBox(
          height: listHeight,
          child: DesktopScrollWrapper(
            controller: _scrollController,
            showButtons: isLarge, // Show nav buttons on desktop and TV
            child: Builder(
              builder: (context) {
                const double spacing = 16.0;
                return ListView.builder(
                  controller: _scrollController,
                  // No vertical padding, so the space under the rail is the
                  // next section's 24 alone rather than 24 + 8 - which is what
                  // made the gap below this row read as bigger than the one
                  // above it. Clip.none is what pays for dropping it:
                  // CardsWrapper draws its focus ring OUTSIDE the card and
                  // blurs a shadow 8 dp further still, and a clipping viewport
                  // would cut both off with a hard edge on a television.
                  clipBehavior: Clip.none,
                  padding: EdgeInsets.symmetric(horizontal: inset),
                  scrollDirection: Axis.horizontal,
                  itemCount: widget.items.length,
                  itemExtent: width + spacing,
                  itemBuilder: (context, index) {
                    final historyItem = widget.items[index];
                    return Padding(
                      padding: const EdgeInsets.only(right: spacing),
                      child: StaggeredEntrance(
                        index: index,
                        child: ContinueWatchingCard(
                          key: ValueKey(historyItem.item.url),
                          historyItem: historyItem,
                          width: width,
                          isLarge: isLarge,
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ),
        // Reserve real height under the rail: cards paint outside
        // their slot while entering (14 dp rise) and when D-pad
        // focused (ring + shadow, Clip.none above), and without
        // this that paint landed on the next section's header.
        const SizedBox(height: 12),
      ],
    );
  }
}
