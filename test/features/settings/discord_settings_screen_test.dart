import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/discord/discord_login_channel.dart';
import 'package:watch_app/core/discord/discord_platform_spoofer.dart';
import 'package:watch_app/core/discord/discord_rpc.dart';
import 'package:watch_app/features/settings/discord_settings_screen.dart';

class _Discord extends DiscordRpc {
  _Discord()
    : super(
        Dio(),
        platformSpoofer: DiscordPlatformSpoofer(
          readToken: () async => null,
          writeToken: (_) async {},
          clearToken: () async {},
        ),
      );
  bool connected = true;
  bool active = true;
  final preferences = <String, Object>{};

  @override
  bool get loggedIn => connected;
  @override
  bool get enabled => active;
  @override
  String get displayName => 'Krishna';
  @override
  String get username => 'krishna';
  @override
  String get avatarUrl => '';
  @override
  String get presenceStatus =>
      preferences['presenceStatus'] as String? ?? 'online';
  @override
  bool get showWhenPaused => preferences['showPaused'] as bool? ?? true;
  @override
  bool get browsingShowsTitle => preferences['browsingTitle'] as bool? ?? true;
  @override
  Future<void> setEnabled(bool value) async => active = value;
  @override
  Future<void> setPresencePref(String key, Object value) async {
    preferences[key] = value;
  }
}

void main() {
  late _Discord rpc;
  setUp(() async {
    await sl.reset();
    rpc = _Discord();
    sl.registerSingleton<DiscordRpc>(rpc);
  });
  tearDown(() => sl.reset());

  Widget screen() => const MaterialApp(home: DiscordSettingsScreen());

  testWidgets('keeps Rich Presence, Show when paused, Show browsing title & PreMiD links', (
    tester,
  ) async {
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();
    expect(find.byType(Switch), findsNWidgets(3));
    expect(find.text('PreMiD'), findsOneWidget);
    expect(find.text('Custom RPC & Status (Roxy+)'), findsOneWidget);
    expect(find.text('Device Spoofer'), findsOneWidget);
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(rpc.enabled, isFalse);
    await tester.tap(find.byType(Switch).at(1));
    await tester.pumpAndSettle();
    expect(rpc.preferences['showPaused'], isFalse);
  });

  testWidgets('Discord status offers four choices and saves the selection', (
    tester,
  ) async {
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discord status'));
    await tester.pumpAndSettle();
    for (final label in ['Online', 'Idle', 'Do not disturb', 'Invisible']) {
      expect(find.text(label), findsWidgets);
    }
    await tester.tap(find.text('Idle').last);
    await tester.pumpAndSettle();
    expect(rpc.presenceStatus, 'idle');
    expect(find.text('Idle'), findsOneWidget);
  });

  testWidgets('PreMiD Crunchyroll preview renders on screen', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Watching BLEACH: Thousand-Year Blood War'),
      250,
    );
    expect(find.text('Watching BLEACH: Thousand-Year Blood War'), findsOneWidget);
    expect(find.text('Episode 1 · The Blood Warfare'), findsOneWidget);
    expect(find.text('on Crunchyroll'), findsOneWidget);
  });

  testWidgets('signed-out screen offers WebView/QR Connect Discord and manual token fallback', (
    tester,
  ) async {
    rpc.connected = false;
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();
    expect(find.text('Connect Discord'), findsOneWidget);
    expect(find.text('Connect with Token (Manual)'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    expect(find.text('Krishna'), findsNothing);
    expect(find.text('Discord status'), findsNothing);
    final res = await tester.runAsync(() => DiscordLoginChannel.openLogin(isTv: true));
    expect(res, isNull);
  });
}
