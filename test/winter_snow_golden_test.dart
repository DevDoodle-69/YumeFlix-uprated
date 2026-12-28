import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:yumeflix/core/router/app_router.dart';
import 'package:yumeflix/core/storage/settings_repository.dart';
import 'package:yumeflix/core/storage/storage_service.dart';
import 'package:yumeflix/shared/widgets/winter_snow_overlay.dart';

class _FakeSettings extends SettingsRepository {
  _FakeSettings() : super(StorageService());
  @override
  String getWinterThemeMode() => 'on';
}

Widget _harness(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  return ProviderScope(
    overrides: [
      settingsRepositoryProvider.overrideWithValue(_FakeSettings()),
      appRouterProvider.overrideWithValue(
        GoRouter(
          routes: [
            GoRoute(path: '/', builder: (_, _) => const SizedBox.shrink()),
          ],
        ),
      ),
    ],
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(brightness: brightness),
      home: WinterSnowOverlay(
        child: Scaffold(
          backgroundColor: dark
              ? const Color(0xFF0B1220)
              : const Color(0xFFF2F5F9),
          body: Stack(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 56, 20, 110),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'YumeFlix',
                      style: TextStyle(
                        fontSize: 30,
                        fontWeight: FontWeight.w800,
                        color: dark ? Colors.white : const Color(0xFF14202E),
                      ),
                    ),
                    const SizedBox(height: 18),
                    for (var row = 0; row < 3; row++) ...[
                      Row(
                        children: [
                          for (var col = 0; col < 3; col++) ...[
                            Expanded(
                              child: Container(
                                height: 120,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(16),
                                  gradient: LinearGradient(
                                    colors: [
                                      Color(0xFF2A4A6B + row * 0x081018),
                                      Color(0xFF16283D + col * 0x0A1420),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            if (col < 2) const SizedBox(width: 12),
                          ],
                        ],
                      ),
                      const SizedBox(height: 14),
                    ],
                  ],
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 16,
                child: Center(
                  child: Container(
                    width: 360,
                    height: 62,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(31),
                      color: (dark ? Colors.white : Colors.black).withValues(
                        alpha: dark ? 0.10 : 0.06,
                      ),
                      border: Border.all(
                        color: (dark ? Colors.white : Colors.black).withValues(
                          alpha: 0.18,
                        ),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        for (final icon in [
                          Icons.home_rounded,
                          Icons.search_rounded,
                          Icons.library_books_rounded,
                          Icons.settings_rounded,
                        ])
                          Icon(
                            icon,
                            color: dark
                                ? Colors.white
                                : const Color(0xFF14202E),
                          ),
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
  );
}

void main() {
  testWidgets('winter snow night', (tester) async {
    tester.view.physicalSize = const Size(390, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_harness(Brightness.dark));
    for (var i = 0; i < 90; i++) {
      await tester.pump(const Duration(milliseconds: 33));
    }
    await expectLater(
      find.byType(WinterSnowOverlay),
      matchesGoldenFile('goldens/winter_night.png'),
    );
  });

  testWidgets('winter snow day', (tester) async {
    tester.view.physicalSize = const Size(390, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_harness(Brightness.light));
    for (var i = 0; i < 90; i++) {
      await tester.pump(const Duration(milliseconds: 33));
    }
    await expectLater(
      find.byType(WinterSnowOverlay),
      matchesGoldenFile('goldens/winter_day.png'),
    );
  });
}
