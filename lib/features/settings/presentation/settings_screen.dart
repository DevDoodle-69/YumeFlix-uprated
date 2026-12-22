import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/layout_constants.dart';
import '../../../core/theme/theme_provider.dart';

import 'widgets/settings_widgets.dart';
import 'widgets/settings_dialogs.dart';
import 'full_screen_mode_provider.dart';
import 'general_settings_provider.dart';

import 'package:yumeflix/l10n/generated/app_localizations.dart';

import '../../../core/theme/design_tokens.dart';
import '../../../shared/widgets/section_header.dart';
import '../../../core/providers/locale_provider.dart';
import '../../../core/router/app_router.dart';
import 'cache_provider.dart';
import 'widgets/discord_integration_tile.dart';
import 'widgets/preferred_audio_language_tile.dart';

class SettingsScreen extends ConsumerWidget {
  final String? initialCategory;
  const SettingsScreen({super.key, this.initialCategory});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;

    final themeMode = ref.watch(appThemeModeProvider);
    final generalSettings = ref.watch(generalSettingsProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          l10n.settings,
          style: const TextStyle(
            fontSize: YumeDesign.headlineSize,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.3,
          ),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: FocusTraversalGroup(
            policy: ReadingOrderTraversalPolicy(),
            child: ListView(
              // Vertical only. SettingsGroup already insets its title and its
              // card by spacingMd, so a horizontal inset here would be paid
              // for twice and the cards would sit further in than on the
              // Accounts screen, which never added one.
              padding: const EdgeInsets.symmetric(
                vertical: LayoutConstants.spacingSm,
              ).copyWith(bottom: 100),
              children: [
                StaggeredEntrance(
                  index: 0,
                  child: _buildGeneralSettingsGroup(
                    context,
                    ref,
                    l10n,
                    themeMode,
                    generalSettings,
                  ),
                ),
                const SizedBox(height: YumeDesign.sectionGap),
                StaggeredEntrance(
                  index: 1,
                  child: SettingsGroup(
                    title: l10n.extensions,
                    children: [
                      SettingsTile(
                        icon: Icons.extension_rounded,
                        title: 'YumeFlix Providers',
                        subtitle: l10n.installRemoveProviders,
                        onTap: () => const ExtensionsRoute().go(context),
                      ),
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
                ),
                const SizedBox(height: YumeDesign.sectionGap),
                StaggeredEntrance(
                  index: 2,
                  child: _buildAppDataSettingsGroup(context, ref, l10n),
                ),
                const SizedBox(height: YumeDesign.sectionGap),
                const _NovaFlixFooter(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGeneralSettingsGroup(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    ThemeMode themeMode,
    GeneralSettings generalSettings,
  ) {
    final fullScreenModeEnabled = ref.watch(fullScreenModeProvider);
    return SettingsGroup(
      title: l10n.general,
      children: [
        SettingsTile(
          icon: Icons.dark_mode_rounded,
          title: l10n.appTheme,
          subtitle: themeMode == ThemeMode.system
              ? l10n.system
              : (themeMode == ThemeMode.dark ? l10n.dark : l10n.light),
          onTap: () => showThemeDialog(context, ref, themeMode),
        ),
        SettingsTile(
          icon: Icons.translate_rounded,
          title: l10n.language,
          subtitle: l10n.languageName,
          onTap: () =>
              showLanguageDialog(context, ref, ref.read(localeProvider)),
        ),
        const PreferredAudioLanguageTile(),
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
          icon: Icons.title_rounded,
          title: l10n.titlePosition,
          subtitle: getTitlePositionLabel(generalSettings.titlePosition, l10n),
          onTap: () => showTitlePositionDialog(
            context,
            ref,
            generalSettings.titlePosition,
          ),
        ),
        // Only shown where it means something. A phone, a tablet and a
        // television are already the size they are going to be; only a
        // desktop has a window that can change.
        if (_supportsFullScreenMode(context))
          SettingsTile(
            icon: Icons.tv_rounded,
            title: l10n.fullScreenMode,
            subtitle: l10n.fullScreenModeSubtitle,
            trailing: Switch(
              value: fullScreenModeEnabled,
              onChanged: (val) =>
                  ref.read(fullScreenModeProvider.notifier).setEnabled(val),
            ),
            onTap: () => ref
                .read(fullScreenModeProvider.notifier)
                .setEnabled(!fullScreenModeEnabled),
          ),
        const DiscordIntegrationTile(),
        SettingsTile(
          icon: Icons.play_circle_outline_rounded,
          title: l10n.player,
          subtitle: 'Default player, gestures, decoding & quality',
          onTap: () => const PlayerSettingsRoute().go(context),
        ),
        SettingsTile(
          icon: Icons.manage_accounts_rounded,
          title: '${l10n.accounts}, ${l10n.network} & ${l10n.downloads}',
          subtitle: 'Subtitles, tracking, network, DNS & downloads',
          isLast: true,
          onTap: () => const AccountSettingsRoute().go(context),
        ),
      ],
    );
  }

  Widget _buildAppDataSettingsGroup(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    return SettingsGroup(
      title: '${l10n.appData} & ${l10n.developer}',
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
          icon: Icons.restore_rounded,
          title: l10n.resetDataKeepExtensions,
          subtitle: l10n.resetDataSubtitle,
          onTap: () => showResetDataDialog(context, ref),
        ),
        SettingsTile(
          icon: Icons.delete_forever_rounded,
          title: l10n.factoryReset,
          subtitle: l10n.factoryResetSubtitle,
          onTap: () => showFactoryResetDialog(context, ref),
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

class _NovaFlixFooter extends StatelessWidget {
  const _NovaFlixFooter();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      child: Row(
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
