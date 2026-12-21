import '../models/episode.dart';
import '../models/episode_title.dart';
import '../models/provider_info.dart';
import '../zmode/zmode_ids.dart';
import 'discord_config.dart';

String _cap128(String value) =>
    value.length <= 128 ? value : '${value.substring(0, 127)}…';

/// Presence episode/subtitle line: episode number plus a real title when we
/// have one. Discord caps activity text fields at 128 characters.
String? discordEpisodeLabel(Episode ep, {int? fallbackNumber}) {
  final out = episodePresenceDetails(ep, fallbackNumber: fallbackNumber);
  if (out == null) return null;
  return _cap128(out);
}

/// Resolve the content section (`anime` vs `moviesTv`) for Discord Rich
/// Presence. Returns `null` for non-video (manga/novel) or unknown sections.
DiscordSection? resolveDiscordSection({
  ProviderType? type,
  String? showUrl,
  int? malId,
  String? scrobbleTitle,
  int? tmdbId,
  String? imdbId,
  bool tmdbIsTv = false,
  bool isMovie = false,
  String? sourceId,
}) {
  if (malId != null || (scrobbleTitle != null && scrobbleTitle.isNotEmpty)) {
    return DiscordSection.anime;
  }
  if (showUrl != null && ZmodeIds.isZ(showUrl)) {
    final canonical = ZmodeIds.parseShow(showUrl);
    if (canonical != null) {
      return switch (canonical.kind) {
        ZKind.anime => DiscordSection.anime,
        ZKind.movie || ZKind.tv => DiscordSection.moviesTv,
        ZKind.manga || ZKind.novel => null,
      };
    }
  }
  if (type != null) {
    return switch (type) {
      ProviderType.anime => DiscordSection.anime,
      ProviderType.movie => DiscordSection.moviesTv,
      ProviderType.manga || ProviderType.novel => null,
    };
  }
  if (tmdbId != null ||
      (imdbId != null && imdbId.isNotEmpty) ||
      tmdbIsTv ||
      isMovie) {
    return DiscordSection.moviesTv;
  }
  if (sourceId != null &&
      (sourceId == 'stremio' ||
          sourceId.startsWith('stremio:') ||
          sourceId == 'nuvio' ||
          sourceId.startsWith('nuvio:'))) {
    return DiscordSection.moviesTv;
  }
  return null;
}

/// Unix-ms timestamps Discord uses to draw a Rich Presence progress bar.
///
/// Both [startMs] and [endMs] must be set for a bar; start-only is elapsed
/// time; omitting both (paused / unknown) shows no timer so the bar cannot
/// keep marching on wall-clock time after a pause.
({int? startMs, int? endMs}) discordPlaybackTimestamps({
  required Duration position,
  required Duration duration,
  required bool playing,
  DateTime? now,
}) {
  if (!playing) return (startMs: null, endMs: null);
  final nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
  final posMs = position.inMilliseconds < 0 ? 0 : position.inMilliseconds;
  final startMs = nowMs - posMs;
  if (duration <= Duration.zero) return (startMs: startMs, endMs: null);
  return (startMs: startMs, endMs: startMs + duration.inMilliseconds);
}

/// Resolve one presence line from the user's chosen source: the app name, the
/// title being watched, or the episode label.
String discordSourceLine(
  String src, {
  required String title,
  String? episode,
  required String appText,
}) {
  if (src == 'title') return title;
  if (src == 'episode') {
    return (episode == null || episode.isEmpty) ? title : episode;
  }
  return appText;
}

/// Gateway `op: 3` presence payload. A null [activity] is an explicit clear
/// (`activities: []`) — dropping the socket without this leaves the last
/// Rich Presence stuck on the profile.
Map<String, dynamic> discordPresenceUpdate(
  DiscordActivity? activity,
  String appId, {
  String status = 'online',
}) {
  return {
    'since': null,
    'activities': activity == null
        ? <dynamic>[]
        : [activity.toJson(appId)],
    'status': status,
    'afk': false,
  };
}

/// Pure section-aware Discord Rich Presence builder.
///
/// Converts playback/browsing inputs into a [DiscordActivity] whose
/// `applicationId` and `name` come from the section's official Discord app
/// (`Crunchyroll` for Anime, `Netflix` for Movies & TV), leaving `largeImage`
/// and `smallImage` free for real cover art / custom user URLs. Returns `null`
/// when [section] is unknown so the caller clears presence cleanly.
class DiscordPresenceService {
  const DiscordPresenceService._();

  static DiscordActivity? buildWatching({
    required DiscordSection? section,
    required String title,
    String? subtitle,
    int? startedAt,
    int? endsAt,
    String? image,
    String? smallImage,
    bool showButton = true,
    bool isMovie = false,
    bool isTv = false,
    List<({String label, String url})>? buttons,
  }) {
    final app = DiscordConfig.appForSection(section);
    final trimmedTitle = title.trim();
    if (app == null || trimmedTitle.isEmpty) return null;

    final cleanSubtitle = subtitle?.trim();
    final stateLine = (cleanSubtitle != null && cleanSubtitle.isNotEmpty)
        ? _cap128(cleanSubtitle)
        : switch (app.section) {
            DiscordSection.anime => 'Anime',
            DiscordSection.moviesTv => isMovie && !isTv ? 'Movie' : 'TV Series',
          };

    final resolvedButtons =
        buttons ??
        (showButton
            ? [(label: app.buttonLabel, url: app.watchLinkFor(trimmedTitle))]
            : const <({String label, String url})>[]);

    return DiscordActivity(
      applicationId: app.applicationId,
      name: app.name,
      type: 3, // Watching
      details: _cap128(trimmedTitle),
      state: stateLine,
      largeImage: (image != null && image.isNotEmpty) ? image : null,
      largeText: (image != null && image.isNotEmpty)
          ? _cap128(trimmedTitle)
          : null,
      smallImage: (smallImage != null && smallImage.isNotEmpty)
          ? smallImage
          : null,
      startMs: startedAt,
      endMs: endsAt,
      buttons: resolvedButtons,
    );
  }

  static DiscordActivity? buildBrowsing({
    required DiscordSection? section,
    required String? title,
    String? image,
    String? smallImage,
  }) {
    final app = DiscordConfig.appForSection(section);
    final trimmedTitle = title?.trim();
    if (app == null || trimmedTitle == null || trimmedTitle.isEmpty) {
      return null;
    }
    return DiscordActivity(
      applicationId: app.applicationId,
      name: app.name,
      type: 3,
      details: _cap128('Looking at $trimmedTitle'),
      state: 'Browsing',
      largeImage: (image != null && image.isNotEmpty) ? image : null,
      largeText: (image != null && image.isNotEmpty)
          ? _cap128(trimmedTitle)
          : null,
      smallImage: (smallImage != null && smallImage.isNotEmpty)
          ? smallImage
          : null,
    );
  }
}

/// A Discord activity (Rich Presence). [type]: 0 Playing · 2 Listening ·
/// 3 Watching. For Watching, [name] is what renders after "Watching ".
class DiscordActivity {
  const DiscordActivity({
    required this.name,
    this.applicationId,
    this.type = 0,
    this.details,
    this.state,
    this.largeImage,
    this.largeText,
    this.smallImage,
    this.smallText,
    this.startMs,
    this.endMs,
    this.buttons = const [],
  });

  final String name;
  final String? applicationId;
  final int type;
  final String? details;
  final String? state;

  /// Real cover art URL or `mp:external/...` key from the external-assets API.
  final String? largeImage;
  final String? largeText;

  /// Optional user-configured custom small image URL or `mp:external/...` key.
  final String? smallImage;
  final String? smallText;
  final int? startMs;
  final int? endMs;
  final List<({String label, String url})> buttons;

  Map<String, dynamic> toJson([String? appId]) {
    final resolvedAppId = applicationId ?? appId;
    final assets = <String, dynamic>{
      if (largeImage != null) 'large_image': largeImage,
      if (largeText != null) 'large_text': largeText,
      if (smallImage != null) 'small_image': smallImage,
      if (smallText != null) 'small_text': smallText,
    };
    final ts = <String, dynamic>{
      if (startMs != null) 'start': startMs,
      if (endMs != null) 'end': endMs,
    };
    return {
      'name': name,
      'type': type,
      'application_id': ?resolvedAppId,
      if (details != null) 'details': details,
      if (state != null) 'state': state,
      if (assets.isNotEmpty) 'assets': assets,
      if (ts.isNotEmpty) 'timestamps': ts,
      if (buttons.isNotEmpty) ...{
        'buttons': [for (final b in buttons) b.label],
        'metadata': {
          'button_urls': [for (final b in buttons) b.url],
        },
      },
    };
  }
}
