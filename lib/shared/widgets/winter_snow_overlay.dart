import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/device_info_provider.dart';
import '../../core/router/app_router.dart';
import '../../core/storage/settings_repository.dart';
import '../../core/theme/winter_theme.dart';

/// Winter snow overlay (3.4.5): light falling snowflakes of several
/// shapes, frozen edge accents, gentle wind sway, and playful pointer
/// interaction — tap or drag and nearby flakes scatter and swirl.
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
/// parallax depth layers, melting near the bottom. Snow caps grow on
/// the dock/top edges and shed; frost vignette corners, icy dock rim,
/// breath-cold gradient and sparkle glints are painted accents. Night
/// flakes carry a soft halo; day flakes are blue-grey for visibility.

///
/// Guards, all hard:
///  * never over the player route (video + controls stay clean);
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

  /// Snow-cap accumulation 0..1, then a shed. Grows over ~40 s of snow,
  /// sheds in about a second, regrows. Purely visual.
  double _capGrowth = 0.35;
  double _shed = 0;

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

  void _syncTicker() {
    final shouldRun =
        _active && !playerRouteIsOnTop(ref.read(appRouterProvider));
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

    // Snow caps accumulate, then shed.
    if (_shed > 0) {
      _shed = math.max(0, _shed - dt / 1.2);
      _capGrowth = _shed * 0.15;
    } else {
      _capGrowth += dt / 40;
      if (_capGrowth >= 1) _shed = 1;
    }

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
      listenable: router.routerDelegate,
      builder: (context, _) {
        final overPlayer = playerRouteIsOnTop(router);
        final active = _active && !overPlayer;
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
                            capGrowth: _capGrowth,
                            shed: _shed,
                            time: _elapsed,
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
    required this.sparkleSeed,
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
  final double sparkleSeed;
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
    final baseRadius = shape == _FlakeShape.round
        ? 1.3 + random.nextDouble() * 2.0
        : 3.0 + random.nextDouble() * 3.4;
    return _Flake(
      x: random.nextDouble() * size.width,
      y: anywhere
          ? random.nextDouble() * size.height
          : -10 - random.nextDouble() * 30,
      radius: baseRadius * (0.55 + depth * 0.7),
      depth: depth,
      phase: random.nextDouble() * math.pi * 2,
      shape: shape,
      opacity: (0.30 + random.nextDouble() * 0.42) * (0.45 + depth * 0.55),
      rotation: random.nextDouble() * math.pi,
      spin: (random.nextDouble() - 0.5) * 0.9,
      sparkleSeed: random.nextDouble() * 20,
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
/// 18 line segments per flake per frame.
class _FlakeSprites {
  static final Map<String, ui.Picture> _cache = {};
  static const double _spriteRadius = 10;

  static ui.Picture of(_FlakeShape shape, bool dark) {
    final key = '${shape.name}-${dark ? 'night' : 'day'}';
    return _cache.putIfAbsent(key, () {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final color = dark ? Colors.white : const Color(0xFF8FBCDD);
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

class _SnowPainter extends CustomPainter {
  const _SnowPainter({
    required this.flakes,
    required this.dark,
    required this.capGrowth,
    required this.shed,
    required this.time,
  });

  final List<_Flake> flakes;
  final bool dark;
  final double capGrowth;
  final double shed;
  final double time;

  @override
  void paint(Canvas canvas, Size size) {
    _paintFrozenAccents(canvas, size);
    for (final flake in flakes) {
      final meltScale = 1 - flake.melt * 0.65;
      final alpha = (flake.opacity * (1 - flake.melt * 0.8)).clamp(0.0, 1.0);
      if (alpha <= 0.01) continue;
      final center = Offset(flake.x, flake.y);
      // Night halo: a soft radial glow baked as concentric alpha
      // circles (no blur filter, no saveLayer).
      if (dark && flake.depth > 0.62) {
        for (final (scale, a) in [(2.6, 0.05), (1.8, 0.08), (1.25, 0.10)]) {
          canvas.drawCircle(
            center,
            flake.radius * scale * meltScale,
            Paint()
              ..color = const Color(0xFFDFF2FF)
                  .withValues(alpha: a * alpha * 2),
          );
        }
      }
      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(flake.rotation);
      final scale = flake.radius / _FlakeSprites._spriteRadius * meltScale;
      canvas.scale(scale, scale * flake.tumbleScaleY);
      // Sprite alpha via a colour-filter-free trick: draw at baked
      // alpha, depth/melt already encoded in scale. A saveLayer only
      // for the faintest far flakes would cost more than it shows.
      canvas.drawPicture(_FlakeSprites.of(flake.shape, dark));
      canvas.restore();
      // Sparkle glint: a brief four-point twinkle on some flakes.
      final glint = math.sin(time * 2.2 + flake.sparkleSeed);
      if (glint > 0.965 && flake.depth > 0.55) {
        final glintAlpha = (glint - 0.965) / 0.035;
        final paint = Paint()
          ..color = Colors.white.withValues(alpha: 0.75 * glintAlpha)
          ..strokeWidth = 1.1
          ..strokeCap = StrokeCap.round;
        final r = flake.radius * 2.1;
        canvas.drawLine(center - Offset(r, 0), center + Offset(r, 0), paint);
        canvas.drawLine(center - Offset(0, r), center + Offset(0, r), paint);
      }
    }
    _paintSnowCaps(canvas, size);
  }

  /// Snow caps accumulate on the top edge and the glass dock, then
  /// shed: the cap slides off in a soft sheet with falling clumps.
  void _paintSnowCaps(Canvas canvas, Size size) {
    final capColor = (dark ? Colors.white : const Color(0xFFE8F4FC)).withValues(
      alpha: dark ? 0.55 : 0.8,
    );
    final paint = Paint()..color = capColor;
    final capHeight = 2 + capGrowth * 7;

    // Top edge cap with a wavy settled line.
    final top = Path()..moveTo(0, 0);
    for (var x = 0.0; x <= size.width; x += 18) {
      top.lineTo(x, capHeight + math.sin(x / 47 + 1.2) * 1.6);
    }
    top
      ..lineTo(size.width, 0)
      ..close();
    canvas.drawPath(top, paint);

    // Dock cap + icy rim (phone dock geometry; TV has a sidebar, so
    // only the frost corners apply there).
    if (size.width < 720) {
      final dockWidth = math.min(420.0, size.width - 32);
      final dockLeft = (size.width - dockWidth) / 2;
      const dockHeight = 62.0;
      final dockTop = size.height - dockHeight - 16;
      final dockRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(dockLeft, dockTop, dockWidth, dockHeight),
        const Radius.circular(31),
      );
      // Icy rim on the glass dock.
      canvas.drawRRect(
        dockRect,
        Paint()
          ..color = (dark ? const Color(0xFFCFE9F7) : const Color(0xFF9CC8E8))
              .withValues(alpha: dark ? 0.35 : 0.5)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.1,
      );
      // Settled cap along the dock's top edge.
      final cap = Path()..moveTo(dockLeft + 14, dockTop + 2);
      for (var x = dockLeft + 14; x <= dockLeft + dockWidth - 14; x += 16) {
        final edgeFade = math
            .sin((x - dockLeft) / dockWidth * math.pi)
            .clamp(0.0, 1.0);
        cap.lineTo(
          x,
          dockTop + 2 - capHeight * edgeFade + math.sin(x / 39) * 1.3,
        );
      }
      cap
        ..lineTo(dockLeft + dockWidth - 14, dockTop + 3)
        ..lineTo(dockLeft + 14, dockTop + 3)
        ..close();
      canvas.drawPath(cap, paint);

      // Shed clumps falling off the dock cap.
      if (shed > 0) {
        final clumpPaint = Paint()
          ..color = capColor.withValues(alpha: 0.7 * shed);
        for (var i = 0; i < 7; i++) {
          final x = dockLeft + 30 + i * (dockWidth - 60) / 6;
          final fall = (1 - shed) * 46 + (i.isEven ? 6 : 0);
          canvas.drawCircle(
            Offset(x + math.sin(i * 2.4) * 5, dockTop + fall),
            2.4 + (i % 3),
            clumpPaint,
          );
        }
      }
    }
  }

  /// Frozen environment: breath-cold gradient, frost vignette corners,
  /// bottom drift. Subtle enough that everything stays visible.
  void _paintFrozenAccents(Canvas canvas, Size size) {
    final frost = (dark ? const Color(0xFFCFE9F7) : const Color(0xFF9CC8E8));
    // Breath-cold gradient from the top.
    final topGradient = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          frost.withValues(alpha: dark ? 0.12 : 0.16),
          frost.withValues(alpha: 0),
        ],
      ).createShader(Rect.fromLTWH(0, 0, size.width, 90));
    canvas.drawRect(Rect.fromLTWH(0, 0, size.width, 90), topGradient);

    // Frost vignette corners: radial frost fading inward.
    for (final corner in [
      Offset.zero,
      Offset(size.width, 0),
      Offset(0, size.height),
      Offset(size.width, size.height),
    ]) {
      final rect = Rect.fromCircle(center: corner, radius: 150);
      canvas.drawRect(
        rect,
        Paint()
          ..shader = RadialGradient(
            colors: [
              frost.withValues(alpha: dark ? 0.14 : 0.18),
              frost.withValues(alpha: 0),
            ],
          ).createShader(rect),
      );
    }

    // Corner frost crystals.
    final crystalPaint = Paint()
      ..color = frost.withValues(alpha: dark ? 0.22 : 0.30)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.round;
    for (final corner in [Offset.zero, Offset(size.width, 0)]) {
      for (var i = 0; i < 5; i++) {
        final angle =
            (corner.dx == 0 ? 0.25 : math.pi - 0.25) +
            (i - 2) * 0.34 * (corner.dx == 0 ? 1 : -1);
        final length = 20.0 + (i.isEven ? 12 : 0);
        canvas.drawLine(
          corner,
          corner + Offset(math.cos(angle), math.sin(angle).abs()) * length,
          crystalPaint,
        );
      }
    }

    // Bottom snow drift silhouette.
    final drift = Path()..moveTo(0, size.height);
    for (var x = 0.0; x <= size.width; x += 24) {
      final y = size.height - 7 - math.sin(x / 90) * 3.5;
      drift.lineTo(x, y);
    }
    drift
      ..lineTo(size.width, size.height)
      ..close();
    canvas.drawPath(
      drift,
      Paint()..color = frost.withValues(alpha: dark ? 0.13 : 0.20),
    );
  }

  @override
  bool shouldRepaint(_SnowPainter oldDelegate) => true;
}
