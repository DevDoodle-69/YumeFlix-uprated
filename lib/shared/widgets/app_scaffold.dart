import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:yumeflix/core/providers/device_info_provider.dart';
import 'package:yumeflix/core/utils/layout_constants.dart';
import 'package:yumeflix/core/utils/responsive_breakpoints.dart';
import 'package:yumeflix/shared/widgets/custom_bottom_nav.dart';
import 'package:yumeflix/shared/widgets/app_sidebar.dart';
import 'package:yumeflix/shared/widgets/glass_card.dart';

import 'package:yumeflix/l10n/generated/app_localizations.dart';

import '../../features/settings/presentation/general_settings_provider.dart';
import 'loading_indicator.dart';

/// The shell's television cursor layer.
///
/// Named because there is more than one [MouseRegion] in the shell - the
/// sidebar's dock magnification and every InkWell add their own - and a test
/// asking "what is the cursor right now" has to be able to say which one it
/// means.
@visibleForTesting
const Key kTvCursorRegionKey = Key('app-scaffold-tv-cursor');

class AppScaffold extends ConsumerStatefulWidget {
  final StatefulNavigationShell navigationShell;
  const AppScaffold({super.key, required this.navigationShell});

  @override
  ConsumerState<AppScaffold> createState() => _AppScaffoldState();
}

class _AppScaffoldState extends ConsumerState<AppScaffold> {
  // Owned here so the content-area LEFT key handler can focus them directly,
  // crossing the Branch Navigator's FocusScope boundary. One per sidebar
  // destination (Home/Search/Settings) — see kSidebarDestinationCount in
  // app_sidebar.dart.
  late final List<FocusNode> _sidebarNodes = List.generate(
    kSidebarDestinationCount,
    (i) => FocusNode(debugLabel: 'sidebar_$i'),
  );

  /// How long a pointer may sit still on a television before the cursor goes.
  ///
  /// Android TV boxes and Fire sticks report a pointer whether or not one is
  /// attached, and trackpad remotes move a real one, so a stationary arrow
  /// parked mid-screen is reachable on shipping hardware. Netflix, Prime Video
  /// and YouTube all take it away after roughly this long; so does Android
  /// TV's own launcher.
  static const Duration kTvCursorIdleTimeout = Duration(seconds: 3);

  /// Runs between the last pointer activity and the cursor going away.
  Timer? _cursorIdleTimer;

  /// Whether [kTvCursorIdleTimeout] has elapsed with the pointer still. Only
  /// ever true while [_cursorAutoHide] is true.
  bool _cursorHidden = false;

  /// Whether the cursor clock may run at all this frame. Written by [build],
  /// read by the pointer handlers and by the timer, so a stand-down also stops
  /// a clock that is already ticking. See [_setCursorAutoHide].
  bool _cursorAutoHide = false;

  /// Whether the phone dock is in its compact (scrolled-down) form.
  /// A notifier so a scroll-direction change rebuilds only the dock,
  /// never the branch screens under it.
  final ValueNotifier<bool> _navCompact = ValueNotifier<bool>(false);

  /// Last focused node inside the content area, so D-pad RIGHT from
  /// the rail returns exactly where the viewer left off instead of
  /// restarting traversal at the first focusable on the screen.
  FocusNode? _lastContentFocus;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_trackContentFocus);
  }

  void _trackContentFocus() {
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null || _sidebarNodes.contains(primary)) return;
    if (primary.canRequestFocus && primary.context?.mounted == true) {
      _lastContentFocus = primary;
    }
  }

  bool _restoreContentFocus() {
    final node = _lastContentFocus;
    if (node != null && node.canRequestFocus && node.context?.mounted == true) {
      node.requestFocus();
      return true;
    }
    return false;
  }

  /// Accumulated vertical scroll distance in the current direction,
  /// for compact/expand hysteresis (see [_onScrollNotification]).
  double _scrollAccum = 0;

  /// Where the pointer was when the clock was last re-armed.
  ///
  /// Motion is what counts: a hover is re-delivered at an unchanged position
  /// when the widget under a *stationary* pointer changes, and a ten-foot home
  /// screen is carousels animating under it. Without this the clock would be
  /// re-armed forever and the cursor would never go. The player learned the
  /// same lesson - see `_onHover` in vlc_player_controls.dart.
  Offset? _pointerAt;

  @override
  void dispose() {
    FocusManager.instance.removeListener(_trackContentFocus);
    _cursorIdleTimer?.cancel();
    _navCompact.dispose();
    for (final n in _sidebarNodes) {
      n.dispose();
    }
    super.dispose();
  }

  /// Phone dock compact-on-scroll: shrink after a sustained scroll
  /// down away from the top, restore on scroll up or back near the
  /// top. Vertical scrollables only (horizontal rails must not drive
  /// it), with distance hysteresis so it never flaps mid-gesture.
  /// The dock is never hidden and its reserved padding never
  /// changes, so focus/tap targets and content layout are stable in
  /// both states. Returning false lets the notification keep
  /// bubbling to any other listener.
  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    if (notification is ScrollUpdateNotification) {
      final delta = notification.scrollDelta ?? 0;
      if (notification.metrics.pixels <= 24) {
        _scrollAccum = 0;
        if (_navCompact.value) _navCompact.value = false;
        return false;
      }
      // Reset accumulation when direction flips.
      if ((_scrollAccum > 0 && delta < 0) || (_scrollAccum < 0 && delta > 0)) {
        _scrollAccum = 0;
      }
      _scrollAccum += delta;
      if (_scrollAccum > 72 && notification.metrics.pixels > 140) {
        if (!_navCompact.value) _navCompact.value = true;
        _scrollAccum = 0;
      } else if (_scrollAccum < -48) {
        if (_navCompact.value) _navCompact.value = false;
        _scrollAccum = 0;
      }
    } else if (notification is ScrollEndNotification) {
      _scrollAccum = 0;
      if (notification.metrics.pixels <= 24 && _navCompact.value) {
        _navCompact.value = false;
      }
    }
    return false;
  }

  /// Every pointer event means the same two things: the focus highlight is no
  /// longer the thing being driven, and the cursor is in use.
  void _onPointerDown(PointerDownEvent event) {
    _pointerIsDriving();
    // A press is activity even when the pointer did not travel to get here, so
    // this one does not go through the motion filter: a click without a nudge
    // has to bring the cursor back.
    _pointerAt = event.position;
    _wakeCursor();
  }

  /// A pointer appearing at all - the box reporting a mouse at launch, or the
  /// viewer brushing a trackpad remote - starts the clock too. Without this an
  /// arrow that arrives and is never touched again would sit there for good,
  /// which is the exact thing this exists to stop.
  void _onPointerEnter(PointerEnterEvent event) {
    _pointerAt = event.position;
    _wakeCursor();
  }

  void _onPointerHover(PointerHoverEvent event) {
    _pointerIsDriving();
    _pointerMoved(event);
  }

  /// A drag: the press that started it already said who is driving, so this
  /// one only feeds the cursor clock. Which also keeps a touch device, where
  /// every scroll is a stream of these, exactly as cheap as it was before.
  void _onPointerMove(PointerMoveEvent event) => _pointerMoved(event);

  void _pointerMoved(PointerEvent event) {
    if (event.position == _pointerAt) return; // see [_pointerAt]
    _pointerAt = event.position;
    _wakeCursor();
  }

  void _pointerIsDriving() {
    ref.read<DpadActiveNotifier>(isDpadActiveProvider.notifier).set(false);
  }

  /// Shows the cursor now and starts the clock that will take it away.
  void _wakeCursor() {
    if (!_cursorAutoHide) return;
    if (_cursorHidden) {
      setState(() => _cursorHidden = false);
    }
    _cursorIdleTimer?.cancel();
    _cursorIdleTimer = Timer(kTvCursorIdleTimeout, _hideCursor);
  }

  void _hideCursor() {
    if (!mounted || !_cursorAutoHide || _cursorHidden) return;
    setState(() => _cursorHidden = true);
  }

  /// Latches whether the cursor clock may run, and puts the cursor back the
  /// instant it may not.
  ///
  /// Two things can forbid it. Off a television there is a real mouse on a
  /// desk and no OS hides that; and while another route sits on top of the
  /// shell the cursor belongs to whatever is up there. The player is the case
  /// that matters: it is a top-level route with a cursor auto-hide of its own
  /// (vlc_player_controls.dart, `MouseCursor.defer` while the bars are up),
  /// and a `defer` from an inner region resolves to whatever an outer one
  /// asks for - so a shell still holding `SystemMouseCursors.none` would hide
  /// the pointer out from under the player's visible chrome. Standing down
  /// here means the two can never disagree.
  void _setCursorAutoHide(bool value) {
    _cursorAutoHide = value;
    if (value) return;
    _cursorIdleTimer?.cancel();
    _cursorIdleTimer = null;
    _cursorHidden = false;
  }

  void _onItemTapped(int index, BuildContext context) {
    widget.navigationShell.goBranch(
      index,
      initialLocation: index == widget.navigationShell.currentIndex,
    );
  }

  /// Sidebar index -> shell branch index.
  ///
  /// The bottom nav shares the branch order, so it needs no translation;
  /// the sidebar does not (it has no Library entry). Sidebar: Home 0,
  /// Search 1, Settings 2 -> branch 3.
  int _branchForSidebarIndex(int index) {
    if (index == 2) return 3;
    return index;
  }

  /// Shell branch index -> sidebar index, for the highlight. A branch with
  /// no sidebar entry (Library) falls back to the nearest entry, matching
  /// the previous behaviour of passing the branch index through.
  int _sidebarIndexForBranch(int branch) {
    if (branch == 3) return 2;
    return branch;
  }

  void _onSidebarItemTapped(int index, BuildContext context) {
    // New branch, new content: never restore a stale node from the
    // previous screen. RIGHT from the rail then traverses to the
    // new screen's first focusable (Netflix rail behaviour).
    _lastContentFocus = null;
    final branch = _branchForSidebarIndex(index);
    widget.navigationShell.goBranch(
      branch,
      initialLocation: branch == widget.navigationShell.currentIndex,
    );
  }

  int _getRouteIndex(String route) {
    switch (route) {
      case '/home':
        return 0;
      case '/search':
        return 1;
      case '/library':
        return 2;
      case '/settings':
        return 3;
      default:
        return 0;
    }
  }

  // Intercepts D-pad LEFT only when the currently focused widget has no
  // focusable neighbour to the left within the content area. In that case we
  // explicitly focus the sidebar item (different FocusScope, so directional
  // traversal can't bridge it on its own). Otherwise we let the event continue
  // so normal in-row navigation works.
  KeyEventResult _onContentKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return KeyEventResult.ignored;

    // Explicit focus graph: LEFT from the first foreground column
    // (first card / hero Watch / first settings row) goes to the rail.
    // Directional traversal alone could jump diagonally to the header
    // and strand the viewer there.
    final renderObject = primary.context?.findRenderObject();
    final screenWidth = MediaQuery.sizeOf(context).width;
    var firstColumn = false;
    if (renderObject is RenderBox &&
        renderObject.hasSize &&
        renderObject.attached) {
      final left = renderObject.localToGlobal(Offset.zero).dx;
      firstColumn = left <= screenWidth * 0.17;
    }
    final moved = firstColumn
        ? false
        : primary.focusInDirection(TraversalDirection.left);
    if (moved) {
      return KeyEventResult.handled;
    }
    // No focusable to the left in this scope — fall back to sidebar. Bail
    // back to ignored if the target node is out of range or unfocusable so
    // we don't silently swallow the Left key when focus can't move.
    final routeIndex = widget.navigationShell.currentIndex;
    // Sidebar destinations are Home, Search, Settings. Library is a
    // phone-only capability, so it is not a D-pad destination on TV, and
    // the branch indices shift past it: Settings (branch 3) -> sidebar 2.
    final int idx = routeIndex == 3 ? 2 : routeIndex;
    if (idx < 0 || idx >= _sidebarNodes.length) {
      return KeyEventResult.ignored;
    }
    final target = _sidebarNodes[idx];
    if (!target.canRequestFocus) {
      return KeyEventResult.ignored;
    }
    target.requestFocus();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final deviceProfileAsync = ref.watch(deviceProfileProvider);
    final defaultHome = ref.watch(
      generalSettingsProvider.select((s) => s.defaultHomeScreen),
    );
    final defaultIndex = _getRouteIndex(defaultHome);
    final isAtDefaultHome = widget.navigationShell.currentIndex == defaultIndex;

    return deviceProfileAsync.when(
      data: (profile) {
        // `isCurrent` is a dependency, so pushing or popping the player route
        // rebuilds this and flips the clock with it.
        _setCursorAutoHide(
          profile.isTv && (ModalRoute.of(context)?.isCurrent ?? true),
        );

        if (profile.isTv || context.isTabletOrLarger) {
          // Fake glass on TV / Fire Stick / low-end (no BackdropFilter
          // saveLayer); capable tablets/desktops keep real blur. This
          // is the shell-wide scope the glass primitives read.
          return GlassQualityScope(
            quality: (profile.isTv || profile.isLowEnd)
                ? GlassQuality.fake
                : GlassQuality.real,
            child: PopScope(
              canPop: isAtDefaultHome,
              onPopInvokedWithResult: (didPop, result) {
                if (!didPop) {
                  widget.navigationShell.goBranch(defaultIndex);
                }
              },
              child: Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: _onPointerDown,
                onPointerHover: _onPointerHover,
                onPointerMove: _onPointerMove,
                child: MouseRegion(
                  key: kTvCursorRegionKey,
                  // Not opaque: `deferToChild` adds no hit target of its own, so
                  // taking the cursor away cannot take a tap away with it.
                  opaque: false,
                  onEnter: _onPointerEnter,
                  // Present in every frame, cursor value or not. Putting the
                  // MouseRegion into the tree only when it has something to say
                  // would remount the branch Navigator under it and throw away
                  // the scroll position of every screen in the shell.
                  cursor: _cursorHidden
                      ? SystemMouseCursors.none
                      : MouseCursor.defer,
                  child: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: (node, event) {
                      if (event is KeyDownEvent) {
                        final key = event.logicalKey;
                        if (key == LogicalKeyboardKey.arrowDown ||
                            key == LogicalKeyboardKey.arrowUp ||
                            key == LogicalKeyboardKey.arrowLeft ||
                            key == LogicalKeyboardKey.arrowRight ||
                            key == LogicalKeyboardKey.enter ||
                            key == LogicalKeyboardKey.select ||
                            key == LogicalKeyboardKey.space ||
                            key == LogicalKeyboardKey.tab) {
                          ref
                              .read<DpadActiveNotifier>(
                                isDpadActiveProvider.notifier,
                              )
                              .set(true);
                        }
                      }
                      return KeyEventResult.ignored;
                    },
                    child: Material(
                      color: Theme.of(context).scaffoldBackgroundColor,
                      // No SafeArea: backdrops/video bleed to the
                      // physical edge. Foreground surfaces carry the
                      // 48/27 dp overscan-safe insets themselves.
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          // Content in its own traversal group, positioned first (bottom layer)
                          Positioned.fill(
                            child: Padding(
                              padding: EdgeInsets.only(
                                left: profile.isTv
                                    ? LayoutConstants.tvContentLeftInset
                                    : LayoutConstants.sidebarWidthCompact,
                              ),
                              child: FocusTraversalGroup(
                                policy: WidgetOrderTraversalPolicy(),
                                child: Focus(
                                  canRequestFocus: false,
                                  skipTraversal: true,
                                  onKeyEvent: _onContentKeyEvent,
                                  child: widget.navigationShell,
                                ),
                              ),
                            ),
                          ),
                          // Sidebar in its own traversal group, positioned second (top layer)
                          Positioned(
                            left: profile.isTv
                                ? LayoutConstants.tvOverscanHorizontal
                                : 0,
                            top: 0,
                            bottom: 0,
                            width: LayoutConstants.sidebarWidthCompact,
                            child: FocusTraversalGroup(
                              policy: WidgetOrderTraversalPolicy(),
                              child: AppSidebar(
                                currentIndex: _sidebarIndexForBranch(
                                  widget.navigationShell.currentIndex,
                                ),
                                onItemTapped: (int index) =>
                                    _onSidebarItemTapped(index, context),
                                focusNodes: _sidebarNodes,
                                onMoveRight: _restoreContentFocus,
                              ),
                            ),
                          ),
                          // Pinned wordmark on every TV branch
                          // (Home/Search/Settings), top-left inside
                          // overscan, never scrolls away.
                          if (profile.isTv)
                            Positioned(
                              left: LayoutConstants.tvOverscanHorizontal,
                              top: LayoutConstants.tvOverscanVertical,
                              child: IgnorePointer(
                                child: ShaderMask(
                                  shaderCallback: (bounds) =>
                                      const LinearGradient(
                                        colors: [
                                          Color(0xFFFF5F8A),
                                          Color(0xFFB388FF),
                                          Color(0xFF64D8FF),
                                        ],
                                      ).createShader(bounds),
                                  child: Text(
                                    'YumeFlix',
                                  maxLines: 1,
                                  softWrap: false,
                                  style: TextStyle(
                                    fontSize: 32,
                                    fontFamily: 'Sora',
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.2,
                                      color: Colors.white,
                                      height: 1.1,
                                      shadows: [
                                        Shadow(
                                          color: Colors.black54,
                                          blurRadius: 8,
                                          offset: Offset(0, 1),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          // No footer overlay on Home/Search (or any
                          // shell branch). The single plain footer
                          // lives at the end of Settings only.
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        // Mobile uses Bottom Navigation
        final bottomInset = CustomBottomNavBar.bottomInsetFor(context);
        // Reserved space is always the full dock height, even while
        // the dock is compact: content must not jump when it shrinks.
        final navBarTotalHeight = CustomBottomNavBar.reservedHeightFor(context);
        final mq = MediaQuery.of(context);

        // Glass quality for the whole shell, from the device profile:
        // real clipped blur on capable phones, fake glass on low-end.
        // (TV/tablet take the sidebar branch above; home installs its
        // own scope too, with the same decision.) Without this the
        // dock — which lives outside home — defaulted to real blur
        // even on low-end phones.
        final glassQuality = profile.isLowEnd
            ? GlassQuality.fake
            : GlassQuality.real;

        // A top-level route (details / title info / player / view
        // all) pushed over the shell hides the dock immediately —
        // from the first transition frame, not once the new page
        // settles — and leaves no empty bar or floating remnant
        // behind. `isCurrent` is read as a dependency so
        // pushing/popping that route rebuilds this; the decision
        // itself is the top location, so a dialog/sheet over a
        // branch (location unchanged) keeps the dock where it was
        // instead of blinking it out under the scrim. The reserved
        // bottom padding below stays injected while hidden so the
        // branch underneath does not relayout (and jump on return);
        // it is covered by the pushed page.
        ModalRoute.of(context)?.isCurrent;
        final router = GoRouter.of(context);
        final topPath = router.routerDelegate.currentConfiguration.isEmpty
            ? '/home'
            : router.state.uri.path;
        final shellIsCurrent = const [
          '/home',
          '/search',
          '/library',
          '/settings',
        ].any((branch) => topPath == branch || topPath.startsWith('$branch/'));

        return GlassQualityScope(
          quality: glassQuality,
          child: PopScope(
            canPop: isAtDefaultHome,
            onPopInvokedWithResult: (didPop, result) {
              if (!didPop) {
                widget.navigationShell.goBranch(defaultIndex);
              }
            },
            child: Scaffold(
              resizeToAvoidBottomInset: false,
              extendBody: true,
              body: MediaQuery(
                // Only padding carries the dock reserve. viewPadding
                // stays the true system inset so dock math
                // (bottomInsetFor / reservedHeightFor /
                // contentBottomPadding) reads the real gesture bar
                // from any context instead of a double-counted one.
                data: mq.copyWith(
                  padding: mq.padding.copyWith(
                    bottom: mq.padding.bottom + navBarTotalHeight,
                  ),
                ),
                child: NotificationListener<ScrollNotification>(
                  onNotification: _onScrollNotification,
                  child: widget.navigationShell,
                ),
              ),
              // Null, not an empty container, while a detail/info
              // route is on top: no bar, no dot, no reserved strip.
              bottomNavigationBar: !shellIsCurrent
                  ? null
                  : Padding(
                      padding: EdgeInsets.only(
                        left: CustomBottomNavBar.horizontalMargin,
                        right: CustomBottomNavBar.horizontalMargin,
                        bottom: bottomInset,
                      ),
                      child: ValueListenableBuilder<bool>(
                        valueListenable: _navCompact,
                        builder: (context, compact, _) => CustomBottomNavBar(
                          currentIndex: widget.navigationShell.currentIndex,
                          compact: compact,
                          onTap: (index) => _onItemTapped(index, context),
                        ),
                      ),
                    ),
            ),
          ),
        );
      },
      loading: () => const Scaffold(body: Center(child: AppLoadingIndicator())),
      error: (err, stack) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              AppLocalizations.of(context)!.errorPrefix(err.toString()),
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ),
    );
  }
}
