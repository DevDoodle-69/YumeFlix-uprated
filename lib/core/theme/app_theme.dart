import 'package:flutter/foundation.dart'
    show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle, rootBundle;

import '../../shared/focus/app_focus.dart';
import 'design_tokens.dart';

class AppTheme {
  /// The bundled application type family.
  ///
  /// The whole ramp used to come from the google_fonts package, which
  /// downloads the .ttf from fonts.gstatic.com on first launch: with no
  /// network the app rendered in a fallback face, and every first launch
  /// reached out to a third-party server before the user had done anything.
  /// The six weights the app uses are now declared in pubspec.yaml under
  /// `fonts:`.
  static const String fontFamily = 'Outfit';

  /// Fonts that ship as bundle assets are not registered with Flutter's
  /// licence registry the way a package's LICENSE file is, so the SIL Open
  /// Font License text that travels with Outfit is registered here. The
  /// package it replaced did the equivalent at runtime; the in-app licence
  /// page keeps showing the entry without it.
  static bool _fontLicenceRegistered = false;

  static void _registerFontLicence() {
    if (_fontLicenceRegistered) return;
    _fontLicenceRegistered = true;
    LicenseRegistry.addLicense(() async* {
      yield LicenseEntryWithLineBreaks(const <String>[
        fontFamily,
      ], await rootBundle.loadString('assets/fonts/OFL.txt'));
      yield LicenseEntryWithLineBreaks(const <String>[
        'Sora',
      ], await rootBundle.loadString('assets/fonts/Sora-OFL.txt'));
    });
  }

  // 3.0 colours: deep charcoal-navy canvas, white/grey text, and one
  // restrained muted sage-green accent (see [YumeDesign]).
  static const Color background = YumeDesign.background;
  static const Color surface = YumeDesign.surface;
  static const Color surfaceHighlight = YumeDesign.surfaceRaised;
  static const Color primary = YumeDesign.accent;
  static const Color primaryVariant = YumeDesign.accent;
  static const Color secondary = YumeDesign.accent;
  static const Color error = Color(0xFFEF4444);
  static const Color onSurface = YumeDesign.textPrimary;
  static const Color textSecondary = YumeDesign.textSecondary;

  // Light Theme Colors
  static const Color lightBackground = Color(
    0xFFF1ECE3,
  ); // warm canvas, deep enough for white cards/posters to read
  static const Color lightSurface = Color(0xFFFFFFFF); // surfaceContainerLowest
  static const Color lightSurfaceHighlight = Color(
    0xFFE3DACB,
  ); // surfaceContainerHigh
  static const Color lightTextPrimary = Color(0xFF1C1814); // onSurface
  static const Color lightTextSecondary = Color(0xFF544C44); // onSurfaceVariant
  static const Color lightCoral = Color(0xFF3F6B47); // Muted sage green

  /// Status/navigation bar icon brightness for [brightness]: dark icons
  /// on the light (cream) canvas, light icons on the dark canvas.
  ///
  /// Nothing set this before 3.0.2's Undroid pass, so Android kept its
  /// default white status icons — invisible on the light theme's cream
  /// background wherever a screen has no [AppBar] of its own (home).
  /// Both [AppBarTheme]s below carry this, which covers every screen
  /// with an app bar; a screen without one (home's overlay top bar)
  /// must wrap itself in an `AnnotatedRegion` carrying
  /// `AppTheme.systemOverlayStyleFor(Theme.of(context).brightness)`.
  /// Note the naming trap: [SystemUiOverlayStyle.dark] means *dark
  /// icons*, for light backgrounds.
  static SystemUiOverlayStyle systemOverlayStyleFor(Brightness brightness) =>
      (brightness == Brightness.dark
              ? SystemUiOverlayStyle.light
              : SystemUiOverlayStyle.dark)
          .copyWith(
            statusBarColor: Colors.transparent,
            systemNavigationBarColor: Colors.transparent,
          );

  /// Status-bar icons for a screen whose top edge is sometimes hero
  /// artwork and sometimes plain canvas (home): light icons while
  /// artwork is actually behind the status bar — in *both* themes,
  /// because the hero's top shade is dark even on the light canvas —
  /// and the theme's own icons once scrolled past the hero or when
  /// there is no hero at all. Dark theme is unchanged either way
  /// (light icons on both backdrops). The light theme used to keep
  /// its dark icons over the dark hero gradient, where they were
  /// barely visible at the top of home.
  static SystemUiOverlayStyle systemOverlayStyleForBackdrop(
    Brightness brightness, {
    required bool overHeroArtwork,
  }) => overHeroArtwork
      ? SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: Colors.transparent,
        )
      : systemOverlayStyleFor(brightness);

  /// Whether a top bar at scroll [offset] sits over actual hero
  /// artwork. [hasHeroContent] is the load-bearing half: the old
  /// scroll-only check (`offset < heroHeight - 96`, initialised true
  /// and only updated on scroll) treated an empty/no-hero home — no
  /// artwork, plain cream canvas, nothing to scroll — as "over hero"
  /// forever, so the white wordmark vanished on the light canvas.
  /// No hero content means never over hero, at any offset.
  static bool topBarOverHeroArtwork({
    required bool hasHeroContent,
    required double offset,
    required double heroHeight,
  }) => hasHeroContent && heroHeight > 96 && offset < heroHeight - 96;

  /// Wordmark colour for what is actually behind it: white only over
  /// hero artwork, the theme's on-surface colour over plain canvas or
  /// scrolled content. Dark theme is unchanged in practice (its
  /// on-surface is near-white either way).
  static Color wordmarkColor(
    ColorScheme colorScheme, {
    required bool overHeroArtwork,
  }) => overHeroArtwork ? Colors.white : colorScheme.onSurface;

  /// 3.0 page transition: fade + a short rise + a settle-scale on the
  /// emphasized curve. One language for every route, no platform
  /// default slide-from-the-edge. Reduce-motion is honoured by the
  /// framework: [PageRoute] collapses the duration when the platform
  /// asks for it, and the transforms below are all identity at rest.
  static const PageTransitionsTheme pageTransitionsTheme = PageTransitionsTheme(
    builders: {
      TargetPlatform.android: _YumePageTransitionsBuilder(),
      TargetPlatform.iOS: _YumePageTransitionsBuilder(),
      TargetPlatform.macOS: _YumePageTransitionsBuilder(),
      TargetPlatform.windows: _YumePageTransitionsBuilder(),
      TargetPlatform.linux: _YumePageTransitionsBuilder(),
      TargetPlatform.fuchsia: _YumePageTransitionsBuilder(),
    },
  );

  static SnackBarThemeData snackBarThemeFor(ColorScheme colorScheme) {
    final isDark = colorScheme.brightness == Brightness.dark;
    return SnackBarThemeData(
      backgroundColor: isDark ? surface : colorScheme.surfaceContainerHigh,
      contentTextStyle: TextStyle(
        color: isDark ? onSurface : colorScheme.onSurface,
      ),
      actionTextColor: colorScheme.primary,
    );
  }

  /// Every Material control's focus indicator, in one place.
  ///
  /// Before this existed, a [FilledButton] in this app had no focus state that
  /// could be seen at all: Material 3 answers focus with an overlay of about
  /// a tenth of the foreground colour, which on an accent-filled pill is
  /// invisible on a phone and simply not there from a sofa. On a television
  /// that is not a cosmetic problem - a fresh install sends the viewer to
  /// Extensions -> Repositories -> Add Repository, and with nothing on screen
  /// telling them which button the remote is pointing at, the app reads as
  /// locked. This is the fix for that, and because it is a theme every button,
  /// tab and list row in the app gets it without being touched.
  ///
  /// Material only resolves [WidgetState.focused] for a node that actually
  /// holds focus, and neither an [InkWell] tap nor a mouse click moves focus,
  /// so nothing here can fire for a touch. The custom affordances that are not
  /// Material controls go through [FocusVisibility] instead - see
  /// `shared/focus/app_focus.dart`.
  /// One button geometry for the whole app (Settings audit): label —
  /// and the icon+label group on `.icon` buttons — centred in the
  /// button, balanced 20/12 padding, and a consistent 48 dp minimum
  /// height/width so dialog actions, settings actions and sheet
  /// buttons all line up and meet the touch-target floor. A
  /// `styleFrom` at a call site still wins where it deliberately
  /// differs; it merges over this rather than replacing it.
  static ButtonStyle _buttonGeometry(ColorScheme cs, {BorderSide? unfocused}) =>
      ButtonStyle(
        side: AppFocus.buttonSide(cs, unfocused: unfocused),
        alignment: Alignment.center,
        minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        ),
        tapTargetSize: MaterialTapTargetSize.padded,
      );

  static FilledButtonThemeData _filledButtonTheme(ColorScheme cs) =>
      FilledButtonThemeData(style: _buttonGeometry(cs));

  static ElevatedButtonThemeData _elevatedButtonTheme(ColorScheme cs) =>
      ElevatedButtonThemeData(style: _buttonGeometry(cs));

  static TextButtonThemeData _textButtonTheme(ColorScheme cs) =>
      TextButtonThemeData(style: _buttonGeometry(cs));

  /// An outlined button already wears a border, so its resolver has to hand
  /// back that border in every state but focused.
  static OutlinedButtonThemeData _outlinedButtonTheme(ColorScheme cs) =>
      OutlinedButtonThemeData(
        style: _buttonGeometry(cs, unfocused: BorderSide(color: cs.outline)),
      );

  static IconButtonThemeData _iconButtonTheme(ColorScheme cs) =>
      IconButtonThemeData(
        style: ButtonStyle(
          side: AppFocus.buttonSide(cs),
          alignment: Alignment.center,
          minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
          padding: const WidgetStatePropertyAll(EdgeInsets.all(12)),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
      );

  /// Tabs and segmented buttons are ink responses rather than shaped buttons,
  /// so they take the wash instead of the ring.
  static TabBarThemeData _tabBarTheme(ColorScheme cs) =>
      TabBarThemeData(overlayColor: AppFocus.overlay(cs));

  static ThemeData createDarkTheme(
    ColorScheme? dynamicScheme, {
    // Accepted for call-site compatibility and intentionally ignored:
    // the canvas is never tinted with artwork colour. It is always the
    // single charcoal-navy [YumeDesign.background] and the only accent
    // is the muted sage green in [YumeDesign.accent].
    Color? accent,
  }) {
    _registerFontLicence();
    // A dynamic (Material You) scheme is neutralised the same way: its
    // seed colour never reaches the canvas or the accent.
    var colorScheme =
        dynamicScheme ??
        ColorScheme.fromSeed(
          seedColor: YumeDesign.accent,
          brightness: Brightness.dark,
          surface: YumeDesign.background,
        );

    const appBackground = background;
    const appSurface = surface;
    const appHighlight = surfaceHighlight;

    colorScheme = colorScheme.copyWith(
      surface: appBackground,
      surfaceContainerLowest: background,
      surfaceContainerLow: surface,
      surfaceContainer: surface,
      surfaceContainerHigh: surfaceHighlight,
      surfaceContainerHighest: YumeDesign.surfaceHighest,
      primary: YumeDesign.accentFill,
      // Near-black on the muted green: white on this fill fails AA at
      // button-label sizes, the canvas colour clears it easily.
      onPrimary: YumeDesign.background,
      primaryContainer: YumeDesign.accentContainer,
      onPrimaryContainer: YumeDesign.accentLight,
      secondary: YumeDesign.accent,
      secondaryContainer: YumeDesign.surfaceRaised,
      onSecondaryContainer: YumeDesign.textPrimary,
      tertiary: YumeDesign.accent,
      onSurface: YumeDesign.textPrimary,
      onSurfaceVariant: YumeDesign.textSecondary,
      outline: YumeDesign.hairlineStrong,
      outlineVariant: YumeDesign.hairline,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      fontFamily: fontFamily,
      pageTransitionsTheme: pageTransitionsTheme,
      scaffoldBackgroundColor: appBackground,
      // Dialog Theme — 3.0: restrained neutral radius.
      dialogTheme: const DialogThemeData(
        backgroundColor: appSurface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: YumeDesign.panelRadius),
        titleTextStyle: TextStyle(
          fontFamily: fontFamily,
          fontSize: 20,
          fontWeight: FontWeight.w600,
          color: Color(0xFFF9FAFB),
        ),
      ),

      // Bottom Sheet Theme — 3.0: restrained neutral radius.
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: appSurface,
        surfaceTintColor: Colors.transparent,
        modalBackgroundColor: appSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(YumeDesign.radiusPanel),
          ),
        ),
      ),

      // Card Theme — 3.0: one neutral card radius.
      cardTheme: const CardThemeData(
        color: appSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        shape: RoundedRectangleBorder(borderRadius: YumeDesign.cardRadius),
      ),

      // Material 3 Color Scheme
      colorScheme: colorScheme,

      // Typography — type scale (see YumeDesign): tighter display,
      // bolder section titles, same Outfit family.
      textTheme: ThemeData.dark().textTheme
          .apply(fontFamily: fontFamily)
          .copyWith(
            displayLarge: const TextStyle(
              fontFamily: fontFamily,
              fontSize: YumeDesign.displaySize,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
              color: YumeDesign.textPrimary,
            ),
            displayMedium: const TextStyle(
              fontFamily: fontFamily,
              fontSize: 32,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
              color: YumeDesign.textPrimary,
            ),
            displaySmall: const TextStyle(
              fontFamily: fontFamily,
              fontSize: 28,
              fontWeight: FontWeight.w800,
              color: YumeDesign.textPrimary,
            ),
            headlineLarge: const TextStyle(
              fontFamily: fontFamily,
              fontSize: 30,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
              color: YumeDesign.textPrimary,
            ),
            headlineMedium: const TextStyle(
              fontFamily: fontFamily,
              fontSize: YumeDesign.headlineSize,
              fontWeight: FontWeight.w700,
              color: YumeDesign.textPrimary,
            ),
            titleLarge: const TextStyle(
              fontFamily: fontFamily,
              fontSize: YumeDesign.sectionTitleSize,
              fontWeight: FontWeight.w700,
              color: YumeDesign.textPrimary,
            ),
            titleMedium: const TextStyle(
              fontFamily: fontFamily,
              fontSize: YumeDesign.titleSize,
              fontWeight: FontWeight.w600,
              color: YumeDesign.textPrimary,
            ),
            bodyLarge: const TextStyle(
              fontFamily: fontFamily,
              fontSize: YumeDesign.titleSize,
              color: YumeDesign.textPrimary,
            ),
            bodyMedium: const TextStyle(
              fontFamily: fontFamily,
              fontSize: 14,
              color: YumeDesign.textSecondary,
            ),
            // WCAG AA (4.5:1) for 12 sp body text, which is the settings
            // subtitle stating the current value of every setting. The old
            // 0xFF6B7280 measured 4.34:1 on the pure-black scaffold and only
            // 3.65:1 on the 0xFF18181F dialog and bottom sheet; this is the
            // same slate lifted 15% and clears both (5.51:1 and 4.63:1).
            bodySmall: const TextStyle(
              fontFamily: fontFamily,
              fontSize: 12,
              color: YumeDesign.textMuted,
            ),
            labelLarge: const TextStyle(
              fontFamily: fontFamily,
              fontSize: 14,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.1,
              color: Color(0xFFF9FAFB),
            ),
            labelSmall: const TextStyle(
              fontFamily: fontFamily,
              fontSize: YumeDesign.overlineSize,
              fontWeight: FontWeight.w700,
              letterSpacing: YumeDesign.overlineTracking,
              color: YumeDesign.textSecondary,
            ),
          ),

      // AppBar
      appBarTheme: AppBarTheme(
        backgroundColor: appBackground,
        elevation: 0,
        centerTitle: false,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        systemOverlayStyle: systemOverlayStyleFor(Brightness.dark),
      ),

      // Bottom Navigation
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: appSurface,
        selectedItemColor: colorScheme.primary,
        unselectedItemColor: colorScheme.onSurfaceVariant,
        type: BottomNavigationBarType.fixed,
        elevation: 0,
        showSelectedLabels: false,
        showUnselectedLabels: false,
        landscapeLayout: BottomNavigationBarLandscapeLayout.spread,
      ),

      // Keep SnackBars visually consistent with the dark application instead
      // of Material's default inverse (light) surface.
      snackBarTheme: snackBarThemeFor(colorScheme),

      // Input Decoration — 3.0: restrained 12 dp radius, hairline border.
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: appSurface,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(YumeDesign.radiusControl),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(YumeDesign.radiusControl),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(YumeDesign.radiusControl),
          borderSide: BorderSide(color: colorScheme.primary, width: 2),
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 20,
          vertical: 16,
        ),
      ),

      // Chip Theme — 3.0: one pill language for filter chips.
      chipTheme: ChipThemeData(
        backgroundColor: appSurface,
        disabledColor: colorScheme.onSurface.withValues(alpha: 0.12),
        selectedColor: colorScheme.primary.withValues(alpha: 0.22),
        secondarySelectedColor: colorScheme.primary.withValues(alpha: 0.22),
        labelStyle: const TextStyle(
          color: YumeDesign.textPrimary,
          fontWeight: FontWeight.w600,
        ),
        secondaryLabelStyle: TextStyle(color: colorScheme.primary),
        checkmarkColor: colorScheme.primary,
        shape: RoundedRectangleBorder(
          borderRadius: YumeDesign.pillRadius,
          side: BorderSide(
            color: colorScheme.onSurface.withValues(alpha: 0.12),
          ),
        ),
      ),

      dividerColor: appHighlight,
      dividerTheme: const DividerThemeData(
        thickness: 1,
        space: 1,
        color: appHighlight,
      ),

      // One focus indicator for every Material control. See
      // [_filledButtonTheme] for why this is a theme and not a widget.
      filledButtonTheme: _filledButtonTheme(colorScheme),
      elevatedButtonTheme: _elevatedButtonTheme(colorScheme),
      textButtonTheme: _textButtonTheme(colorScheme),
      outlinedButtonTheme: _outlinedButtonTheme(colorScheme),
      iconButtonTheme: _iconButtonTheme(colorScheme),
      tabBarTheme: _tabBarTheme(colorScheme),
      // Every bare [InkWell] and [ListTile] in the app reads this one, so a
      // row that is not a button still shows where the remote is.
      focusColor: colorScheme.onSurface.withValues(alpha: 0.16),

      // Switch Theme
      switchTheme: SwitchThemeData(
        thumbIcon: WidgetStateProperty.resolveWith<Icon?>((states) {
          if (states.contains(WidgetState.focused) ||
              states.contains(WidgetState.hovered)) {
            if (states.contains(WidgetState.selected)) {
              return const Icon(Icons.check_rounded, size: 14);
            } else {
              return const Icon(Icons.close_rounded, size: 14);
            }
          }
          return null;
        }),
      ),
    );
  }

  static ThemeData createLightTheme(
    ColorScheme? dynamicScheme, {
    // Accepted for call-site compatibility and intentionally ignored:
    // the light theme is never tinted with artwork colour either.
    Color? accent,
  }) {
    _registerFontLicence();
    final colorScheme = const ColorScheme.light(
      primary: Color(0xFF3F6B47),
      onPrimary: Colors.white,
      primaryContainer: Color(0xFFDCE8DD),
      onPrimaryContainer: Color(0xFF16241A),
      secondary: Color(0xFF3F6B47),
      onSecondary: Colors.white,
      secondaryContainer: lightSurfaceHighlight,
      onSecondaryContainer: Color(0xFF16241A),
      tertiary: Color(0xFF3F6B47),
      onTertiary: Colors.white,
      tertiaryContainer: Color(0xFFDDE3E8),
      onTertiaryContainer: Color(0xFF16241A),
      surface: lightBackground,
      onSurface: lightTextPrimary,
      onSurfaceVariant: lightTextSecondary,
      outline: Color(0xFFB3A186), // Warm sand outline
      outlineVariant: Color(0xFFCBBC9F), // Soft warm tan outlineVariant
      error: Color(0xFFBA1A1A),
      onError: Colors.white,
      surfaceContainerLowest: lightSurface,
      surfaceContainerLow: Color(0xFFFAF7F1),
      surfaceContainer: Color(0xFFECE5D8),
      surfaceContainerHigh: lightSurfaceHighlight,
      surfaceContainerHighest: Color(0xFFDCD0BB),
    ).copyWith(primary: const Color(0xFF3F6B47), onPrimary: Colors.white);

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      fontFamily: fontFamily,
      pageTransitionsTheme: pageTransitionsTheme,
      scaffoldBackgroundColor: colorScheme.surface,

      // Dialog Theme
      dialogTheme: DialogThemeData(
        backgroundColor: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          fontFamily: fontFamily,
          fontSize: 20,
          fontWeight: FontWeight.w600,
          color: colorScheme.onSurface,
        ),
      ),

      // Bottom Sheet Theme
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        modalBackgroundColor: colorScheme.surface,
      ),

      // Card Theme
      cardTheme: CardThemeData(
        color: colorScheme.surfaceContainerLowest,
        surfaceTintColor: Colors.transparent,
        elevation: 1,
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        shape: const RoundedRectangleBorder(
          borderRadius: YumeDesign.cardRadius,
        ),
      ),

      // Material 3 Color Scheme
      colorScheme: colorScheme,

      // Typography
      textTheme: ThemeData.light().textTheme
          .apply(fontFamily: fontFamily)
          .copyWith(
            displayLarge: TextStyle(
              fontFamily: fontFamily,
              fontSize: 32,
              fontWeight: FontWeight.bold,
              color: colorScheme.onSurface,
            ),
            headlineMedium: TextStyle(
              fontFamily: fontFamily,
              fontSize: 24,
              fontWeight: FontWeight.w600,
              color: colorScheme.onSurface,
            ),
            titleLarge: TextStyle(
              fontFamily: fontFamily,
              fontSize: 20,
              fontWeight: FontWeight.w600,
              color: colorScheme.onSurface,
            ),
            bodyLarge: TextStyle(
              fontFamily: fontFamily,
              fontSize: 16,
              color: colorScheme.onSurface,
            ),
            bodyMedium: TextStyle(
              fontFamily: fontFamily,
              fontSize: 14,
              color: colorScheme.onSurfaceVariant,
            ),
            // Full-strength onSurfaceVariant, not 80% of it: the alpha
            // blended 0xFF5C5C5C down to 0xFF7B7A79 on the 0xFFF5F1EC
            // scaffold, which is 3.81:1 and fails WCAG AA. Undimmed it is
            // 5.95:1 on the scaffold and 4.80:1 on the darkest container.
            bodySmall: TextStyle(
              fontFamily: fontFamily,
              fontSize: 12,
              color: colorScheme.onSurfaceVariant,
            ),
          ),

      // AppBar
      appBarTheme: AppBarTheme(
        backgroundColor: colorScheme.surface,
        elevation: 0,
        centerTitle: false,
        scrolledUnderElevation: 0,
        systemOverlayStyle: systemOverlayStyleFor(Brightness.light),
        iconTheme: IconThemeData(color: colorScheme.onSurface),
        titleTextStyle: TextStyle(
          color: colorScheme.onSurface,
          fontSize: 20,
          fontWeight: FontWeight.w600,
          fontFamily: fontFamily,
        ),
      ),

      // Bottom Navigation
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: colorScheme.surface,
        selectedItemColor: colorScheme.primary,
        unselectedItemColor: colorScheme.onSurfaceVariant,
        type: BottomNavigationBarType.fixed,
        elevation: 8,
        showSelectedLabels: false,
        showUnselectedLabels: false,
      ),

      // Input Decoration
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colorScheme.surfaceContainerHigh,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(YumeDesign.radiusControl),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(YumeDesign.radiusControl),
          borderSide: BorderSide(color: colorScheme.primary, width: 1.5),
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
      ),

      // Chip Theme
      chipTheme: ChipThemeData(
        backgroundColor: colorScheme.surfaceContainerHigh,
        disabledColor: colorScheme.onSurface.withValues(alpha: 0.12),
        selectedColor: colorScheme.primary.withValues(alpha: 0.15),
        secondarySelectedColor: colorScheme.primary.withValues(alpha: 0.15),
        labelStyle: TextStyle(color: colorScheme.onSurface),
        secondaryLabelStyle: TextStyle(color: colorScheme.primary),
        checkmarkColor: colorScheme.primary,
        shape: const RoundedRectangleBorder(
          borderRadius: YumeDesign.pillRadius,
          side: BorderSide.none,
        ),
      ),

      // Switch Theme
      switchTheme: SwitchThemeData(
        thumbIcon: WidgetStateProperty.resolveWith<Icon?>((states) {
          if (states.contains(WidgetState.focused) ||
              states.contains(WidgetState.hovered)) {
            if (states.contains(WidgetState.selected)) {
              return const Icon(Icons.check_rounded, size: 14);
            } else {
              return const Icon(Icons.close_rounded, size: 14);
            }
          }
          return null;
        }),
      ),

      // Slider Theme
      sliderTheme: SliderThemeData(
        activeTrackColor: colorScheme.primary,
        inactiveTrackColor: colorScheme.primary.withValues(alpha: 0.24),
        thumbColor: colorScheme.primary,
        overlayColor: colorScheme.primary.withValues(alpha: 0.12),
      ),

      // Floating Action Button Theme
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: colorScheme.primary,
        foregroundColor: colorScheme.onPrimary,
      ),

      // SnackBar Theme
      snackBarTheme: snackBarThemeFor(colorScheme),

      // Ripple / Splash / Highlights
      splashColor: colorScheme.primary.withValues(alpha: 0.1),
      hoverColor: colorScheme.primary.withValues(alpha: 0.04),
      highlightColor: colorScheme.primary.withValues(alpha: 0.05),

      // Selection Text Theme
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: colorScheme.primary,
        selectionColor: colorScheme.primary.withValues(alpha: 0.3),
        selectionHandleColor: colorScheme.primary,
      ),

      dividerColor: colorScheme.outlineVariant,
      dividerTheme: DividerThemeData(
        thickness: 1,
        space: 1,
        color: colorScheme.outlineVariant,
      ),

      // The same focus indicator as the dark theme; the ring colour comes
      // from the scheme, so it is near-black here and near-white there.
      filledButtonTheme: _filledButtonTheme(colorScheme),
      elevatedButtonTheme: _elevatedButtonTheme(colorScheme),
      textButtonTheme: _textButtonTheme(colorScheme),
      outlinedButtonTheme: _outlinedButtonTheme(colorScheme),
      iconButtonTheme: _iconButtonTheme(colorScheme),
      tabBarTheme: _tabBarTheme(colorScheme),
      // Every bare [InkWell] and [ListTile] in the app reads this one, so a
      // row that is not a button still shows where the remote is.
      focusColor: colorScheme.onSurface.withValues(alpha: 0.16),
    );
  }
}

/// Fade + rise + settle-scale, driven by the route animation.
/// Approximates M3 Expressive spatial motion with a curve; no new
/// dependencies and no blur anywhere near a route transition.
class _YumePageTransitionsBuilder extends PageTransitionsBuilder {
  const _YumePageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: YumeDesign.curveEmphasized,
      reverseCurve: YumeDesign.curveEmphasized.flipped,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.025),
          end: Offset.zero,
        ).animate(curved),
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.985, end: 1.0).animate(curved),
          child: child,
        ),
      ),
    );
  }
}
