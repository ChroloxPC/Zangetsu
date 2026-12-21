import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/discord/discord_config.dart';
import 'package:watch_app/core/discord/discord_presence.dart';
import 'package:watch_app/core/discord/discord_rpc.dart';
import 'package:watch_app/core/discord/discord_sdk_gateway.dart';
import 'package:watch_app/core/privacy/incognito_mode.dart';
import 'package:watch_app/core/profiles/viewer_profile.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('zangetsu/discord_presence');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory dir;
  late List<MethodCall> calls;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('discord_spoof');
    Hive.init(dir.path);
    await sl.reset();
    await IncognitoMode.init();
    await IncognitoMode.set(false);
    await DiscordRpc.init();
    await ViewerProfileStore.init();
    debugSupportsNativeDiscordPresenceOverride = true;
    calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() async {
    debugSupportsNativeDiscordPresenceOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
    await sl.reset();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Future<DiscordRpc> connectedRpc({
    String userId = 'u1',
    String username = 'alice',
  }) async {
    final box = Hive.box(DiscordRpc.boxName);
    await box.put('enabled', true);
    await box.put('accessToken', 'oauth-token');
    await box.put('userId', userId);
    await box.put('username', username);
    final rpc = DiscordRpc(Dio());
    await rpc.start();
    await Future<void>.delayed(Duration.zero);
    return rpc;
  }

  Map<String, dynamic> lastActivity() {
    final update = calls.lastWhere((c) => c.method == 'update');
    return Map<String, dynamic>.from(
      (update.arguments as Map)['activity'] as Map,
    );
  }

  test(
    'SDK watching uses service logo as largeImage, omits smallImage/buttons, and updates immediately on switch',
    () async {
      final rpc = await connectedRpc();
      await rpc.setWatching(
        title: 'Frieren',
        episodeLabel: 'Episode 4',
        posterUrl: 'https://example.invalid/poster.jpg',
        position: const Duration(minutes: 2),
        duration: const Duration(minutes: 24),
        playing: true,
        openUrl: 'https://zangetsu.online/open/?s=1',
      );
      await Future<void>.delayed(const Duration(milliseconds: 450));

      var activity = lastActivity();
      expect(activity['type'], 3);
      expect(activity['name'], 'Frieren');
      expect(activity['details'], 'Episode 4');
      expect(activity.containsKey('state'), isFalse);
      expect(activity['application_id'], DiscordConfig.applicationId);
      expect(activity.containsKey('buttons'), isFalse);
      final assets = Map<String, dynamic>.from(activity['assets'] as Map);
      expect(assets['large_image'], 'https://example.invalid/poster.jpg');
      expect(assets.containsKey('small_image'), isFalse);
      expect(assets.containsKey('small_text'), isFalse);
      expect(activity['timestamps'], isA<Map>());

      // Switching to Crunchyroll pushes immediately with Crunchyroll logo.
      await rpc.setSpoofService(SpoofService.crunchyroll);
      await Future<void>.delayed(Duration.zero);
      activity = lastActivity();
      expect(activity['type'], 3);
      expect(activity['name'], 'Crunchyroll');
      expect(activity['details'], 'Frieren');
      expect(activity['state'], 'Episode 4');
      expect(activity['details'], isNot(contains('Crunchyroll')));
      expect(activity['state'], isNot(contains('Crunchyroll')));
      final crAssets = Map<String, dynamic>.from(activity['assets'] as Map);
      expect(crAssets['large_image'], SpoofService.crunchyroll.logoUrl);
      expect(crAssets.containsKey('small_image'), isFalse);
      expect(crAssets.containsKey('small_text'), isFalse);
      expect(activity.containsKey('buttons'), isFalse);

      // Switching to Netflix updates immediately with Netflix logo.
      await rpc.setSelectedSpoofProfile(SpoofService.netflix);
      await Future<void>.delayed(Duration.zero);
      activity = lastActivity();
      expect(activity['name'], 'Netflix');
      expect(activity['details'], 'Frieren');
      expect(activity['state'], 'Episode 4');
      expect(activity['details'], isNot(contains('Netflix')));
      expect(activity['state'], isNot(contains('Netflix')));
      final nfAssets = Map<String, dynamic>.from(activity['assets'] as Map);
      expect(nfAssets['large_image'], SpoofService.netflix.logoUrl);
      expect(nfAssets.containsKey('small_image'), isFalse);
      expect(nfAssets.containsKey('small_text'), isFalse);

      // Toggling OFF restores normal activity while preserving Netflix choice.
      await rpc.setSpoofEnabled(false);
      await Future<void>.delayed(Duration.zero);
      expect(rpc.spoofEnabled, isFalse);
      expect(rpc.selectedSpoofProfile, SpoofService.netflix);
      activity = lastActivity();
      expect(activity['name'], 'Frieren');
      expect(activity['details'], 'Episode 4');
      expect(activity.containsKey('state'), isFalse);
      expect(activity.containsKey('buttons'), isFalse);
      final offAssets = Map<String, dynamic>.from(activity['assets'] as Map);
      expect(offAssets['large_image'], 'https://example.invalid/poster.jpg');
      expect(offAssets.containsKey('small_image'), isFalse);
      expect(offAssets.containsKey('small_text'), isFalse);

      // Toggling ON again restores the saved Netflix profile.
      await rpc.setSpoofEnabled(true);
      await Future<void>.delayed(Duration.zero);
      activity = lastActivity();
      expect(activity['name'], 'Netflix');
      expect(
        (activity['assets'] as Map)['large_image'],
        SpoofService.netflix.logoUrl,
      );

      // Pause omits timestamps; clear drops presence.
      await rpc.setWatching(
        title: 'Frieren',
        episodeLabel: 'Episode 4',
        posterUrl: 'https://example.invalid/poster.jpg',
        position: const Duration(minutes: 2),
        duration: const Duration(minutes: 24),
        playing: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(lastActivity().containsKey('timestamps'), isFalse);

      rpc.clear();
      await Future<void>.delayed(Duration.zero);
      expect(calls.last.method, 'clear');
    },
  );

  test('browsing uses Reading and respects active service profile without Zangetsu branding', () async {
    final rpc = await connectedRpc();
    await rpc.setBrowsing(
      title: 'Vinland Saga',
      posterUrl: 'https://example.invalid/vs.jpg',
    );
    await Future<void>.delayed(const Duration(milliseconds: 450));
    var activity = lastActivity();
    expect(activity['details'], 'Reading Vinland Saga');
    expect(activity['name'], 'Streaming');
    expect(activity['application_id'], DiscordConfig.applicationId);

    // Switching to Crunchyroll updates active browsing presence immediately.
    await rpc.setSpoofService(SpoofService.crunchyroll);
    await Future<void>.delayed(Duration.zero);
    activity = lastActivity();
    expect(activity['name'], 'Crunchyroll');
    expect(activity['details'], 'Reading Vinland Saga');
    expect((activity['assets'] as Map)['small_image'], isNull);

    // Switching to Netflix updates immediately too; without poster it uses logoUrl.
    await rpc.setBrowsing(title: 'Dark');
    await Future<void>.delayed(const Duration(milliseconds: 450));
    await rpc.setSelectedSpoofProfile(SpoofService.netflix);
    await Future<void>.delayed(Duration.zero);
    activity = lastActivity();
    expect(activity['name'], 'Netflix');
    expect(activity['details'], 'Reading Dark');
    expect((activity['assets'] as Map)['large_image'], SpoofService.netflix.logoUrl);

    expect(SpoofService.crunchyroll.supportsDedicatedOAuth, isFalse);
    expect(SpoofService.netflix.supportsDedicatedOAuth, isFalse);
    expect(rpc.tokenApplicationId, DiscordConfig.applicationId);
    expect(rpc.requestedApplicationId, SpoofService.netflix.referenceAppId);
    expect(rpc.activeApplicationId, DiscordConfig.applicationId);
    expect(rpc.isSpoofIdentityApplied, isFalse);
    expect(rpc.identityLimitationReason, contains('926541425682829352'));
    expect(rpc.identityLimitationReason, contains(DiscordConfig.applicationId));
    expect(calls.where((c) => c.method == 'close'), isEmpty);
    final start = calls.firstWhere((c) => c.method == 'start').arguments as Map;
    expect(start['applicationId'], DiscordConfig.applicationId);
    expect(activity['application_id'], DiscordConfig.applicationId);
  });

  test('never reuses Zangetsu OAuth token under third-party App IDs across profile switches', () async {
    final rpc = await connectedRpc();
    await rpc.setWatching(
      title: 'Attack on Titan',
      episodeLabel: 'Episode 12',
      posterUrl: 'https://example.invalid/aot.jpg',
      position: const Duration(minutes: 4),
      duration: const Duration(minutes: 24),
      playing: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 450));

    for (final profile in [SpoofService.crunchyroll, SpoofService.netflix]) {
      await rpc.setSpoofService(profile);
      await Future<void>.delayed(Duration.zero);
      expect(rpc.isProfileIdentityAuthorized(profile), isFalse);
      expect(rpc.activeApplicationId, DiscordConfig.applicationId);
      expect(rpc.isSpoofIdentityApplied, isFalse);
      final activity = lastActivity();
      expect(activity['name'], profile.label);
      expect(activity['application_id'], DiscordConfig.applicationId);
      expect(calls.where((c) => c.method == 'close'), isEmpty);
    }

    // Master toggle OFF clears requested spoof ID & limitation without disconnecting.
    await rpc.setSpoofEnabled(false);
    await Future<void>.delayed(Duration.zero);
    expect(rpc.requestedApplicationId, DiscordConfig.applicationId);
    expect(rpc.identityLimitationReason, isNull);
    expect(calls.where((c) => c.method == 'close'), isEmpty);
  });

  test('spoof service preference is saved per user across restarts', () async {
    final store = ViewerProfileStore();
    await store.initAccount(null);
    sl.registerSingleton<ViewerProfileStore>(store);

    final rpcA = await connectedRpc(userId: 'user-a', username: 'alice');
    await rpcA.setSpoofService(SpoofService.netflix);
    expect(rpcA.spoofService, SpoofService.netflix);

    // Different Discord account has its own preference.
    final rpcB = await connectedRpc(userId: 'user-b', username: 'bob');
    expect(rpcB.spoofService, isNull);
    await rpcB.setSpoofService(SpoofService.crunchyroll);
    expect(rpcB.spoofService, SpoofService.crunchyroll);

    // Returning to user-a preserves Netflix.
    final rpcA2 = await connectedRpc(userId: 'user-a', username: 'alice');
    expect(rpcA2.spoofService, SpoofService.netflix);
  });

  test('spoof service stays null when Social SDK is unavailable', () async {
    debugSupportsNativeDiscordPresenceOverride = false;
    final rpc = DiscordRpc(Dio());
    await rpc.start();
    await rpc.setSpoofService(SpoofService.netflix);
    expect(rpc.spoofService, isNull);
  });
}
