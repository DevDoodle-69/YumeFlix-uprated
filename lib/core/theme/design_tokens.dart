import 'package:flutter/material.dart';

import '../config/app_flavor.dart';

/// YumeFlix 3.0 design tokens — the single source of truth for the
/// cinematic glass visual language.
///
/// The reference is the 3.0 key art: a deep charcoal-navy canvas, artwork
/// running full-bleed under frosted glass pills and panels, big Outfit
/// display type grouped to the left, and ONE restrained muted-green
/// accent (the "MOVIE" badge / dock home icon in the poster). No neon,
/// no coloured halo, no glow anywhere: glass is neutral white/black at
/// low opacity with a 1 dp light hairline, and artwork supplies the only
/// saturated colour on screen.
///
/// Every screen reads its colours, radii, spacing, type and motion from
/// here (via [AppTheme] and the shared glass/card widgets) instead of
/// inventing its own numbers. Token names are stable across releases —
/// 3.0 changed values and added tokens, it did not rename any.
class YumeDesign {
  YumeDesign._();

  // ── Canvas ──────────────────────────────────────────────────────────
  /// Deep charcoal-navy canvas, sampled from the poster's shadow side.
  /// One dark canvas for the whole app; hero artwork fades into it.
  static const Color background = kTvOnly ? Color(0xFF12071F) : Color(0xFF0A1118);
  static const Color surface = kTvOnly ? Color(0xFF1D0B31) : Color(0xFF101A23);
  static const Color surfaceRaised = kTvOnly ? Color(0xFF281242) : Color(0xFF16222E);
  static const Color surfaceHighest = kTvOnly ? Color(0xFF371A59) : Color(0xFF1E2D3B);

  // ── Accent ──────────────────────────────────────────────────────────
  /// The single restrained accent: muted sage green. No halo, no
  /// gradient. Used sparingly — primary actions, active states, the
  /// type badge and the section underline; everything else is white,
  /// grey or a hairline border.
  static const Color accent = kTvOnly ? Color(0xFFFF5F8A) : Color(0xFF5C8A63);

  /// Lighter sage for small text and icons on the dark canvas, where
  /// the fill accent would be too dark to read as a colour.
  static const Color accentLight = kTvOnly ? Color(0xFFFF9EBB) : Color(0xFFA3C9A8);

  /// Muted accent fill for selected / active surfaces (e.g. a selected
  /// chip or progress fill). Flat colour, never a gradient. Dark text
  /// ([background]) sits on it; white on this green fails AA at small
  /// sizes, near-black on it clears it comfortably.
  static const Color accentFill = kTvOnly ? Color(0xFFFF5F8A) : Color(0xFF63946B);

  /// Tinted container behind accent content (selected rows, icon wells).
  static const Color accentContainer = kTvOnly ? Color(0xFF3A1230) : Color(0xFF1C2E24);

  // ── Text ────────────────────────────────────────────────────────────
  static const Color textPrimary = Color(0xFFF4F7F5);
  static const Color textSecondary = kTvOnly ? Color(0xFFD8CBE8) : Color(0xFFA7B3BC);
  static const Color textMuted = kTvOnly ? Color(0xFFA995C2) : Color(0xFF7E8B96);

  // ── Hairlines ───────────────────────────────────────────────────────
  /// Hairline border: white at low opacity, on any surface.
  static const Color hairline = Color(0x1AFFFFFF); // white 10%
  static const Color hairlineStrong = Color(0x29FFFFFF); // white 16%

  // ── Glass ───────────────────────────────────────────────────────────
  /// Real glass is a [BackdropFilter] blur, which costs a saveLayer per
  /// surface. The rules that keep it cheap (see `glass_card.dart`):
  /// one central widget, small clipped areas only, a static sigma in
  /// the 8–14 range that is never animated, and a fake-glass fallback
  /// (translucent dark fill + hairline + shadow, no blur) on TV and
  /// low-end devices, decided by `GlassQualityScope`.
  static const double glassSigma = 12;
  static const double glassSigmaSmall = 8;

  /// Fill for real glass over artwork. Neutral, low opacity so the
  /// blurred backdrop shows through; the hairline border is what makes
  /// it read as glass over a varied backdrop.
  static const Color glassFill = Color(0x1AFFFFFF); // white 10%
  static const Color glassFillStrong = Color(0x29FFFFFF); // white 16%
  static const Color glassFillDark = Color(0x660A1219); // canvas 40%

  /// Fill for fake glass (no blur): a translucent canvas tint dark
  /// enough to keep white text legible over bright artwork without
  /// paying for a backdrop filter.
  static const Color fakeGlassFill = Color(0x8C0E1822); // ~55%
  static const Color fakeGlassFillStrong = Color(0xB30E1822); // ~70%

  /// Hairline border for glass panels. Slightly stronger than the
  /// surface hairline: over artwork the border carries the glass read.
  static const Color glassBorder = Color(0x2EFFFFFF); // white 18%
  static const Color glassBorderStrong = Color(0x47FFFFFF); // white 28%

  /// The soft shadow a glass panel casts on the canvas. Plain black —
  /// never a coloured halo.
  static List<BoxShadow> glassShadow({double blur = 18, double y = 8}) => [
    BoxShadow(
      color: Colors.black.withValues(alpha: 0.38),
      blurRadius: blur,
      offset: Offset(0, y),
    ),
  ];

  /// Neutral black scrim for text legibility over artwork: transparent
  /// to near-black. Monochrome by construction.
  static const LinearGradient legibilityScrim = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Colors.transparent, Colors.black87],
    stops: [0.0, 1.0],
  );

  /// Hero bottom scrim: artwork melts into the canvas colour so the
  /// first rail below the hero sits on the same ground. The last stop
  /// is exactly [background].
  static const LinearGradient heroBottomScrim = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [
      Colors.transparent,
      Color(0x590A1219), // canvas 35%
      Color(0xCC0A1219), // canvas 80%
      background,
    ],
    stops: [0.0, 0.45, 0.78, 1.0],
  );

  /// Hero left scrim: the title block is grouped left (poster layout),
  /// so the left edge darkens toward the canvas while the right side
  /// of the artwork stays bright.
  static const LinearGradient heroLeftScrim = LinearGradient(
    begin: Alignment.centerLeft,
    end: Alignment.centerRight,
    colors: [Color(0xB30A1219), Color(0x400A1219), Colors.transparent],
    stops: [0.0, 0.45, 0.85],
  );

  /// Hero top scrim: just enough shade for the branding and glass
  /// pills to read over bright artwork.
  static const LinearGradient heroTopScrim = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0x730A1219), Colors.transparent],
    stops: [0.0, 1.0],
  );

  // ── Radii ───────────────────────────────────────────────────────────
  /// One card language: poster cards 18 dp, small cards 14 dp, panels
  /// 24 dp, controls 12 dp, chips 10 dp, pills fully round.
  static const double radiusCard = 18;
  static const double radiusCardSmall = 14;
  static const double radiusPanel = 24;
  static const double radiusControl = 12;
  static const double radiusPill = 999;
  static const double radiusChip = 10;

  static const BorderRadius cardRadius = BorderRadius.all(
    Radius.circular(radiusCard),
  );
  static const BorderRadius cardSmallRadius = BorderRadius.all(
    Radius.circular(radiusCardSmall),
  );
  static const BorderRadius panelRadius = BorderRadius.all(
    Radius.circular(radiusPanel),
  );
  static const BorderRadius pillRadius = BorderRadius.all(
    Radius.circular(radiusPill),
  );

  // ── Spacing (4 dp base scale) ───────────────────────────────────────
  static const double space2 = 4;
  static const double space4 = 8;
  static const double space6 = 12;
  static const double space8 = 16;
  static const double space10 = 20;
  static const double space12 = 24;
  static const double space16 = 32;
  static const double space20 = 40;
  static const double space24 = 48;

  /// Horizontal page inset (phone) and rail inset (widescreen), matching
  /// [LayoutConstants] so existing layout code stays in rhythm.
  static const double pageInset = 16;
  static const double railInset = 24;

  /// Gap between sections on a screen.
  static const double sectionGap = 28;

  /// Gap between cards in a horizontal rail.
  static const double railGap = 12;
  static const double railGapLarge = 16;

  // ── Poster cards ────────────────────────────────────────────────────
  /// Card widths for the cinematic poster card, aligned with the rail
  /// extents `MediaHorizontalList` lays out (130/200 phone, 200/300
  /// large) so the card exactly fills its slot.
  static const double posterWidthPhone = 130;
  static const double posterWidthLarge = 200;
  static const double backdropWidthPhone = 200;
  static const double backdropWidthLarge = 300;

  /// Focus / hover lift. TV gets a slightly larger lift (the card is
  /// the whole focus affordance from a sofa); touch gets the smaller
  /// one. Directional-focus scale is opt-in per card — see
  /// `CardsWrapper.scaleOnDirectionalFocus`.
  static const double focusScaleTv = 1.05;
  static const double focusScaleTouch = 1.04;

  /// Press feedback: a small dip below 1.0, never a bounce.
  static const double pressScale = 0.97;

  // ── Type scale (Outfit, bundled) ────────────────────────────────────
  /// The hero title is the biggest type in the app (poster: the title
  /// is set like a movie one-sheet). Phone and large-screen sizes are
  /// separate tokens; callers pick by form factor and must let the
  /// text wrap/ellipsize rather than fixing a height around it.
  static const double heroTitleSize = 42;
  static const double heroTitleSizeLarge = 60;

  /// Brand wordmark typeface (the 'YumeFlix' name only): Sora, a
  /// premium geometric sans, bundled ExtraBold/Bold under SIL OFL
  /// (assets/fonts/Sora-OFL.txt). Distinct from the Outfit UI ramp so
  /// the name reads as a logo, not a heading. Never use for body/UI.
  static const String brandFontFamily = 'Sora';
  static const double brandSize = 28;
  static const double brandSizeLarge = 32;
  static const double displaySize = 40;
  static const double headlineSize = 26;
  static const double sectionTitleSize = 22;
  static const double sectionTitleSizeLarge = 26;
  static const double titleSize = 16;
  static const double bodySize = 15;
  static const double captionSize = 12;
  static const double overlineSize = 11;

  /// Letter-spacing for the small-caps section overlines and chip labels.
  static const double overlineTracking = 1.2;

  // ── Motion ──────────────────────────────────────────────────────────
  /// One motion language, approximated with curves (no new deps):
  /// entrances are scale+fade+rise on [curveEntrance] over
  /// [entranceDuration]; state changes use the M3-emphasized-like
  /// [curveEmphasized]; focus/press lifts use the spring-like
  /// [curveSpring] with a whisper of overshoot. Nothing animates a
  /// blur sigma, ever.
  static const Curve curveEntrance = Curves.easeOutCubic;
  static const Curve curveEmphasized = Cubic(0.2, 0.0, 0.0, 1.0);
  static const Curve curveSpring = Cubic(0.34, 1.25, 0.64, 1.0);

  static const Duration durationFast = Duration(milliseconds: 150);
  static const Duration durationMedium = Duration(milliseconds: 280);
  static const Duration durationSlow = Duration(milliseconds: 400);

  /// Staggered entrance: each rail item waits [staggerStep] longer than
  /// the previous one, capped at [staggerMaxItems] so a long rail does
  /// not keep animating after the user has scrolled past it.
  static const Duration staggerStep = Duration(milliseconds: 40);
  static const int staggerMaxItems = 8;
  static const Duration entranceDuration = Duration(milliseconds: 380);

  /// Hero carousel: how long a slide holds before auto-advancing, and
  /// how long the crossfade between slides takes. Auto-advance pauses
  /// on focus, pointer interaction and when scrolled off screen.
  static const Duration heroHoldDuration = Duration(milliseconds: 5500);
  static const Duration heroCrossfadeDuration = Duration(milliseconds: 650);

  /// Fan centre-card idle float: one slow breath up/down. Transform
  /// only, a few dp, paused by reduce-motion (callers gate it).
  static const Duration fanFloatDuration = Duration(milliseconds: 2600);
  static const double fanFloatAmplitude = 3.5;
}
