import '../models/provider_info.dart';
import 'discord_config.dart';
import 'discord_presence.dart';

/// Media category routed through the PreMiD activity builder.
enum PreMiDMediaKind {
  anime,
  movie,
  series,
  manga,
  novel,
  unknown;

  static PreMiDMediaKind fromProvider(
    ProviderType? type, {
    bool isSeries = false,
  }) {
    return switch (type) {
      ProviderType.anime => PreMiDMediaKind.anime,
      ProviderType.movie =>
        isSeries ? PreMiDMediaKind.series : PreMiDMediaKind.movie,
      ProviderType.manga => PreMiDMediaKind.manga,
      ProviderType.novel => PreMiDMediaKind.novel,
      null => PreMiDMediaKind.unknown,
    };
  }
}

/// Complete PreMiD feature configuration persisted in the `discord` Hive box.
///
/// Mirrors settings from `PreMiD/PreMiD` and `PreMiD/Activities` (Crunchyroll
/// & Netflix) plus Zangetsu's `📖` reading spoof for Manga & Novels.
class PreMiDConfig {
  const PreMiDConfig({
    this.enabled = false,
    this.animeCrunchyrollSpoof = true,
    this.movieNetflixSpoof = true,
    this.readingSpoof = true,
    this.readingEmoji = '📖',
    this.privacyMode = false,
    this.titleAsPresence = true,
    this.showBrowsingActivity = true,
    this.showCover = true,
    this.showTimestamps = true,
    this.showSmallImages = true,
    this.showWhenPaused = true,
    this.netflixShowMovies = true,
    this.netflixShowSeries = true,
    this.netflixLogoType = 1,
    this.statusDisplayType = 0,
    this.showButton = true,
    this.buttonLabel = '',
    this.useUserTokenForRpc = true,
  });

  /// Master PreMiD toggle. When false, standard Zangetsu presence is used.
  final bool enabled;

  /// Spoof watching/browsing Anime as Crunchyroll (`PreMiD/Activities`).
  final bool animeCrunchyrollSpoof;

  /// Spoof watching/browsing Movies & TV as Netflix (`PreMiD/Activities`).
  final bool movieNetflixSpoof;

  /// Spoof reading Manga & Novels with [readingEmoji] (`📖`).
  final bool readingSpoof;

  /// Emoji prefix for Manga/Novel reading presence (default `📖`).
  final String readingEmoji;

  /// PreMiD Privacy Mode: hides titles, episodes, covers, timestamps, buttons.
  final bool privacyMode;

  /// Show media title in the presence header (`Watching <Title>` vs
  /// `Watching Crunchyroll` / `Watching Netflix`).
  final bool titleAsPresence;

  /// Integrated with Discord's `Show browsing title` setting.
  final bool showBrowsingActivity;

  /// Show media poster art as `large_image` (otherwise service logo).
  final bool showCover;

  /// Show playback progress bar / reading elapsed timestamps.
  final bool showTimestamps;

  /// Show small status icon (`play`, `pause`, `reading`, `viewing`).
  final bool showSmallImages;

  /// Integrated with Discord's `Show when paused` (inverse of PreMiD
  /// `hideWhenPaused`).
  final bool showWhenPaused;

  /// Netflix PreMiD setting: show presence for movies.
  final bool netflixShowMovies;

  /// Netflix PreMiD setting: show presence for TV series.
  final bool netflixShowSeries;

  /// Netflix PreMiD icon variant: 0 = Animated, 1 = Still, 2 = No Background.
  final int netflixLogoType;

  /// PreMiD 2.8+ StatusDisplayType: 0 = Name, 1 = State, 2 = Details.
  final int statusDisplayType;

  /// Show clickable button on Discord profile (when openUrl is available).
  final bool showButton;

  /// Custom button label override (empty uses spoof-appropriate default).
  final String buttonLabel;

  /// When a Discord User Token is configured, use it to push authentic
  /// Crunchyroll / Netflix Application IDs over the Gateway.
  final bool useUserTokenForRpc;

  String get effectiveReadingEmoji {
    final trimmed = readingEmoji.trim();
    return trimmed.isEmpty ? '📖' : trimmed;
  }

  String get netflixLogoUrl => switch (netflixLogoType) {
    0 => DiscordConfig.netflixAnimatedLogoUrl,
    2 => DiscordConfig.netflixNoBackLogoUrl,
    _ => DiscordConfig.netflixStillLogoUrl,
  };

  bool shouldSpoof(PreMiDMediaKind kind) {
    if (!enabled) return false;
    return switch (kind) {
      PreMiDMediaKind.anime => animeCrunchyrollSpoof,
      PreMiDMediaKind.movie || PreMiDMediaKind.series => movieNetflixSpoof,
      PreMiDMediaKind.manga || PreMiDMediaKind.novel => readingSpoof,
      PreMiDMediaKind.unknown => false,
    };
  }
}

/// Raw activity specification before external-asset resolution.
class PreMiDActivitySpec {
  const PreMiDActivitySpec({
    required this.applicationId,
    required this.serviceName,
    required this.name,
    required this.type,
    this.details,
    this.state,
    this.largeImageUrl,
    this.largeText,
    this.smallImageUrl,
    this.smallText,
    this.startMs,
    this.endMs,
    this.buttons = const [],
    this.statusDisplayType,
  });

  final String applicationId;
  final String serviceName;
  final String name;
  final int type;
  final String? details;
  final String? state;
  final String? largeImageUrl;
  final String? largeText;
  final String? smallImageUrl;
  final String? smallText;
  final int? startMs;
  final int? endMs;
  final List<({String label, String url})> buttons;
  final int? statusDisplayType;

  DiscordActivity toActivity({String? resolvedLarge, String? resolvedSmall}) {
    return DiscordActivity(
      applicationId: applicationId,
      name: name,
      type: type,
      details: details,
      state: state,
      largeImage: resolvedLarge ?? largeImageUrl,
      largeText: largeText,
      smallImage: resolvedSmall ?? smallImageUrl,
      smallText: smallText,
      startMs: startMs,
      endMs: endMs,
      buttons: buttons,
      statusDisplayType: statusDisplayType,
    );
  }
}

String _clip128(String value) =>
    value.length <= 128 ? value : '${value.substring(0, 127)}…';

/// Build a PreMiD watching specification for Anime (Crunchyroll) or
/// Movie/TV (Netflix). Returns `null` if hidden by PreMiD rules (e.g.
/// paused with `showWhenPaused == false`, or Netflix movie/series disabled).
PreMiDActivitySpec? buildPreMiDWatchingSpec(
  PreMiDConfig config, {
  required PreMiDMediaKind kind,
  required String title,
  String? episodeLabel,
  String? posterUrl,
  Duration position = Duration.zero,
  Duration duration = Duration.zero,
  bool playing = true,
  String? openUrl,
  DateTime? now,
}) {
  if (!playing && !config.showWhenPaused) return null;

  final isAnime = kind == PreMiDMediaKind.anime;
  final isSeries = kind == PreMiDMediaKind.series;
  final isMovie = kind == PreMiDMediaKind.movie;

  if (!isAnime) {
    if (isMovie && !config.netflixShowMovies) return null;
    if (isSeries && !config.netflixShowSeries) return null;
  }

  final serviceName = isAnime ? 'Crunchyroll' : 'Netflix';
  final appId = isAnime
      ? DiscordConfig.crunchyrollAppId
      : DiscordConfig.netflixAppId;
  final serviceLogo = isAnime
      ? DiscordConfig.crunchyrollLogoUrl
      : config.netflixLogoUrl;

  final ts = config.showTimestamps && !config.privacyMode
      ? discordPlaybackTimestamps(
          position: position,
          duration: duration,
          playing: playing,
          now: now,
        )
      : (startMs: null, endMs: null);

  final smallUrl = config.showSmallImages
      ? (playing
            ? DiscordConfig.premidPlayIconUrl
            : DiscordConfig.premidPauseIconUrl)
      : null;
  final smallText = config.showSmallImages
      ? (playing ? 'Playing' : 'Paused')
      : null;

  if (config.privacyMode) {
    final privacyDetails = isAnime
        ? 'Watching an anime'
        : isSeries
        ? 'Watching a series'
        : 'Watching a movie';
    return PreMiDActivitySpec(
      applicationId: appId,
      serviceName: serviceName,
      name: serviceName,
      type: 3,
      details: privacyDetails,
      largeImageUrl: serviceLogo,
      largeText: serviceName,
      smallImageUrl: smallUrl,
      smallText: smallText,
      statusDisplayType: config.statusDisplayType,
    );
  }

  final largeUrl = (config.showCover && posterUrl != null && posterUrl.isNotEmpty)
      ? posterUrl
      : serviceLogo;

  final useTitleHeader = config.titleAsPresence;
  final name = useTitleHeader ? _clip128(title) : serviceName;
  final details = useTitleHeader
      ? (episodeLabel != null && episodeLabel.isNotEmpty
            ? _clip128(episodeLabel)
            : _clip128(title))
      : _clip128(title);
  final state = useTitleHeader
      ? (playing ? 'on $serviceName' : 'Paused on $serviceName')
      : (episodeLabel != null && episodeLabel.isNotEmpty
            ? _clip128(episodeLabel)
            : isAnime
            ? 'Watching Anime'
            : isSeries
            ? 'TV Series'
            : 'Movie');

  final defaultBtn = isAnime
      ? (episodeLabel != null ? 'Watch Episode' : 'Watch on Crunchyroll')
      : (isSeries ? 'Watch Episode' : 'Watch Movie');
  final btnLabel = config.buttonLabel.trim().isNotEmpty
      ? config.buttonLabel.trim()
      : defaultBtn;

  return PreMiDActivitySpec(
    applicationId: appId,
    serviceName: serviceName,
    name: name,
    type: 3,
    details: details,
    state: state,
    largeImageUrl: largeUrl,
    largeText: _clip128(title),
    smallImageUrl: smallUrl,
    smallText: smallText,
    startMs: ts.startMs,
    endMs: ts.endMs,
    buttons: config.showButton && openUrl != null
        ? [(label: btnLabel, url: openUrl)]
        : const [],
    statusDisplayType: config.statusDisplayType,
  );
}

/// Build a PreMiD browsing specification when looking at a detail screen or
/// returning to the app library. Returns `null` if browsing activity should
/// be hidden (e.g. Privacy Mode).
PreMiDActivitySpec? buildPreMiDBrowsingSpec(
  PreMiDConfig config, {
  required PreMiDMediaKind kind,
  String? title,
  String? posterUrl,
  bool browsingShowsTitle = true,
  DateTime? now,
}) {
  if (!config.showBrowsingActivity) {
    return null;
  }

  final isReading =
      kind == PreMiDMediaKind.manga || kind == PreMiDMediaKind.novel;
  final isNetflix =
      kind == PreMiDMediaKind.movie || kind == PreMiDMediaKind.series;
  final isAnime = kind == PreMiDMediaKind.anime;

  final emoji = config.effectiveReadingEmoji;
  final serviceName = isReading
      ? '$emoji Reading'
      : isNetflix
      ? 'Netflix'
      : isAnime
      ? 'Crunchyroll'
      : DiscordConfig.appName;
  final appId = isNetflix
      ? DiscordConfig.netflixAppId
      : isAnime
      ? DiscordConfig.crunchyrollAppId
      : DiscordConfig.applicationId;
  final serviceLogo = isReading
      ? DiscordConfig.premidReadingIconUrl
      : isNetflix
      ? config.netflixLogoUrl
      : isAnime
      ? DiscordConfig.crunchyrollLogoUrl
      : DiscordConfig.appLogoUrl;

  if (config.privacyMode) {
    return PreMiDActivitySpec(
      applicationId: appId,
      serviceName: serviceName,
      name: serviceName,
      type: isReading ? 0 : 3,
      details: 'Browsing $serviceName',
      largeImageUrl: serviceLogo,
      largeText: serviceName,
      smallImageUrl: config.showSmallImages
          ? DiscordConfig.premidViewingIconUrl
          : null,
      smallText: 'Browsing',
      statusDisplayType: config.statusDisplayType,
    );
  }

  final hasTitle = browsingShowsTitle && title != null && title.isNotEmpty;
  final largeUrl =
      (hasTitle && config.showCover && posterUrl != null && posterUrl.isNotEmpty)
      ? posterUrl
      : serviceLogo;

  final startMs = config.showTimestamps
      ? (now ?? DateTime.now()).millisecondsSinceEpoch
      : null;

  return PreMiDActivitySpec(
    applicationId: appId,
    serviceName: serviceName,
    name: serviceName,
    type: isReading ? 0 : 3,
    details: hasTitle ? 'Viewing ${_clip128(title)}' : 'Browsing $serviceName',
    state: hasTitle ? 'on $serviceName' : null,
    largeImageUrl: largeUrl,
    largeText: hasTitle ? _clip128(title) : serviceName,
    smallImageUrl: config.showSmallImages
        ? DiscordConfig.premidViewingIconUrl
        : null,
    smallText: 'Browsing',
    startMs: startMs,
    statusDisplayType: config.statusDisplayType,
  );
}

/// Build a PreMiD reading specification for Manga and Novels with `📖`.
PreMiDActivitySpec buildPreMiDReadingSpec(
  PreMiDConfig config, {
  required ProviderType mediaType,
  required String title,
  String? chapterLabel,
  int? page,
  int? totalPages,
  String? posterUrl,
  String? openUrl,
  int? sessionStartMs,
  DateTime? now,
}) {
  final emoji = config.effectiveReadingEmoji;
  final isNovel = mediaType == ProviderType.novel;
  final kindLabel = isNovel ? 'Novel' : 'Manga';
  final readingHeader = '$emoji Reading $kindLabel';

  final smallUrl = config.showSmallImages
      ? DiscordConfig.premidReadingIconUrl
      : null;

  if (config.privacyMode) {
    return PreMiDActivitySpec(
      applicationId: DiscordConfig.applicationId,
      serviceName: readingHeader,
      name: readingHeader,
      type: 0,
      details: isNovel ? '$emoji Reading a novel' : '$emoji Reading a manga',
      largeImageUrl: DiscordConfig.premidReadingIconUrl,
      largeText: readingHeader,
      smallImageUrl: smallUrl,
      smallText: 'Reading',
      statusDisplayType: config.statusDisplayType,
    );
  }

  final progressParts = <String>[
    if (chapterLabel != null && chapterLabel.isNotEmpty) chapterLabel,
    if (page != null && page > 0)
      (totalPages != null && totalPages > 0)
          ? 'Page $page/$totalPages'
          : 'Page $page',
  ];
  final progressLine = progressParts.join(' · ');

  final useTitleHeader = config.titleAsPresence;
  final name = useTitleHeader ? _clip128('$emoji $title') : readingHeader;
  final details = useTitleHeader
      ? (progressLine.isNotEmpty ? _clip128(progressLine) : _clip128(title))
      : _clip128('$emoji $title');
  final state = useTitleHeader
      ? readingHeader
      : (progressLine.isNotEmpty ? _clip128(progressLine) : readingHeader);

  final largeUrl = (config.showCover && posterUrl != null && posterUrl.isNotEmpty)
      ? posterUrl
      : DiscordConfig.premidReadingIconUrl;

  final startMs = config.showTimestamps
      ? (sessionStartMs ?? (now ?? DateTime.now()).millisecondsSinceEpoch)
      : null;

  final btnLabel = config.buttonLabel.trim().isNotEmpty
      ? config.buttonLabel.trim()
      : 'Read $kindLabel';

  return PreMiDActivitySpec(
    applicationId: DiscordConfig.applicationId,
    serviceName: readingHeader,
    name: name,
    type: 0,
    details: details,
    state: state,
    largeImageUrl: largeUrl,
    largeText: _clip128('$emoji $title'),
    smallImageUrl: smallUrl,
    smallText: 'Reading $kindLabel',
    startMs: startMs,
    buttons: config.showButton && openUrl != null
        ? [(label: btnLabel, url: openUrl)]
        : const [],
    statusDisplayType: config.statusDisplayType,
  );
}
