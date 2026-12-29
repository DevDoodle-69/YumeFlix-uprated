
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yumeflix/core/extensions/models/extension_plugin.dart';
import 'package:yumeflix/features/first_run/first_run.dart';

ExtensionPlugin _plugin(String packageName, {int version = 1}) {
  return ExtensionPlugin(
    packageName: packageName,
    name: packageName,
    repositoryId: 'test-repo',
    sourceUrl: 'https://example.invalid/$packageName.sky',
    version: version,
  );
}

FirstRunItem _item(String id) => FirstRunItem(
  id: 'repo:$id',
  packageName: id,
  name: id,
  source: FirstRunItemSource.repository,
  plugin: _plugin(id),
);

FirstRunDecision _decide({
  bool complete = false,
  bool incomplete = false,
  List<String> planned = const [],
  int installed = 0,
  Set<String> installedPackages = const {},
  bool legacy = false,
  List<String> repos = const [],
}) {
  return decideFirstRun(
    persistedComplete: complete,
    persistedIncomplete: incomplete,
    persistedPlannedPackages: planned,
    realInstalledCount: installed,
    installedPackages: installedPackages,
    legacyGuideSeen: legacy,
    persistedRepoUrls: repos,
    defaultRepositoryShortcode: 'universe',
    defaultRepositoryAlias: 'yumeflix',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('decideFirstRun (fresh vs upgrade)', () {
    test('fresh install runs setup', () {
      expect(_decide(), FirstRunDecision.runSetup);
    });

    test(
      'fresh install with default repo already auto-added still runs setup',
      () {
        // Startup init persists the default shortcode for discovery before
        // the setup check may run; that must not read as "existing user".
        expect(_decide(repos: ['universe']), FirstRunDecision.runSetup);
        expect(_decide(repos: ['yumeflix']), FirstRunDecision.runSetup);
      },
    );

    test('upgrading user with plugins completes silently', () {
      expect(
        _decide(installed: 3, legacy: true, repos: ['universe']),
        FirstRunDecision.markCompleteSilently,
      );
    });

    test('interrupted run resumes even though some plugins installed', () {
      // Setup installed 1 of 3 planned, then died: the other 2 must not be
      // silently abandoned just because something is installed.
      expect(
        _decide(
          incomplete: true,
          planned: ['a', 'b', 'c'],
          installed: 1,
          installedPackages: {'a'},
        ),
        FirstRunDecision.resumeSetup,
      );
    });

    test(
      'incomplete record with everything planned installed ends silently',
      () {
        // User finished installing by hand after an interrupted run: the
        // resume nag must end.
        expect(
          _decide(
            incomplete: true,
            planned: ['a', 'b'],
            installed: 2,
            installedPackages: {'a', 'b'},
          ),
          FirstRunDecision.markCompleteSilently,
        );
      },
    );

    test('offline first launch (no planned list) resumes next launch', () {
      // Bundled plugin installed, discovery never succeeded.
      expect(
        _decide(incomplete: true, installed: 1, installedPackages: {'a'}),
        FirstRunDecision.resumeSetup,
      );
    });

    test('persisted complete does nothing', () {
      expect(_decide(complete: true), FirstRunDecision.nothing);
      expect(
        _decide(complete: true, installed: 0, incomplete: true),
        FirstRunDecision.nothing,
      );
    });

    test('interrupted run with nothing installed resumes', () {
      expect(_decide(incomplete: true), FirstRunDecision.resumeSetup);
    });

    test('custom repo + tutorial seen + no plugins is respected silently', () {
      expect(
        _decide(legacy: true, repos: ['https://example.invalid/repo.json']),
        FirstRunDecision.markCompleteSilently,
      );
    });

    test('tutorial seen but never installed anything runs setup', () {
      expect(
        _decide(legacy: true, repos: ['universe']),
        FirstRunDecision.runSetup,
      );
    });

    test('dev asset plugins do not count as an existing install', () {
      final installed = [
        _plugin('com.example.real'),
        _plugin('com.moviesublk.yumeflix.debug'),
      ];
      expect(countRealInstalledPlugins(installed), 1);
      expect(
        countRealInstalledPlugins([_plugin('com.moviesublk.yumeflix.debug')]),
        0,
      );
    });
  });

  group('FirstRunSetupPersistence', () {
    const persistence = FirstRunSetupPersistence();

    test('round-trips incomplete with failed packages', () async {
      await persistence.markIncomplete(failedPackages: ['a.b', 'c.d']);
      final read = await persistence.read();
      expect(read.incomplete, isTrue);
      expect(read.complete, isFalse);
      expect(read.failedPackages, ['a.b', 'c.d']);
    });

    test('markComplete clears failures', () async {
      await persistence.markIncomplete(failedPackages: ['a.b']);
      await persistence.markComplete();
      final read = await persistence.read();
      expect(read.complete, isTrue);
      expect(read.incomplete, isFalse);
      expect(read.failedPackages, isEmpty);
    });

    test('reads the legacy tutorial key for upgrade detection', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'home_extension_setup_guide_seen_v1': true,
      });
      final read = await persistence.read();
      expect(read.legacyGuideSeen, isTrue);
      expect(read.complete, isFalse);
    });

    test('clear forgets setup but keeps the legacy key', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'home_extension_setup_guide_seen_v1': true,
      });
      await persistence.markComplete();
      await persistence.clear();
      final read = await persistence.read();
      expect(read.complete, isFalse);
      expect(read.legacyGuideSeen, isTrue);
    });
  });

  group('FirstRunSetupEngine', () {
    test('installs everything with at most 3 in flight', () async {
      var inFlight = 0;
      var maxInFlight = 0;
      final engine = FirstRunSetupEngine(
        concurrency: 3,
        retryDelay: Duration.zero,
        installer: (item, report) async {
          inFlight++;
          maxInFlight = maxInFlight < inFlight ? inFlight : maxInFlight;
          report(FirstRunItemStatus.installing);
          await Future<void>.delayed(const Duration(milliseconds: 20));
          inFlight--;
          return const FirstRunInstallOutcome.success();
        },
      );

      final items = [for (var i = 0; i < 10; i++) _item('p$i')];
      final done = await engine.run(items);

      expect(done.every((i) => i.status == FirstRunItemStatus.done), isTrue);
      expect(maxInFlight, lessThanOrEqualTo(3));
      expect(maxInFlight, greaterThan(1)); // actually parallel
      // Original order preserved.
      expect(done.map((i) => i.packageName), items.map((i) => i.packageName));
    });

    test('one automatic retry, then success', () async {
      var calls = 0;
      final engine = FirstRunSetupEngine(
        retryDelay: Duration.zero,
        installer: (item, report) async {
          calls++;
          return calls == 1
              ? const FirstRunInstallOutcome.failure('flaky')
              : const FirstRunInstallOutcome.success();
        },
      );
      final done = await engine.run([_item('a')]);
      expect(calls, 2);
      expect(done.single.status, FirstRunItemStatus.done);
      expect(done.single.attempts, 2);
      expect(done.single.error, isNull);
    });

    test(
      'failure after retry is marked failed, neighbours unaffected',
      () async {
        final engine = FirstRunSetupEngine(
          retryDelay: Duration.zero,
          installer: (item, report) async {
            if (item.packageName == 'bad') {
              throw Exception('boom');
            }
            return const FirstRunInstallOutcome.success();
          },
        );
        final done = await engine.run([
          _item('ok1'),
          _item('bad'),
          _item('ok2'),
        ]);
        expect(done[0].status, FirstRunItemStatus.done);
        expect(done[1].status, FirstRunItemStatus.failed);
        expect(done[1].attempts, 2);
        expect(done[1].error, contains('boom'));
        expect(done[2].status, FirstRunItemStatus.done);
      },
    );

    test('per-attempt timeout fails the row instead of hanging', () async {
      final engine = FirstRunSetupEngine(
        retryDelay: Duration.zero,
        perAttemptTimeout: const Duration(milliseconds: 30),
        installer: (item, report) async {
          await Future<void>.delayed(const Duration(milliseconds: 400));
          return const FirstRunInstallOutcome.success();
        },
      );
      final done = await engine.run([_item('slow')]);
      expect(done.single.status, FirstRunItemStatus.failed);
      expect(done.single.error, contains('Timed out'));
    });

    test(
      'terminal items are untouched; retryFailed resets only failed',
      () async {
        final installed = <String>[];
        final engine = FirstRunSetupEngine(
          retryDelay: Duration.zero,
          installer: (item, report) async {
            installed.add(item.packageName);
            return const FirstRunInstallOutcome.success();
          },
        );
        final items = [
          _item('done').copyWith(status: FirstRunItemStatus.done),
          _item('skipped').copyWith(status: FirstRunItemStatus.skipped),
          _item('failed').copyWith(
            status: FirstRunItemStatus.failed,
            attempts: 2,
            error: 'nope',
          ),
        ];
        final done = await engine.run(items, retryFailed: true);
        expect(installed, ['failed']);
        expect(done.every((i) => i.status.isReady), isTrue);
      },
    );

    test('reports live status transitions', () async {
      final seen = <FirstRunItemStatus>[];
      final engine = FirstRunSetupEngine(
        retryDelay: Duration.zero,
        onItemChanged: (item) => seen.add(item.status),
        installer: (item, report) async {
          report(FirstRunItemStatus.installing);
          return const FirstRunInstallOutcome.success();
        },
      );
      await engine.run([_item('a')]);
      expect(seen, [
        FirstRunItemStatus.downloading,
        FirstRunItemStatus.installing,
        FirstRunItemStatus.done,
      ]);
    });
  });

  group('FirstRunSetupState progress', () {
    test('progress counts settled items and reaches 100% with failures', () {
      final state = FirstRunSetupState(
        phase: FirstRunPhase.finished,
        items: [
          _item('a').copyWith(status: FirstRunItemStatus.done),
          _item('b').copyWith(status: FirstRunItemStatus.skipped),
          _item('c').copyWith(status: FirstRunItemStatus.failed),
          _item('d'),
        ],
      );
      expect(state.readyCount, 2);
      expect(state.failedCount, 1);
      expect(state.progress, 0.75);
      expect(state.progressPercent, 75);
    });
  });

  group('FirstRunSetupController (fakes, no network)', () {
    FirstRunSetupController controllerWith({
      required FirstRunProbe probe,
      FirstRunInstaller? installer,
      Future<FirstRunDiscovery> Function()? discoverer,
    }) {
      return FirstRunSetupController(
        probeOverride: () async => probe,
        installerOverride:
            installer ??
            (item, report) async => const FirstRunInstallOutcome.success(),
        discovererOverride:
            discoverer ??
            () async => (
              plugins: [_plugin('com.example.one'), _plugin('com.example.two')],
              partialFailures: 0,
            ),
        skipRefresh: true,
      );
    }

    test(
      'fresh install: bundled + all repo plugins, persisted complete',
      () async {
        final container = ProviderContainer(
          overrides: [
            firstRunSetupProvider.overrideWith(
              () => controllerWith(
                probe: (
                  realInstalledCount: 0,
                  installedPackages: <String>{},
                  repoUrls: ['universe'],
                ),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        final controller = container.read(firstRunSetupProvider.notifier);

        final decision = await controller.checkAndStart();
        expect(decision, FirstRunDecision.runSetup);
        // Popup state is set synchronously with the decision.
        expect(container.read(firstRunSetupProvider).shouldShow, isTrue);
        // Step 1 waits: no auto-download until Continue.
        expect(container.read(firstRunSetupProvider).onboardingStep, 1);
        await controller.continueOnboarding();

        final finished = await controller.waitForCompletion();
        expect(finished.phase, FirstRunPhase.finished);
        expect(finished.hasFailures, isFalse);
        // Bundled MovieSubLK + 2 repository plugins.
        expect(finished.totalCount, 3);
        expect(finished.readyCount, 3);
        expect(finished.items.first.source, FirstRunItemSource.bundled);
        final persisted = await const FirstRunSetupPersistence().read();
        expect(persisted.complete, isTrue);
      },
    );

    test('upgrade with plugins: silent, no popup, nothing installed', () async {
      var installs = 0;
      final container = ProviderContainer(
        overrides: [
          firstRunSetupProvider.overrideWith(
            () => controllerWith(
              probe: (
                realInstalledCount: 5,
                installedPackages: {'a', 'b', 'c', 'd', 'e'},
                repoUrls: ['universe'],
              ),
              installer: (item, report) async {
                installs++;
                return const FirstRunInstallOutcome.success();
              },
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(firstRunSetupProvider.notifier);

      final decision = await controller.checkAndStart();
      expect(decision, FirstRunDecision.markCompleteSilently);
      final state = container.read(firstRunSetupProvider);
      expect(state.shouldShow, isFalse);
      expect(state.phase, FirstRunPhase.complete);
      expect(installs, 0);
      // Persistence write is fire-and-forget; let it land.
      await Future<void>.delayed(Duration.zero);
      expect((await const FirstRunSetupPersistence().read()).complete, isTrue);
    });

    test(
      'offline discovery: bundled still installs, Retry/Continue state',
      () async {
        final container = ProviderContainer(
          overrides: [
            firstRunSetupProvider.overrideWith(
              () => controllerWith(
                probe: (
                  realInstalledCount: 0,
                  installedPackages: <String>{},
                  repoUrls: const [],
                ),
                discoverer: () async => throw Exception('no network'),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        final controller = container.read(firstRunSetupProvider.notifier);

        await controller.checkAndStart();
        await controller.continueOnboarding();
        final finished = await controller.waitForCompletion();
        expect(finished.phase, FirstRunPhase.offline);
        expect(finished.readyCount, 1); // bundled MovieSubLK
        expect(finished.message, contains('repository'));
        final persisted = await const FirstRunSetupPersistence().read();
        expect(persisted.incomplete, isTrue);
        expect(persisted.complete, isFalse);
      },
    );

    test(
      'failed plugin: finished with failure, incomplete persisted',
      () async {
        final container = ProviderContainer(
          overrides: [
            firstRunSetupProvider.overrideWith(
              () => controllerWith(
                probe: (
                  realInstalledCount: 0,
                  installedPackages: <String>{},
                  repoUrls: const [],
                ),
                installer: (item, report) async =>
                    item.packageName == 'com.example.two'
                    ? const FirstRunInstallOutcome.failure('dead link')
                    : const FirstRunInstallOutcome.success(),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        final controller = container.read(firstRunSetupProvider.notifier);

        await controller.checkAndStart();
        await controller.continueOnboarding();
        final finished = await controller.waitForCompletion();
        expect(finished.phase, FirstRunPhase.finished);
        expect(finished.failedCount, 1);
        final persisted = await const FirstRunSetupPersistence().read();
        expect(persisted.incomplete, isTrue);
        expect(persisted.failedPackages, ['com.example.two']);
      },
    );

    test('resume skips already-installed plugins', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        FirstRunSetupPersistence.statusKey: 'incomplete',
        FirstRunSetupPersistence.plannedPackagesKey: <String>[
          bundledPluginPackageName,
          'com.example.one',
          'com.example.two',
        ],
      });
      final installedNames = <String>[];
      final container = ProviderContainer(
        overrides: [
          firstRunSetupProvider.overrideWith(
            () => controllerWith(
              // Bundled + one repo plugin landed before the interruption;
              // the incomplete record resumes for the rest.
              probe: (
                realInstalledCount: 2,
                installedPackages: {
                  'com.example.one',
                  bundledPluginPackageName,
                },
                repoUrls: ['universe'],
              ),
              installer: (item, report) async {
                installedNames.add(item.packageName);
                return const FirstRunInstallOutcome.success();
              },
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(firstRunSetupProvider.notifier);

      final decision = await controller.checkAndStart();
      expect(decision, FirstRunDecision.resumeSetup);
      final finished = await controller.waitForCompletion();
      expect(installedNames, ['com.example.two']);
      expect(finished.readyCount, 3);
    });
  });

  group('FirstRunSetupSheet widget', () {
    testWidgets('shows live rows, progress, Retry and Continue', (
      tester,
    ) async {
      final initial = FirstRunSetupState(
        phase: FirstRunPhase.finished,
        shouldShow: true,
        onboardingStep: 2,
        message: '1 plugin could not be installed.',
        items: [
          _item('Alpha').copyWith(status: FirstRunItemStatus.done),
          _item('Beta').copyWith(
            status: FirstRunItemStatus.failed,
            error: 'Download failed.',
          ),
        ],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            firstRunSetupProvider.overrideWith(
              () => FirstRunSetupController(
                initialState: initial,
                skipRefresh: true,
              ),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: Center(child: FirstRunSetupSheet())),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Alpha'), findsOneWidget);
      expect(find.text('Beta'), findsOneWidget);
      expect(find.textContaining('100%'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Continue'), findsOneWidget);
      expect(find.text("Don't show again"), findsOneWidget);

      // Continue advances to the How to Use guide (step 3).
      await tester.tap(find.text('Continue'));
      await tester.pump();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(FirstRunSetupSheet)),
      );
      expect(container.read(firstRunSetupProvider).onboardingStep, 3);
      expect(find.text('Start Watching'), findsOneWidget);
    });

    testWidgets(
      'finished sheet never auto-closes',
      (tester) async {
        final initial = FirstRunSetupState(
          phase: FirstRunPhase.finished,
          shouldShow: true,
          onboardingStep: 2,
          items: [_item('Alpha').copyWith(status: FirstRunItemStatus.done)],
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              firstRunSetupProvider.overrideWith(
                () => FirstRunSetupController(
                  initialState: initial,
                  skipRefresh: true,
                ),
              ),
            ],
            child: const MaterialApp(
              home: Scaffold(body: Center(child: FirstRunSetupSheet())),
            ),
          ),
        );
        await tester.pump();
        final container = ProviderScope.containerOf(
          tester.element(find.byType(FirstRunSetupSheet)),
        );
        expect(container.read(firstRunSetupProvider).shouldShow, isTrue);
        await tester.pump(const Duration(seconds: 5));
        // No auto-close: user taps Continue when ready.
        expect(container.read(firstRunSetupProvider).shouldShow, isTrue);
      },
    );

    testWidgets('overlay renders nothing when setup should not show', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            firstRunSetupProvider.overrideWith(
              () => FirstRunSetupController(skipRefresh: true),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: Stack(children: [FirstRunSetupOverlay()])),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(FirstRunSetupSheet), findsNothing);
    });
  });
}
