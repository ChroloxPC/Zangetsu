import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/discord/discord_config.dart';
import 'package:watch_app/core/discord/discord_rpc.dart';
import 'package:watch_app/core/privacy/incognito_mode.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('zangetsu/discord_presence');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late Directory directory;
  late DiscordRpc rpc;
  late Dio dio;

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 450));

  List<Map> activities() => calls
      .where((call) => call.method == 'update')
      .map((call) => (call.arguments as Map)['activity'] as Map)
      .toList();

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('discord_adversarial');
    Hive.init(directory.path);
    await Hive.openBox(DiscordRpc.boxName);
    dio = Dio();
    rpc = DiscordRpc(dio);
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    IncognitoMode.notifier.value = false;
    await Hive.box(DiscordRpc.boxName).putAll({
      'presenceStatus': 'online',
      'accessToken': 'fake-test-token',
      'expiresAt': DateTime.now()
          .add(const Duration(hours: 1))
          .millisecondsSinceEpoch,
      'browsingTitle': true,
      'largeImage': 'poster',
      'smallImageUrl': '',
      'showPaused': true,
    });
    await rpc.getValidAccessToken();
    await rpc.setEnabled(true);
    await Future<void>.delayed(Duration.zero);
    calls.clear();
  });

  tearDown(() async {
    await rpc.setEnabled(false);
    await settle();
    calls.clear();
    IncognitoMode.notifier.value = false;
    debugDefaultTargetPlatformOverride = null;
  });

  tearDownAll(() async {
    messenger.setMockMethodCallHandler(channel, null);
    dio.close();
    await Hive.close();
    await directory.delete(recursive: true);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    test('browsing sends section app, title and artwork on ${platform.name}', () async {
      debugDefaultTargetPlatformOverride = platform;
      await rpc.setBrowsing(
        title: 'Title A',
        posterUrl: 'https://example.com/a.jpg',
        section: DiscordSection.anime,
      );
      await settle();
      final activity = activities().single;
      expect(activity['application_id'], DiscordConfig.animeApplicationId);
      expect(activity['name'], 'Crunchyroll');
      expect(activity['details'], 'Looking at Title A');
      expect(activity['type'], 3);
      expect(
        (activity['assets'] as Map)['large_image'],
        'https://example.com/a.jpg',
      );
      expect((activity['assets'] as Map).containsKey('small_image'), isFalse);
    });
  }

  test('status changes persist and resend the current activity', () async {
    await rpc.setBrowsing(title: 'Title A', section: DiscordSection.moviesTv);
    await settle();
    for (final status in ['idle', 'dnd', 'invisible', 'online']) {
      calls.clear();
      await rpc.setPresencePref('presenceStatus', status);
      await settle();
      expect(rpc.presenceStatus, status);
      final update =
          calls.singleWhere((c) => c.method == 'update').arguments as Map;
      expect(update['status'], status);
      expect((update['activity'] as Map)['details'], 'Looking at Title A');
      expect(
        (update['activity'] as Map)['application_id'],
        DiscordConfig.moviesApplicationId,
      );
    }
  });

  test('status can change without inventing a watching activity', () async {
    rpc.clear();
    await settle();
    calls.clear();
    await rpc.setPresencePref('presenceStatus', 'dnd');
    await settle();
    final clear =
        calls.singleWhere((c) => c.method == 'clear').arguments as Map;
    expect(clear['status'], 'dnd');
    expect(clear['activity'], isNull);
  });

  test(
    'invalid statuses are rejected and legacy invalid values use Online',
    () async {
      await Hive.box(DiscordRpc.boxName).put('presenceStatus', 'invalid');
      expect(rpc.presenceStatus, 'online');
      await expectLater(
        rpc.setPresencePref('presenceStatus', 'invalid'),
        throwsArgumentError,
      );
    },
  );

  test(
    'disabled Rich Presence saves status without sending or reconnecting',
    () async {
      await rpc.setEnabled(false);
      await settle();
      calls.clear();
      await rpc.setPresencePref('presenceStatus', 'invisible');
      await settle();
      expect(rpc.presenceStatus, 'invisible');
      expect(calls, isEmpty);
    },
  );

  test(
    'hidden browsing title or missing section clears activity without Zangetsu trace',
    () async {
      await rpc.setPresencePref('browsingTitle', false);
      await rpc.setBrowsing(
        title: 'Private title',
        section: DiscordSection.anime,
      );
      await settle();
      expect(activities(), isEmpty);
      expect(calls.where((c) => c.method == 'clear'), isNotEmpty);
    },
  );

  test('rapid title changes publish only the latest title', () async {
    await Future.wait([
      rpc.setBrowsing(
        title: 'Old',
        posterUrl: 'https://example.com/a.jpg',
        section: DiscordSection.anime,
      ),
      rpc.setBrowsing(
        title: 'Latest',
        posterUrl: 'https://example.com/b.jpg',
        section: DiscordSection.anime,
      ),
    ]);
    await settle();
    expect(activities(), hasLength(1));
    expect(activities().single['details'], 'Looking at Latest');
  });

  test('watching replaces pending browsing and switches section badge', () async {
    await Future.wait([
      rpc.setBrowsing(
        title: 'Old detail',
        posterUrl: 'https://example.com/a.jpg',
        section: DiscordSection.anime,
      ),
      rpc.setWatching(
        title: 'Inception',
        section: DiscordSection.moviesTv,
        isMovie: true,
        duration: const Duration(minutes: 20),
      ),
    ]);
    await settle();
    final activity = activities().single;
    expect(activity['type'], 3);
    expect(activity['application_id'], DiscordConfig.moviesApplicationId);
    expect(activity['name'], 'Netflix');
    expect(activity['details'], 'Inception');
    expect(activity['state'], 'Movie');
  });

  test('switching watching section reconnects SDK with new clientId', () async {
    await rpc.setWatching(
      title: 'Frieren',
      episodeLabel: 'Episode 12',
      section: DiscordSection.anime,
      duration: const Duration(minutes: 24),
    );
    await settle();
    calls.clear();

    await rpc.setWatching(
      title: 'Dark',
      episodeLabel: 'Episode 1',
      section: DiscordSection.moviesTv,
      duration: const Duration(minutes: 50),
    );
    await settle();

    final start = calls.singleWhere((c) => c.method == 'start').arguments as Map;
    expect(start['applicationId'], DiscordConfig.moviesApplicationId);
    final activity = activities().single;
    expect(activity['application_id'], DiscordConfig.moviesApplicationId);
    expect(activity['name'], 'Netflix');
    expect(activity['details'], 'Dark');
  });

  test('custom smallImageUrl updates presence and clears cleanly', () async {
    await rpc.setSmallImageUrl('https://example.com/custom.png');
    await rpc.setWatching(
      title: 'Frieren',
      episodeLabel: 'Episode 4',
      posterUrl: 'https://example.com/poster.jpg',
      section: DiscordSection.anime,
      duration: const Duration(minutes: 24),
    );
    await settle();
    expect(
      (activities().single['assets'] as Map)['small_image'],
      'https://example.com/custom.png',
    );

    calls.clear();
    await rpc.setSmallImageUrl('');
    await settle();
    expect(
      (activities().single['assets'] as Map).containsKey('small_image'),
      isFalse,
    );
  });

  test('unknown section clears watching presence', () async {
    await rpc.setWatching(
      title: 'Frieren',
      section: DiscordSection.anime,
      duration: const Duration(minutes: 24),
    );
    await settle();
    calls.clear();

    await rpc.setWatching(
      title: 'Unknown',
      section: null,
      duration: const Duration(minutes: 24),
    );
    await settle();
    expect(activities(), isEmpty);
    expect(calls.where((c) => c.method == 'clear'), isNotEmpty);
  });

  test('clear cannot be undone by unfinished browsing work', () async {
    final pending = rpc.setBrowsing(
      title: 'Already left',
      section: DiscordSection.anime,
    );
    rpc.clear();
    await pending;
    await settle();
    expect(activities(), isEmpty);
  });

  test('clear cannot be undone by unfinished watching work', () async {
    final pending = rpc.setWatching(
      title: 'Already stopped',
      section: DiscordSection.anime,
    );
    rpc.clear();
    await pending;
    await settle();
    expect(activities(), isEmpty);
  });

  test('scheduled exit clear discards older unfinished browsing', () async {
    final pending = rpc.setBrowsing(
      title: 'Already left',
      section: DiscordSection.anime,
    );
    rpc.clear(delay: const Duration(milliseconds: 50));
    await pending;
    await settle();
    expect(activities(), isEmpty);
  });

  test('new playback still cancels a scheduled exit clear', () async {
    await rpc.setWatching(
      title: 'Previous episode',
      section: DiscordSection.anime,
    );
    await settle();
    calls.clear();
    rpc.clear(delay: const Duration(milliseconds: 50));
    await rpc.setWatching(
      title: 'Next episode',
      section: DiscordSection.anime,
    );
    await settle();
    expect(activities().single['details'], 'Next episode');
    expect(activities().single['name'], 'Crunchyroll');
    expect(calls.where((call) => call.method == 'clear'), isEmpty);
  });

  test('older slow browsing cannot replace newer watching', () async {
    await Future.wait([
      rpc.setBrowsing(
        title: 'Old detail',
        section: DiscordSection.anime,
      ),
      rpc.setWatching(
        title: 'Playing now',
        posterUrl: 'https://example.com/a.jpg',
        section: DiscordSection.moviesTv,
      ),
    ]);
    await settle();
    expect(activities().single['type'], 3);
    expect(activities().single['name'], 'Netflix');
    expect(activities().single['details'], 'Playing now');
  });

  test('disabled and incognito browsing never publish', () async {
    IncognitoMode.notifier.value = true;
    await rpc.setBrowsing(title: 'Hidden', section: DiscordSection.anime);
    await settle();
    expect(activities(), isEmpty);
    IncognitoMode.notifier.value = false;
    await rpc.setEnabled(false);
    await settle();
    calls.clear();
    await rpc.setBrowsing(title: 'Disabled', section: DiscordSection.anime);
    await settle();
    expect(activities(), isEmpty);
  });

  test('disable during browsing does not replay it when re-enabled', () async {
    final pending = rpc.setBrowsing(
      title: 'Before disable',
      section: DiscordSection.anime,
    );
    await rpc.setEnabled(false);
    await pending;
    await settle();
    calls.clear();
    await rpc.setEnabled(true);
    await settle();
    expect(activities(), isEmpty);
  });

  test('native-player lifecycle pause keeps watching activity', () async {
    await rpc.setWatching(
      title: 'Still playing',
      section: DiscordSection.moviesTv,
    );
    await settle();
    calls.clear();
    rpc.onPaused();
    await settle();
    expect(
      calls.where((call) => call.method == 'clear' || call.method == 'close'),
      isEmpty,
    );
  });
}
