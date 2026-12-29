import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/app_flavor.dart';
import '../../../core/providers/locale_provider.dart';
import '../../../core/router/app_router.dart';
import '../../../core/theme/design_tokens.dart';
import '../../../core/theme/theme_provider.dart';
import '../../../core/utils/layout_constants.dart';
import '../../../shared/widgets/custom_bottom_nav.dart';
import '../../../shared/widgets/section_header.dart';

import 'package:yumeflix/l10n/generated/app_localizations.dart';

import 'app_version_provider.dart';
import 'cache_provider.dart';
import 'full_screen_mode_provider.dart';
import 'general_settings_provider.dart';
import 'widgets/curation_settings_tiles.dart';
import 'widgets/preferred_audio_language_tile.dart';
import 'widgets/settings_dialogs.dart';
import 'widgets/settings_widgets.dart';

/// Settings, grouped by what the viewer is trying to change rather than by
/// which provider happens to own the value (3.0.1):
///
///  1. Playback & Video Quality — the player screen (quality, decoding,
///     gestures, controls).
///  2. Subtitles & Audio — preferred audio language, subtitle/tracking
///     accounts, network & downloads (the account screen).
///  3. Appearance & Interface — theme (inline segmented pills), language,
///     home screen, title position, desktop full-screen.
///  4. Cache & Storage — cache size/clear, watch-history recording, resets.
///  5. Sources & Extensions — providers, Nuvio plugins, Stremio add-ons.
///  6. About — version, developer options.
///
/// Every row is a [SettingsTile] inside a glass [SettingsGroup] card, in
/// reading order, so D-pad traversal walks the page top to bottom with no
/// traps. Persisted preference keys are unchanged from 3.0.0.
class SettingsScreen extends ConsumerStatefulWidget {
  final String? initialCategory;
  const SettingsScreen({super.key, this.initialCategory});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final themeMode = ref.watch(appThemeModeProvider);
    final generalSettings = ref.watch(generalSettingsProvider);

    final groups = <Widget>[
      if (kTvOnly) ...[
        SettingsGroup(
          title: 'Sources',
          description: 'Where streams come from',
          children: [
            SettingsTile(
              icon: Icons.extension_rounded,
              title: 'Extensions & Repositories',
              subtitle: 'Install and manage providers',
              onTap: () => const ExtensionsRoute().go(context),
            ),
            const ExtensionPacksTile(),
          ],
        ),
        SettingsGroup(
          title: 'Playback',
          description: 'Player and stream quality',
          children: [
            SettingsTile(
              icon: Icons.play_circle_outline_rounded,
              title: l10n.player,
              subtitle: 'Quality, decoding and controls',
              onTap: () => const PlayerSettingsRoute().go(context),
            ),
            const DataSaverTile(),
          ],
        ),
        const SettingsGroup(
          title: 'Subtitles & Audio',
          description: 'Preferred languages',
          children: [
            PreferredAudioLanguageTile(),
            PreferredSubtitleLanguageTile(),
          ],
        ),
        _cacheGroup(context, ref, l10n, generalSettings),
        SettingsGroup(
          title: l10n.about,
          children: [
            SettingsTile(
              icon: Icons.info_outline_rounded,
              title: l10n.version,
              subtitle: ref
                  .watch(appVersionProvider)
                  .when(
                    data: (version) => version,
                    loading: () => l10n.calculating,
                    error: (_, _) => 'YumeFlix TV',
                  ),
              isLast: true,
              onTap: () {},
            ),
          ],
        ),
      ] else ...[
        SettingsGroup(
          title: 'Sources & Extensions',
          description: 'Where streams come from',
          children: [
            SettingsTile(
              icon: Icons.extension_rounded,
              title: 'Extensions & Repositories',
              subtitle: 'Install providers, add a repository (Add Repo)',
              onTap: () => const ExtensionsRoute().go(context),
            ),
            const ExtensionPacksTile(),
            SettingsTile(
              icon: Icons.hub_rounded,
              title: 'Nuvio Plugins',
              subtitle: 'Manage and configure Nuvio scrapers',
              onTap: () => const NuvioPluginsRoute().go(context),
            ),
            SettingsTile(
              icon: Icons.dashboard_customize_rounded,
              title: 'Stremio Add-ons',
              subtitle: 'Manage and discover installed add-ons',
              isLast: true,
              onTap: () => const AddonsRoute().go(context),
            ),
          ],
        ),
        SettingsGroup(
          title: 'Playback & Video Quality',
          description: 'Player, quality, decoding, gestures and controls',
          children: [
            SettingsTile(
              icon: Icons.play_circle_outline_rounded,
              title: l10n.player,
              subtitle: 'Default player, gestures, decoding & quality',
              onTap: () => const PlayerSettingsRoute().go(context),
            ),
            const DataSaverTile(),
          ],
        ),
        SettingsGroup(
          title: 'Subtitles & Audio',
          description: 'Audio language, subtitle services and tracking',
          children: [
            const PreferredAudioLanguageTile(),
            const PreferredSubtitleLanguageTile(),
            SettingsTile(
              icon: Icons.manage_accounts_rounded,
              title: '${l10n.accounts}, ${l10n.network} & ${l10n.downloads}',
              subtitle: 'Subtitles, tracking, network, DNS & downloads',
              isLast: true,
              onTap: () => const AccountSettingsRoute().go(context),
            ),
          ],
        ),
        const SettingsGroup(
          title: 'Notifications',
          description: 'New release alerts',
          children: [ReleaseNotificationsTile()],
        ),
        _appearanceGroup(context, ref, l10n, themeMode, generalSettings),
        _cacheGroup(context, ref, l10n, generalSettings),
        _aboutGroup(context, ref, l10n),
      ],
    ];

    final dark = Theme.of(context).brightness == Brightness.dark;
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      // Matches the gradient's top stop, so the app bar sits on the
      // same colour the body starts with.
      backgroundColor: dark
          ? YumeDesign.surfaceRaised
          : colors.surfaceContainerLow,
      appBar: AppBar(
        // Opaque, in the body's top gradient colour: a transparent
        // bar let half-clipped row text ('Factory Reset', 'add-ons')
        // stay readable right under the Settings title while
        // scrolling. Same colour the gradient starts with, so the
        // bar still reads as one surface with the body — it just
        // actually occludes what scrolls beneath it.
        backgroundColor: dark
            ? YumeDesign.surfaceRaised
            : colors.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        title: Text(
          l10n.settings,
          style: const TextStyle(
            fontSize: YumeDesign.headlineSize,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.3,
          ),
        ),
      ),
      body: DecoratedBox(
        // Neutral cinematic gradient, static: a whisper of raised
        // surface at the top settling into the canvas. No colour, no
        // glow, nothing animated.
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: dark
                ? const [
                    YumeDesign.surfaceRaised,
                    YumeDesign.background,
                    YumeDesign.background,
                  ]
                : [colors.surfaceContainerLow, colors.surface, colors.surface],
            stops: const [0, 0.38, 1],
          ),
        ),
        // No fade band under the app bar (3.4.8): the old 96 dp
        // opaque-plateau gradient painted a tall empty band and a
        // full-width seam over scrolled rows. The opaque AppBar alone
        // occludes rows; they glide cleanly under it.
        child: Stack(
          children: [
            Align(
              alignment: kTvOnly ? Alignment.topLeft : Alignment.center,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: kTvOnly ? double.infinity : 800),
                child: FocusTraversalGroup(
                  policy: ReadingOrderTraversalPolicy(),
                  child: ListView(
                    // The whole page is ~20 rows: keep every group built
                    // once built, so the staggered entrance runs once and
                    // scrolling back never replays it over live rows.
                    scrollCacheExtent: ScrollCacheExtent.pixels(kTvOnly ? 900 : 2600),
                    // Vertical only; SettingsGroup owns the horizontal
                    // inset. Bottom padding is dock-aware: inside the
                    // shell MediaQuery bottom padding already includes
                    // the dock's reserved height, so
                    // contentBottomPadding tracks the real dock top
                    // edge at any system inset; the 124 floor keeps
                    // clearance where there is no dock (TV/widescreen)
                    // or the injected padding is absent. (The old
                    // 124 + viewPadding double-counted the shell's
                    // injected inset.)
                    padding: EdgeInsets.fromLTRB(
                      0,
                      kTvOnly ? 72 : LayoutConstants.spacingSm,
                      kTvOnly ? LayoutConstants.tvOverscanHorizontal : 0,
                      kTvOnly
                          ? LayoutConstants.tvOverscanVertical
                          : CustomBottomNavBar.contentBottomPadding(context) >
                                124
                          ? CustomBottomNavBar.contentBottomPadding(context)
                          : 124,
                    ),
                    children: [
                      for (var i = 0; i < groups.length; i++) ...[
                        if (i > 0)
                          const SizedBox(height: YumeDesign.sectionGap),
                        StaggeredEntrance(index: i, child: groups[i]),
                      ],
                      if (!kTvOnly) ...[
                        const SizedBox(height: YumeDesign.sectionGap),
                        const _NovaFlixFooter(),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _appearanceGroup(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    ThemeMode themeMode,
    GeneralSettings generalSettings,
  ) {
    final fullScreenModeEnabled = ref.watch(fullScreenModeProvider);
    final showFullScreen = _supportsFullScreenMode(context);
    return SettingsGroup(
      title: 'Appearance & Interface',
      description: 'Theme, language and layout',
      children: [
        // Label on top, full-width segmented control below it, and no
        // dialog anywhere: the old row squeezed the label into a
        // ListTile trailing slot (vertical letter-by-letter text) and
        // still opened the Choose Theme dialog on tap.
        SettingsThemeTile(
          title: l10n.appTheme,
          subtitle: 'Appearance for the whole app',
          systemLabel: l10n.system,
          darkLabel: l10n.dark,
          lightLabel: l10n.light,
          selected: themeMode,
          onChanged: (mode) =>
              ref.read(appThemeModeProvider.notifier).setThemeMode(mode),
        ),
        SettingsTile(
          icon: Icons.translate_rounded,
          title: l10n.language,
          subtitle: l10n.languageName,
          onTap: () =>
              showLanguageDialog(context, ref, ref.read(localeProvider)),
        ),
        SettingsTile(
          icon: Icons.home_rounded,
          title: l10n.defaultHomeScreen,
          subtitle: getHomeScreenLabel(generalSettings.defaultHomeScreen, l10n),
          onTap: () => showDefaultHomeScreenDialog(
            context,
            ref,
            generalSettings.defaultHomeScreen,
          ),
        ),
        SettingsTile(
          icon: Icons.title_rounded,
          title: l10n.titlePosition,
          subtitle: getTitlePositionLabel(generalSettings.titlePosition, l10n),
          isLast: !showFullScreen,
          onTap: () => showTitlePositionDialog(
            context,
            ref,
            generalSettings.titlePosition,
          ),
        ),
        // Only shown where it means something. A phone, a tablet and a
        // television are already the size they are going to be; only a
        // desktop has a window that can change.
        if (showFullScreen)
          SettingsTile(
            icon: Icons.tv_rounded,
            title: l10n.fullScreenMode,
            subtitle: l10n.fullScreenModeSubtitle,
            isLast: true,
            trailing: Switch(
              value: fullScreenModeEnabled,
              onChanged: (val) =>
                  ref.read(fullScreenModeProvider.notifier).setEnabled(val),
            ),
            onTap: () => ref
                .read(fullScreenModeProvider.notifier)
                .setEnabled(!fullScreenModeEnabled),
          ),
      ],
    );
  }

  Widget _cacheGroup(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    GeneralSettings generalSettings,
  ) {
    return SettingsGroup(
      title: 'Cache & Storage',
      description: 'Cached images and video, history and resets',
      children: [
        if (!kIsWeb)
          SettingsTile(
            icon: Icons.cleaning_services_rounded,
            title: l10n.clearCache,
            subtitle: ref
                .watch(cacheSizeProvider)
                .when(
                  data: (bytes) =>
                      '${l10n.clearCacheSubtitle} • ${_formatBytes(bytes)}',
                  loading: () => l10n.calculating,
                  error: (_, _) => l10n.clearCacheSubtitle,
                ),
            onTap: () => showClearCacheDialog(context, ref),
          ),
        SettingsTile(
          icon: Icons.history_rounded,
          title: l10n.recordWatchHistory,
          subtitle: generalSettings.watchHistoryEnabled
              ? l10n.enabled
              : l10n.disabled,
          trailing: Switch(
            value: generalSettings.watchHistoryEnabled,
            onChanged: (val) => ref
                .read(generalSettingsProvider.notifier)
                .setWatchHistoryEnabled(val),
          ),
          onTap: () => ref
              .read(generalSettingsProvider.notifier)
              .setWatchHistoryEnabled(!generalSettings.watchHistoryEnabled),
        ),
        SettingsTile(
          icon: Icons.restore_rounded,
          title: l10n.resetDataKeepExtensions,
          subtitle: l10n.resetDataSubtitle,
          onTap: () => showResetDataDialog(context, ref),
        ),
        if (!kTvOnly)
          SettingsTile(
            icon: Icons.delete_forever_rounded,
            title: l10n.factoryReset,
            subtitle: l10n.factoryResetSubtitle,
            isLast: true,
            onTap: () => showFactoryResetDialog(context, ref),
          ),
      ],
    );
  }

  Widget _aboutGroup(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    return SettingsGroup(
      title: l10n.about,
      children: [
        SettingsTile(
          icon: Icons.info_outline_rounded,
          title: l10n.version,
          subtitle: ref
              .watch(appVersionProvider)
              .when(
                data: (version) => version,
                loading: () => l10n.calculating,
                error: (_, _) => 'YumeFlix',
              ),
          onTap: () {},
        ),
        SettingsTile(
          icon: Icons.developer_mode_rounded,
          title: l10n.developerOptions,
          subtitle: l10n.developerOptionsSubtitle,
          isLast: true,
          onTap: () => const DeveloperOptionsRoute().go(context),
        ),
      ],
    );
  }
}

class _NovaFlixFooter extends StatefulWidget {
  const _NovaFlixFooter();

  @override
  State<_NovaFlixFooter> createState() => _NovaFlixFooterState();
}

class _NovaFlixFooterState extends State<_NovaFlixFooter> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'settings-footer');
  bool _focused = false;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  void _open() => launchUrl(
    Uri.parse('https://www.instagram.com/me._.nzr'),
    mode: LaunchMode.externalApplication,
  );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    // The single footer in the app: plain centred text at the end of
    // Settings, never an overlay and never a button look. D-pad focus
    // shows a ring; OK/tap quietly opens the creator Instagram.
    return Semantics(
      button: true,
      label: 'Made with love by NZ R, open Instagram',
      child: Focus(
        focusNode: _focusNode,
        onFocusChange: (focused) {
          if (mounted && _focused != focused) {
            setState(() => _focused = focused);
          }
        },
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.select ||
                  event.logicalKey == LogicalKeyboardKey.enter ||
                  event.logicalKey == LogicalKeyboardKey.space)) {
            _open();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _open,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
              decoration: BoxDecoration(
                border: Border.all(
                  color: _focused ? Colors.white : Colors.transparent,
                  width: 2.5,
                  strokeAlign: BorderSide.strokeAlignOutside,
                ),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    'Made With',
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: colors.onSurfaceVariant),
                  ),
                  const SizedBox(width: 5),
                  Icon(
                    Icons.favorite_rounded,
                    size: 15,
                    color: Theme.of(context).brightness == Brightness.dark
                        ? YumeDesign.accentLight
                        : colors.primary,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    'By NZ R',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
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

String _formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var size = bytes.toDouble();
  var unitIndex = 0;
  while (size >= 1024 && unitIndex < units.length - 1) {
    size /= 1024;
    unitIndex++;
  }
  final value = unitIndex == 0
      ? size.toStringAsFixed(0)
      : size.toStringAsFixed(1);
  return '$value ${units[unitIndex]}';
}

/// Whether the full screen / windowed choice is offered at all.
///
/// It needs a window to make full screen and a form factor worth overriding,
/// which is the three desktops and nowhere else. A phone, a tablet and an
/// Android TV never see the row, so its subtitle never has to hedge about
/// devices that have no window to speak of. Read through [ThemeData.platform]
/// rather than dart:io so a test can state which device it is pretending to
/// be.
bool _supportsFullScreenMode(BuildContext context) {
  if (kIsWeb) return false;
  return switch (Theme.of(context).platform) {
    TargetPlatform.windows ||
    TargetPlatform.linux ||
    TargetPlatform.macOS => true,
    _ => false,
  };
}
