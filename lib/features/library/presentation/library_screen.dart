import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/layout_constants.dart';
import '../../../core/utils/responsive_breakpoints.dart';
import '../../../core/providers/device_info_provider.dart';
import '../../../l10n/generated/app_localizations.dart';
import 'widgets/bookmarks_tab.dart';
import 'widgets/downloads_tab.dart';
import '../../../shared/focus/app_focus.dart';
import '../../../core/theme/design_tokens.dart';
import '../../../shared/widgets/glass_card.dart';
import '../../../shared/widgets/section_header.dart';

class LibraryScreen extends ConsumerStatefulWidget {
  /// 0 = Downloads, 1 = Bookmarks. Settings opens the screen on a given tab
  /// now that Library is no longer a navigation destination.
  final int initialTab;

  const LibraryScreen({super.key, this.initialTab = 0});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  late PageController _pageController;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialTab.clamp(0, 1);
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: initial,
    );
    _pageController = PageController(initialPage: initial);

    // Sync TabBar -> PageView
    _tabController.addListener(() {
      if (_tabController.indexIsChanging) {
        _pageController.animateToPage(
          _tabController.index,
          duration: const Duration(milliseconds: 300),
          curve: Curves.ease,
        );
      }
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Widescreen is a size question, so it is asked of the size. A
    // television is 960 dp wide and clears the tablet breakpoint like any
    // other big window; it needs no device clause of its own.
    final isWidescreen = context.isTabletOrLarger;
    final isTv = ref.watch(deviceProfileProvider).asData?.value.isTv ?? false;

    if (isTv) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(48),
            child: GlassCard(
              borderRadius: YumeDesign.panelRadius,
              padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 36),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primaryContainer,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.phone_android_rounded,
                      size: 36,
                      color: Theme.of(context).brightness == Brightness.dark
                          ? YumeDesign.accentLight
                          : Theme.of(context).colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    'Library is available on mobile',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineSmall
                        ?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Downloads and bookmarks are hidden on TV so the remote-first experience stays focused on watching.',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (isWidescreen) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              // Inline header matching other widescreen screens
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Container(
                  height: LayoutConstants.dashboardHeaderHeight,
                  padding: const EdgeInsets.symmetric(
                    horizontal: LayoutConstants.dashboardContentPadding,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: SectionHeader(
                          title: AppLocalizations.of(context)!.library,
                          isLarge: true,
                        ),
                      ),
                      const SizedBox(width: 16),
                      // Tab chips
                      _buildTabChips(context),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: PageView.builder(
                  controller: _pageController,
                  onPageChanged: (index) {
                    _tabController.animateTo(index);
                  },
                  physics: const BouncingScrollPhysics(),
                  itemCount: 2,
                  itemBuilder: (_, i) =>
                      i == 0 ? const DownloadsTab() : const BookmarksTab(),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Mobile layout: one in-body header, no AppBar. The old AppBar
    // title sat in the same top-left slot the home wordmark occupies,
    // so pushing Library over Home (and the branch switch) showed
    // "YumeFlix" and "Library" stacked on each other through the
    // transition. The wordmark belongs to Home only; here a single
    // title hierarchy — large section title, then the tab chips in
    // one glass pill row — on an opaque canvas, so nothing from the
    // route underneath can ghost through.
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                YumeDesign.pageInset,
                12,
                YumeDesign.pageInset,
                0,
              ),
              child: StaggeredEntrance(
                index: 0,
                child: SectionHeader(
                  title: AppLocalizations.of(context)!.library,
                  isLarge: true,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                YumeDesign.pageInset,
                16,
                YumeDesign.pageInset,
                4,
              ),
              child: StaggeredEntrance(
                index: 1,
                child: _buildTabChips(context),
              ),
            ),
            Expanded(
              child: PageView(
                controller: _pageController,
                onPageChanged: (index) {
                  _tabController.animateTo(index);
                },
                physics: const BouncingScrollPhysics(),
                children: const [DownloadsTab(), BookmarksTab()],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabChips(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);

    return AnimatedBuilder(
      animation: _tabController,
      builder: (context, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _TabChip(
              label: l10n.downloads,
              icon: Icons.download_for_offline_rounded,
              selected: _tabController.index == 0,
              onTap: () => _tabController.animateTo(0),
              theme: theme,
            ),
            const SizedBox(width: 8),
            _TabChip(
              label: l10n.bookmarks,
              icon: Icons.bookmark_rounded,
              selected: _tabController.index == 1,
              onTap: () => _tabController.animateTo(1),
              theme: theme,
            ),
          ],
        );
      },
    );
  }
}

class _TabChip extends StatefulWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  final ThemeData theme;

  const _TabChip({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
    required this.theme,
  });

  @override
  State<_TabChip> createState() => _TabChipState();
}

class _TabChipState extends State<_TabChip> {
  bool _isFocused = false;

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    // Read through [FocusVisibility] rather than [FocusManager] directly: the
    // highlight mode alone does not rebuild this widget when it changes, and
    // it calls a mouse click keyboard navigation.
    final showHighlight = showFocusIndicator(context, _isFocused);
    final scale = showHighlight ? 1.04 : 1.0;

    return Focus(
      onFocusChange: (f) {
        if (mounted) setState(() => _isFocused = f);
      },
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
                event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.space)) {
          widget.onTap();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Semantics(
        button: true,
        selected: widget.selected,
        label: widget.label,
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedScale(
            scale: scale,
            duration: YumeDesign.durationFast,
            curve: YumeDesign.curveSpring,
            child: AnimatedContainer(
              duration: YumeDesign.durationMedium,
              curve: YumeDesign.curveEmphasized,
              // Focus thickens the border 1 -> 2.5 dp; shrink the
              // padding by the same 1.5 dp so the chip (and its
              // neighbour) does not grow/shift when the ring arrives.
              // 42 dp tall at rest, icon+label centred as a group.
              padding: EdgeInsets.symmetric(
                horizontal: showHighlight ? 16.5 : 18,
                vertical: showHighlight ? 10.5 : 12,
              ),
              decoration: BoxDecoration(
                color: widget.selected
                    ? YumeDesign.accentFill
                    : theme.colorScheme.onSurface.withValues(alpha: 0.06),
                borderRadius: YumeDesign.pillRadius,
                border: showHighlight
                    ? AppFocus.border(context, focused: true)
                    : Border.all(
                        color: widget.selected
                            ? YumeDesign.accent
                            : (theme.brightness == Brightness.dark
                                  ? YumeDesign.glassBorder
                                  : theme.colorScheme.outlineVariant),
                        width: 1,
                      ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    widget.icon,
                    size: 16,
                    color: widget.selected
                        ? YumeDesign.background
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    fit: FlexFit.loose,
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: widget.selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: widget.selected
                            ? YumeDesign.background
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
