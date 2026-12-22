import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/discord/discord_config.dart';
import 'package:watch_app/core/discord/discord_desktop_ipc_gateway.dart';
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
    'SDK watching switches real Application ID via tokenless local RPC without reusing OAuth token or interrupting playback',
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

      // Switching to Crunchyroll starts tokenless local RPC under 981509069309354054.
      await rpc.setSpoofService(SpoofService.crunchyroll);
      await Future<void>.delayed(Duration.zero);
      expect(rpc.identityStatus, DiscordIdentityStatus.connecting);
      expect(rpc.isSpoofIdentityApplied, isFalse);
      var start = calls.lastWhere((c) => c.method == 'start').arguments as Map;
      expect(start['applicationId'], '981509069309354054');
      expect(start.containsKey('token'), isFalse);

      await emitSdkStatus('published:ok');
      expect(rpc.identityStatus, DiscordIdentityStatus.active);
      expect(rpc.isSpoofIdentityApplied, isTrue);
      expect(rpc.activeApplicationId, '981509069309354054');

      activity = lastActivity();
      expect(activity['type'], 3);
      expect(activity['application_id'], '981509069309354054');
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

      // Switching to Netflix updates immediately under 926541425682829352 without calling close.
      await rpc.setSelectedSpoofProfile(SpoofService.netflix);
      await Future<void>.delayed(Duration.zero);
      start = calls.lastWhere((c) => c.method == 'start').arguments as Map;
      expect(start['applicationId'], '926541425682829352');
      expect(start.containsKey('token'), isFalse);
      await emitSdkStatus('published:ok');
      expect(rpc.activeApplicationId, '926541425682829352');

      activity = lastActivity();
      expect(activity['application_id'], '926541425682829352');
      expect(activity['name'], 'Netflix');
      expect(activity['details'], 'Frieren');
      expect(activity['state'], 'Episode 4');
      expect(activity['details'], isNot(contains('Netflix')));
      expect(activity['state'], isNot(contains('Netflix')));
      final nfAssets = Map<String, dynamic>.from(activity['assets'] as Map);
      expect(nfAssets['large_image'], SpoofService.netflix.logoUrl);
      expect(nfAssets.containsKey('small_image'), isFalse);
      expect(nfAssets.containsKey('small_text'), isFalse);
      expect(calls.where((c) => c.method == 'close'), isEmpty);

      // Toggling OFF restores normal OAuth activity while preserving Netflix choice.
      await rpc.setSpoofEnabled(false);
      await Future<void>.delayed(Duration.zero);
      expect(rpc.spoofEnabled, isFalse);
      expect(rpc.selectedSpoofProfile, SpoofService.netflix);
      expect(rpc.identityStatus, DiscordIdentityStatus.normal);
      start = calls.lastWhere((c) => c.method == 'start').arguments as Map;
      expect(start['applicationId'], DiscordConfig.applicationId);
      expect(start['token'], 'oauth-token');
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

      // Toggling ON again restores the saved Netflix profile.
      await rpc.setSpoofEnabled(true);
      await Future<void>.delayed(Duration.zero);
      start = calls.lastWhere((c) => c.method == 'start').arguments as Map;
      expect(start['applicationId'], '926541425682829352');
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

    // Switching to Crunchyroll updates active browsing presence under 981509069309354054.
    await rpc.setSpoofService(SpoofService.crunchyroll);
    await Future<void>.delayed(Duration.zero);
    activity = lastActivity();
    expect(activity['name'], 'Crunchyroll');
    expect(activity['details'], 'Reading Vinland Saga');
    expect(activity['application_id'], '981509069309354054');
    expect((activity['assets'] as Map)['small_image'], isNull);

    // Switching to Netflix updates immediately too; without poster it uses logoUrl.
    await rpc.setBrowsing(title: 'Dark');
    await Future<void>.delayed(const Duration(milliseconds: 450));
    await rpc.setSelectedSpoofProfile(SpoofService.netflix);
    await Future<void>.delayed(Duration.zero);
    activity = lastActivity();
    expect(activity['name'], 'Netflix');
    expect(activity['details'], 'Reading Dark');
    expect(activity['application_id'], '926541425682829352');
    expect((activity['assets'] as Map)['large_image'], SpoofService.netflix.logoUrl);
  });

  test('falls back cleanly to authorized OAuth display profile when local RPC rejects, without reusing Zangetsu token under third-party App ID', () async {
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

    await rpc.setSpoofService(SpoofService.netflix);
    await Future<void>.delayed(Duration.zero);
    final attemptStart =
        calls.lastWhere((c) => c.method == 'start').arguments as Map;
    expect(attemptStart['applicationId'], '926541425682829352');
    expect(attemptStart.containsKey('token'), isFalse);

    await emitSdkStatus('published:error=2:http=403:code=0');
    await Future<void>.delayed(Duration.zero);
    expect(rpc.identityStatus, DiscordIdentityStatus.rejected);
    expect(rpc.isSpoofIdentityApplied, isFalse);
    expect(rpc.isUsingDisplayFallback, isTrue);
    expect(rpc.activeApplicationId, DiscordConfig.applicationId);
    expect(rpc.identityLimitationReason, contains('published:error='));
    expect(rpc.identityLimitationReason, contains(DiscordConfig.applicationId));

    final fallbackStart =
        calls.lastWhere((c) => c.method == 'start').arguments as Map;
    expect(fallbackStart['applicationId'], DiscordConfig.applicationId);
    expect(fallbackStart['token'], 'oauth-token');
    final fallbackActivity = lastActivity();
    expect(fallbackActivity['name'], 'Netflix');
    expect(fallbackActivity['application_id'], DiscordConfig.applicationId);
    expect(
      (fallbackActivity['assets'] as Map)['large_image'],
      SpoofService.netflix.logoUrl,
    );

    // Master toggle OFF clears rejection and restores normal Watching presence cleanly.
    await rpc.setSpoofEnabled(false);
    await Future<void>.delayed(Duration.zero);
    expect(rpc.identityStatus, DiscordIdentityStatus.normal);
    expect(rpc.isUsingDisplayFallback, isFalse);
    expect(rpc.activeApplicationId, DiscordConfig.applicationId);
    expect(rpc.identityLimitationReason, isNull);
    expect(lastActivity()['name'], 'Attack on Titan');
  });

  test('desktop local IPC path switches profile App IDs without Zangetsu OAuth reuse', () async {
    debugSupportsNativeDiscordPresenceOverride = false;
    debugSupportsDesktopDiscordIpcOverride = true;
    addTearDown(() => debugSupportsDesktopDiscordIpcOverride = null);

    final sockPath = '${dir.path}/discord-ipc-0';
    final server = await ServerSocket.bind(
      InternetAddress(sockPath, type: InternetAddressType.unix),
      0,
    );
    addTearDown(() => server.close());

    final clientIds = <String>[];
    server.listen((client) {
      final buf = BytesBuilder(copy: false);
      client.listen((chunk) {
        buf.add(chunk);
        final bytes = buf.takeBytes();
        var off = 0;
        while (off + 8 <= bytes.length) {
          final bd = ByteData.sublistView(bytes, off, off + 8);
          final op = bd.getUint32(0, Endian.little);
          final len = bd.getUint32(4, Endian.little);
          if (off + 8 + len > bytes.length) break;
          final msg = jsonDecode(
            utf8.decode(Uint8List.sublistView(bytes, off + 8, off + 8 + len)),
          ) as Map<String, dynamic>;
          if (op == 0) {
            clientIds.add(msg['client_id'] as String);
            client.add(
              DiscordDesktopIpcGateway.encodeFrame(1, {
                'cmd': 'DISPATCH',
                'evt': 'READY',
                'data': {'v': 1},
              }),
            );
          }
          off += 8 + len;
        }
        if (off < bytes.length) {
          buf.add(Uint8List.sublistView(bytes, off));
        }
      });
    });

    final rpc = DiscordRpc(Dio())
      ..debugDesktopIpcPaths = () => [sockPath];
    final box = Hive.box(DiscordRpc.boxName);
    await box.putAll({
      'enabled': true,
      'accessToken': 'oauth-token',
      'userId': 'u1',
      'username': 'alice',
    });
    await rpc.start();
    await Future<void>.delayed(Duration.zero);

    await rpc.setWatching(
      title: 'Dandadan',
      episodeLabel: 'Episode 1',
      position: const Duration(minutes: 1),
      duration: const Duration(minutes: 24),
      playing: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 450));

    await rpc.setSpoofService(SpoofService.netflix);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(clientIds, ['926541425682829352']);
    expect(rpc.identityStatus, DiscordIdentityStatus.active);
    expect(rpc.isSpoofIdentityApplied, isTrue);
    expect(rpc.activeApplicationId, '926541425682829352');

    await rpc.setSpoofService(SpoofService.crunchyroll);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(clientIds, ['926541425682829352', '981509069309354054']);
    expect(rpc.activeApplicationId, '981509069309354054');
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

  test('spoof service stays null when Social SDK and desktop IPC are unavailable', () async {
    debugSupportsNativeDiscordPresenceOverride = false;
    debugSupportsDesktopDiscordIpcOverride = false;
    addTearDown(() => debugSupportsDesktopDiscordIpcOverride = null);
    final rpc = DiscordRpc(Dio());
    await rpc.start();
    await rpc.setSpoofService(SpoofService.netflix);
    expect(rpc.spoofService, isNull);
  });
}
