import '../models/episode.dart';
import '../models/episode_title.dart';

/// Optional third-party streaming service display profile for Social SDK Rich Presence.
///
/// Updates activity display name and large artwork only; Discord OAuth2 and
/// Social SDK `SetApplicationId` remain bound to [DiscordConfig.applicationId]
/// because third-party application OAuth authorization for [referenceAppId]
/// is unavailable without owning that application in the Discord Developer Portal.
enum SpoofService {
  crunchyroll(
    label: 'Crunchyroll',
    referenceAppId: '981509069309354054',
    logoUrl:
        'https://cdn.discordapp.com/app-icons/981509069309354054/dd1e7c707eb05e410ee8462c6beccf14.png',
  ),
  netflix(
    label: 'Netflix',
    referenceAppId: '926541425682829352',
    logoUrl:
        'https://cdn.discordapp.com/app-icons/926541425682829352/5f0df1d2e4b78a1c8fa5eba23fda5992.png',
  );

  const SpoofService({
    required this.label,
    required this.referenceAppId,
    required this.logoUrl,
  });

  final String label;
  final String referenceAppId;
  final String logoUrl;

  /// Whether this app has legitimate third-party OAuth authorization to
  /// authenticate and swap the underlying Discord `application_id`.
  bool get supportsDedicatedOAuth => false;

  static SpoofService? fromKey(String? raw) => switch (raw) {
    'crunchyroll' => SpoofService.crunchyroll,
    'netflix' => SpoofService.netflix,
    _ => null,
  };
}

/// Connection and initialization state for Discord Rich Presence.
enum DiscordPresenceConnectionState {
  /// Rich Presence is turned off or paused (e.g. Incognito).
  disabled,

  /// Rich Presence is enabled but not logged in or currently disconnected.
  disconnected,

  /// Initializing the native Social SDK / Gateway transport.
  initializing,

  /// Authorized SDK / Gateway connection is ready.
  connected,

  /// SDK initialization or connection failed (e.g. missing native lib or auth error).
  failed,
}

/// Real Discord application-identity state reported to UI and diagnostics.
enum DiscordIdentityStatus {
  /// Standard presence (no third-party profile selected).
  normal,

  /// Local RPC or per-app OAuth handshake is in flight.
  connecting,

  /// Discord accepted the selected Application ID connection.
  active,

  /// Discord or its local RPC service rejected the Application ID / handshake.
  rejected,

  /// Local RPC / required Discord client transport is unavailable on this host.
  unavailable,
}

/// Presence "details" line: episode number plus a real title when we have one.
/// Discord caps [details] at 128 characters.
String? discordEpisodeLabel(Episode ep, {int? fallbackNumber}) {
  final out = episodePresenceDetails(ep, fallbackNumber: fallbackNumber);
  if (out == null) return null;
  if (out.length <= 128) return out;
  return '${out.substring(0, 127)}…';
}

/// Unix-ms timestamps Discord uses to draw a Rich Presence progress bar.///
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
/// title being watched, or the episode label. [appText] is what the App source
/// renders for this line ('Zangetsu' for name, 'on Zangetsu' for state). The
/// episode source falls back to the title when there is no episode label, so
/// a name line is never empty.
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

/// A Discord activity (Rich Presence). [type]: 0 Playing · 2 Listening ·
/// 3 Watching. For Watching, [name] is what renders after "Watching ".
class DiscordActivity {
  const DiscordActivity({
    required this.name,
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
  final int type;
  final String? details;
  final String? state;

  /// Asset key uploaded to the app, OR an `mp:external/...` key from the
  /// external-assets API (real poster URL).
  final String? largeImage;
  final String? largeText;
  final String? smallImage;
  final String? smallText;
  final int? startMs;
  final int? endMs;
  final List<({String label, String url})> buttons;

  Map<String, dynamic> toJson(String appId) {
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
      'application_id': appId,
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

  /// Payload for Discord local RPC (`SET_ACTIVITY`) where the connection's
  /// `client_id` owns the header name and icon and timestamps use Unix seconds.
  Map<String, dynamic> toLocalRpcJson() {
    final assets = <String, dynamic>{
      if (largeImage != null) 'large_image': largeImage,
      if (largeText != null) 'large_text': largeText,
      if (smallImage != null) 'small_image': smallImage,
      if (smallText != null) 'small_text': smallText,
    };
    final ts = <String, dynamic>{
      if (startMs != null) 'start': startMs! ~/ 1000,
      if (endMs != null) 'end': endMs! ~/ 1000,
    };
    return {
      'type': type,
      if (details != null) 'details': details,
      if (state != null) 'state': state,
      if (assets.isNotEmpty) 'assets': assets,
      if (ts.isNotEmpty) 'timestamps': ts,
    };
  }
}
