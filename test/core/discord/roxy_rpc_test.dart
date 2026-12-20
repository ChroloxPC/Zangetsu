import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/discord/discord_config.dart';
import 'package:watch_app/core/discord/discord_presence.dart';
import 'package:watch_app/core/discord/roxy_rpc.dart';

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1_700_000_000_000);

  test('normalizeDiscordAssetUrl converts cdn/media URLs to mp: prefix', () {
    expect(
      normalizeDiscordAssetUrl(
        'https://cdn.discordapp.com/app-icons/123/abc.png?size=240',
      ),
      'mp:app-icons/123/abc.png?size=240',
    );
    expect(
      normalizeDiscordAssetUrl('https://media.discordapp.net/attachments/1/2.png'),
      'mp:attachments/1/2.png',
    );
    expect(normalizeDiscordAssetUrl('mp:external/xyz'), 'mp:external/xyz');
    expect(normalizeDiscordAssetUrl('123456789012345678'), '123456789012345678');
    expect(normalizeDiscordAssetUrl('https://example.com/a.png'), isNull);
  });

  test('parseCustomStatusEmoji supports unicode and custom Discord emojis', () {
    expect(parseCustomStatusEmoji('🔥'), {
      'name': '🔥',
      'id': null,
      'animated': false,
    });
    expect(parseCustomStatusEmoji('<a:dance:987654321>'), {
      'name': 'dance',
      'id': '987654321',
      'animated': true,
    });
    expect(parseCustomStatusEmoji('<:pepe:123456>'), {
      'name': 'pepe',
      'id': '123456',
      'animated': false,
    });
    final status = buildCustomStatusActivity(
      customStatus: '',
      emoji: '🔥',
    )!;
    expect(status['type'], 4);
    expect(status['state'], ' ');
    expect(status['emoji']['name'], '🔥');
  });

  test('buildRoxyRpcActivity builds all 9 game spoofs with PS5 platform', () {
    expect(RoxySpoofGame.values.length, 9);
    const cfg = RoxyRpcConfig(
      gameSpoofing: true,
      selectedGame: RoxySpoofGame.wutheringWaves,
    );
    final activity = buildRoxyRpcActivity(
      cfg,
      fallbackAppId: DiscordConfig.applicationId,
      gameStartMs: 5000,
    )!;
    expect(activity.applicationId, RoxySpoofGame.wutheringWaves.appId);
    expect(activity.name, 'Wuthering Waves');
    expect(activity.platform, 'ps5');
    expect(activity.startMs, 5000);
  });

  test('buildRoxyRpcActivity builds Streaming + PS5 Spoof + Progress Bar + Buttons', () {
    const cfg = RoxyRpcConfig(
      customRpcEnabled: true,
      type: RoxyActivityType.streaming,
      name: 'My Stream',
      details: 'Playing Ranked',
      state: 'Live',
      streamUrl: 'https://twitch.tv/test',
      spoofEnabled: true,
      spoofType: RoxyAppSpoof.playstation,
      enableProgressBar: true,
      startTimestampMs: 60000,
      endTimestampMs: 300000,
      button1Text: 'Watch',
      button1Url: 'https://example.com',
      button2Text: 'Invalid',
      button2Url: 'ftp://bad',
    );
    final act = buildRoxyRpcActivity(
      cfg,
      fallbackAppId: DiscordConfig.applicationId,
      now: now,
    )!;
    final json = act.toJson(DiscordConfig.applicationId);
    expect(json['type'], 1);
    expect(json['url'], 'https://twitch.tv/test');
    expect(json['application_id'], DiscordConfig.roxyPs5AppId);
    expect(json['platform'], 'ps5');
    expect(json['timestamps'], {
      'start': now.millisecondsSinceEpoch - 60000,
      'end': now.millisecondsSinceEpoch - 60000 + 300000,
    });
    expect(json['buttons'], ['Watch']);
    expect(json['metadata']['button_urls'], ['https://example.com']);
  });
}
