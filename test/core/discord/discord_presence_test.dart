import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/discord/discord_config.dart';
import 'package:watch_app/core/discord/discord_presence.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/provider_info.dart';

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1_700_000_000_000);

  group('discordPlaybackTimestamps', () {
    test('playing with duration yields start+end so Discord can draw a bar', () {
      final ts = discordPlaybackTimestamps(
        position: const Duration(minutes: 5),
        duration: const Duration(minutes: 24),
        playing: true,
        now: now,
      );
      expect(ts.startMs, now.millisecondsSinceEpoch - 5 * 60 * 1000);
      expect(ts.endMs, ts.startMs! + 24 * 60 * 1000);
    });

    test('playing with unknown duration is start-only (elapsed, no bar)', () {
      final ts = discordPlaybackTimestamps(
        position: const Duration(seconds: 90),
        duration: Duration.zero,
        playing: true,
        now: now,
      );
      expect(ts.startMs, now.millisecondsSinceEpoch - 90 * 1000);
      expect(ts.endMs, isNull);
    });

    test('paused omits timestamps so the bar does not keep moving', () {
      final ts = discordPlaybackTimestamps(
        position: const Duration(minutes: 5),
        duration: const Duration(minutes: 24),
        playing: false,
        now: now,
      );
      expect(ts.startMs, isNull);
      expect(ts.endMs, isNull);
    });
  });

  group('discordEpisodeLabel', () {
    Episode ep({
      String title = '',
      double? number,
      String? metaTitle,
    }) =>
        Episode(id: '1', title: title, url: 'u', number: number, metaTitle: metaTitle);

    test('number plus real title', () {
      expect(
        discordEpisodeLabel(ep(title: 'Episode 47: The Two Chakra Beasts', number: 47)),
        'Episode 47 · The Two Chakra Beasts',
      );
    });

    test('generic source title uses AniZip/TMDB metaTitle', () {
      expect(
        discordEpisodeLabel(ep(title: 'Episode 47', number: 47, metaTitle: 'The Two Chakra Beasts')),
        'Episode 47 · The Two Chakra Beasts',
      );
    });

    test('generic title with no meta is number only', () {
      expect(discordEpisodeLabel(ep(title: 'Episode 4', number: 4)), 'Episode 4');
    });

    test('title only when number is missing', () {
      expect(discordEpisodeLabel(ep(title: 'Movie')), 'Movie');
    });
  });

  group('resolveDiscordSection', () {
    test('maps anime signals to DiscordSection.anime', () {
      expect(
        resolveDiscordSection(type: ProviderType.anime),
        DiscordSection.anime,
      );
      expect(
        resolveDiscordSection(malId: 52991),
        DiscordSection.anime,
      );
      expect(
        resolveDiscordSection(showUrl: 'zm://anime/al:154587'),
        DiscordSection.anime,
      );
    });

    test('maps movies & tv signals to DiscordSection.moviesTv', () {
      expect(
        resolveDiscordSection(type: ProviderType.movie),
        DiscordSection.moviesTv,
      );
      expect(
        resolveDiscordSection(showUrl: 'zm://movie/tmdb:27205'),
        DiscordSection.moviesTv,
      );
      expect(
        resolveDiscordSection(showUrl: 'zm://tv/tmdb:1399'),
        DiscordSection.moviesTv,
      );
      expect(
        resolveDiscordSection(tmdbId: 27205, isMovie: true),
        DiscordSection.moviesTv,
      );
    });

    test('returns null for reading or unknown sections', () {
      expect(resolveDiscordSection(type: ProviderType.manga), isNull);
      expect(resolveDiscordSection(type: ProviderType.novel), isNull);
      expect(resolveDiscordSection(showUrl: 'zm://manga/mal:1'), isNull);
      expect(resolveDiscordSection(), isNull);
    });
  });

  group('DiscordPresenceService', () {
    test('Anime active emits Crunchyroll application_id and Watch in Crunchyroll link', () {
      final activity = DiscordPresenceService.buildWatching(
        section: DiscordSection.anime,
        title: "Frieren: Beyond Journey's End",
        subtitle: 'Season 1 · Episode 12',
        startedAt: 100,
        endsAt: 200,
        image: 'https://example.com/frieren.jpg',
      )!;
      final json = activity.toJson();
      expect(json['type'], 3);
      expect(json['application_id'], DiscordConfig.animeApplicationId);
      expect(json['name'], 'Crunchyroll');
      expect(json['details'], "Frieren: Beyond Journey's End");
      expect(json['state'], 'Season 1 · Episode 12');
      expect(json['timestamps'], {'start': 100, 'end': 200});
      expect(json['assets'], {
        'large_image': 'https://example.com/frieren.jpg',
        'large_text': "Frieren: Beyond Journey's End",
      });
      expect(json['buttons'], ['Watch in Crunchyroll']);
      expect(
        (json['metadata'] as Map)['button_urls'],
        [
          "https://www.crunchyroll.com/search?q=Frieren%3A+Beyond+Journey%27s+End",
        ],
      );
      expect(json.toString().toLowerCase(), isNot(contains('zangetsu')));
    });

    test('Movies & TV active emits Netflix application_id and Watch in Netflix link', () {
      final activity = DiscordPresenceService.buildWatching(
        section: DiscordSection.moviesTv,
        title: 'Inception (2010)',
        isMovie: true,
        startedAt: 100,
        endsAt: 200,
      )!;
      final json = activity.toJson();
      expect(json['type'], 3);
      expect(json['application_id'], DiscordConfig.moviesApplicationId);
      expect(json['name'], 'Netflix');
      expect(json['details'], 'Inception (2010)');
      expect(json['state'], 'Movie');
      expect(json.containsKey('assets'), isFalse);
      expect(json['buttons'], ['Watch in Netflix']);
      expect(
        (json['metadata'] as Map)['button_urls'],
        ['https://www.netflix.com/search?q=Inception+%282010%29'],
      );
    });

    test('custom smallImage is included only when provided', () {
      final activity = DiscordPresenceService.buildWatching(
        section: DiscordSection.moviesTv,
        title: 'Dark',
        subtitle: 'Episode 1',
        smallImage: 'https://example.com/badge.png',
      )!;
      final json = activity.toJson();
      expect(
        (json['assets'] as Map)['small_image'],
        'https://example.com/badge.png',
      );
    });

    test('unknown section returns null so presence clears', () {
      expect(
        DiscordPresenceService.buildWatching(
          section: null,
          title: 'Unknown',
        ),
        isNull,
      );
    });
  });

  group('DiscordActivity', () {
    test('watching payload uses type 3 and both timestamps', () {
      final json = DiscordActivity(
        name: 'Crunchyroll',
        applicationId: DiscordConfig.animeApplicationId,
        type: 3,
        details: 'Frieren',
        state: 'Episode 4',
        startMs: 100,
        endMs: 200,
      ).toJson();
      expect(json['type'], 3);
      expect(json['application_id'], DiscordConfig.animeApplicationId);
      expect(json['name'], 'Crunchyroll');
      expect(json['timestamps'], {'start': 100, 'end': 200});
    });

    test('buttons render as labels plus metadata button_urls', () {
      final json = const DiscordActivity(
        name: 'Netflix',
        type: 3,
        buttons: [(label: 'Watch in Netflix', url: 'https://www.netflix.com/search?q=Dark')],
      ).toJson('app');
      expect(json['buttons'], ['Watch in Netflix']);
      expect(
        (json['metadata'] as Map)['button_urls'],
        ['https://www.netflix.com/search?q=Dark'],
      );
    });

    test('no buttons key when the list is empty', () {
      final json = const DiscordActivity(name: 'Netflix', type: 3).toJson('app');
      expect(json.containsKey('buttons'), isFalse);
      expect(json.containsKey('metadata'), isFalse);
    });
  });

  group('discordPresenceUpdate', () {
    test('null activity sends an empty list so the profile status drops', () {
      final payload = discordPresenceUpdate(null, 'app');
      expect(payload['activities'], isEmpty);
    });

    test('watching activity prefers activity applicationId', () {
      const a = DiscordActivity(
        name: 'Crunchyroll',
        applicationId: DiscordConfig.animeApplicationId,
        type: 3,
      );
      final payload = discordPresenceUpdate(a, 'fallback');
      expect(payload['activities'], hasLength(1));
      final activity = (payload['activities'] as List).single as Map;
      expect(activity['type'], 3);
      expect(activity['application_id'], DiscordConfig.animeApplicationId);
    });

    test('status override is carried on the payload', () {
      const a = DiscordActivity(name: 'Netflix', type: 3);
      expect(discordPresenceUpdate(a, 'app')['status'], 'online');
      expect(
        discordPresenceUpdate(a, 'app', status: 'idle')['status'],
        'idle',
      );
    });
  });
}
