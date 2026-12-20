/// Discord Gateway, PreMiD, and Roxy+ RPC constants.
class DiscordConfig {
  DiscordConfig._();

  /// Fallback Application ID used only for proxying external artwork URLs
  /// when a third-party app ID rejects external-assets.
  static const String applicationId = '1518610045422665748';

  static const String appName = 'PreMiD';

  /// Discord REST API base (v9, matching discord.js-selfbot-v13 / Roxy+).
  static const String api = 'https://discord.com/api/v9';

  /// Discord Gateway WebSocket URL (v9 JSON).
  static const String gatewayUrl =
      'wss://gateway.discord.gg/?v=9&encoding=json';

  /// Desktop Discord Client User-Agent (from Roxy+ / discord.js-selfbot-v13).
  static const String userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) discord/1.0.9210 Chrome/134.0.6998.205 '
      'Electron/35.3.0 Safari/537.36';

  static bool get configured => true;

  // ── PreMiD official Application IDs & CDN assets ──────────────────────────
  static const String crunchyrollAppId = '608065709741965327';
  static const String roxyCrunchyrollAppId = '981509069309354054';
  static const String roxyPs5AppId = '1008890872156405890';

  static const String crunchyrollLogoUrl =
      'https://cdn.rcd.gg/PreMiD/websites/C/Crunchyroll/assets/logo.png';
  static const String crunchyrollOpenBookUrl =
      'https://cdn.rcd.gg/PreMiD/websites/C/Crunchyroll/assets/0.png';

  static const String netflixAppId = '926541425682829352';
  static const String netflixAnimatedLogoUrl =
      'https://cdn.rcd.gg/PreMiD/websites/N/Netflix/assets/0.gif';
  static const String netflixStillLogoUrl =
      'https://cdn.rcd.gg/PreMiD/websites/N/Netflix/assets/1.png';
  static const String netflixNoBackLogoUrl =
      'https://cdn.rcd.gg/PreMiD/websites/N/Netflix/assets/2.png';

  static const String premidPlayIconUrl =
      'https://cdn.rcd.gg/PreMiD/resources/play.png';
  static const String premidPauseIconUrl =
      'https://cdn.rcd.gg/PreMiD/resources/pause.png';
  static const String premidReadingIconUrl =
      'https://cdn.rcd.gg/PreMiD/resources/reading.png';
  static const String premidViewingIconUrl =
      'https://cdn.rcd.gg/PreMiD/resources/viewing.png';
  static const String premidSearchIconUrl =
      'https://cdn.rcd.gg/PreMiD/resources/search.png';

  static String? avatarUrl(String userId, String? hash) {
    if (userId.isEmpty || hash == null || hash.isEmpty) return null;
    final ext = hash.startsWith('a_') ? 'gif' : 'png';
    return 'https://cdn.discordapp.com/avatars/$userId/$hash.$ext?size=256';
  }
}
