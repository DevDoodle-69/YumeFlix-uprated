import '../../../../shared/widgets/artwork_image.dart';

import 'dart:math' as math;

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

class _HomeFanTrioState extends State<HomeFanTrio>
    with TickerProviderStateMixin {
  /// Continuous centre position, in item-index units. At rest it is
  /// an integer (that item is centred); during a drag it follows the
  /// finger and during the settle it springs to the target integer.
  /// Every card's slot is derived from this one value, so position,
  /// drop, tilt and paint order can never disagree mid-animation.
  ///
  /// This replaces per-card AnimatedPositioned/AnimatedRotation:
  /// those animated each card independently, the paint order was
  /// sorted with a comparator that tied the two side cards (Dart's
  /// sort is not stable, so their z-order could flip between
  /// frames), and the incoming centre card jumped on top of the
  /// outgoing one at animation start — the chaotic mid-swipe
  /// overlap/flicker. Now z-order is a deterministic function of
  /// continuous centrality: the most-centred card is on top, the
  /// card wrapping around the back stays behind both, and order
  /// only changes at the symmetric midpoint.
  double _position = 0;

  /// Item identity (url + title) currently D-pad/hover focused, for
  /// the focus ring. Null when nothing in the fan is focused.
  String? _focusedKey;

  /// Accumulated horizontal drag distance for the current gesture,
  /// and the centre position when the gesture started.
  double _dragDistance = 0;
  double _dragStartPosition = 0;

  /// True while a horizontal drag is rotating the fan. Together with
  /// the settle animation this marks "cards are moving": a tap that
  /// starts or ends while cards move is ignored, because the card
  /// under the finger at tap-down is not the card there at tap-up —
  /// that mismatch opened a different title than the one tapped
  /// (left card showed one rating, a different title opened).
  bool _dragging = false;
  bool get _rotating => _dragging || _settle.isAnimating;

  /// Last laid-out card width, to convert drag pixels to slot units.
  double _lastCardWidth = 140;

  late final AnimationController _settle = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  Animation<double>? _settleAnimation;

  /// One-shot staggered entrance clock (centre card first, sides
  /// trailing). Driven from state, not per-card tweens, so a swipe
  /// rotation remounting a slot never replays the entrance.
  late final AnimationController _entrance = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 720),
  );

  /// Centre-card idle float: a slow ±few-dp breath. Weighted by
  /// centrality per card, so it hands over smoothly during a swipe
  /// and never moves a side card at rest. Transform only.
  late final AnimationController _float = AnimationController(
    vsync: this,
    duration: YumeDesign.fanFloatDuration,
  );
  int _floatCycles = 0;

  /// Stable identity for each card's subtree. The card widget itself
  /// is keyed by slot (tests and focus traversal address slots), so
  /// without this a rotation would remount the poster/ink subtree
  /// and flicker; the GlobalKey reparents the live subtree to its
  /// new slot instead, preserving image and focus state.
  final Map<String, GlobalKey> _cardSubtreeKeys = {};

  List<MultimediaItem> get _shown => widget.items.take(3).toList();

  static String _keyOf(MultimediaItem item) => '${item.url}|${item.title}';

  GlobalKey _subtreeKeyFor(MultimediaItem item) =>
      _cardSubtreeKeys.putIfAbsent(_keyOf(item), GlobalKey.new);

  @override
  void initState() {
    super.initState();
    _settle.addListener(() {
      final animation = _settleAnimation;
      if (animation == null) return;
      setState(() => _position = animation.value);
    });
    _settle.addStatusListener((status) {
      if (status != AnimationStatus.completed) return;
      // Normalise to the equivalent rest position so repeated
      // rotations cannot drift the value away from the item range.
      final count = _shown.length;
      if (count >= 3) {
        setState(() => _position = _position.round() % count.toDouble());
      }
    });
    _float.addStatusListener((status) {
      if (!mounted) return;
      if (status == AnimationStatus.completed) {
        _float.reverse();
      } else if (status == AnimationStatus.dismissed && ++_floatCycles < 3) {
        _float.forward();
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _reduceMotion) {
        _entrance.value = 1;
        return;
      }
      _entrance.forward();
      // A few breaths, then rest: a forever-repeating controller
      // rebuilds the fan every frame for the life of the screen
      // (battery, and pumpAndSettle can never settle in tests).
      _floatCycles = 0;
      _float.forward();
    });
  }

  @override
  void didUpdateWidget(covariant HomeFanTrio oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_shown.length < 3) {
      _settle.stop();
      _position = 0;
    }
  }

  @override
  void dispose() {
    _settle.dispose();
    _entrance.dispose();
    _float.dispose();
    super.dispose();
  }

  bool get _reduceMotion =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  /// Springs the fan to [target] (an integer centre position, may be
  /// outside the item range; it normalises on completion).
  void _animateTo(double target) {
    if (_shown.length < 3) return;
    // Already there: do not run a no-op settle. A plain tap cancels
    // the parent drag recogniser, whose cancel handler springs back
    // to the current slot — animating that would mark the fan as
    // rotating and swallow the very tap that caused it.
    if ((target - _position).abs() < 0.001) {
      _settle.stop();
      return;
    }
    if (_reduceMotion) {
      _settle.stop();
      setState(() => _position = target % _shown.length);
      return;
    }
    _settleAnimation = Tween<double>(
      begin: _position,
      end: target,
    ).animate(CurvedAnimation(parent: _settle, curve: YumeDesign.curveSpring));
    _settle.forward(from: 0);
  }

  /// Continuous slot for [index]: -1 left, 0 centre, +1 right at
  /// rest; fractional while dragging/settling.
  double _slotOf(int index) {
    final shown = _shown;
    if (shown.length < 3) {
      if (shown.length == 1) return 0;
      return index == 0 ? -1 : 1;
    }
    var delta = (index - _position) % shown.length;
    if (delta > shown.length / 2) delta -= shown.length;
    return delta;
  }

  /// Tilt for a continuous slot. Rest geometry is exactly the 3.0.0
  /// fan: -0.10 rad left, +0.02 centre, +0.10 right; between slots
  /// the tilt interpolates so a card unwinds as it centres.
  static double _angleFor(double slot) {
    if (slot <= 0) {
      final t = (-slot).clamp(0.0, 1.0);
      return 0.02 + (-0.10 - 0.02) * t;
    }
    final t = slot.clamp(0.0, 1.0);
    return 0.02 + (0.10 - 0.02) * t;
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
        _lastCardWidth = cardWidth;
        final cardHeight = cardWidth * 1.5;
        const drop = 26.0;
        final fanHeight = cardHeight + 44;
        final centreX = (width - cardWidth) / 2;

        // Paint order from continuous centrality: furthest from
        // centre first, most-centred last (on top). Ties break by
        // item index, so the order is deterministic frame to frame.
        final slots = [for (var i = 0; i < shown.length; i++) _slotOf(i)];
        final order = List<int>.generate(shown.length, (i) => i)
          ..sort((a, b) {
            final byCentrality = slots[b].abs().compareTo(slots[a].abs());
            return byCentrality != 0 ? byCentrality : a.compareTo(b);
          });

        final fan = SizedBox(
          height: fanHeight,
          width: width,
          child: AnimatedBuilder(
            animation: Listenable.merge([_entrance, _float]),
            builder: (context, _) => Stack(
              // Hard clip is now safe — and desirable: every card is
              // inside the bounds by construction, and clipping stops
              // shadow/tilt paint leaking into neighbouring sections.
              clipBehavior: Clip.hardEdge,
              children: [
                for (final index in order)
                  Positioned(
                    key: ValueKey('home-fan-pos-${_keyOf(shown[index])}'),
                    left: centreX + slots[index] * cardWidth * _sideReach,
                    top: drop * slots[index].abs().clamp(0.0, 1.0),
                    width: cardWidth,
                    height: cardHeight,
                    child: _cardMotion(
                      slot: slots[index],
                      reduceMotion: reduceMotion,
                      child: _FanCard(
                        key: ValueKey(
                          'home-fan-card-${_slotName(slots[index].round())}',
                        ),
                        subtreeKey: _subtreeKeyFor(shown[index]),
                        item: shown[index],
                        index: index,
                        slot: slots[index].round(),
                        angle: _angleFor(slots[index]),
                        showTitleOnCard: widget.showTitleOnCard,
                        focused: _focusedKey == _keyOf(shown[index]),
                        reduceMotion: reduceMotion,
                        posterBuilder: widget.posterBuilder,
                        rotationInProgress: _rotating,
                        onTap: (item) {
                          if (_rotating) return;
                          widget.onTap(item);
                        },
                        onFocusChange: (focused) {
                          setState(() {
                            _focusedKey = focused ? _keyOf(shown[index]) : null;
                          });
                        },
                      ),
                    ),
                  ),
              ],
            ),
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
            onHorizontalDragStart: (_) {
              _settle.stop();
              _dragging = true;
              _dragDistance = 0;
              _dragStartPosition = _position;
            },
            onHorizontalDragUpdate: (details) {
              if (shown.length < 3) return;
              _dragDistance += details.delta.dx;
              // The fan follows the finger: one slot of travel is
              // one side-reach of pixels. Clamped to just past one
              // slot so a long drag cannot spin the fan wildly; the
              // release decides the final centre.
              final step = _lastCardWidth * _sideReach;
              final travelled = (-_dragDistance / step).clamp(-1.2, 1.2);
              setState(() => _position = _dragStartPosition + travelled);
            },
            onHorizontalDragEnd: (details) {
              _dragging = false;
              if (shown.length < 3) return;
              final velocity = details.primaryVelocity ?? 0;
              final start = _dragStartPosition.round().toDouble();
              if (_dragDistance < -42 || velocity < -320) {
                _animateTo(start + 1);
                HapticFeedback.selectionClick();
              } else if (_dragDistance > 42 || velocity > 320) {
                _animateTo(start - 1);
                HapticFeedback.selectionClick();
              } else {
                // Short drag: spring back to the nearest rest slot.
                _animateTo(_position.round().toDouble());
              }
              _dragDistance = 0;
            },
            onHorizontalDragCancel: () {
              // A tap also cancels this recogniser, without a drag
              // ever starting. Springing back then would rotate the
              // fan to the stale drag-start slot of some earlier
              // swipe — the fan visibly jumping away from the card
              // just tapped. Only a real, started drag springs back.
              if (!_dragging) return;
              _dragging = false;
              if (shown.length >= 3) {
                _animateTo(_dragStartPosition.round().toDouble());
              }
              _dragDistance = 0;
            },
            child: fan,
          ),
        );
      },
    );
  }

  /// Entrance + idle-float + settle motion for one card, as pure
  /// transforms around the unchanged rest geometry:
  ///  * entrance: centre rises/fades/scales in first, side cards
  ///    trail by slot distance (stagger), one-shot;
  ///  * idle float: the centred card breathes ±[YumeDesign
  ///    .fanFloatAmplitude] dp, weighted by centrality so the float
  ///    hands over during a swipe and side cards stay put at rest;
  ///  * settle: a whisper of scale dip mid-travel (fractional slot),
  ///    exactly 1.0 at every rest slot.
  /// Reduce-motion: identity transform, no float.
  Widget _cardMotion({
    required double slot,
    required bool reduceMotion,
    required Widget child,
  }) {
    if (reduceMotion) return child;
    final delay = slot.abs().clamp(0.0, 1.0) * 0.22;
    final t = YumeDesign.curveEntrance.transform(
      ((_entrance.value - delay) / (1 - delay)).clamp(0.0, 1.0),
    );
    final centrality = (1 - slot.abs()).clamp(0.0, 1.0);
    final floatDy =
        math.sin(_float.value * math.pi) *
        -YumeDesign.fanFloatAmplitude *
        centrality *
        t;
    final frac = (slot - slot.roundToDouble()).abs();
    final settleScale = 1 - 0.015 * math.sin(frac * math.pi);
    return Opacity(
      opacity: t,
      child: Transform.translate(
        offset: Offset(0, 18 * (1 - t) + floatDy),
        child: Transform.scale(
          scale: (0.96 + 0.04 * t) * settleScale,
          child: child,
        ),
      ),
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

class _FanCard extends StatefulWidget {
  final MultimediaItem item;
  final int index;

  /// Rounded slot (-1/0/+1) for focus traversal order and the slot
  /// key; [angle] carries the continuous tilt.
  final int slot;
  final double angle;

  /// Preserves the poster/ink subtree across slot changes (see
  /// _HomeFanTrioState._cardSubtreeKeys).
  final GlobalKey subtreeKey;
  final bool showTitleOnCard;
  final bool focused;
  final bool reduceMotion;
  final HomeFanPosterBuilder? posterBuilder;

  /// Opens [item] — the item bound at tap-down, not whatever item
  /// this card happens to show by tap-up.
  final ValueChanged<MultimediaItem> onTap;

  /// Whether the fan was rotating when last built; read at tap-down.
  final bool rotationInProgress;
  final ValueChanged<bool> onFocusChange;

  const _FanCard({
    super.key,
    required this.subtreeKey,
    required this.item,
    required this.index,
    required this.slot,
    required this.angle,
    required this.showTitleOnCard,
    required this.focused,
    required this.reduceMotion,
    required this.posterBuilder,
    required this.onTap,
    required this.rotationInProgress,
    required this.onFocusChange,
  });

  @override
  State<_FanCard> createState() => _FanCardState();
}

class _FanCardState extends State<_FanCard> {
  /// Identity captured at tap-down. A rotation (or a home refresh
  /// swapping items) between down and up must not retarget the tap
  /// to a different title.
  MultimediaItem? _tapDownItem;
  bool _tapDownDuringRotation = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final index = widget.index;
    final slot = widget.slot;
    final angle = widget.angle;
    final subtreeKey = widget.subtreeKey;
    final showTitleOnCard = widget.showTitleOnCard;
    final focused = widget.focused;
    final reduceMotion = widget.reduceMotion;
    final posterBuilder = widget.posterBuilder;
    final onFocusChange = widget.onFocusChange;
    // 3.0.0 values, unchanged: 18 dp card radius, side tilt 0.10 rad,
    // centre tilt 0.02 rad (interpolated between slots by the fan).
    const radius = YumeDesign.cardRadius;
    final showRing = showFocusIndicator(context, focused);

    final poster =
        posterBuilder?.call(context, item) ??
        LayoutBuilder(
          builder: (context, constraints) {
            return ArtworkImage(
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
              placeholder: (context) => ShimmerPlaceholder(borderRadius: 18),
              errorWidget: (context) => ColoredBox(
                color: Theme.of(context).brightness == Brightness.dark
                    ? YumeDesign.surfaceRaised
                    : const Color(0xFFE3DAC8),
                child: const Icon(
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
        child: KeyedSubtree(
          key: subtreeKey,
          child: Transform.rotate(
            angle: angle,
            child: AnimatedScale(
              // Press dip composes over the focus lift: touch gets
              // immediate feedback, D-pad focus keeps its lift.
              scale: _pressed
                  ? YumeDesign.pressScale
                  : showRing
                  ? 1.03
                  : 1.0,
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
                        : (Theme.of(context).brightness == Brightness.dark
                              ? YumeDesign.hairline
                              : Colors.black.withValues(alpha: 0.14)),
                    width: showRing ? 2.5 : 1,
                  ),
                ),
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTapDown: (_) {
                      _tapDownItem = widget.item;
                      _tapDownDuringRotation = widget.rotationInProgress;
                      if (!reduceMotion) setState(() => _pressed = true);
                    },
                    onTapUp: (_) {
                      if (_pressed) setState(() => _pressed = false);
                    },
                    onTapCancel: () {
                      _tapDownItem = null;
                      if (_pressed) setState(() => _pressed = false);
                    },
                    onTap: () {
                      final tapped = _tapDownItem ?? widget.item;
                      final duringRotation = _tapDownDuringRotation;
                      _tapDownItem = null;
                      _tapDownDuringRotation = false;
                      // Cards were moving when the finger landed: the
                      // painted card and the hit card can disagree by
                      // release, so this tap opens nothing. The next
                      // tap, on a settled fan, opens exactly its card.
                      if (duringRotation) return;
                      widget.onTap(tapped);
                    },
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
                          if (isDisplayableRating(item.score))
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
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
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
      ),
    );
  }

  String? _metaLine() {
    final item = widget.item;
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
