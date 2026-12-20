import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/discord/discord_platform_spoofer.dart';
import 'package:watch_app/core/discord/discord_rpc.dart';
import 'package:watch_app/features/settings/discord_platform_spoofer_screen.dart';
import 'package:watch_app/features/settings/premid_settings_screen.dart';

void main() {
  late Directory dir;
  late DiscordRpc rpc;
  late Dio dio;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('premid_spoofer_ui');
    Hive.init(dir.path);
    await Hive.openBox(DiscordRpc.boxName);
  });

  setUp(() async {
    await sl.reset();
    await Hive.box(DiscordRpc.boxName).clear();
    dio = Dio();
    final spoofer = DiscordPlatformSpoofer(
      readToken: () async => null,
      writeToken: (_) async {},
      clearToken: () async {},
    );
    rpc = DiscordRpc(dio, platformSpoofer: spoofer);
    sl.registerSingleton<DiscordRpc>(rpc);
  });

  tearDown(() async {
    await rpc.platformSpoofer.stopAll();
    dio.close();
    await sl.reset();
  });

  tearDownAll(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  testWidgets('PreMiDSettingsScreen toggles integration and switches previews', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: PreMiDSettingsScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Enable PreMiD Integration'), findsOneWidget);
    expect(find.text('Anime → Crunchyroll Spoof'), findsOneWidget);
    expect(find.text('Movie & TV → Netflix Spoof'), findsOneWidget);

    await tester.tap(find.text('Enable PreMiD Integration'));
    await tester.pumpAndSettle();
    expect(rpc.premidEnabled, isTrue);

    await tester.scrollUntilVisible(find.text('Novel (📖)'), 250);
    await tester.tap(find.text('Novel (📖)'));
    await tester.pumpAndSettle();
    expect(find.text('Playing 📖 Shadow Slave'), findsOneWidget);
  });

  testWidgets('DiscordPlatformSpooferScreen shows all 7 devices and toggles', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: DiscordPlatformSpooferScreen()),
    );
    await tester.pumpAndSettle();

    expect(find.text('Set Discord User Token'), findsOneWidget);
    expect(find.text('Spoof All Platforms'), findsOneWidget);
    for (final p in SpoofPlatform.values) {
      await tester.scrollUntilVisible(find.text(p.label), 200);
      expect(find.text(p.label), findsOneWidget);
    }

    await tester.scrollUntilVisible(find.text('Spoof All Platforms'), -200);
    await tester.tap(find.text('Spoof All Platforms'));
    await tester.pumpAndSettle();
    expect(rpc.platformSpoofer.selectedPlatforms, isEmpty);
  });
}
