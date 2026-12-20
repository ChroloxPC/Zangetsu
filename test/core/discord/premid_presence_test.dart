import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/discord/discord_config.dart';
import 'package:watch_app/core/discord/premid_presence.dart';
import 'package:watch_app/core/models/provider_info.dart';

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1_700_000_000_000);

  group('PreMiD Anime -> Crunchyroll spoof', () {
    test('builds Watching Crunchyroll activity with title as presence', () {
      const cfg = PreMiDConfig(enabled: true, titleAsPresence: true);
      final spec = buildPreMiDWatchingSpec(
        cfg,
        kind: PreMiDMediaKind.anime,
        title: 'Solo Leveling',
        episodeLabel: 'Episode 12 · Arise',
        posterUrl: 'https://example.com/sl.jpg',
        position: const Duration(minutes: 10),
        duration: const Duration(minutes: 24),
        playing: true,
        openUrl: 'https://zangetsu.online/open',
        now: now,
      )!;

      expect(spec.applicationId, DiscordConfig.crunchyrollAppId);
      expect(spec.type, 3);
      expect(spec.name, 'Solo Leveling');
      expect(spec.details, 'Episode 12 · Arise');
      expect(spec.state, 'on Crunchyroll');
      expect(spec.largeImageUrl, 'https://example.com/sl.jpg');
      expect(spec.smallImageUrl, DiscordConfig.premidPlayIconUrl);
      expect(spec.startMs, isNotNull);
      expect(spec.endMs, isNotNull);
      expect(spec.buttons.single.label, 'Watch Episode');
    });

    test('uses Crunchyroll as header when titleAsPresence is false', () {
      const cfg = PreMiDConfig(enabled: true, titleAsPresence: false);
      final spec = buildPreMiDWatchingSpec(
        cfg,
        kind: PreMiDMediaKind.anime,
        title: 'Frieren',
        episodeLabel: 'Episode 28',
        now: now,
      )!;

      expect(spec.name, 'Crunchyroll');
      expect(spec.details, 'Frieren');
      expect(spec.state, 'Episode 28');
      expect(spec.largeImageUrl, DiscordConfig.crunchyrollLogoUrl);
    });

    test('hides activity when paused and showWhenPaused is false', () {
      const cfg = PreMiDConfig(enabled: true, showWhenPaused: false);
      final spec = buildPreMiDWatchingSpec(
        cfg,
        kind: PreMiDMediaKind.anime,
        title: 'Bleach',
        playing: false,
      );
      expect(spec, isNull);
    });

    test('privacyMode strips title, cover, timestamps, and buttons', () {
      const cfg = PreMiDConfig(enabled: true, privacyMode: true);
      final spec = buildPreMiDWatchingSpec(
        cfg,
        kind: PreMiDMediaKind.anime,
        title: 'Secret Anime',
        episodeLabel: 'Episode 1',
        posterUrl: 'https://example.com/cover.jpg',
        position: const Duration(minutes: 5),
        duration: const Duration(minutes: 24),
        openUrl: 'https://zangetsu.online/open',
        now: now,
      )!;

      expect(spec.name, 'Crunchyroll');
      expect(spec.details, 'Watching an anime');
      expect(spec.state, isNull);
      expect(spec.largeImageUrl, DiscordConfig.crunchyrollLogoUrl);
      expect(spec.startMs, isNull);
      expect(spec.endMs, isNull);
      expect(spec.buttons, isEmpty);
    });
  });

  group('PreMiD Movie/TV -> Netflix spoof', () {
    test('builds Netflix spoof for movies and honors logo variants', () {
      const cfg = PreMiDConfig(
        enabled: true,
        titleAsPresence: false,
        showCover: false,
        netflixLogoType: 0,
      );
      final spec = buildPreMiDWatchingSpec(
        cfg,
        kind: PreMiDMediaKind.movie,
        title: 'Dune: Part Two',
        posterUrl: 'https://example.com/dune.jpg',
        now: now,
      )!;

      expect(spec.applicationId, DiscordConfig.netflixAppId);
      expect(spec.name, 'Netflix');
      expect(spec.details, 'Dune: Part Two');
      expect(spec.state, 'Movie');
      expect(spec.largeImageUrl, DiscordConfig.netflixAnimatedLogoUrl);
    });

    test('respects netflixShowMovies and netflixShowSeries toggles', () {
      const noMovies = PreMiDConfig(enabled: true, netflixShowMovies: false);
      expect(
        buildPreMiDWatchingSpec(
          noMovies,
          kind: PreMiDMediaKind.movie,
          title: 'Movie',
        ),
        isNull,
      );
      expect(
        buildPreMiDWatchingSpec(
          noMovies,
          kind: PreMiDMediaKind.series,
          title: 'Series',
        ),
        isNotNull,
      );
    });
  });

  group('PreMiD Manga & Novel -> 📖 Reading spoof', () {
    test('builds reading presence with 📖 prefix and page progress', () {
      const cfg = PreMiDConfig(enabled: true, titleAsPresence: true);
      final spec = buildPreMiDReadingSpec(
        cfg,
        mediaType: ProviderType.manga,
        title: 'One Piece',
        chapterLabel: 'Chapter 1100',
        page: 7,
        totalPages: 20,
        posterUrl: 'https://example.com/op.jpg',
        sessionStartMs: 12345,
      );

      expect(spec.type, 0);
      expect(spec.name, '📖 One Piece');
      expect(spec.details, 'Chapter 1100 · Page 7/20');
      expect(spec.state, '📖 Reading Manga');
      expect(spec.largeImageUrl, 'https://example.com/op.jpg');
      expect(spec.smallImageUrl, DiscordConfig.premidReadingIconUrl);
      expect(spec.startMs, 12345);
    });

    test('supports novel reading and privacy mode', () {
      const cfg = PreMiDConfig(
        enabled: true,
        privacyMode: true,
        readingEmoji: '📚',
      );
      final spec = buildPreMiDReadingSpec(
        cfg,
        mediaType: ProviderType.novel,
        title: 'Shadow Slave',
        chapterLabel: 'Chapter 100',
      );

      expect(spec.name, '📚 Reading Novel');
      expect(spec.details, '📚 Reading a novel');
      expect(spec.largeImageUrl, DiscordConfig.premidReadingIconUrl);
    });
  });

  group('PreMiD Browsing', () {
    test('hides browsing when showBrowsingActivity is false', () {
      const cfg = PreMiDConfig(enabled: true, showBrowsingActivity: false);
      expect(
        buildPreMiDBrowsingSpec(
          cfg,
          kind: PreMiDMediaKind.anime,
          title: 'Bleach',
        ),
        isNull,
      );
    });
  });
}
