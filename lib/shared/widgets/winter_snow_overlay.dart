import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/device_info_provider.dart';
import '../../core/router/app_router.dart';
import '../../core/storage/settings_repository.dart';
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
///  * season/mode from Settings (auto Dec 10–Jan 25 / on / off);
///  * pointer events pass through — the Listener is translucent, so
///    taps and scrolls reach the UI underneath untouched.
/// Winter theme mode (auto/on/off), persisted. Settings writes it; the
/// overlay watches it so the toggle applies immediately.
final winterThemeModeProvider =
    NotifierProvider<WinterThemeModeNotifier, WinterThemeMode>(
      WinterThemeModeNotifier.new,
    );

class WinterThemeModeNotifier extends Notifier<WinterThemeMode> {
  @override
  WinterThemeMode build() {
    try {
      return winterThemeModeFromName(
        ref.read(settingsRepositoryProvider).getWinterThemeMode(),
      );
    } catch (_) {
      return WinterThemeMode.auto;
    }
  }

  Future<void> setMode(WinterThemeMode mode) async {
    state = mode;
    try {
      await ref.read(settingsRepositoryProvider).setWinterThemeMode(mode.name);
    } catch (_) {}
  }
}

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
  int _flakeTarget = 36;
  bool _resumed = true;
  Duration _lastTick = Duration.zero;
  Offset? _pointer;
  Offset _pointerVelocity = Offset.zero;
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
    return winterThemeActive(ref.read(winterThemeModeProvider), DateTime.now());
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
      _flakes.add(_Flake.spawn(_random, size, anywhere: true));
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
    final lowPower = _flakeTarget <= 16;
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

    for (var i = 0; i < _flakes.length; i++) {
      final flake = _flakes[i];
      flake.update(dt, _wind, _pointer, _pointerVelocity, _size.height);
      if (flake.y > _size.height + 12 ||
          flake.x < -24 ||
          flake.x > _size.width + 24) {
        _flakes[i] = _Flake.spawn(_random, _size, anywhere: false);
      }
    }
    if (mounted) setState(() {});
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
        if (distance < 110 && distance > 0.1) {
          final push = (1 - distance / 110) * 130;
          flake.vx += delta.dx / distance * push;
          flake.vy += delta.dy / distance * push - 24;
          flake.spin += (flake.radius > 3 ? 1 : -1) * 2.4;
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(winterThemeModeProvider);
    final profile = ref.watch(deviceProfileProvider).asData?.value;
    _flakeTarget = winterFlakeCount(
      isTv: profile?.isTv ?? false,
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
        if (!active) return widget.child;
        final dark = Theme.of(context).brightness == Brightness.dark;
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _onPointer,
          onPointerMove: _onPointer,
          onPointerUp: (_) => _pointer = null,
          onPointerCancel: (_) => _pointer = null,
          child: Stack(
            fit: StackFit.expand,
            children: [
              widget.child,
              Positioned.fill(
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        _ensureFlakes(constraints.biggest);
                        return CustomPaint(
                          painter: _SnowPainter(
                            flakes: List.of(_flakes)
                              ..sort((a, b) => a.depth.compareTo(b.depth)),
                            dark: dark,
                          ),
                          size: constraints.biggest,
                        );
                      },
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

enum _FlakeShape { round, crystal, diamond, branch }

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
  }) {
    final shape = _FlakeShape.values[random.nextInt(_FlakeShape.values.length)];
    final depth = 0.35 + random.nextDouble() * 0.65;
    // Small: a flake crossing a poster or a line of text must
    // never cover either.
    final baseRadius = shape == _FlakeShape.round
        ? 1.0 + random.nextDouble() * 1.5
        : 2.2 + random.nextDouble() * 2.4;
    return _Flake(
      x: random.nextDouble() * size.width,
      y: anywhere
          ? random.nextDouble() * size.height
          : -10 - random.nextDouble() * 30,
      radius: baseRadius * (0.55 + depth * 0.7),
      depth: depth,
      phase: random.nextDouble() * math.pi * 2,
      shape: shape,
      // Low ceiling (max ~0.42, far flakes ~0.08): baked into the
      // sprite alpha, so text/posters stay readable through snow.
      opacity: (0.16 + random.nextDouble() * 0.26) * (0.45 + depth * 0.55),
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
      if (distance < 96 && distance > 0.1) {
        final falloff = 1 - distance / 96;
        // Repel: breath on snow.
        vx += delta.dx / distance * falloff * 120 * dt;
        vy += delta.dy / distance * falloff * 120 * dt;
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
      final color = (dark ? Colors.white : const Color(0xFF8FBCDD)).withValues(
        alpha: bucket / 20,
      );
      final stroke = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 1.7;
      const center = Offset.zero;
      const r = _spriteRadius;
      switch (shape) {
        case _FlakeShape.diamond:
          final path = Path()
            ..moveTo(0, -r)
            ..lineTo(r * 0.62, 0)
            ..lineTo(0, r)
            ..lineTo(-r * 0.62, 0)
            ..close();
          canvas.drawPath(path, Paint()..color = color);
        case _FlakeShape.crystal:
        case _FlakeShape.branch:
          for (var i = 0; i < 6; i++) {
            final angle = i * math.pi / 3;
            final dir = Offset(math.cos(angle), math.sin(angle));
            canvas.drawLine(center, dir * r, stroke);
            if (shape == _FlakeShape.crystal) {
              final mid = dir * r * 0.58;
              for (final side in [-1, 1]) {
                final branchAngle = angle + side * 0.7;
                canvas.drawLine(
                  mid,
                  mid +
                      Offset(math.cos(branchAngle), math.sin(branchAngle)) *
                          r *
                          0.38,
                  stroke,
                );
              }
            }
          }
          canvas.drawCircle(center, r * 0.16, Paint()..color = color);
        case _FlakeShape.round:
          canvas.drawCircle(center, r * 0.5, Paint()..color = color);
      }
      return recorder.endRecording();
    });
  }
}

/// Flakes only. No caps, rim, frost, drift, halo or glints: every
/// painted accent either obscured content or drew a white arc over
/// the dock / top edge.
class _SnowPainter extends CustomPainter {
  const _SnowPainter({required this.flakes, required this.dark});

  final List<_Flake> flakes;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    for (final flake in flakes) {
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
