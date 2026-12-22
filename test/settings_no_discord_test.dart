import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/storage/settings_repository.dart';
import 'package:yumeflix/core/storage/storage_service.dart';
import 'package:yumeflix/features/settings/presentation/app_version_provider.dart';
import 'package:yumeflix/features/settings/presentation/cache_provider.dart';
import 'package:yumeflix/features/settings/presentation/settings_screen.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';

/// In-memory stand-in: every getter the settings screen reads, answered
/// without Hive. The real [StorageService] is never initialised.
class _FakeSettingsRepository extends SettingsRepository {
  _FakeSettingsRepository() : super(StorageService());

  @override
  String? getThemeMode() => 'dark';
  @override
  bool isWatchHistoryEnabled() => true;
  @override
  String getDefaultHomeScreen() => '/home';
  @override
  bool isGithubProxyEnabled() => false;
  @override
  bool isAlwaysOnTop() => false;
  @override
  String getTitlePosition() => 'below';
  @override
  String? getDownloadDirectory() => null;
  @override
  int getDownloadConcurrency() => 3;
  @override
  int getDownloadChunks() => 1;
  @override
  String getTmdbApiKey() => '';
  @override
  String getPreferredAudioLanguage() => 'all';
  @override
  bool? getFullScreenMode() => false;
}

void main() {
  testWidgets('settings builds grouped, with no Discord entry anywhere', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(
            _FakeSettingsRepository(),
          ),
          cacheSizeProvider.overrideWith((ref) async => 2048),
          appVersionProvider.overrideWith((ref) async => '3.0.1 +301'),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: Locale('en'),
          home: SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Walk the whole list (it builds lazily), collecting every visible
    // string, so a Discord row hiding below the fold is still caught.
    final seen = <String>{};
    for (var i = 0; i < 12; i++) {
      for (final text in tester.widgetList<Text>(find.byType(Text))) {
        if (text.data != null) seen.add(text.data!);
      }
      await tester.drag(find.byType(ListView), const Offset(0, -600));
      await tester.pumpAndSettle();
    }
    for (final text in tester.widgetList<Text>(find.byType(Text))) {
      if (text.data != null) seen.add(text.data!);
    }

    expect(
      seen.where((t) => t.toLowerCase().contains('discord')),
      isEmpty,
      reason: 'Discord authentication was removed in 3.0.1; no settings '
          'entry may mention it. Saw: $seen',
    );

    // The 3.0.1 category hierarchy is present (group titles render
    // upper-cased).
    for (final category in [
      'PLAYBACK & VIDEO QUALITY',
      'SUBTITLES & AUDIO',
      'APPEARANCE & INTERFACE',
      'CACHE & STORAGE',
      'SOURCES & EXTENSIONS',
      'ABOUT',
    ]) {
      expect(seen, contains(category), reason: 'missing group $category');
    }
  });
}
