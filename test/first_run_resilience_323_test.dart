import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yumeflix/core/extensions/models/extension_plugin.dart';
import 'package:yumeflix/core/theme/app_theme.dart';
import 'package:yumeflix/features/first_run/first_run.dart';
import 'package:yumeflix/shared/widgets/glass_card.dart';

ExtensionPlugin _plugin(String packageName) => ExtensionPlugin(
  packageName: packageName,
  name: packageName,
  repositoryId: 'test-repo',
  sourceUrl: 'https://example.invalid/$packageName.sky',
  version: 1,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  ProviderContainer containerFor(FirstRunSetupController Function() create) {
    final container = ProviderContainer(
      overrides: [firstRunSetupProvider.overrideWith(create)],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('discovery auto-retries with backoff before offline dialog', () async {
    var calls = 0;
    final slept = <Duration>[];
    final container = containerFor(
      () => FirstRunSetupController(
        probeOverride: () async => (
          realInstalledCount: 0,
          installedPackages: <String>{},
          repoUrls: <String>[],
        ),
        installerOverride: (item, report) async =>
            const FirstRunInstallOutcome.success(),
        discovererOverride: () async {
          calls++;
          if (calls < 3) throw Exception('transient');
          return (plugins: [_plugin('com.example.one')], partialFailures: 0);
        },
        discoveryRetryDelays: const [
          Duration(seconds: 3),
          Duration(seconds: 8),
        ],
        sleeperOverride: (delay) async => slept.add(delay),
        watchResumeTriggers: false,
        skipRefresh: true,
      ),
    );
    final controller = container.read(firstRunSetupProvider.notifier);
    await controller.checkAndStart();
    await controller.continueOnboarding();
    final end = await controller.waitForCompletion();
    expect(calls, 3);
    expect(slept, const [Duration(seconds: 3), Duration(seconds: 8)]);
    expect(end.phase, FirstRunPhase.finished);
  });

  test('offline only after all attempts; resumeIncompleteSetup retries '
      'in background when dismissed', () async {
    var calls = 0;
    var fail = true;
    final container = containerFor(
      () => FirstRunSetupController(
        probeOverride: () async => (
          realInstalledCount: 0,
          installedPackages: <String>{},
          repoUrls: <String>[],
        ),
        installerOverride: (item, report) async =>
            const FirstRunInstallOutcome.success(),
        discovererOverride: () async {
          calls++;
          if (fail) throw Exception('unreachable');
          return (plugins: [_plugin('com.example.one')], partialFailures: 0);
        },
        discoveryRetryDelays: const [Duration.zero, Duration.zero],
        sleeperOverride: (_) async {},
        watchResumeTriggers: false,
        autoResumeMinInterval: Duration.zero,
        skipRefresh: true,
      ),
    );
    final controller = container.read(firstRunSetupProvider.notifier);
    await controller.checkAndStart();
    await controller.continueOnboarding();
    var end = await controller.waitForCompletion();
    expect(calls, 3, reason: '3 attempts before offline dialog');
    expect(end.phase, FirstRunPhase.offline);

    // Continue (dismiss), network returns, foreground/connectivity
    // trigger: resumes without re-showing the popup.
    await controller.dismiss();
    fail = false;
    await controller.resumeIncompleteSetup();
    end = container.read(firstRunSetupProvider);
    expect(end.phase, FirstRunPhase.finished);
    expect(end.shouldShow, isFalse);
  });

  test('connectivity regain resumes incomplete setup', () async {
    var fail = true;
    final connectivity = StreamController<List<ConnectivityResult>>();
    addTearDown(connectivity.close);
    final container = containerFor(
      () => FirstRunSetupController(
        probeOverride: () async => (
          realInstalledCount: 0,
          installedPackages: <String>{},
          repoUrls: <String>[],
        ),
        installerOverride: (item, report) async =>
            const FirstRunInstallOutcome.success(),
        discovererOverride: () async {
          if (fail) throw Exception('unreachable');
          return (plugins: [_plugin('com.example.one')], partialFailures: 0);
        },
        discoveryRetryDelays: const [],
        connectivityOverride: connectivity.stream,
        autoResumeMinInterval: Duration.zero,
        skipRefresh: true,
      ),
    );
    final controller = container.read(firstRunSetupProvider.notifier);
    await controller.checkAndStart();
    await controller.continueOnboarding();
    await controller.waitForCompletion();
    expect(container.read(firstRunSetupProvider).phase, FirstRunPhase.offline);

    fail = false;
    connectivity.add([ConnectivityResult.none]);
    connectivity.add([ConnectivityResult.wifi]);
    // Let the resume run to completion.
    for (var i = 0; i < 50; i++) {
      await Future<void>.delayed(Duration.zero);
      if (container.read(firstRunSetupProvider).phase ==
          FirstRunPhase.finished) {
        break;
      }
    }
    expect(container.read(firstRunSetupProvider).phase, FirstRunPhase.finished);
  });

  testWidgets('light search empty card: white fake-glass panel, '
      'near-full-strength subtitle', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createLightTheme(null),
        home: Scaffold(
          body: GlassCard(
            fill: Colors.white.withValues(alpha: 0.72),
            fakeFill: Colors.white.withValues(alpha: 0.88),
            quality: GlassQuality.fake,
            child: Builder(
              builder: (context) => Text(
                'subtitle',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurface
                      .withValues(alpha: 0.8),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final container = tester.widget<Container>(
      find
          .descendant(
            of: find.byType(GlassCard),
            matching: find.byType(Container),
          )
          .first,
    );
    final decoration = container.decoration! as BoxDecoration;
    expect(decoration.color, Colors.white.withValues(alpha: 0.88));
    final text = tester.widget<Text>(find.text('subtitle'));
    // Contrast sanity: dark text on near-white, not brown on dark grey.
    expect(text.style!.color!.computeLuminance(), lessThan(0.1));
    expect(decoration.color!.computeLuminance(), greaterThan(0.7));
  });
}
