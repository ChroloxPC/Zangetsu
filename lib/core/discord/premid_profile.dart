import 'discord_presence.dart';

/// PreMiD spoofing profiles backed by official `PreMiD/Activities` IDs and assets.
enum PreMiDProfile {
  netflix(
    id: 'netflix',
    appName: 'Netflix',
    clientId: '926541425682829352',
    brandColorValue: 0xFFDB0000,
    stillLogoUrl: 'https://cdn.rcd.gg/PreMiD/websites/N/Netflix/assets/1.png',
    nobackLogoUrl: 'https://cdn.rcd.gg/PreMiD/websites/N/Netflix/assets/2.png',
    animatedLogoUrl:
        'https://cdn.rcd.gg/PreMiD/websites/N/Netflix/assets/0.gif',
    browsingFallback: 'Browsing Netflix',
    privacyWatchingText: 'Watching a series',
  ),
  crunchyroll(
    id: 'crunchyroll',
    appName: 'Crunchyroll',
    clientId: '608065709741965327',
    brandColorValue: 0xFFF47521,
    stillLogoUrl:
        'https://cdn.rcd.gg/PreMiD/websites/C/Crunchyroll/assets/logo.png',
    nobackLogoUrl:
        'https://cdn.rcd.gg/PreMiD/websites/C/Crunchyroll/assets/logo.png',
    animatedLogoUrl:
        'https://cdn.rcd.gg/PreMiD/websites/C/Crunchyroll/assets/logo.png',
    browsingFallback: 'Browsing Crunchyroll',
    privacyWatchingText: 'Watching anime',
  );

  const PreMiDProfile({
    required this.id,
    required this.appName,
    required this.clientId,
    required this.brandColorValue,
    required this.stillLogoUrl,
    required this.nobackLogoUrl,
    required this.animatedLogoUrl,
    required this.browsingFallback,
    required this.privacyWatchingText,
  });

  final String id;
  final String appName;
  final String clientId;
  final int brandColorValue;
  final String stillLogoUrl;
  final String nobackLogoUrl;
  final String animatedLogoUrl;
  final String browsingFallback;
  final String privacyWatchingText;

  static PreMiDProfile fromId(String? raw) =>
      raw == crunchyroll.id ? crunchyroll : netflix;

  /// Selects the PreMiD logo asset URL for the profile.
  /// [netflixLogoType]: 0 = Animated, 1 = Still, 2 = Still, No Background.
  String logoUrl({int netflixLogoType = 0}) {
    if (this == crunchyroll) return stillLogoUrl;
    return switch (netflixLogoType) {
      1 => stillLogoUrl,
      2 => nobackLogoUrl,
      _ => animatedLogoUrl,
    };
  }
}

/// Shared PreMiD small-image asset URLs (`Assets` enum in `premid`).
class PreMiDAssets {
  PreMiDAssets._();

  static const String play = 'https://cdn.rcd.gg/PreMiD/resources/play.png';
  static const String pause = 'https://cdn.rcd.gg/PreMiD/resources/pause.png';
  static const String reading =
      'https://cdn.rcd.gg/PreMiD/resources/reading.png';
}

/// Playback or browsing snapshot collected from Zangetsu's built-in activity
/// hooks and forwarded solely to PreMiD.
sealed class PreMiDSnapshot {
  const PreMiDSnapshot();
}

class PreMiDWatchingSnapshot extends PreMiDSnapshot {
  const PreMiDWatchingSnapshot({
    required this.title,
    this.episodeLabel,
    this.posterUrl,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.playing = true,
  });

  final String title;
  final String? episodeLabel;
  final String? posterUrl;
  final Duration position;
  final Duration duration;
  final bool playing;
}

class PreMiDBrowsingSnapshot extends PreMiDSnapshot {
  const PreMiDBrowsingSnapshot({
    this.title,
    this.posterUrl,
    required this.startedAtMs,
  });

  final String? title;
  final String? posterUrl;
  final int startedAtMs;
}

/// User-facing PreMiD presentation options.
class PreMiDOptions {
  const PreMiDOptions({
    this.privacyMode = false,
    this.usePresenceName = true,
    this.showCover = true,
    this.showBrowsing = true,
    this.showWhenPaused = true,
    this.showTimestamps = true,
    this.showSmallImages = true,
    this.netflixLogoType = 0,
  });

  final bool privacyMode;
  final bool usePresenceName;
  final bool showCover;
  final bool showBrowsing;
  final bool showWhenPaused;
  final bool showTimestamps;
  final bool showSmallImages;
  final int netflixLogoType;
}

/// Truncates a Discord presence text field to Discord's 128-char cap.
String? _clip128(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.length <= 128) return trimmed;
  return '${trimmed.substring(0, 127)}…';
}

/// Builds a PreMiD-formatted [DiscordActivity] for [snapshot] using [profile].
///
/// Resolved `mp:external/...` asset keys are passed via [resolvedLargeImage]
/// and [resolvedSmallImage]; if null, PreMiD omits that image slot cleanly so
/// Discord never displays a broken question-mark placeholder.
DiscordActivity? buildPreMiDActivity({
  required PreMiDProfile profile,
  required PreMiDSnapshot snapshot,
  required PreMiDOptions options,
  String? resolvedLargeImage,
  String? resolvedSmallImage,
  DateTime? now,
}) {
  if (snapshot is PreMiDWatchingSnapshot) {
    if (!snapshot.playing && !options.showWhenPaused) return null;

    if (options.privacyMode) {
      return DiscordActivity(
        applicationId: profile.clientId,
        name: profile.appName,
        type: 3, // Watching
        details: profile.privacyWatchingText,
        largeImage: resolvedLargeImage,
        largeText: profile.appName,
      );
    }

    final ts = options.showTimestamps
        ? discordPlaybackTimestamps(
            position: snapshot.position,
            duration: snapshot.duration,
            playing: snapshot.playing,
            now: now,
          )
        : (startMs: null, endMs: null);

    final episode = _clip128(snapshot.episodeLabel);
    final title = _clip128(snapshot.title) ?? profile.appName;

    final String name;
    final String? details;
    final String? state;

    if (options.usePresenceName) {
      name = title;
      details = episode ?? 'Watching on ${profile.appName}';
      state = episode != null ? profile.appName : null;
    } else {
      name = profile.appName;
      details = title;
      state = episode;
    }

    final largeText = _clip128(
      episode != null ? '$title • $episode' : title,
    );

    return DiscordActivity(
      applicationId: profile.clientId,
      name: name,
      type: 3, // Watching
      details: details,
      state: state,
      largeImage: resolvedLargeImage,
      largeText: largeText,
      smallImage: options.showSmallImages ? resolvedSmallImage : null,
      smallText: options.showSmallImages
          ? (snapshot.playing ? 'Playing' : 'Paused')
          : null,
      startMs: ts.startMs,
      endMs: ts.endMs,
    );
  }

  final browsing = snapshot as PreMiDBrowsingSnapshot;
  if (!options.showBrowsing) return null;

  if (options.privacyMode) {
    return DiscordActivity(
      applicationId: profile.clientId,
      name: profile.appName,
      type: 3,
      details: 'Browsing',
      largeImage: resolvedLargeImage,
      largeText: profile.appName,
      startMs: options.showTimestamps ? browsing.startedAtMs : null,
    );
  }

  final title = _clip128(browsing.title);
  return DiscordActivity(
    applicationId: profile.clientId,
    name: profile.appName,
    type: 3,
    details: title != null ? 'Viewing $title' : profile.browsingFallback,
    state: title != null ? profile.browsingFallback : null,
    largeImage: resolvedLargeImage,
    largeText: title ?? profile.appName,
    smallImage: options.showSmallImages ? resolvedSmallImage : null,
    smallText: options.showSmallImages ? 'Browsing' : null,
    startMs: options.showTimestamps ? browsing.startedAtMs : null,
  );
}

/// Picks the URL to resolve for `smallImage` for a snapshot.
String? preMiDSmallImageUrl(PreMiDSnapshot snapshot, PreMiDOptions options) {
  if (!options.showSmallImages || options.privacyMode) return null;
  return switch (snapshot) {
    PreMiDWatchingSnapshot(:final playing) =>
      playing ? PreMiDAssets.play : PreMiDAssets.pause,
    PreMiDBrowsingSnapshot() => PreMiDAssets.reading,
  };
}

/// Picks the URL to resolve for `largeImage` for a snapshot + profile.
String preMiDLargeImageUrl({
  required PreMiDProfile profile,
  required PreMiDSnapshot snapshot,
  required PreMiDOptions options,
}) {
  final fallback = profile.logoUrl(netflixLogoType: options.netflixLogoType);
  if (options.privacyMode || !options.showCover) return fallback;
  final poster = switch (snapshot) {
    PreMiDWatchingSnapshot(:final posterUrl) => posterUrl,
    PreMiDBrowsingSnapshot(:final posterUrl) => posterUrl,
  };
  if (poster == null || poster.trim().isEmpty) return fallback;
  return poster.trim();
}
