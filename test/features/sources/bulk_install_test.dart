import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/aniyomi/aniyomi_repo.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/prefs/source_lang_prefs.dart';
import 'package:watch_app/core/provider/provider_downloader.dart';
import 'package:watch_app/core/provider/provider_manager.dart';
import 'package:watch_app/core/provider/provider_registry.dart';
import 'package:watch_app/core/provider/provider_repo_registry.dart';
import 'package:watch_app/features/sources/bulk_install_dialog.dart';
import 'package:watch_app/features/sources/bulk_install_plans.dart';

class _FakeFetcher implements ProviderJsFetcher {
  final fetched = <String>[];
  @override
  Future<CachedProvider> fetch({
    required String name,
    required String url,
    bool force = false,
  }) async {
    fetched.add(name);
    return CachedProvider(
      name: name,
      jsCode: 'function search() { return []; }',
      url: url,
      fetchedAt: DateTime.now(),
    );
  }

  @override
  Future<void> remove(String name) async {}
}

class _FakeRuntime implements ProviderRuntimeLoader {
  @override
  JsProvider? get(String id) => null;

  @override
  Future<void> load({
    required String sourceId,
    required String jsSource,
    String originRepoUrl = '',
    String displayName = '',
  }) async {}

  @override
  void setSettings(String sourceId, Map<String, dynamic> settings) {}

  @override
  void remove(String id) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BulkInstallRunner', () {
    test('limits parallel downloads and isolates failures', () async {
      var active = 0;
      var peakActive = 0;
      final ran = <String>[];

      final items = [
        for (var i = 0; i < 6; i++)
          BulkInstallItem(
            id: 'id-$i',
            name: 'Ext $i',
            install: () async {
              active++;
              if (active > peakActive) peakActive = active;
              await Future<void>.delayed(const Duration(milliseconds: 20));
              ran.add('Ext $i');
              active--;
              if (i == 2 || i == 4) {
                throw Exception('boom $i');
              }
            },
          ),
      ];

      final result = await BulkInstallRunner.run(items, maxConcurrent: 2);
      expect(peakActive, lessThanOrEqualTo(2));
      expect(ran.length, 6);
      expect(result.succeeded, 4);
      expect(result.cancelled, isFalse);
      expect(result.failures.map((f) => f.item.name), ['Ext 2', 'Ext 4']);
    });

    test('cancellation stops queueing remaining items', () async {
      var cancel = false;
      var started = 0;

      final items = [
        for (var i = 0; i < 6; i++)
          BulkInstallItem(
            id: 'id-$i',
            name: 'Ext $i',
            install: () async {
              started++;
              if (started >= 2) cancel = true;
              await Future<void>.delayed(const Duration(milliseconds: 15));
            },
          ),
      ];

      final result = await BulkInstallRunner.run(
        items,
        maxConcurrent: 1,
        isCancelled: () => cancel,
      );
      expect(result.cancelled, isTrue);
      expect(started, 2);
      expect(result.succeeded, 2);
    });
  });

  group('showBulkInstallFlow UI', () {
    testWidgets('confirms count, shows failures, and retries failed items', (
      tester,
    ) async {
      var failSecond = true;
      final attempts = <String, int>{};

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showBulkInstallFlow(
                  context,
                  sectionTitle: 'Test',
                  prepare: () async => [
                    BulkInstallItem(
                      id: 'a',
                      name: 'GoodSource',
                      install: () async {
                        attempts['GoodSource'] =
                            (attempts['GoodSource'] ?? 0) + 1;
                      },
                    ),
                    BulkInstallItem(
                      id: 'b',
                      name: 'FlakySource',
                      install: () async {
                        attempts['FlakySource'] =
                            (attempts['FlakySource'] ?? 0) + 1;
                        if (failSecond) throw Exception('network');
                      },
                    ),
                  ],
                ),
                child: const Text('Install all'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Install all'));
      await tester.pumpAndSettle();

      // Confirm dialog shows count and third-party warning.
      expect(find.text('Install 2 extensions?'), findsOneWidget);
      expect(find.textContaining('third-party code'), findsOneWidget);

      await tester.tap(find.text('Install 2'));
      await tester.pumpAndSettle();

      // Failure dialog lists failed name and offers Retry.
      expect(find.text('Install finished with errors'), findsOneWidget);
      expect(find.text('• FlakySource'), findsOneWidget);
      expect(find.text('Retry failed (1)'), findsOneWidget);

      failSecond = false;
      await tester.tap(find.text('Retry failed (1)'));
      await tester.pumpAndSettle();

      expect(attempts['GoodSource'], 1);
      expect(attempts['FlakySource'], 2);
      expect(find.text('Installed 1 extension'), findsOneWidget);
    });
  });

  group('bulk_install_plans filters', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('bulk_plans');
      Hive.init(dir.path);
      await sl.reset();
      await PlaybackPrefs.init();
      sl.registerSingleton<PlaybackPrefs>(PlaybackPrefs());
    });
    tearDown(() async {
      await sl.reset();
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test('zangetsuBulkItems skips installed and respects NSFW filter', () async {
      await ProviderReposRegistry.init();
      await ProviderRegistry.init();
      final repos = ProviderReposRegistry(dio: Dio());
      final registry = ProviderRegistry(
        downloader: _FakeFetcher(),
        manager: _FakeRuntime(),
        repos: repos,
      );
      sl.registerSingleton<ProviderReposRegistry>(repos);
      sl.registerSingleton<ProviderRegistry>(registry);

      final repoBox = Hive.box<Map>(ProviderReposRegistry.boxName);
      await repoBox.put('https://repo.example/manifest.json', {
        'url': 'https://repo.example/manifest.json',
        'name': 'TestRepo',
        'sources': [
          {
            'id': 'installed_src',
            'name': 'AlreadyInstalled',
            'version': '1.0.0',
            'type': 'anime',
            'lang': 'en',
            'file': 'a.js',
          },
          {
            'id': 'clean_src',
            'name': 'CleanSource',
            'version': '1.0.0',
            'type': 'anime',
            'lang': 'en',
            'file': 'b.js',
          },
          {
            'id': 'adult_src',
            'name': 'AdultSource',
            'version': '1.0.0',
            'type': 'anime',
            'lang': 'en',
            'file': 'c.js',
            'nsfw': true,
          },
        ],
      });
      await Hive.box<Map>(ProviderRegistry.boxName).put(
        ProviderRegistry.providerKey(
          'https://repo.example/manifest.json',
          'installed_src',
        ),
        {
          'name': 'installed_src',
          'url': 'https://repo.example/a.js',
          'originRepoUrl': 'https://repo.example/manifest.json',
          'displayName': 'AlreadyInstalled',
        },
      );

      await sl<PlaybackPrefs>().setNsfwSources(false);
      final filtered = await zangetsuBulkItems();
      expect(filtered.map((e) => e.name), ['CleanSource']);

      await sl<PlaybackPrefs>().setNsfwSources(true);
      final withNsfw = await zangetsuBulkItems();
      expect(withNsfw.map((e) => e.name), ['CleanSource', 'AdultSource']);
    });

    test('aniyomiBulkItems skips installed and respects lang + NSFW filters', () async {
      final langPrefs = AnimeLangPrefs();
      await langPrefs.init();
      sl.registerSingleton<AnimeLangPrefs>(langPrefs);
      await langPrefs.setEnabled({'en'});

      final entries = [
        AniyomiRepoEntry(
          name: 'EnglishInstalled',
          pkg: 'pkg.installed',
          apk: 'a.apk',
          lang: 'en',
          version: '1.0',
          code: 1,
          nsfw: false,
          sources: const [],
          repoBaseUrl: 'https://example.invalid',
          absoluteApkUrl: 'https://example.invalid/a.apk',
        ),
        AniyomiRepoEntry(
          name: 'EnglishNew',
          pkg: 'pkg.new',
          apk: 'b.apk',
          lang: 'en',
          version: '1.0',
          code: 1,
          nsfw: false,
          sources: const [],
          repoBaseUrl: 'https://example.invalid',
          absoluteApkUrl: 'https://example.invalid/b.apk',
        ),
        AniyomiRepoEntry(
          name: 'JapaneseHidden',
          pkg: 'pkg.ja',
          apk: 'c.apk',
          lang: 'ja',
          version: '1.0',
          code: 1,
          nsfw: false,
          sources: const [],
          repoBaseUrl: 'https://example.invalid',
          absoluteApkUrl: 'https://example.invalid/c.apk',
        ),
        AniyomiRepoEntry(
          name: 'AdultHidden',
          pkg: 'pkg.nsfw',
          apk: 'd.apk',
          lang: 'en',
          version: '1.0',
          code: 1,
          nsfw: true,
          sources: const [],
          repoBaseUrl: 'https://example.invalid',
          absoluteApkUrl: 'https://example.invalid/d.apk',
        ),
      ];

      await sl<PlaybackPrefs>().setShowNsfwAniyomi(false);
      final items = await aniyomiBulkItems(
        repoUrl: 'https://repo.example',
        fetchIndexFn: (_) async => entries,
        installedPkgsFn: (pkg) => pkg == 'pkg.installed',
        installFn: (_) async {},
      );
      expect(items.map((e) => e.name), ['EnglishNew']);
    });
  });
}
