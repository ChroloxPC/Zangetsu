import '../models/episode.dart';
import '../models/episode_title.dart';

/// Presence "details" line: episode number plus a real title when we have one.
/// Discord caps [details] at 128 characters.
String? discordEpisodeLabel(Episode ep, {int? fallbackNumber}) {
  final out = episodePresenceDetails(ep, fallbackNumber: fallbackNumber);
  if (out == null) return null;
  if (out.length <= 128) return out;
  return '${out.substring(0, 127)}…';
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

/// Converts Discord CDN / Media Proxy URLs into `mp:...` keys expected by
/// Discord Gateway `op: 3` (mirrors `discord.js-selfbot-v13` `RichPresenceAssets.parseImage`).
String? normalizeDiscordAssetUrl(String? image) {
  if (image == null) return null;
  final trimmed = image.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.startsWith('mp:')) return trimmed;
  if (RegExp(r'^[0-9]{17,19}$').hasMatch(trimmed)) return trimmed;
  for (final prefix in const [
    'https://cdn.discordapp.com/',
    'http://cdn.discordapp.com/',
    'https://media.discordapp.net/',
    'http://media.discordapp.net/',
  ]) {
    if (trimmed.startsWith(prefix)) {
      return 'mp:${trimmed.substring(prefix.length)}';
    }
  }
  return null;
}

/// Builds the list of serialized Discord activities for `op: 3` / `IDENTIFY`.
List<Map<String, dynamic>> discordActivitiesList(
  DiscordActivity? activity,
  String appId, {
  List<Map<String, dynamic>> extraActivities = const [],
}) {
  final effectiveAppId = activity?.applicationId ?? appId;
  return [
    if (activity != null) activity.toJson(effectiveAppId),
    ...extraActivities,
  ];
}

/// Gateway `op: 3` presence payload. Passing null [activity] with no
/// [extraActivities] clears all activities (`activities: []`).
Map<String, dynamic> discordPresenceUpdate(
  DiscordActivity? activity,
  String appId, {
  String status = 'online',
  List<Map<String, dynamic>> extraActivities = const [],
}) {
  return {
    'since': 0,
    'activities': discordActivitiesList(
      activity,
      appId,
      extraActivities: extraActivities,
    ),
    'status': status,
    'afk': false,
  };
}

/// A Discord activity (Rich Presence).
/// [type]: 0 Playing · 1 Streaming · 2 Listening · 3 Watching · 4 Custom · 5 Competing.
class DiscordActivity {
  const DiscordActivity({
    required this.name,
    this.type = 0,
    this.details,
    this.state,
    this.url,
    this.platform,
    this.largeImage,
    this.largeText,
    this.smallImage,
    this.smallText,
    this.startMs,
    this.endMs,
    this.buttons = const [],
    this.applicationId,
    this.statusDisplayType,
  });

  final String name;
  final int type;
  final String? details;
  final String? state;

  /// Stream URL (required by Discord when [type] == 1 STREAMING).
  final String? url;

  /// Platform override (e.g. `'ps5'` from Roxy+ RPC).
  final String? platform;

  /// `mp:external/...`, `mp:app-icons/...`, or numeric asset ID.
  final String? largeImage;
  final String? largeText;
  final String? smallImage;
  final String? smallText;
  final int? startMs;
  final int? endMs;
  final List<({String label, String url})> buttons;

  /// Application ID (e.g. Crunchyroll / Netflix PreMiD IDs or Roxy+ Game IDs).
  final String? applicationId;

  /// Optional Discord status_display_type (0 Name, 1 State, 2 Details).
  final int? statusDisplayType;

  Map<String, dynamic> toJson(String appId) {
    final effectiveAppId = applicationId ?? appId;
    final assets = <String, dynamic>{
      if (largeImage != null && largeImage!.isNotEmpty)
        'large_image': largeImage,
      if (largeText != null && largeText!.isNotEmpty) 'large_text': largeText,
      if (smallImage != null && smallImage!.isNotEmpty)
        'small_image': smallImage,
      if (smallText != null && smallText!.isNotEmpty) 'small_text': smallText,
    };
    final ts = <String, dynamic>{
      if (startMs != null && startMs! > 0) 'start': startMs,
      if (endMs != null && endMs! > 0) 'end': endMs,
    };
    final validButtons = [
      for (final b in buttons)
        if (b.label.trim().isNotEmpty &&
            (b.url.startsWith('http://') || b.url.startsWith('https://')))
          b,
    ].take(2).toList();

    return {
      'name': name,
      'type': type,
      if (effectiveAppId.isNotEmpty) 'application_id': effectiveAppId,
      if (type == 1 && url != null && url!.isNotEmpty) 'url': url,
      if (platform != null && platform!.isNotEmpty) 'platform': platform,
      if (statusDisplayType != null) 'status_display_type': statusDisplayType,
      if (details != null && details!.isNotEmpty) 'details': details,
      if (state != null && state!.isNotEmpty) 'state': state,
      if (assets.isNotEmpty) 'assets': assets,
      if (ts.isNotEmpty) 'timestamps': ts,
      if (validButtons.isNotEmpty) ...{
        'buttons': [for (final b in validButtons) b.label],
        'metadata': {
          'button_urls': [for (final b in validButtons) b.url],
        },
      },
    };
  }
}
