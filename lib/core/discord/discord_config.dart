import 'dart:convert';

/// Discord Gateway, PreMiD, and Roxy+ RPC constants.
class DiscordConfig {
  DiscordConfig._();

  /// Fallback Application ID used only for proxying external artwork URLs
  /// when a third-party app ID rejects external-assets.
  static const String applicationId = '1518610045422665748';

  static const String appName = 'PreMiD';

  /// Discord REST API base (v10).
  static const String api = 'https://discord.com/api/v10';

  /// Discord Gateway WebSocket URL (v10 JSON, matching Kizzy).
  static const String gatewayUrl =
      'wss://gateway.discord.gg/?v=10&encoding=json';

  /// Browser User-Agent matching [superPropertiesBase64] for REST requests.
  static const String userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36';

  static final String superPropertiesBase64 = base64Encode(
    utf8.encode(
      jsonEncode({
        'os': 'Windows',
        'browser': 'Chrome',
        'device': '',
        'system_locale': 'en-US',
        'browser_user_agent': userAgent,
        'browser_version': '134.0.0.0',
        'os_version': '10',
        'referrer': '',
        'referring_domain': '',
        'referrer_current': '',
        'referring_domain_current': '',
        'release_channel': 'stable',
        'client_build_number': 380500,
        'client_event_source': null,
      }),
    ),
  );

  /// Full browser-matched REST headers (`X-Super-Properties` + CORS metadata)
  /// so Discord does not flag external-asset resolution as a bare token scrape.
  static Map<String, String> restHeaders(String token) => {
    'Authorization': token,
    'User-Agent': userAgent,
    'X-Super-Properties': superPropertiesBase64,
    'X-Discord-Locale': 'en-US',
    'X-Discord-Timezone': 'UTC',
    'Origin': 'https://discord.com',
    'Referer': 'https://discord.com/channels/@me',
    'Accept': '*/*',
    'Accept-Language': 'en-US,en;q=0.9',
    'Sec-Ch-Ua': '"Chromium";v="134", "Not:A-Brand";v="24"',
    'Sec-Ch-Ua-Mobile': '?0',
    'Sec-Ch-Ua-Platform': '"Windows"',
    'Sec-Fetch-Dest': 'empty',
    'Sec-Fetch-Mode': 'cors',
    'Sec-Fetch-Site': 'same-origin',
  };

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
