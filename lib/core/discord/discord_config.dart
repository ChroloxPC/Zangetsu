/// Discord Rich Presence config.
///
/// SETUP (one time): https://discord.com/developers/applications → New
/// Application → copy its **Application ID** into [applicationId] below. Upload
/// a square logo under Rich Presence → Art Assets named `logo` (that's the
/// small icon). Until [applicationId] is a real id, RPC stays disabled.
class DiscordConfig {
  DiscordConfig._();

  /// Zangetsu's Discord Application ID (Developer Portal → General Information).
  static const String applicationId = '1518610045422665748';

  /// Rich-Presence art-asset key for a named portal upload (optional). We
  /// prefer [appLogoUrl] via the external-assets API so browsing doesn't
  /// fall back to Discord's question-mark placeholder when `logo` isn't
  /// uploaded in the Developer Portal.
  static const String appLogoAsset = 'logo';

  /// Public square app icon Discord can proxy (same file as the launcher).
  static const String appLogoUrl =
      'https://cdn.jsdelivr.net/gh/Spyou/Zangetsu@main/assets/icon/app_icon.png';

  static const String appName = 'Zangetsu';

  /// Discord API base (v10).
  static const String api = 'https://discord.com/api/v10';

  static const String gatewayUrl =
      'wss://gateway.discord.gg/?v=10&encoding=json';

  /// True once a real Application ID has been set.
  static bool get configured =>
      applicationId.length >= 17 && applicationId != '0';

  // ── PreMiD spoofed application IDs & official CDN assets ─────────────────
  // Sourced from PreMiD/Activities (Crunchyroll, Netflix) and PreMiD SDK.
  static const String crunchyrollAppId = '608065709741965327';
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
}
