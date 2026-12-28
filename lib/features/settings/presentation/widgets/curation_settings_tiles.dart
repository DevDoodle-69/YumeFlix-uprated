import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/curation/curated_core.dart';
import '../../../../core/notifications/release_notification_service.dart';
import '../../../../core/notifications/release_notifications.dart';
import '../../../../core/storage/settings_repository.dart';
import '../../../../core/theme/winter_theme.dart';
import '../../../../shared/widgets/winter_snow_overlay.dart'
    show winterThemeModeProvider;
import '../../../first_run/first_run.dart';
import '../../../player/presentation/subtitle_search_provider.dart'
    show subtitleLanguageProvider;
import 'settings_widgets.dart';

/// Opt-in extension packs (3.4.5): the providers first open deliberately
/// did not install. Installing a pack reuses the first-run engine and
/// its live-progress sheet.
class ExtensionPacksTile extends ConsumerWidget {
  const ExtensionPacksTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SettingsTile(
      icon: Icons.inventory_2_rounded,
      title: 'Extension packs',
      subtitle: 'Optional providers beyond the curated core',
      onTap: () => unawaited(_choose(context, ref)),
    );
  }

  Future<void> _choose(BuildContext context, WidgetRef ref) async {
    final pack = await showDialog<ExtensionPack>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Extension packs'),
        children: [
          for (final pack in kExtensionPacks)
            SimpleDialogOption(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              onPressed: () => Navigator.pop(context, pack),
              child: ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                leading: const Icon(Icons.extension_rounded),
                title: Text(pack.label),
                subtitle: Text(pack.description),
              ),
            ),
        ],
      ),
    );
    if (pack == null || !context.mounted) return;
    final controller = ref.read(firstRunSetupProvider.notifier);
    final installing = controller.installPack(pack.id);
    await Future<void>.delayed(Duration.zero);
    if (!context.mounted) return;
    if (ref.read(firstRunSetupProvider).shouldShow) {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        barrierColor: FirstRunSetupSheet.scrimColor,
        builder: (dialogContext) => Consumer(
          builder: (consumerContext, consumerRef, _) {
            final shouldShow = consumerRef.watch(
              firstRunSetupProvider.select((s) => s.shouldShow),
            );
            if (!shouldShow) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (dialogContext.mounted &&
                    Navigator.of(dialogContext).canPop()) {
                  Navigator.of(dialogContext).pop();
                }
              });
              return const SizedBox.shrink();
            }
            return const Dialog(
              backgroundColor: Colors.transparent,
              elevation: 0,
              insetPadding: EdgeInsets.all(16),
              child: FirstRunSetupSheet(),
            );
          },
        ),
      );
    }
    await installing;
  }
}

/// Preferred subtitle language (3.4.5): persisted and auto-selected on
/// embedded and side-car tracks alike.
class PreferredSubtitleLanguageTile extends ConsumerStatefulWidget {
  const PreferredSubtitleLanguageTile({super.key});

  @override
  ConsumerState<PreferredSubtitleLanguageTile> createState() =>
      _PreferredSubtitleLanguageTileState();
}

class _PreferredSubtitleLanguageTileState
    extends ConsumerState<PreferredSubtitleLanguageTile> {
  String _language = 'en';

  @override
  void initState() {
    super.initState();
    _language = ref
        .read(settingsRepositoryProvider)
        .getPreferredSubtitleLanguage();
  }

  Future<void> _choose() async {
    final selected = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Preferred subtitle language'),
        children: [
          for (final language in kContentLanguages)
            if (language.code != 'all')
              SimpleDialogOption(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                onPressed: () => Navigator.pop(context, language.code),
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                  leading: CircleAvatar(
                    radius: 16,
                    child: Text(language.code.toUpperCase()),
                  ),
                  title: Text(language.label),
                  subtitle: Text(language.nativeLabel),
                ),
              ),
        ],
      ),
    );
    if (!mounted || selected == null) return;
    ref.read(subtitleLanguageProvider.notifier).set(selected);
    setState(() => _language = selected);
  }

  @override
  Widget build(BuildContext context) {
    final match = kContentLanguages
        .where((l) => l.code == _language)
        .firstOrNull;
    return SettingsTile(
      icon: Icons.subtitles_rounded,
      title: 'Preferred subtitle language',
      subtitle: match == null
          ? _language.toUpperCase()
          : '${match.label} · ${match.nativeLabel}',
      onTap: _choose,
    );
  }
}

/// Data saver quality cap (3.4.5): when on, sources never prefer above
/// the cap on any network.
class DataSaverTile extends ConsumerStatefulWidget {
  const DataSaverTile({super.key});

  @override
  ConsumerState<DataSaverTile> createState() => _DataSaverTileState();
}

class _DataSaverTileState extends ConsumerState<DataSaverTile> {
  bool _enabled = false;
  String _cap = 'q720';

  static const _caps = <String, String>{
    'q360': '360p',
    'q480': '480p',
    'q720': '720p',
    'q1080': '1080p',
  };

  @override
  void initState() {
    super.initState();
    final repo = ref.read(settingsRepositoryProvider);
    _enabled = repo.isDataSaverEnabled();
    _cap = repo.getDataSaverCap();
  }

  Future<void> _choose() async {
    final selected = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Data saver'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'off'),
            child: const ListTile(
              leading: Icon(Icons.data_saver_off_rounded),
              title: Text('Off'),
              subtitle: Text('Use Wi-Fi / mobile quality preferences'),
            ),
          ),
          for (final entry in _caps.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, entry.key),
              child: ListTile(
                leading: const Icon(Icons.data_saver_on_rounded),
                title: Text('Cap at ${entry.value}'),
                subtitle: const Text('Never prefer a higher quality'),
              ),
            ),
        ],
      ),
    );
    if (!mounted || selected == null) return;
    final repo = ref.read(settingsRepositoryProvider);
    if (selected == 'off') {
      await repo.setDataSaverEnabled(false);
      if (mounted) setState(() => _enabled = false);
    } else {
      await repo.setDataSaverCap(selected);
      await repo.setDataSaverEnabled(true);
      if (mounted) {
        setState(() {
          _enabled = true;
          _cap = selected;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return SettingsTile(
      icon: Icons.data_saver_on_rounded,
      title: 'Data saver',
      subtitle: _enabled
          ? 'On · capped at ${_caps[_cap] ?? _cap}'
          : 'Off · no quality cap',
      onTap: _choose,
    );
  }
}

/// Winter theme override (3.4.5): auto (Dec 10–Jan 25), on, or off.
class WinterThemeTile extends ConsumerWidget {
  const WinterThemeTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(winterThemeModeProvider);
    final active = winterThemeActive(mode, DateTime.now());
    return SettingsTile(
      icon: Icons.ac_unit_rounded,
      title: 'Winter theme',
      subtitle: switch (mode) {
        WinterThemeMode.auto =>
          active
              ? 'Auto · snowing until 25 January'
              : 'Auto · 10 December to 25 January',
        WinterThemeMode.on => 'On · always snowing',
        WinterThemeMode.off => 'Off',
      },
      onTap: () => unawaited(_choose(context, ref, mode)),
    );
  }

  Future<void> _choose(
    BuildContext context,
    WidgetRef ref,
    WinterThemeMode current,
  ) async {
    final selected = await showDialog<WinterThemeMode>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Winter theme'),
        children: [
          for (final (mode, label, detail) in const [
            (
              WinterThemeMode.auto,
              'Auto',
              'Snow from 10 December to 25 January, every year',
            ),
            (WinterThemeMode.on, 'On', 'Always snowing'),
            (WinterThemeMode.off, 'Off', 'No snow'),
          ])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, mode),
              child: ListTile(
                leading: Icon(
                  mode == current
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_unchecked_rounded,
                ),
                title: Text(label),
                subtitle: Text(detail),
              ),
            ),
        ],
      ),
    );
    if (selected == null) return;
    await ref.read(winterThemeModeProvider.notifier).setMode(selected);
  }
}

/// Release notifications (3.4.5): new movies/series/Hindi releases as
/// local notifications with cover + description; tap opens details.
/// No server push — Android checks periodically (every 6 hours, OS may
/// delay), which the copy states plainly.
class ReleaseNotificationsTile extends StatefulWidget {
  const ReleaseNotificationsTile({super.key});

  @override
  State<ReleaseNotificationsTile> createState() =>
      _ReleaseNotificationsTileState();
}

class _ReleaseNotificationsTileState extends State<ReleaseNotificationsTile> {
  ReleaseNotificationSettings? _settings;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final settings = await ReleaseNotificationService.instance.loadSettings();
    if (mounted) setState(() => _settings = settings);
  }

  Future<void> _save(ReleaseNotificationSettings settings) async {
    setState(() => _settings = settings);
    await ReleaseNotificationService.instance.saveSettings(settings);
  }

  Future<void> _toggle(bool enable) async {
    final current = _settings ?? const ReleaseNotificationSettings();
    if (enable) {
      // Android 13+ runtime permission, asked exactly when the user
      // turns the feature on — never at first open.
      final granted = await ReleaseNotificationService.instance
          .requestPermission();
      if (!granted) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Notifications are blocked for YumeFlix. '
                'Allow them in system Settings to get release alerts.',
              ),
            ),
          );
        }
        return;
      }
    }
    await _save(current.copyWith(enabled: enable));
  }

  String get _subtitle {
    final settings = _settings;
    if (settings == null) return 'New movies and series alerts';
    if (!settings.enabled) return 'Off · new movies and series alerts';
    final cats = [
      if (settings.categories.contains(ReleaseCategory.movies)) 'Movies',
      if (settings.categories.contains(ReleaseCategory.series)) 'Series',
      if (settings.categories.contains(ReleaseCategory.hindi)) 'Hindi',
    ].join(', ');
    final quiet = settings.quietHours.enabled
        ? ' · quiet ${QuietHours.label(settings.quietHours.startMinute)}–${QuietHours.label(settings.quietHours.endMinute)}'
        : '';
    return 'On · $cats$quiet';
  }

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    return SettingsTile(
      icon: Icons.notifications_active_rounded,
      title: 'Release notifications',
      subtitle: _subtitle,
      trailing: Switch(
        value: settings?.enabled ?? false,
        onChanged: settings == null ? null : (v) => unawaited(_toggle(v)),
      ),
      onTap: settings == null
          ? null
          : () => unawaited(_configure(context, settings)),
    );
  }

  Future<void> _configure(
    BuildContext context,
    ReleaseNotificationSettings current,
  ) async {
    final categories = {...current.categories};
    var quiet = current.quietHours;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Release notifications'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'YumeFlix has no server, so there is no instant push. '
                  'Android checks for new releases about every 6 hours '
                  '(the system may delay checks to save battery) and '
                  'notifies you with the cover and description. '
                  'Tap a notification to open its details.',
                ),
                const SizedBox(height: 16),
                const Text(
                  'Notify me about',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final (category, label) in const [
                      (ReleaseCategory.movies, 'Movies'),
                      (ReleaseCategory.series, 'Series'),
                      (ReleaseCategory.hindi, 'Hindi'),
                    ])
                      FilterChip(
                        label: Text(label),
                        selected: categories.contains(category),
                        onSelected: (selected) => setDialogState(() {
                          if (selected) {
                            categories.add(category);
                          } else {
                            categories.remove(category);
                          }
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                const Text(
                  'Quiet hours',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                const Text(
                  'No alerts during these hours; releases found then '
                  'are announced at the next check after.',
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () async {
                          final picked = await _pickTime(
                            dialogContext,
                            quiet.startMinute,
                          );
                          if (picked != null) {
                            setDialogState(
                              () => quiet = QuietHours(
                                startMinute: picked,
                                endMinute: quiet.endMinute,
                              ),
                            );
                          }
                        },
                        child: Text(
                          'From ${QuietHours.label(quiet.startMinute)}',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () async {
                          final picked = await _pickTime(
                            dialogContext,
                            quiet.endMinute,
                          );
                          if (picked != null) {
                            setDialogState(
                              () => quiet = QuietHours(
                                startMinute: quiet.startMinute,
                                endMinute: picked,
                              ),
                            );
                          }
                        },
                        child: Text('To ${QuietHours.label(quiet.endMinute)}'),
                      ),
                    ),
                  ],
                ),
                if (quiet.enabled)
                  TextButton(
                    onPressed: () => setDialogState(
                      () => quiet = const QuietHours(
                        startMinute: 0,
                        endMinute: 0,
                      ),
                    ),
                    child: const Text('Turn quiet hours off'),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (saved != true || !mounted) return;
    await _save(current.copyWith(categories: categories, quietHours: quiet));
  }

  Future<int?> _pickTime(BuildContext context, int minute) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: minute ~/ 60, minute: minute % 60),
    );
    if (picked == null) return null;
    return picked.hour * 60 + picked.minute;
  }
}
