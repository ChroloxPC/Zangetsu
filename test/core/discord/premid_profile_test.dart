import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/discord/discord_presence.dart';
import 'package:watch_app/core/discord/premid_profile.dart';

void main() {
  group('PreMiDProfile', () {
    test('uses official PreMiD Netflix and Crunchyroll clientIds', () {
      expect(PreMiDProfile.netflix.clientId, '926541425682829352');
      expect(PreMiDProfile.crunchyroll.clientId, '608065709741965327');
      expect(PreMiDProfile.fromId('crunchyroll'), PreMiDProfile.crunchyroll);
      expect(PreMiDProfile.fromId('netflix'), PreMiDProfile.netflix);
      expect(PreMiDProfile.fromId(null), PreMiDProfile.netflix);
    });

    test('selects Netflix icon style variants', () {
      expect(
        PreMiDProfile.netflix.logoUrl(netflixLogoType: 0),
        PreMiDProfile.netflix.animatedLogoUrl,
      );
      expect(
        PreMiDProfile.netflix.logoUrl(netflixLogoType: 1),
        PreMiDProfile.netflix.stillLogoUrl,
      );
      expect(
        PreMiDProfile.netflix.logoUrl(netflixLogoType: 2),
        PreMiDProfile.netflix.nobackLogoUrl,
      );
    });
  });

  group('buildPreMiDActivity', () {
    final fixedNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
    const watching = PreMiDWatchingSnapshot(
      title: 'Bleach: TYBW',
      episodeLabel: 'Episode 1 • The Blood Warfare',
      posterUrl: 'https://example.com/poster.jpg',
      position: Duration(minutes: 5),
      duration: Duration(minutes: 24),
      playing: true,
    );

    test('builds Netflix watching activity with official clientId', () {
      final activity = buildPreMiDActivity(
        profile: PreMiDProfile.netflix,
        snapshot: watching,
        options: const PreMiDOptions(),
        resolvedLargeImage: 'mp:external/abc',
        resolvedSmallImage: 'mp:external/play',
        now: fixedNow,
      )!;

      expect(activity.applicationId, '926541425682829352');
      expect(activity.type, 3);
      expect(activity.name, 'Bleach: TYBW');
      expect(activity.details, 'Episode 1 • The Blood Warfare');
      expect(activity.state, 'Netflix');
      expect(activity.largeImage, 'mp:external/abc');
      expect(activity.smallImage, 'mp:external/play');
      expect(activity.smallText, 'Playing');
      expect(activity.buttons, isEmpty);
      expect(activity.startMs, isNotNull);
      expect(activity.endMs, isNotNull);

      final payload = discordPresenceUpdate(activity, 'fallback-id');
      final sent = (payload['activities'] as List).single as Map;
      expect(sent['application_id'], '926541425682829352');
    });

    test('switches cleanly to Crunchyroll clientId and app name', () {
      final activity = buildPreMiDActivity(
        profile: PreMiDProfile.crunchyroll,
        snapshot: watching,
        options: const PreMiDOptions(usePresenceName: false),
        resolvedLargeImage: 'mp:external/cr',
        now: fixedNow,
      )!;

      expect(activity.applicationId, '608065709741965327');
      expect(activity.name, 'Crunchyroll');
      expect(activity.details, 'Bleach: TYBW');
      expect(activity.state, 'Episode 1 • The Blood Warfare');
      expect(activity.buttons, isEmpty);
    });

    test('omits timestamps when paused and hides activity when showWhenPaused is false', () {
      const paused = PreMiDWatchingSnapshot(
        title: 'Bleach: TYBW',
        episodeLabel: 'Episode 1',
        position: Duration(minutes: 5),
        duration: Duration(minutes: 24),
        playing: false,
      );

      final shown = buildPreMiDActivity(
        profile: PreMiDProfile.netflix,
        snapshot: paused,
        options: const PreMiDOptions(showWhenPaused: true),
        now: fixedNow,
      )!;
      expect(shown.startMs, isNull);
      expect(shown.endMs, isNull);
      expect(shown.smallText, 'Paused');

      final hidden = buildPreMiDActivity(
        profile: PreMiDProfile.netflix,
        snapshot: paused,
        options: const PreMiDOptions(showWhenPaused: false),
        now: fixedNow,
      );
      expect(hidden, isNull);
    });

    test('respects privacy mode and hides browsing when disabled', () {
      final priv = buildPreMiDActivity(
        profile: PreMiDProfile.crunchyroll,
        snapshot: watching,
        options: const PreMiDOptions(privacyMode: true),
        resolvedLargeImage: 'mp:external/logo',
        now: fixedNow,
      )!;
      expect(priv.name, 'Crunchyroll');
      expect(priv.details, 'Watching anime');
      expect(priv.state, isNull);
      expect(priv.startMs, isNull);

      final browsing = PreMiDBrowsingSnapshot(
        title: 'Frieren',
        startedAtMs: fixedNow.millisecondsSinceEpoch,
      );
      expect(
        buildPreMiDActivity(
          profile: PreMiDProfile.netflix,
          snapshot: browsing,
          options: const PreMiDOptions(showBrowsing: false),
        ),
        isNull,
      );
    });
  });
}
