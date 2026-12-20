import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/discord/discord_platform_spoofer.dart';
import 'package:watch_app/core/discord/discord_rpc.dart';
import 'package:watch_app/core/discord/premid_presence.dart';
import 'package:watch_app/core/discord/roxy_rpc.dart';
import 'package:watch_app/features/settings/discord_platform_spoofer_screen.dart';
import 'package:watch_app/features/settings/premid_settings_screen.dart';
import 'package:watch_app/features/settings/roxy_rpc_settings_screen.dart';

class _FakeDiscordRpc extends DiscordRpc {
  _FakeDiscordRpc(Dio dio, {required super.platformSpoofer}) : super(dio);

  final Map<String, Object> prefs = {};

  @override
  bool get premidEnabled => prefs['premidEnabled'] as bool? ?? true;

  @override
  bool get browsingShowsTitle => prefs['browsingTitle'] as bool? ?? true;

  @override
  bool get showWhenPaused => prefs['showPaused'] as bool? ?? true;

  @override
  bool get showPresenceButton => prefs['showButton'] as bool? ?? true;

  @override
  String get presenceButtonLabel => prefs['buttonLabel'] as String? ?? '';

  @override
  PreMiDConfig get premidConfig => PreMiDConfig(
    enabled: premidEnabled,
    animeCrunchyrollSpoof: prefs['premidAnimeCrunchyroll'] as bool? ?? true,
    movieNetflixSpoof: prefs['premidMovieNetflix'] as bool? ?? true,
    readingSpoof: prefs['premidReadingSpoof'] as bool? ?? true,
    readingEmoji: prefs['premidReadingEmoji'] as String? ?? '📖',
    privacyMode: prefs['premidPrivacyMode'] as bool? ?? false,
    titleAsPresence: prefs['premidTitleAsPresence'] as bool? ?? true,
    showBrowsingActivity: browsingShowsTitle,
    showCover: prefs['premidShowCover'] as bool? ?? true,
    showTimestamps: prefs['premidShowTimestamps'] as bool? ?? true,
    showSmallImages: prefs['premidShowSmallImages'] as bool? ?? true,
    showWhenPaused: showWhenPaused,
    netflixShowMovies: prefs['premidNetflixShowMovies'] as bool? ?? true,
    netflixShowSeries: prefs['premidNetflixShowSeries'] as bool? ?? true,
    netflixLogoType: prefs['premidNetflixLogoType'] as int? ?? 1,
    statusDisplayType: prefs['premidStatusDisplayType'] as int? ?? 0,
    showButton: showPresenceButton,
    buttonLabel: presenceButtonLabel,
  );

  @override
  RoxyRpcConfig get roxyConfig => RoxyRpcConfig(
    customRpcEnabled: prefs['roxyCustomRpcEnabled'] as bool? ?? false,
    overrideMediaPresence: prefs['roxyOverrideMedia'] as bool? ?? false,
    gameSpoofing: prefs['roxyGameSpoofing'] as bool? ?? false,
    customStatus: prefs['roxyCustomStatus'] as String? ?? '',
    customEmoji: prefs['roxyCustomEmoji'] as String? ?? '',
  );

  @override
  Future<void> setPreMiDPref(String key, Object value) async {
    prefs[key] = value;
  }

  @override
  Future<void> setRoxyPrefs(Map<String, Object> entries) async {
    prefs.addAll(entries);
  }

  @override
  Future<void> setPresencePref(String key, Object value) async {
    prefs[key] = value;
  }
}

void main() {
  late _FakeDiscordRpc rpc;
  late Dio dio;

  setUp(() async {
    await sl.reset();
    dio = Dio();
    final spoofer = DiscordPlatformSpoofer(
      readToken: () async => null,
      writeToken: (_) async {},
      clearToken: () async {},
    );
    rpc = _FakeDiscordRpc(dio, platformSpoofer: spoofer);
    sl.registerSingleton<DiscordRpc>(rpc);
  });

  tearDown(() async {
    await rpc.platformSpoofer.stopAll();
    dio.close();
    await sl.reset();
  });

  testWidgets('PreMiDSettingsScreen toggles integration and switches previews', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: PreMiDSettingsScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Enable PreMiD Integration'), findsOneWidget);
    expect(find.text('Anime → Crunchyroll Spoof'), findsOneWidget);
    expect(find.text('Movie & TV → Netflix Spoof'), findsOneWidget);

    expect(rpc.premidEnabled, isTrue);
    await tester.tap(find.text('Enable PreMiD Integration'));
    await tester.pumpAndSettle();
    expect(rpc.premidEnabled, isFalse);

    await tester.scrollUntilVisible(find.text('Novel (📖)'), 250);
    await tester.tap(find.text('Novel (📖)'));
    await tester.pumpAndSettle();
    expect(find.text('Playing 📖 Shadow Slave'), findsOneWidget);
  });

  testWidgets('RoxyRpcSettingsScreen renders custom status, game spoofing, and custom RPC', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: RoxyRpcSettingsScreen()));
    await tester.pumpAndSettle();

    expect(find.text('CUSTOM STATUS & EMOJI'), findsOneWidget);
    expect(find.text('Enable Game Spoofing'), findsOneWidget);
    expect(find.text('Enable Custom RPC'), findsOneWidget);

    await tester.tap(find.text('Enable Game Spoofing'));
    await tester.pumpAndSettle();
    expect(find.text('Wuthering Waves'), findsOneWidget);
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

    expect(rpc.platformSpoofer.selectedPlatforms, isEmpty);
    await tester.scrollUntilVisible(find.text('Spoof All Platforms'), -200);
    await tester.tap(find.text('Spoof All Platforms'));
    await tester.pumpAndSettle();
    expect(rpc.platformSpoofer.selectedPlatforms.length, SpoofPlatform.values.length);
    await tester.tap(find.text('Spoof All Platforms'));
    await tester.pumpAndSettle();
    expect(rpc.platformSpoofer.selectedPlatforms, isEmpty);
  });
}
