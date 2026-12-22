import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/core/theme/design_tokens.dart';
import 'package:yumeflix/core/utils/image_utils.dart';
import 'package:yumeflix/shared/focus/app_focus.dart';
import 'package:yumeflix/shared/widgets/glass_card.dart';
import 'package:yumeflix/shared/widgets/shimmer_placeholder.dart';

/// Builds the poster artwork for one fan card. Injectable so widget
/// tests can render the trio without network images.
typedef HomeFanPosterBuilder = Widget Function(
  BuildContext context,
  MultimediaItem item,
);

/// The fanned three-card Trending feature (phone / tablet portrait).
///
/// Why this widget exists in this shape — the 3.0.0 fan's side cards
/// did not open on tap, only the centre card did. Root cause: the old
/// fan was a [Stack] sized by its only non-positioned child (the
/// centre card, one card wide), with the side cards [Positioned] at
/// negative offsets outside that box. `clipBehavior: Clip.none` let
/// them *paint* outside the stack, but hit testing never leaves a
/// render box's own bounds: a tap on the exposed part of a side card
/// landed outside the stack, so the stack (and therefore the card)
/// was never hit-tested at all. The only hit-testable part of a side
/// card was the sliver overlapping the stack, and the centre card —
/// painted last, on top — won that region. Hence: centre opens, sides
/// are dead.
///
/// Here the stack is laid out at the full available width and every
/// card is positioned *inside* those bounds, so each card's exposed
/// area is genuinely hit-testable. A clean tap on any card opens that
/// title directly (tapping a side card never just rotates it to the
/// centre); a horizontal drag/swipe rotates which title sits in the
/// centre. Tap and drag share the gesture arena, so a drag that wins
/// the arena cancels the tap — a swipe never also opens a title.
///
/// Layout is exactly the 3.0.0 fan — same card size, overlap, tilt
/// and artwork — with one removal: no title text under the cards.
/// (When the user's title-position setting is "inside", the title
/// and meta still render on the poster scrim exactly as the 3.0.0
/// card did; the rating chip is likewise unchanged.) The title is
/// still exposed to assistive tech
/// via [Semantics], and every card is a D-pad focus stop
/// (left → centre → right) that opens on Select/Enter/Space.
///
/// No glow, no neon, no coloured shadow anywhere in the fan: depth
/// comes from the overlap, tilt and neutral black focus shadow only.
class HomeFanTrio extends StatefulWidget {
  /// Up to three titles are shown; extra items are ignored (the
  /// caller picks which three). With fewer than three, the fan
  /// degrades to a centred pair/single and swipe rotation is off.
  final List<MultimediaItem> items;

  /// Opens a title. Fired by a tap (or D-pad activation) on any card,
  /// with exactly that card's item.
  final void Function(MultimediaItem item) onTap;

  /// Test seam: replaces the network poster.
  final HomeFanPosterBuilder? posterBuilder;

  /// Mirrors the user's title-position setting: true renders title +
  /// meta on the poster scrim (3.0.0 "inside" mode); false renders
  /// no title text at all. Title text under the cards is never
  /// rendered in either mode.
  final bool showTitleOnCard;

  const HomeFanTrio({
    super.key,
    required this.items,
    required this.onTap,
    this.posterBuilder,
    this.showTitleOnCard = false,
  });

  @override
  State<HomeFanTrio> createState() => _HomeFanTrioState();
}

class _HomeFanTrioState extends State<HomeFanTrio> {
  /// Index into the shown items of the card currently in the centre.
  int _centreIndex = 0;

  /// Item identity (url + title) currently D-pad/hover focused, for
  /// the focus ring. Null when nothing in the fan is focused.
  String? _focusedKey;

  /// Accumulated horizontal drag distance for the current gesture.
  double _dragDistance = 0;

  List<MultimediaItem> get _shown => widget.items.take(3).toList();

  static String _keyOf(MultimediaItem item) => '${item.url}|${item.title}';

  @override
  void didUpdateWidget(covariant HomeFanTrio oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_centreIndex >= _shown.length) _centreIndex = 0;
  }

  void _rotate(int direction) {
    final count = _shown.length;
    if (count < 3) return;
    setState(() {
      _centreIndex = (_centreIndex + direction) % count;
      if (_centreIndex < 0) _centreIndex += count;
    });
    HapticFeedback.selectionClick();
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    if (shown.isEmpty) return const SizedBox.shrink();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        // Card proportions: poster 2:3. Width is a fraction of the
        // screen, clamped so the whole fan (centre + 72% of each side
        // card) always fits inside the layout bounds — the invariant
        // the old fan broke.
        // Exact 3.0.0 fan geometry: same card size, overlap, drop
        // and tilt. The only layout change from 3.0.0 is that the
        // under-card title text (and only its own space) is gone.
        var cardWidth = (width * 0.36).clamp(124.0, 176.0);
        // Fan total = cardWidth * (1 + 2 * _sideReach). On very
        // narrow screens (< ~310 dp) that would push the side cards
        // outside the stack bounds and make their exposed edges
        // untappable again, so only there the fan scales down
        // proportionally to fit.
        final fitWidth = (width - 16) / (1 + 2 * _sideReach);
        if (cardWidth > fitWidth) cardWidth = fitWidth;
        final cardHeight = cardWidth * 1.5;
        const drop = 26.0;
        final fanHeight = cardHeight + 44;
        final centreX = (width - cardWidth) / 2;

        // Slot for each shown item: -1 left, 0 centre, +1 right.
        int slotOf(int index) {
          if (shown.length < 3) {
            // Pair: left/right with no centre card. Single: centre.
            if (shown.length == 1) return 0;
            return index == 0 ? -1 : 1;
          }
          var delta = (index - _centreIndex) % shown.length;
          if (delta > 1) delta -= shown.length;
          return delta;
        }

        double leftFor(int slot) => switch (slot) {
          -1 => centreX - cardWidth * _sideReach,
          1 => centreX + cardWidth * _sideReach,
          _ => centreX,
        };

        // Paint order: side cards first, centre card last (on top).
        // Focus traversal order is declared separately (left, centre,
        // right) via FocusTraversalOrder, so paint order does not
        // dictate D-pad order.
        final order = List<int>.generate(shown.length, (i) => i)
          ..sort((a, b) => slotOf(a).abs().compareTo(slotOf(b).abs()) * -1);

        final fan = SizedBox(
          height: fanHeight,
          width: width,
          child: Stack(
            // Hard clip is now safe — and desirable: every card is
            // inside the bounds by construction, and clipping stops
            // shadow/tilt paint leaking into neighbouring sections.
            clipBehavior: Clip.hardEdge,
            children: [
              for (final index in order)
                AnimatedPositioned(
                  key: ValueKey('home-fan-pos-${_keyOf(shown[index])}'),
                  duration: reduceMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 420),
                  curve: YumeDesign.curveEmphasized,
                  left: leftFor(slotOf(index)),
                  top: slotOf(index) == 0 ? 0 : drop,
                  width: cardWidth,
                  height: cardHeight,
                  child: _FanCard(
                    key: ValueKey('home-fan-card-${_slotName(slotOf(index))}'),
                    item: shown[index],
                    index: index,
                    slot: slotOf(index),
                    showTitleOnCard: widget.showTitleOnCard,
                    focused: _focusedKey == _keyOf(shown[index]),
                    reduceMotion: reduceMotion,
                    posterBuilder: widget.posterBuilder,
                    onTap: () => widget.onTap(shown[index]),
                    onFocusChange: (focused) {
                      setState(() {
                        _focusedKey = focused ? _keyOf(shown[index]) : null;
                      });
                    },
                  ),
                ),
            ],
          ),
        );

        return FocusTraversalGroup(
          policy: OrderedTraversalPolicy(),
          child: GestureDetector(
            // Translucent so the cards' own tap recognisers still
            // receive the pointer; this detector only claims the
            // gesture once it is clearly a horizontal drag, which
            // cancels the pending tap in the arena.
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: (_) => _dragDistance = 0,
            onHorizontalDragUpdate: (details) {
              _dragDistance += details.delta.dx;
            },
            onHorizontalDragEnd: (details) {
              final velocity = details.primaryVelocity ?? 0;
              if (_dragDistance < -42 || velocity < -320) {
                _rotate(1);
              } else if (_dragDistance > 42 || velocity > 320) {
                _rotate(-1);
              }
              _dragDistance = 0;
            },
            child: _FanEntrance(reduceMotion: reduceMotion, child: fan),
          ),
        );
      },
    );
  }

  static String _slotName(int slot) => switch (slot) {
    -1 => 'left',
    1 => 'right',
    _ => 'centre',
  };

  /// How far each side card's inner edge reaches from the centre
  /// card's edge, as a fraction of card width. 0.72 leaves 28% of
  /// each side card tucked behind the centre card.
  static const double _sideReach = 0.72;
}

/// One-shot fade/rise for the whole fan. Transform + opacity only.
class _FanEntrance extends StatelessWidget {
  final bool reduceMotion;
  final Widget child;
  const _FanEntrance({required this.reduceMotion, required this.child});

  @override
  Widget build(BuildContext context) {
    if (reduceMotion) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: YumeDesign.entranceDuration,
      curve: YumeDesign.curveEntrance,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 14 * (1 - t)),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

class _FanCard extends StatelessWidget {
  final MultimediaItem item;
  final int index;
  final int slot;
  final bool showTitleOnCard;
  final bool focused;
  final bool reduceMotion;
  final HomeFanPosterBuilder? posterBuilder;
  final VoidCallback onTap;
  final ValueChanged<bool> onFocusChange;

  const _FanCard({
    super.key,
    required this.item,
    required this.index,
    required this.slot,
    required this.showTitleOnCard,
    required this.focused,
    required this.reduceMotion,
    required this.posterBuilder,
    required this.onTap,
    required this.onFocusChange,
  });

  @override
  Widget build(BuildContext context) {
    // 3.0.0 values, unchanged: 18 dp card radius, side tilt 0.10 rad,
    // centre tilt 0.02 rad.
    const radius = YumeDesign.cardRadius;
    final angle = switch (slot) {
      -1 => -0.10,
      1 => 0.10,
      _ => 0.02,
    };
    final showRing = showFocusIndicator(context, focused);

    final poster =
        posterBuilder?.call(context, item) ??
        LayoutBuilder(
          builder: (context, constraints) {
            return CachedNetworkImage(
              imageUrl: item.posterImageUrl,
              fit: BoxFit.cover,
              width: double.infinity,
              height: double.infinity,
              memCacheWidth: ImageUtils.coverDecodeWidth(
                context,
                width: constraints.maxWidth,
                height: constraints.maxHeight,
                sourceAspectRatio: ImageUtils.posterAspectRatio,
              ),
              placeholder: (context, url) =>
                  ShimmerPlaceholder(borderRadius: 18),
              errorWidget: (context, url, error) => const ColoredBox(
                color: YumeDesign.surfaceRaised,
                child: Icon(
                  Icons.movie_outlined,
                  color: YumeDesign.textMuted,
                  size: 32,
                ),
              ),
            );
          },
        );

    return FocusTraversalOrder(
      order: NumericFocusOrder(slot + 1.0),
      child: Semantics(
        button: true,
        label: item.title,
        child: AnimatedRotation(
          turns: angle / (2 * math.pi),
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 420),
          curve: YumeDesign.curveEmphasized,
          child: AnimatedScale(
            scale: showRing ? 1.03 : 1.0,
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 420),
            curve: YumeDesign.curveEmphasized,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: radius,
                // No resting shadow, as in 3.0.0; the shadow is the
                // D-pad focus affordance only.
                boxShadow: AppFocus.shadows(focused: showRing),
              ),
              foregroundDecoration: BoxDecoration(
                borderRadius: radius,
                border: Border.all(
                  color: showRing
                      ? AppFocus.ringColor(context)
                      : YumeDesign.hairline,
                  width: showRing ? 2.5 : 1,
                ),
              ),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: onTap,
                  onFocusChange: onFocusChange,
                  borderRadius: radius,
                  focusColor: Colors.transparent,
                  hoverColor: Colors.white.withValues(alpha: 0.06),
                  splashColor: Colors.white.withValues(alpha: 0.08),
                  child: ClipRRect(
                    borderRadius: radius,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Hero(
                          tag:
                              'home_fan_${item.id}_${item.title.hashCode}_$index',
                          child: poster,
                        ),
                        // Rating chip, exactly as the 3.0.0 card.
                        if (item.score != null)
                          Positioned(
                            top: 10,
                            left: 10,
                            child: GlassChip.rating(
                              item.score!.toStringAsFixed(1),
                            ),
                          ),
                        // "Inside" title mode: title + meta on the
                        // poster scrim, as in 3.0.0. Never under the
                        // card.
                        if (showTitleOnCard)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: IgnorePointer(
                              child: Container(
                                decoration: const BoxDecoration(
                                  gradient: YumeDesign.legibilityScrim,
                                ),
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  28,
                                  12,
                                  12,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      item.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                        height: 1.2,
                                        shadows: [
                                          Shadow(
                                            color: Colors.black87,
                                            blurRadius: 4,
                                            offset: Offset(0, 1),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (_metaLine() != null) ...[
                                      const SizedBox(height: 3),
                                      Text(
                                        _metaLine()!,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: Colors.white.withValues(
                                            alpha: 0.75,
                                          ),
                                          fontSize: 11,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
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
      ),
    );
  }

  String? _metaLine() {
    final parts = <String>[];
    if (item.year != null) parts.add(item.year.toString());
    final minutes = item.duration;
    if (minutes != null && minutes > 0) {
      final h = minutes ~/ 60;
      final m = minutes % 60;
      parts.add(h > 0 ? (m > 0 ? '${h}h ${m}m' : '${h}h') : '${m}m');
    }
    return parts.isEmpty ? null : parts.join('  \u2022  ');
  }
}
