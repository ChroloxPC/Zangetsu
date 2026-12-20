import 'discord_config.dart';
import 'discord_presence.dart';

/// Activity types supported by Roxy+ RPC (`commands/rpcManager.js`).
enum RoxyActivityType {
  playing(0, 'PLAYING', 'Playing'),
  streaming(1, 'STREAMING', 'Streaming'),
  listening(2, 'LISTENING', 'Listening'),
  watching(3, 'WATCHING', 'Watching'),
  competing(5, 'COMPETING', 'Competing');

  const RoxyActivityType(this.discordType, this.key, this.label);

  final int discordType;
  final String key;
  final String label;

  static RoxyActivityType fromKey(String key) {
    final upper = key.toUpperCase();
    for (final t in values) {
      if (t.key == upper) return t;
    }
    return RoxyActivityType.playing;
  }
}

/// Application override presets from Roxy+ `commands/rpcManager.js`.
enum RoxyAppSpoof {
  none('none', 'None', ''),
  crunchyroll(
    'crunchyroll',
    'Crunchyroll',
    DiscordConfig.roxyCrunchyrollAppId,
  ),
  playstation(
    'playstation',
    'PlayStation 5',
    DiscordConfig.roxyPs5AppId,
  );

  const RoxyAppSpoof(this.key, this.label, this.applicationId);

  final String key;
  final String label;
  final String applicationId;

  static RoxyAppSpoof fromKey(String key) {
    for (final s in values) {
      if (s.key == key) return s;
    }
    return RoxyAppSpoof.none;
  }
}

/// Built-in Game Spoofing presets ported 1:1 from `roxy-plus-main/commands/rpcManager.js`.
enum RoxySpoofGame {
  minecraft(
    key: 'minecraft',
    name: 'Minecraft',
    appId: '1402418491272986635',
    imageUrl:
        'https://cdn.discordapp.com/app-icons/1402418491272986635/166fbad351ecdd02d11a3b464748f66b.png?size=240&keep_aspect_ratio=false',
  ),
  genshin(
    key: 'genshin',
    name: 'Genshin Impact',
    appId: '762434991303950386',
    imageUrl:
        'https://cdn.discordapp.com/app-icons/762434991303950386/eb0e25b739e4fa38c1671a3d1edcd1e0.png?size=240&keep_aspect_ratio=false',
  ),
  wutheringWaves(
    key: 'wuthering_waves',
    name: 'Wuthering Waves',
    appId: '1247227126416146462',
    imageUrl:
        'https://cdn.discordapp.com/app-icons/1247227126416146462/c7bb04bdddaa82cf045b02df7168365e.png?size=240&keep_aspect_ratio=false',
  ),
  forzaHorizon5(
    key: 'forza_horizon_5',
    name: 'Forza Horizon 5',
    appId: '905961880789590076',
    imageUrl:
        'https://cdn.discordapp.com/app-icons/905961880789590076/229e83c3817d45ecabdaa2f343eadd34.png?size=240&keep_aspect_ratio=false',
  ),
  arknightsEndfield(
    key: 'arknights_endfield',
    name: 'Arknights:Endfield',
    appId: '1461154307171811401',
    imageUrl:
        'https://cdn.discordapp.com/app-icons/1461154307171811401/a1c43f46f274856e6fb9edc8afda149d.png?size=240&keep_aspect_ratio=false',
  ),
  valorant(
    key: 'valorant',
    name: 'Valorant',
    appId: '700136079562375258',
    imageUrl:
        'https://cdn.discordapp.com/app-icons/700136079562375258/e55fc8259df1548328f977d302779ab7.png?size=240&keep_aspect_ratio=false',
  ),
  gta5(
    key: 'gta5',
    name: 'GTA5',
    appId: '1402418714716143646',
    imageUrl:
        'https://cdn.discordapp.com/app-icons/1402418714716143646/b77111108195cd5e4dd2011dd39bf67d.png?size=240&keep_aspect_ratio=false',
  ),
  vrchat(
    key: 'vrchat',
    name: 'VRChat',
    appId: '398632010442211348',
    imageUrl:
        'https://cdn.discordapp.com/app-icons/398632010442211348/5881acfa9405ee69158591ec1a791c74.png?size=240&keep_aspect_ratio=false',
  ),
  cs2(
    key: 'cs2',
    name: 'Counter-Strike 2',
    appId: '1158877933042143272',
    imageUrl:
        'https://cdn.discordapp.com/app-icons/1158877933042143272/558f5a26ecb3b17c3dea3d15c1df537a.png?size=80&keep_aspect_ratio=false',
  );

  const RoxySpoofGame({
    required this.key,
    required this.name,
    required this.appId,
    required this.imageUrl,
  });

  final String key;
  final String name;
  final String appId;
  final String imageUrl;

  static RoxySpoofGame? fromKey(String key) {
    for (final g in values) {
      if (g.key == key) return g;
    }
    return null;
  }
}

/// Parses Unicode or `<a:name:id>` / `<:name:id>` Discord emojis per
/// `roxy-plus-main/commands/statusManager.js`.
Map<String, dynamic>? parseCustomStatusEmoji(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  final match = RegExp(r'<(a)?:(\w+):(\d+)>').firstMatch(text);
  if (match != null) {
    return {
      'name': match.group(2)!,
      'id': match.group(3)!,
      'animated': match.group(1) != null,
    };
  }
  return {'name': text, 'id': null, 'animated': false};
}

/// Builds the `type: 4` Custom Status activity object (`statusManager.js`).
Map<String, dynamic>? buildCustomStatusActivity({
  required String customStatus,
  required String emoji,
}) {
  final text = customStatus.trim();
  final parsedEmoji = parseCustomStatusEmoji(emoji);
  if (text.isEmpty && parsedEmoji == null) return null;
  return {
    'type': 4,
    'name': 'Custom Status',
    // Single space prevents Discord from falling back to literal "Custom Status".
    'state': text.isEmpty ? ' ' : text,
    if (parsedEmoji != null) 'emoji': parsedEmoji,
  };
}

/// Complete Roxy+ RPC + Custom Status configuration.
class RoxyRpcConfig {
  const RoxyRpcConfig({
    this.customRpcEnabled = false,
    this.overrideMediaPresence = false,
    this.type = RoxyActivityType.playing,
    this.name = 'PreMiD',
    this.applicationId = '',
    this.details = '',
    this.state = '',
    this.streamUrl = 'https://twitch.tv/discord',
    this.largeImage = '',
    this.largeText = '',
    this.smallImage = '',
    this.smallText = '',
    this.enableProgressBar = false,
    this.startTimestampMs = 0,
    this.endTimestampMs = 0,
    this.button1Text = '',
    this.button1Url = '',
    this.button2Text = '',
    this.button2Url = '',
    this.spoofEnabled = false,
    this.spoofType = RoxyAppSpoof.none,
    this.gameSpoofing = false,
    this.selectedGame = RoxySpoofGame.minecraft,
    this.customStatus = '',
    this.customEmoji = '',
  });

  final bool customRpcEnabled;

  /// When true, Custom RPC / Game Spoofing takes priority even while watching
  /// or reading; when false, it activates whenever idle / not in playback.
  final bool overrideMediaPresence;

  final RoxyActivityType type;
  final String name;
  final String applicationId;
  final String details;
  final String state;
  final String streamUrl;
  final String largeImage;
  final String largeText;
  final String smallImage;
  final String smallText;
  final bool enableProgressBar;
  final int startTimestampMs;
  final int endTimestampMs;
  final String button1Text;
  final String button1Url;
  final String button2Text;
  final String button2Url;
  final bool spoofEnabled;
  final RoxyAppSpoof spoofType;
  final bool gameSpoofing;
  final RoxySpoofGame selectedGame;
  final String customStatus;
  final String customEmoji;

  bool get hasActiveActivity => gameSpoofing || customRpcEnabled;
}

/// Builds a [DiscordActivity] from [RoxyRpcConfig], returning `null` if neither
/// Game Spoofing nor Custom RPC is enabled.
DiscordActivity? buildRoxyRpcActivity(
  RoxyRpcConfig cfg, {
  required String fallbackAppId,
  int? gameStartMs,
  DateTime? now,
}) {
  if (!cfg.hasActiveActivity) return null;
  final nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;

  if (cfg.gameSpoofing) {
    final game = cfg.selectedGame;
    return DiscordActivity(
      applicationId: game.appId,
      name: game.name,
      type: RoxyActivityType.playing.discordType,
      platform: 'ps5',
      largeImage: game.imageUrl,
      startMs: gameStartMs ?? nowMs,
    );
  }

  String effectiveAppId = cfg.applicationId.trim().isNotEmpty
      ? cfg.applicationId.trim()
      : fallbackAppId;
  String? platform;
  if (cfg.spoofEnabled && cfg.spoofType != RoxyAppSpoof.none) {
    effectiveAppId = cfg.spoofType.applicationId;
    if (cfg.spoofType == RoxyAppSpoof.playstation) {
      platform = 'ps5';
    }
  }

  int? startMs;
  int? endMs;
  if (cfg.enableProgressBar && cfg.endTimestampMs > 0) {
    final start = nowMs - (cfg.startTimestampMs > 0 ? cfg.startTimestampMs : 0);
    startMs = start;
    endMs = start + cfg.endTimestampMs;
  } else if (cfg.startTimestampMs > 0) {
    startMs = nowMs - cfg.startTimestampMs;
  }

  final buttons = <({String label, String url})>[
    if (cfg.button1Text.trim().isNotEmpty &&
        (cfg.button1Url.startsWith('http://') ||
            cfg.button1Url.startsWith('https://')))
      (label: cfg.button1Text.trim(), url: cfg.button1Url.trim()),
    if (cfg.button2Text.trim().isNotEmpty &&
        (cfg.button2Url.startsWith('http://') ||
            cfg.button2Url.startsWith('https://')))
      (label: cfg.button2Text.trim(), url: cfg.button2Url.trim()),
  ];

  return DiscordActivity(
    applicationId: effectiveAppId,
    name: cfg.name.trim().isNotEmpty ? cfg.name.trim() : 'PreMiD',
    type: cfg.type.discordType,
    url: cfg.type == RoxyActivityType.streaming
        ? (cfg.streamUrl.trim().isNotEmpty
              ? cfg.streamUrl.trim()
              : 'https://twitch.tv/discord')
        : null,
    platform: platform,
    details: cfg.details.trim().isNotEmpty ? cfg.details.trim() : null,
    state: cfg.state.trim().isNotEmpty ? cfg.state.trim() : null,
    largeImage: cfg.largeImage.trim().isNotEmpty ? cfg.largeImage.trim() : null,
    largeText: cfg.largeText.trim().isNotEmpty ? cfg.largeText.trim() : null,
    smallImage: cfg.smallImage.trim().isNotEmpty ? cfg.smallImage.trim() : null,
    smallText: cfg.smallText.trim().isNotEmpty ? cfg.smallText.trim() : null,
    startMs: startMs,
    endMs: endMs,
    buttons: buttons,
  );
}
