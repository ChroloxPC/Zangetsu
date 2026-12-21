import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/app_config.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/update/update_service.dart';
import 'package:watch_app/features/settings/settings_screen.dart';
import 'package:watch_app/features/settings/settings_search_index.dart';
import 'package:watch_app/features/update/update_dialog.dart';
import 'package:watch_app/l10n/app_localizations_en.dart';
import 'package:hive/hive.dart';

void main() {
  tearDown(() async {
    debugAppSelfUpdateEnabledOverride = null;
    await sl.reset();
  });

  test('self-update flag defaults to false and gates UpdateService', () async {
    expect(kAppSelfUpdateEnabled, isFalse);
    expect(isAppSelfUpdateEnabled, isFalse);

    final svc = UpdateService();
    expect(await svc.checkForUpdate(), isNull);
    expect(
      () => svc.downloadApk('https://example.invalid/app.apk'),
      throwsStateError,
    );
    expect(await svc.installApk(File('/nonexistent.apk')), isFalse);
  });

  testWidgets('maybeShowUpdateDialog and confirmJoinBeta no-op when frozen', (
    tester,
  ) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            ctx = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    await maybeShowUpdateDialog(ctx, manual: true);
    await tester.pump();
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(await confirmJoinBeta(ctx), isFalse);
  });

  for (final isTv in [false, true]) {
    testWidgets(
      'AboutSettingsScreen hides update controls when frozen (tv=$isTv)',
      (tester) async {
        sl.registerSingleton<AppMode>(AppMode(isTv: isTv));
        await tester.pumpWidget(const MaterialApp(home: AboutSettingsScreen()));
        await tester.pumpAndSettle();

        expect(find.text('Check for updates'), findsNothing);
        expect(find.text('Beta updates'), findsNothing);
      },
    );
  }

  test('settings search hides checkForUpdates and betaUpdates when frozen', () async {
    final dir = await Directory.systemTemp.createTemp('freeze_search');
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });
    Hive.init(dir.path);
    await Hive.openBox(PlaybackPrefs.boxName);
    final leaves = mobileSettingsLeaves(
      AppLocalizationsEn(),
      PlaybackPrefs(),
      android: true,
      handheld: true,
      wallpaper: true,
      shadersReady: true,
      novelPaginated: true,
      listAnimations: true,
      signedIn: true,
      discord: true,
      remote: true,
    ).toList();
    expect(leaves.any((l) => l.anchor == 'checkForUpdates'), isFalse);
    expect(leaves.any((l) => l.anchor == 'betaUpdates'), isFalse);

    debugAppSelfUpdateEnabledOverride = true;
    final reenabled = mobileSettingsLeaves(
      AppLocalizationsEn(),
      PlaybackPrefs(),
      android: true,
      handheld: true,
      wallpaper: true,
      shadersReady: true,
      novelPaginated: true,
      listAnimations: true,
      signedIn: true,
      discord: true,
      remote: true,
    ).toList();
    expect(reenabled.any((l) => l.anchor == 'checkForUpdates'), isTrue);
    expect(reenabled.any((l) => l.anchor == 'betaUpdates'), isTrue);
  });
}
