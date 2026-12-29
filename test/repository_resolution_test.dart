import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yumeflix/core/extensions/models/extension_plugin.dart';
import 'package:yumeflix/core/extensions/providers.dart';
import 'package:yumeflix/core/extensions/services/plugin_storage_service.dart';
import 'package:yumeflix/core/extensions/services/repository_service.dart';
import 'package:yumeflix/core/storage/settings_repository.dart';
import 'package:yumeflix/core/storage/storage_service.dart';
import 'package:yumeflix/features/extensions/providers/extensions_controller.dart';
import 'package:yumeflix/features/first_run/first_run.dart';

/// Fake HTTP layer: records every requested URL and answers from a handler,
/// so resolution order (direct first, shortener never) is directly
/// assertable with no network.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<String> requested = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requested.add(options.uri.toString());
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object body, [int status = 200]) {
  return ResponseBody.fromString(
    jsonEncode(body),
    status,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
}

/// The Undroid failure shape: connection reset, with raw OS text that must
/// never reach the user.
DioException _connectionReset(RequestOptions options) {
  return DioException(
    requestOptions: options,
    type: DioExceptionType.connectionError,
    error: const SocketException('Connection reset by peer'),
    message: 'Connection reset by peer (0x0)',
  );
}

RepositoryService _service(_FakeAdapter adapter) {
  final dio = Dio()..httpClientAdapter = adapter;
  return RepositoryService(dio);
}

const _megaRepo = {
  'name': 'SkyStream Universe Repository',
  'id': 'sky.universe',
  'description': 'SkyStream Universe plugins repository',
  'manifestVersion': 1,
  'repos': ['https://example.invalid/leaf/repo.json'],
};

const _leafRepo = {
  'name': 'Leaf Repo',
  'packageName': 'leaf.repo',
  'pluginLists': ['https://example.invalid/leaf/plugins.json'],
};

class _FakeStorage extends PluginStorageService {
  @override
  Future<List<ExtensionPlugin>> listInstalledPlugins() async => [];
}

class _FakeSettings extends SettingsRepository {
  _FakeSettings() : super(StorageService());

  @override
  bool getDevLoadAssets() => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('DefaultRepository alias / resolution order', () {
    test('yumeflix alias resolves direct with zero network calls', () async {
      final adapter = _FakeAdapter((_) async => _json(_megaRepo));
      final service = _service(adapter);

      expect(
        await service.parseRepoUrl('yumeflix'),
        DefaultRepository.directUrl,
      );
      expect(
        await service.parseRepoUrl('  YumeFlix  '),
        DefaultRepository.directUrl,
      );
      expect(adapter.requested, isEmpty);
    });

    test(
      'legacy shortcode and short link canonicalise direct, no fetch',
      () async {
        final adapter = _FakeAdapter((_) async => _json(_megaRepo));
        final service = _service(adapter);

        for (final input in [
          'universe',
          'sky-universe',
          'cutt.ly/sky-universe',
          'https://cutt.ly/sky-universe',
          'https://cutt.ly/sky-universe/',
          DefaultRepository.directUrl,
        ]) {
          expect(
            await service.parseRepoUrl(input),
            DefaultRepository.directUrl,
            reason: input,
          );
        }
        expect(adapter.requested, isEmpty);
        expect(adapter.requested.any((u) => u.contains('cutt.ly')), isFalse);
      },
    );

    test(
      'fetchRepository(yumeflix) hits the direct URL first and only',
      () async {
        final adapter = _FakeAdapter((options) async {
          expect(options.uri.toString(), DefaultRepository.directUrl);
          return _json(_megaRepo);
        });
        final repo = await _service(adapter).fetchRepository('yumeflix');

        expect(repo, isNotNull);
        expect(repo!.name, 'SkyStream Universe Repository');
        // Canonical identity, not the typed alias.
        expect(repo.url, DefaultRepository.directUrl);
        expect(repo.includedRepos, ['https://example.invalid/leaf/repo.json']);
        expect(adapter.requested, [DefaultRepository.directUrl]);
      },
    );

    test('full URLs and bare hosts still pass through', () async {
      final adapter = _FakeAdapter((_) async => _json(_megaRepo));
      final service = _service(adapter);
      expect(
        await service.parseRepoUrl('https://example.com/repo.json'),
        'https://example.com/repo.json',
      );
      expect(
        await service.parseRepoUrl('example.com/repo.json'),
        'https://example.com/repo.json',
      );
      expect(adapter.requested, isEmpty);
    });

    test('third-party shortcode still resolves via the shortener', () async {
      final adapter = _FakeAdapter((options) async {
        if (options.uri.toString() == 'https://cutt.ly/sky-mine') {
          return ResponseBody.fromString(
            '',
            301,
            headers: {
              'location': ['https://example.com/mine/repo.json'],
            },
          );
        }
        return ResponseBody.fromString('', 404);
      });
      expect(
        await _service(adapter).parseRepoUrl('mine'),
        'https://example.com/mine/repo.json',
      );
    });
  });

  group('friendly categorised repository errors', () {
    test('connection reset becomes offline, with no raw text', () async {
      final adapter = _FakeAdapter(
        (options) async => throw _connectionReset(options),
      );
      await expectLater(
        _service(adapter).fetchRepository('yumeflix'),
        throwsA(
          isA<RepositoryException>()
              .having(
                (e) => e.category,
                'category',
                RepositoryErrorCategory.offline,
              )
              .having((e) => e.message, 'message', contains('repository'))
              .having(
                (e) => e.toString(),
                'toString',
                isNot(contains('Connection reset')),
              )
              .having((e) => e.toString(), 'toString', isNot(contains('0x'))),
        ),
      );
      // Direct URL was attempted; the shortener never was.
      expect(adapter.requested, [DefaultRepository.directUrl]);
    });

    test('shortcode service reset is offline, not "does not exist"', () async {
      final adapter = _FakeAdapter(
        (options) async => throw _connectionReset(options),
      );
      await expectLater(
        _service(adapter).parseRepoUrl('somecode'),
        throwsA(
          isA<RepositoryException>()
              .having(
                (e) => e.category,
                'category',
                RepositoryErrorCategory.offline,
              )
              .having(
                (e) => e.message,
                'message',
                isNot(contains('Connection reset')),
              ),
        ),
      );
    });

    test('unknown shortcode is notFound', () async {
      final adapter = _FakeAdapter(
        (_) async => ResponseBody.fromString('', 404),
      );
      await expectLater(
        _service(adapter).parseRepoUrl('nosuchcode'),
        throwsA(
          isA<RepositoryException>().having(
            (e) => e.category,
            'category',
            RepositoryErrorCategory.notFound,
          ),
        ),
      );
    });

    test('404 manifest is notFound; 500 is server; junk is invalid', () async {
      final notFound = _FakeAdapter((_) async => _json({}, 404));
      await expectLater(
        _service(notFound).fetchRepository('https://example.com/r.json'),
        throwsA(
          isA<RepositoryException>().having(
            (e) => e.category,
            'category',
            RepositoryErrorCategory.notFound,
          ),
        ),
      );

      final server = _FakeAdapter((_) async => _json({}, 500));
      await expectLater(
        _service(server).fetchRepository('https://example.com/r.json'),
        throwsA(
          isA<RepositoryException>().having(
            (e) => e.category,
            'category',
            RepositoryErrorCategory.server,
          ),
        ),
      );

      final junk = _FakeAdapter(
        (_) async => ResponseBody.fromString('<html>hi</html>', 200),
      );
      await expectLater(
        _service(junk).fetchRepository('https://example.com/r.json'),
        throwsA(
          isA<RepositoryException>()
              .having(
                (e) => e.category,
                'category',
                RepositoryErrorCategory.invalid,
              )
              .having(
                (e) => e.message,
                'message',
                isNot(contains('pluginLists')),
              ),
        ),
      );
    });

    test('empty input is a friendly invalid error', () async {
      final adapter = _FakeAdapter((_) async => _json(_megaRepo));
      await expectLater(
        _service(adapter).parseRepoUrl('   '),
        throwsA(
          isA<RepositoryException>().having(
            (e) => e.category,
            'category',
            RepositoryErrorCategory.invalid,
          ),
        ),
      );
    });
  });

  group('ExtensionsController default seeding', () {
    ProviderContainer containerWith(_FakeAdapter adapter) {
      final container = ProviderContainer(
        overrides: [
          repositoryServiceProvider.overrideWithValue(_service(adapter)),
          pluginStorageServiceProvider.overrideWithValue(_FakeStorage()),
          settingsRepositoryProvider.overrideWithValue(_FakeSettings()),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    test(
      'fresh install offline: default repo seeded + visible placeholder',
      () async {
        final adapter = _FakeAdapter(
          (options) async => throw _connectionReset(options),
        );
        final container = containerWith(adapter);
        final controller = container.read(
          extensionsControllerProvider.notifier,
        );

        await controller.ensureInitialized();

        final state = container.read(extensionsControllerProvider);
        expect(state.repositories, hasLength(1));
        expect(state.repositories.single.url, DefaultRepository.directUrl);
        expect(state.repositories.single.name, DefaultRepository.name);
        expect(state.repositories.single.description, contains('online'));
        // Persisted for manual retry, seeded exactly once.
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getStringList(ExtensionsController.repoUrlsKey), [
          DefaultRepository.directUrl,
        ]);
        expect(
          prefs.getBool(ExtensionsController.defaultRepoSeededKey),
          isTrue,
        );
        // Only the direct URL was ever requested.
        expect(adapter.requested, [DefaultRepository.directUrl]);
      },
    );

    test('manual add "yumeflix" offline: friendly error, repo kept', () async {
      final adapter = _FakeAdapter(
        (options) async => throw _connectionReset(options),
      );
      final container = containerWith(adapter);
      final controller = container.read(extensionsControllerProvider.notifier);
      await controller.ensureInitialized();

      await controller.addRepository('yumeflix');

      final state = container.read(extensionsControllerProvider);
      expect(state, isA<ExtensionsError>());
      final message = (state as ExtensionsError).message;
      expect(message, isNot(contains('Connection reset')));
      expect(message, isNot(contains('0x')));
      expect(message, isNot(contains('shortcode service')));
      // Still visible + persisted for retry.
      expect(state.repositories, hasLength(1));
      expect(state.repositories.single.url, DefaultRepository.directUrl);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(ExtensionsController.repoUrlsKey), [
        DefaultRepository.directUrl,
      ]);
      expect(
        adapter.requested.every((u) => u == DefaultRepository.directUrl),
        isTrue,
      );
    });

    test('online: container expands to leaves, leaves persisted', () async {
      final adapter = _FakeAdapter((options) async {
        final url = options.uri.toString();
        if (url == DefaultRepository.directUrl) return _json(_megaRepo);
        if (url == 'https://example.invalid/leaf/repo.json') {
          return _json(_leafRepo);
        }
        if (url == 'https://example.invalid/leaf/plugins.json') {
          return _json([
            {
              'packageName': 'leaf.plugin',
              'name': 'Leaf Plugin',
              'url': 'https://example.invalid/leaf/plugin.sky',
              'version': 1,
            },
          ]);
        }
        return _json({}, 404);
      });
      final container = containerWith(adapter);
      final controller = container.read(extensionsControllerProvider.notifier);

      await controller.ensureInitialized();

      final state = container.read(extensionsControllerProvider);
      expect(state.repositories.map((r) => r.url), [
        'https://example.invalid/leaf/repo.json',
      ]);
      expect(
        state.availablePlugins['https://example.invalid/leaf/repo.json'],
        hasLength(1),
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(ExtensionsController.repoUrlsKey), [
        'https://example.invalid/leaf/repo.json',
      ]);
      expect(adapter.requested.first, DefaultRepository.directUrl);
      expect(adapter.requested.any((u) => u.contains('cutt.ly')), isFalse);
    });

    test('legacy persisted "universe" migrates to the direct URL', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        ExtensionsController.repoUrlsKey: <String>['universe'],
      });
      final adapter = _FakeAdapter(
        (options) async => throw _connectionReset(options),
      );
      final container = containerWith(adapter);
      await container
          .read(extensionsControllerProvider.notifier)
          .ensureInitialized();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(ExtensionsController.repoUrlsKey), [
        DefaultRepository.directUrl,
      ]);
      expect(adapter.requested, [DefaultRepository.directUrl]);
    });

    test('removed default repository is not re-seeded', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        ExtensionsController.defaultRepoSeededKey: true,
      });
      final adapter = _FakeAdapter((_) async => _json(_megaRepo));
      final container = containerWith(adapter);
      await container
          .read(extensionsControllerProvider.notifier)
          .ensureInitialized();

      final state = container.read(extensionsControllerProvider);
      expect(state.repositories, isEmpty);
      expect(adapter.requested, isEmpty);
    });

    test(
      'seedDefaultRepository persists + shows placeholder, no network',
      () async {
        final adapter = _FakeAdapter((_) async => _json(_megaRepo));
        final container = containerWith(adapter);
        final controller = container.read(
          extensionsControllerProvider.notifier,
        );

        await controller.seedDefaultRepository();

        final state = container.read(extensionsControllerProvider);
        expect(state.repositories, hasLength(1));
        expect(state.repositories.single.url, DefaultRepository.directUrl);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getStringList(ExtensionsController.repoUrlsKey), [
          DefaultRepository.directUrl,
        ]);
        expect(adapter.requested, isEmpty);
      },
    );
  });

  group('first-run offline honesty', () {
    test(
      'offline state: bundled ready, repository unreachable, never 100%',
      () {
        const state = FirstRunSetupState(
          phase: FirstRunPhase.offline,
          shouldShow: true,
          repositoryStatus: FirstRunRepositoryStatus.unreachable,
          items: [
            FirstRunItem(
              id: 'bundled:com.moviesublk.yumeflix',
              packageName: 'com.moviesublk.yumeflix',
              name: 'MovieSubLK',
              source: FirstRunItemSource.bundled,
              status: FirstRunItemStatus.done,
            ),
          ],
        );
        expect(state.bundledReady, isTrue);
        expect(state.repositoryUnreachable, isTrue);
        expect(state.repositoryReachable, isFalse);
        expect(state.totalIsKnown, isFalse);
        expect(state.progressIsIndeterminate, isTrue);
        expect(state.repositoryTotalCount, 0);
        expect(state.progress, lessThan(1));
        expect(state.progressPercent, isNot(100));
      },
    );

    test(
      'controller offline discovery exposes unreachable + honest copy',
      () async {
        final container = ProviderContainer(
          overrides: [
            firstRunSetupProvider.overrideWith(
              () => FirstRunSetupController(
                probeOverride: () async => (
                  realInstalledCount: 0,
                  installedPackages: <String>{},
                  repoUrls: const <String>[],
                ),
                installerOverride: (item, report) async =>
                    const FirstRunInstallOutcome.success(),
                discovererOverride: () async => throw const _OfflineForTest(),
                skipRefresh: true,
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
        expect(finished.repositoryUnreachable, isTrue);
        expect(finished.bundledReady, isTrue);
        expect(finished.readyCount, 1);
        expect(finished.progressPercent, isNot(100));
        expect(finished.message, contains('built-in plugin is ready'));
        expect(finished.message, contains('repository'));
        expect(finished.message, isNot(contains('Connection reset')));
      },
    );

    test(
      'seeded direct URL does not read as a custom repo (fresh install)',
      () {
        final decision = decideFirstRun(
          persistedComplete: false,
          persistedIncomplete: false,
          persistedPlannedPackages: const [],
          realInstalledCount: 0,
          installedPackages: const {},
          legacyGuideSeen: true,
          persistedRepoUrls: const [DefaultRepository.directUrl],
          defaultRepositoryShortcode: 'universe',
          defaultRepositoryAlias: 'yumeflix',
          defaultRepositoryUrl: DefaultRepository.directUrl,
        );
        expect(decision, FirstRunDecision.runSetup);
      },
    );

    test('engine sanitises raw transport errors from installers', () async {
      final engine = FirstRunSetupEngine(
        retryDelay: Duration.zero,
        maxAttempts: 1,
        installer: (item, report) async {
          throw const SocketException('Connection reset by peer (0x0)');
        },
      );
      final done = await engine.run([
        const FirstRunItem(
          id: 'repo:x',
          packageName: 'x',
          name: 'X',
          source: FirstRunItemSource.repository,
        ),
      ]);
      expect(done.single.status, FirstRunItemStatus.failed);
      expect(done.single.error, isNot(contains('Connection reset')));
      expect(done.single.error, isNot(contains('0x')));
      expect(done.single.error, contains('connection'));
    });
  });
}

/// Stand-in for the controller's private offline exception: any throw from
/// discovery must land in the same honest offline state.
class _OfflineForTest implements Exception {
  const _OfflineForTest();
}
