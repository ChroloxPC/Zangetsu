/// Content sections mapped to an official Discord application badge.
enum DiscordSection { anime, moviesTv }

/// Metadata for the Discord application representing one content section.
class DiscordSectionApp {
  const DiscordSectionApp({
    required this.section,
    required this.applicationId,
    required this.name,
    required this.iconUrl,
    required this.buttonLabel,
    required this.baseUrl,
    required this.searchUrlPrefix,
  });

  final DiscordSection section;
  final String applicationId;
  final String name;
  final String iconUrl;
  final String buttonLabel;
  final String baseUrl;
  final String searchUrlPrefix;

  /// Direct watch/search URL on the section's platform for [title].
  String watchLinkFor(String title) {
    final query = title.trim();
    if (query.isEmpty) return baseUrl;
    return '$searchUrlPrefix${Uri.encodeQueryComponent(query)}';
  }
}

/// Discord Rich Presence config.
///
/// SETUP (one time): https://discord.com/developers/applications → New
/// Application → copy its **Application ID** into [applicationId] below. Until
/// [applicationId] is a real id, OAuth login stays disabled.
class DiscordConfig {
  DiscordConfig._();

  /// Zangetsu's OAuth2 Application ID (used only for PKCE login, `/users/@me`,
  /// and `/external-assets`; never shown in Rich Presence activities).
  static const String applicationId = '1518610045422665748';

  static const String appName = 'Zangetsu';

  /// Fixed section → Discord application mapping.
  ///
  /// Note: Reusing another app's Discord application ID to display its native
  /// icon/badge on your presence is outside Discord's intended use of the API.
  static const String animeApplicationId = '981509069309354054';
  static const String animeAppName = 'Crunchyroll';
  static const String animeAppIconUrl =
      'https://cdn.discordapp.com/app-icons/981509069309354054/dd1e7c707eb05e410ee8462c6beccf14.png';

  static const String moviesApplicationId = '926541425682829352';
  static const String moviesAppName = 'Netflix';
  static const String moviesAppIconUrl =
      'https://cdn.discordapp.com/app-icons/926541425682829352/5f0df1d2e4b78a1c8fa5eba23fda5992.png';

  static const Map<DiscordSection, DiscordSectionApp> sectionApps = {
    DiscordSection.anime: DiscordSectionApp(
      section: DiscordSection.anime,
      applicationId: animeApplicationId,
      name: animeAppName,
      iconUrl: animeAppIconUrl,
      buttonLabel: 'Watch in Crunchyroll',
      baseUrl: 'https://www.crunchyroll.com',
      searchUrlPrefix: 'https://www.crunchyroll.com/search?q=',
    ),
    DiscordSection.moviesTv: DiscordSectionApp(
      section: DiscordSection.moviesTv,
      applicationId: moviesApplicationId,
      name: moviesAppName,
      iconUrl: moviesAppIconUrl,
      buttonLabel: 'Watch in Netflix',
      baseUrl: 'https://www.netflix.com',
      searchUrlPrefix: 'https://www.netflix.com/search?q=',
    ),
  };

  static DiscordSectionApp? appForSection(DiscordSection? section) =>
      section == null ? null : sectionApps[section];

  /// Discord API base (v10).
  static const String api = 'https://discord.com/api/v10';

  static const String gatewayUrl =
      'wss://gateway.discord.gg/?v=10&encoding=json';

  /// True once a real Application ID has been set.
  static bool get configured =>
      applicationId.length >= 17 && applicationId != '0';
}
