import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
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
    FlutterSecureStorage.setMockInitialValues({});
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

  Future<void> emitSdkStatus(String status) async {
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('status', status),
      ),
      (_) {},
    );
  }

  test(
    'SDK watching preserves authorized App ID, updates card in place on switch, and omits smallImage/buttons',
    () async {
      final rpc = await connectedRpc();
      expect(rpc.connectionState, DiscordPresenceConnectionState.initializing);
      await emitSdkStatus('connection:Ready:error=0:detail=0');
      expect(rpc.connectionState, DiscordPresenceConnectionState.connected);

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

      // Switching to Crunchyroll updates the existing card in place under DiscordConfig.applicationId.
      await rpc.setSpoofService(SpoofService.crunchyroll);
      await Future<void>.delayed(Duration.zero);
      expect(rpc.activeApplicationId, DiscordConfig.applicationId);
      expect(calls.where((c) => c.method == 'start'), hasLength(1));

      activity = lastActivity();
      expect(activity['type'], 3);
      expect(activity['application_id'], DiscordConfig.applicationId);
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

      // Switching to Netflix updates immediately in place without creating a second connection.
      await rpc.setSelectedSpoofProfile(SpoofService.netflix);
      await Future<void>.delayed(Duration.zero);
      expect(calls.where((c) => c.method == 'start'), hasLength(1));
      expect(calls.where((c) => c.method == 'close'), isEmpty);

      activity = lastActivity();
      expect(activity['application_id'], DiscordConfig.applicationId);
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
      expect(calls.where((c) => c.method == 'start'), hasLength(1));
      activity = lastActivity();
      expect(activity['application_id'], DiscordConfig.applicationId);
      expect(activity['name'], 'Frieren');
      expect(activity['details'], 'Episode 4');
      expect(activity.containsKey('state'), isFalse);
      expect(activity.containsKey('buttons'), isFalse);
      final offAssets = Map<String, dynamic>.from(activity['assets'] as Map);
      expect(offAssets['large_image'], 'https://example.invalid/poster.jpg');
      expect(offAssets.containsKey('small_image'), isFalse);
      expect(offAssets.containsKey('small_text'), isFalse);

      // Toggling ON again restores the saved Netflix profile on the same connection.
      await rpc.setSpoofEnabled(true);
      await Future<void>.delayed(Duration.zero);
      expect(calls.where((c) => c.method == 'start'), hasLength(1));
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

      // Disabling master Rich Presence sets connectionState to disabled cleanly.
      await rpc.setEnabled(false);
      await Future<void>.delayed(Duration.zero);
      expect(rpc.connectionState, DiscordPresenceConnectionState.disabled);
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

    // Switching to Crunchyroll updates active browsing presence under DiscordConfig.applicationId.
    await rpc.setSpoofService(SpoofService.crunchyroll);
    await Future<void>.delayed(Duration.zero);
    activity = lastActivity();
    expect(activity['name'], 'Crunchyroll');
    expect(activity['details'], 'Reading Vinland Saga');
    expect(activity['application_id'], DiscordConfig.applicationId);
    expect((activity['assets'] as Map)['small_image'], isNull);

    // Switching to Netflix updates immediately too; without poster it uses logoUrl.
    await rpc.setBrowsing(title: 'Dark');
    await Future<void>.delayed(const Duration(milliseconds: 450));
    await rpc.setSelectedSpoofProfile(SpoofService.netflix);
    await Future<void>.delayed(Duration.zero);
    activity = lastActivity();
    expect(activity['name'], 'Netflix');
    expect(activity['details'], 'Reading Dark');
    expect(activity['application_id'], DiscordConfig.applicationId);
    expect((activity['assets'] as Map)['large_image'], SpoofService.netflix.logoUrl);
    expect(calls.where((c) => c.method == 'start'), hasLength(1));
  });

  test('handles SDK initialization failures and disconnects explicitly', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'start') {
        throw PlatformException(
          code: 'DISCORD_SDK_UNAVAILABLE',
          message: 'Discord native library could not load',
        );
      }
      return null;
    });

    final rpc = await connectedRpc();
    await Future<void>.delayed(Duration.zero);
    expect(rpc.connectionState, DiscordPresenceConnectionState.failed);
    expect(rpc.lastSdkError, 'Discord native library could not load');

    // Recover when native SDK starts working and emits Ready -> Disconnected.
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    await rpc.setEnabled(false);
    await rpc.setEnabled(true);
    await Future<void>.delayed(Duration.zero);
    await emitSdkStatus('connection:Ready:error=0:detail=0');
    expect(rpc.connectionState, DiscordPresenceConnectionState.connected);
    expect(rpc.lastSdkError, isNull);

    await emitSdkStatus('connection:Disconnected:error=0:detail=0');
    expect(rpc.connectionState, DiscordPresenceConnectionState.disconnected);
  });

  test('spoof service preference is saved per user across restarts', () async {
    final store = ViewerProfileStore();
    await store.loadForUser(attemptRemote: false);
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
