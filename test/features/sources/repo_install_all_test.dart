import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/aniyomi/aniyomi_repo.dart';
import 'package:watch_app/core/mihon/mihon_extension_service.dart';
import 'package:watch_app/features/sources/aniyomi_repo_tab.dart';
import 'package:watch_app/features/sources/mihon_repo_tab.dart';

AniyomiRepoEntry _fakeEntry(String name, String pkg) => AniyomiRepoEntry(
  name: name,
  pkg: pkg,
  apk: '$pkg-v1.apk',
  lang: 'en',
  version: '1.0',
  code: 1,
  nsfw: false,
  sources: const [],
  repoBaseUrl: 'https://repo.example.com',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('repo_install_all_test_');
    Hive.init(tempDir.path);
    await Hive.openBox<String>(kAniyomiReposBoxName);
    await Hive.openBox<dynamic>('aniyomi_installed');
    await Hive.openBox<String>(kMihonReposBoxName);
    await Hive.openBox<dynamic>(MihonExtensionService.installedBoxName);
  });

  tearDownAll(() async {
    await Hive.close();
    await tempDir.delete(recursive: true);
  });

  setUp(() async {
    await Hive.box<String>(kAniyomiReposBoxName).clear();
    await Hive.box<dynamic>('aniyomi_installed').clear();
    await Hive.box<String>(kMihonReposBoxName).clear();
    await Hive.box<dynamic>(MihonExtensionService.installedBoxName).clear();
  });

  testWidgets('AniyomiRepoTab Install all installs only uninstalled entries', (
    tester,
  ) async {
    final installed = <String>{'pkg.already'};
    final called = <String>[];
    final entries = [
      _fakeEntry('Already', 'pkg.already'),
      _fakeEntry('One', 'pkg.one'),
      _fakeEntry('Two', 'pkg.two'),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AniyomiRepoTab(
            repoUrls: const ['https://repo.example.com'],
            onRemoveRepo: (_) {},
            fetchIndexFn: (_) async => entries,
            installedPkgsFn: installed.contains,
            installFn: (entry) async {
              called.add(entry.pkg);
              installed.add(entry.pkg);
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Install all (2)'), findsOneWidget);
    await tester.tap(find.text('Install all (2)'));
    await tester.pumpAndSettle();

    expect(called, ['pkg.one', 'pkg.two']);
    expect(find.text('Install all (2)'), findsNothing);
  });

  testWidgets('MihonRepoTab Install all installs only uninstalled entries', (
    tester,
  ) async {
    final installed = <String>{'pkg.already'};
    final called = <String>[];
    final entries = [
      _fakeEntry('Already', 'pkg.already'),
      _fakeEntry('Manga A', 'pkg.a'),
      _fakeEntry('Manga B', 'pkg.b'),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MihonRepoTab(
            repoUrls: const ['https://repo.example.com'],
            onRemoveRepo: (_) {},
            fetchIndexFn: (_) async => entries,
            installedPkgsFn: installed.contains,
            installFn: (entry) async {
              called.add(entry.pkg);
              installed.add(entry.pkg);
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Install all (2)'), findsOneWidget);
    await tester.tap(find.text('Install all (2)'));
    await tester.pumpAndSettle();

    expect(called, ['pkg.a', 'pkg.b']);
    expect(find.text('Install all (2)'), findsNothing);
  });
}
