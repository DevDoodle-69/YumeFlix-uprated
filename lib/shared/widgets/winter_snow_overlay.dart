import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sensors_plus/sensors_plus.dart';

import '../../core/providers/device_info_provider.dart';
import '../../core/router/app_router.dart';
import '../../core/theme/winter_theme.dart';

/// Winter snow overlay (3.4.5): light falling snowflakes of several
/// shapes, gentle wind sway, and playful pointer interaction — tap
/// or drag and nearby flakes scatter and swirl.
///
/// Own implementation adapted from the common Flutter snowfall pattern
/// (researched: snow_fall_animation, winter_theme, atmospheric_particles
/// on pub.dev — all CustomPainter particle fields, but defaulting to
/// 150–200 flakes). This one is deliberately light: 36 flakes on a
/// phone, 16 on TV/low-end, one ticker, one CustomPaint in a
/// RepaintBoundary, cached shape sprites, no blur, no widget-per-flake.
///
/// Physics per flake: gravity against size-based terminal velocity
/// (drag), wind gust waves, turbulence sway, rotation + tumble,
/// parallax depth layers, melting near the bottom. Flakes only:
/// the painted snow caps / icy dock rim / frost corners / halo that
/// used to ride along obscured text and posters and drew a white
/// arc over the dock, so they are gone. Flake alpha is baked into
/// the sprites at a low ceiling, so a flake crossing text or a
/// poster is a whisper, never a cover.
///
/// Guards, all hard:
///  * never over the player route (video + controls stay clean);
///  * never over detail / title-info routes;
///  * never over a dialog, sheet or menu (see [modalRouteTracker]);
///  * paused when the app is not resumed;
///  * reduced motion (disableAnimations) renders nothing;
///  * automatic season only (Dec 10–Jan 25), no Settings toggle;
///  * device shake swirls flakes via user accelerometer (not TV);
///  * pointer events pass through — the Listener is translucent, so
///    taps and scrolls reach the UI underneath untouched.
class WinterSnowOverlay extends ConsumerStatefulWidget {
  const WinterSnowOverlay({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<WinterSnowOverlay> createState() => _WinterSnowOverlayState();
}

class _WinterSnowOverlayState extends ConsumerState<WinterSnowOverlay>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller;
  final List<_Flake> _flakes = [];
  final math.Random _random = math.Random(20261210);
  Size _size = Size.zero;
  int _flakeTarget = 90;
  double _flakeScale = 1.15;
  bool _isTv = false;
  bool _resumed = true;
  Duration _lastTick = Duration.zero;
  Offset? _pointer;
  Offset _pointerVelocity = Offset.zero;
  StreamSubscription<UserAccelerometerEvent>? _shakeSub;
  Offset _shakeImpulse = Offset.zero;
  double _wind = 0;
  int _frame = 0;
  double _elapsed = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 1),
    )..addListener(_tick);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _shakeSub?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    _syncTicker();
  }

  bool get _active {
    if (!_resumed) return false;
    if (MediaQuery.disableAnimationsOf(context)) return false;
    return winterThemeActive(WinterThemeMode.auto, DateTime.now());
  }

  /// Routes/surfaces snow must never cover: player, detail/info,
  /// and any modal (dialog/sheet/menu) on top.
  bool get _suppressed {
    final router = ref.read(appRouterProvider);
    return playerRouteIsOnTop(router) ||
        detailRouteIsOnTop(router) ||
        modalRouteTracker.modalOnTop.value;
  }

  void _syncTicker() {
    final shouldRun = _active && !_suppressed;
    // Shake listening only while snow is actually falling and
    // never on TV (no accelerometer, D-pad only).
    if (shouldRun && !_isTv && _shakeSub == null) {
      _shakeSub = userAccelerometerEventStream(
        samplingPeriod: SensorInterval.gameInterval,
      ).listen(_onShake, onError: (_) {});
    } else if ((!shouldRun || _isTv) && _shakeSub != null) {
      _shakeSub?.cancel();
      _shakeSub = null;
      _shakeImpulse = Offset.zero;
    }
    if (shouldRun && !_controller.isAnimating) {
      _lastTick = Duration.zero;
      _controller.repeat();
    } else if (!shouldRun && _controller.isAnimating) {
      _controller.stop();
    }
  }

  void _ensureFlakes(Size size) {
    _size = size;
    while (_flakes.length < _flakeTarget) {
      _flakes.add(_Flake.spawn(_random, size, anywhere: true, scale: _flakeScale));
    }
    if (_flakes.length > _flakeTarget) {
      _flakes.removeRange(_flakeTarget, _flakes.length);
    }
  }

  void _tick() {
    if (_size == Size.zero) return;
    final now = _controller.lastElapsedDuration ?? Duration.zero;
    var dt = (now - _lastTick).inMicroseconds / 1e6;
    _lastTick = now;
    if (dt <= 0 || dt > 0.1) dt = 1 / 60;
    _frame++;
    // TV/low-end: physics at half rate, painting stays cheap either way.
    final lowPower = _flakeTarget <= 48 && !_isTv;
    if (lowPower && _frame.isOdd) return;

    _elapsed += dt;
    // Wind: slow sway + gust waves (enveloped sine bursts that change
    // direction over minutes); a drag adds its own gust that decays.
    final t = _elapsed;
    final sway = math.sin(t * 0.35) * 13 + math.sin(t * 0.13) * 8;
    final gustEnvelope = math.pow(math.max(0, math.sin(t * 0.11 + 1.7)), 3);
    final gust = gustEnvelope * 44 * (math.sin(t * 0.043) >= 0 ? 1 : -1);
    _wind += ((sway + gust + _pointerVelocity.dx * 0.6) - _wind) * 0.04;
    _pointerVelocity *= 0.92;
    _shakeImpulse *= math.pow(0.12, dt).toDouble();

    for (var i = 0; i < _flakes.length; i++) {
      final flake = _flakes[i];
      flake.vx += _shakeImpulse.dx * flake.depth * dt * 3.2;
      flake.vy += _shakeImpulse.dy * flake.depth * dt * 2.4;
      flake.spin += _shakeImpulse.dx * dt * 0.004 * flake.depth;
      flake.update(dt, _wind, _pointer, _pointerVelocity, _size.height);
      if (flake.y > _size.height + 12 ||
          flake.x < -24 ||
          flake.x > _size.width + 24) {
        _flakes[i] = _Flake.spawn(_random, _size, anywhere: false, scale: _flakeScale);
      }
    }
    // No setState: CustomPaint repaints via the controller listenable,
    // so the app subtree below never rebuilds at frame rate (that
    // rebuild churn ate taps and reset scroll positions).
  }

  /// Device shake: snow lags opposite the acceleration (inertia),
  /// then drag settles it back to calm fall. Impulse is capped so
  /// a hard shake swirls the field without emptying the screen.
  void _onShake(UserAccelerometerEvent e) {
    final ax = e.x.clamp(-18.0, 18.0);
    final ay = e.y.clamp(-18.0, 18.0);
    if (ax.abs() < 1.2 && ay.abs() < 1.2) return;
    _shakeImpulse = Offset(
      (_shakeImpulse.dx - ax * 14).clamp(-260.0, 260.0),
      (_shakeImpulse.dy + ay * 10).clamp(-200.0, 200.0),
    );
  }

  void _onPointer(PointerEvent event) {
    final previous = _pointer;
    _pointer = event.localPosition;
    if (previous != null) {
      _pointerVelocity = event.localPosition - previous;
    }
    // Tap burst: flakes near the touch scatter outward playfully.
    if (event is PointerDownEvent) {
      for (final flake in _flakes) {
        final delta = Offset(flake.x, flake.y) - event.localPosition;
        final distance = delta.distance;
        if (distance < 150 && distance > 0.1) {
          final push = (1 - distance / 150) * 190;
          flake.vx += delta.dx / distance * push;
          flake.vy += delta.dy / distance * push - 24;
          flake.spin += (flake.radius > 3 ? 1 : -1) * 2.4;
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(deviceProfileProvider).asData?.value;
    _isTv = profile?.isTv ?? false;
    _flakeTarget = winterFlakeCount(
      isTv: _isTv,
      isLowEnd: profile?.isLowEnd ?? false,
    );
    _flakeScale = winterFlakeScale(
      isTv: _isTv,
      isLowEnd: profile?.isLowEnd ?? false,
    );
    final router = ref.watch(appRouterProvider);
    return ListenableBuilder(
      // Route changes (player/detail) and modal push/pop both
      // suppress snow immediately, mid-transition included.
      listenable: Listenable.merge([
        router.routerDelegate,
        modalRouteTracker.modalOnTop,
      ]),
      builder: (context, _) {
        final active = _active && !_suppressed;
        // Ticker sync after build: starting/stopping an animation
        // during build is how frame callbacks get lost.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _syncTicker();
        });
        final dark = Theme.of(context).brightness == Brightness.dark;
        // STRUCTURE IS STABLE, always: Listener > Stack > [child,
        // IgnorePointer paint]. The previous build returned
        // `widget.child` bare when suppressed (detail/player/modal)
        // and Listener>Stack>child when active — every navigation
        // re-parented the Navigator subtree, which reset scroll
        // positions and could eat the detail back-arrow tap during
        // the restructure. Snow paint is IgnorePointer in every
        // state; the translucent Listener only observes pointers
        // for the playful scatter and never blocks the UI below.
        return ExcludeSemantics(
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: active ? _onPointer : null,
            onPointerMove: active ? _onPointer : null,
            onPointerUp: (_) => _pointer = null,
            onPointerCancel: (_) => _pointer = null,
            child: Stack(
              fit: StackFit.expand,
              children: [
                widget.child,
                Positioned.fill(
                  child: IgnorePointer(
                    child: active
                        ? RepaintBoundary(
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                _ensureFlakes(constraints.biggest);
                                return CustomPaint(
                                  // Repaint via controller: flakes move
                                  // without rebuilding this overlay or
                                  // anything under it.
                                  painter: _SnowPainter(
                                    flakes: _flakes,
                                    dark: dark,
                                    elapsed: _elapsed,
                                    isTv: _isTv,
                                    repaint: _controller,
                                  ),
                                  size: constraints.biggest,
                                );
                              },
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

enum _FlakeShape { round, crystal }

class _Flake {
  _Flake({
    required this.x,
    required this.y,
    required this.radius,
    required this.depth,
    required this.phase,
    required this.shape,
    required this.opacity,
    required this.rotation,
    required this.spin,
  });

  double x;
  double y;
  double vx = 0;
  double vy = 0;
  final double radius;

  /// Parallax depth 0.35 (far) .. 1 (near): scales size, opacity, wind
  /// and fall speed, and paint order.
  final double depth;
  final double phase;
  final _FlakeShape shape;
  final double opacity;
  double rotation;
  double spin;
  double _phaseTime = 0;
  double melt = 0;

  /// Terminal velocity grows with flake size and depth: big near flakes
  /// fall faster, tiny far ones drift.
  double get terminalVelocity => (16 + radius * 9) * (0.55 + depth * 0.65);

  factory _Flake.spawn(
    math.Random random,
    Size size, {
    required bool anywhere,
    double scale = 1.15,
  }) {
    // 3.5.2 perfect combination: 80% soft dots carry the field,
    // 20% real delicate 6-point vector crystals (canvas branches +
    // barbs, thin strokes, rotation) sparkle through it. No emoji,
    // no asterisk, no chunky star glyphs.
    final shape = random.nextDouble() < 0.20
        ? _FlakeShape.crystal
        : _FlakeShape.round;
    // Three depth layers: far drift, mid field, near sparkle.
    final layer = random.nextDouble();
    final depth = layer < 0.38
        ? 0.30 + random.nextDouble() * 0.25
        : layer < 0.78
        ? 0.55 + random.nextDouble() * 0.25
        : 0.80 + random.nextDouble() * 0.20;
    // Crystal diameter 6-13 dp (radius 3-6.5, TV scale capped);
    // soft dots smaller.
    final baseRadius = shape == _FlakeShape.crystal
        ? (3.0 + random.nextDouble() * 3.5) * math.min(scale, 1.3)
        : (1.6 + random.nextDouble() * 2.6) * scale;
    return _Flake(
      x: random.nextDouble() * size.width,
      y: anywhere
          ? random.nextDouble() * size.height
          : -10 - random.nextDouble() * 30,
      radius: baseRadius * (0.55 + depth * 0.7),
      depth: depth,
      phase: random.nextDouble() * math.pi * 2,
      shape: shape,
      // Alpha 0.22-0.42 by depth: visible, never covering content.
      opacity: 0.16 + depth * 0.26,
      rotation: random.nextDouble() * math.pi,
      spin: (random.nextDouble() - 0.5) * 0.9,
    );
  }

  double get phaseNow => phase + _phaseTime * 1.4;

  /// Tumble: the flake flips as it falls, foreshortening vertically.
  double get tumbleScaleY => 0.55 + 0.45 * math.cos(phaseNow * 0.9).abs();

  void update(
    double dt,
    double wind,
    Offset? pointer,
    Offset pointerVelocity,
    double height,
  ) {
    _phaseTime += dt;
    // Gravity vs drag: vy approaches terminal velocity, never past it
    // (a tap burst can exceed it briefly, then drag wins it back).
    const gravity = 58.0;
    final drag = gravity / terminalVelocity;
    vy += (gravity * (0.6 + depth * 0.55) - drag * vy) * dt;
    // Horizontal: wind by depth + turbulence sway, drag-smoothed.
    final turbulence =
        math.sin(phaseNow) * 11 + math.sin(phaseNow * 2.7 + 1.3) * 5;
    final targetVx = wind * (0.3 + depth * 0.85) + turbulence * depth;
    vx += (targetVx - vx) * math.min(1, dt * 1.7);

    if (pointer != null) {
      final delta = Offset(x, y) - pointer;
      final distance = delta.distance;
      if (distance < 135 && distance > 0.1) {
        final falloff = 1 - distance / 135;
        // Repel: breath on snow.
        vx += delta.dx / distance * falloff * 175 * dt;
        vy += delta.dy / distance * falloff * 175 * dt;
        // Vortex: a moving finger swirls flakes tangentially.
        final speed = pointerVelocity.distance.clamp(0, 28);
        if (speed > 2) {
          final tangent = Offset(-delta.dy / distance, delta.dx / distance);
          final direction = pointerVelocity.dx >= 0 ? 1 : -1;
          vx += tangent.dx * falloff * speed * 3.2 * direction * dt;
          vy += tangent.dy * falloff * speed * 3.2 * direction * dt;
        }
      }
    }

    x += vx * dt;
    y += vy * dt;
    rotation += spin * dt;
    spin *= 0.995;
    // Melt near the bottom: shrink and fade into the drift.
    melt = height <= 0 ? 0 : ((y - (height - 64)) / 64).clamp(0.0, 1.0);
  }
}

/// Cached shape sprites: each crystal/branch/diamond is recorded once
/// as a Picture and replayed with a transform, instead of re-stroking
/// 18 line segments per flake per frame. Alpha is baked into the
/// sprite colour in coarse buckets (drawPicture has no per-draw
/// alpha without a saveLayer, which a full-screen overlay must not
/// pay per frame) — this is what actually keeps flakes translucent
/// over text and posters.
class _FlakeSprites {
  static final Map<String, ui.Picture> _cache = {};
  static const double _spriteRadius = 10;

  static ui.Picture of(_FlakeShape shape, bool dark, double alpha) {
    // 0.05-wide buckets: a handful of sprites per shape/theme.
    final bucket = (alpha.clamp(0.0, 1.0) * 20).round();
    final key = '${shape.name}-${dark ? 'night' : 'day'}-$bucket';
    return _cache.putIfAbsent(key, () {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final color = (dark ? Colors.white : const Color(0xFF4E86B8)).withValues(
        alpha: bucket / 20,
      );
      const center = Offset.zero;
      const r = _spriteRadius;
      if (shape == _FlakeShape.crystal) {
        // Delicate 6-point vector flake: six branches, two barbs
        // per branch angled back toward the centre, thin round-cap
        // strokes. Drawn once into the cached sprite.
        final branch = Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 1.05;
        for (var i = 0; i < 6; i++) {
          final angle = i * math.pi / 3;
          final dir = Offset(math.cos(angle), math.sin(angle));
          canvas.drawLine(center, dir * r, branch);
          for (final (at, len) in [(0.42, 0.34), (0.68, 0.24)]) {
            final base = dir * (r * at);
            for (final side in [-1, 1]) {
              final barbAngle = angle + side * 0.62;
              // Barbs point outward-forward like real dendrites.
              final tip = base +
                  Offset(math.cos(barbAngle), math.sin(barbAngle)) *
                      (r * len);
              canvas.drawLine(base, tip, branch);
            }
          }
        }
        canvas.drawCircle(center, r * 0.10, Paint()..color = color);
      } else {
        // Soft dot with a whisper halo.
        canvas.drawCircle(
          center,
          r * 0.95,
          Paint()
            ..color = color.withValues(alpha: (bucket / 20) * 0.16)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.2),
        );
        canvas.drawCircle(center, r * 0.52, Paint()..color = color);
        canvas.drawCircle(
          center,
          r * 0.30,
          Paint()..color = color.withValues(alpha: (bucket / 20) * 0.9),
        );
      }
      return recorder.endRecording();
    });
  }
}

/// Flakes only. No caps, rim, frost, drift, halo or glints: every
/// painted accent either obscured content or drew a white arc over
/// the dock / top edge.
class _SnowPainter extends CustomPainter {
  _SnowPainter({
    required this.flakes,
    required this.dark,
    this.elapsed = 0,
    this.isTv = false,
    super.repaint,
  });

  final List<_Flake> flakes;
  final bool dark;
  final double elapsed;
  final bool isTv;

  @override
  void paint(Canvas canvas, Size size) {
    // Flakes only — zero frame: no screen-edge border, frost
    // outline, corner frost, drift, caps or icy rim anywhere.
    final ordered = [...flakes]..sort((a, b) => a.depth.compareTo(b.depth));
    for (final flake in ordered) {
      final meltScale = 1 - flake.melt * 0.65;
      final alpha = (flake.opacity * (1 - flake.melt * 0.8)).clamp(0.0, 1.0);
      if (alpha <= 0.01) continue;
      final center = Offset(flake.x, flake.y);
      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(flake.rotation);
      final scale = flake.radius / _FlakeSprites._spriteRadius * meltScale;
      canvas.scale(scale, scale * flake.tumbleScaleY);
      canvas.drawPicture(_FlakeSprites.of(flake.shape, dark, alpha));
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_SnowPainter oldDelegate) => true;
}
