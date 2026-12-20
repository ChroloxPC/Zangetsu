import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/discord/discord_config.dart';
import '../../core/discord/discord_presence.dart';
import '../../core/discord/discord_rpc.dart';
import '../../core/discord/premid_presence.dart';
import '../../core/models/provider_info.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/settings_widgets.dart';

/// Complete PreMiD presence integration screen:
/// - Crunchyroll spoof for Anime
/// - Netflix spoof for Movies & TV
/// - `📖` Reading spoof for Manga & Novels
/// - Full PreMiD activity & privacy controls integrated with Discord settings
class PreMiDSettingsScreen extends StatefulWidget {
  const PreMiDSettingsScreen({super.key});

  @override
  State<PreMiDSettingsScreen> createState() => _PreMiDSettingsScreenState();
}

class _PreMiDSettingsScreenState extends State<PreMiDSettingsScreen> {
  DiscordRpc get _rpc => sl<DiscordRpc>();
  PreMiDMediaKind _previewKind = PreMiDMediaKind.anime;

  Future<void> _setPreMiD(String key, Object value) async {
    await _rpc.setPreMiDPref(key, value);
    if (mounted) setState(() {});
  }

  Future<void> _setShared(String key, Object value) async {
    await _rpc.setPresencePref(key, value);
    if (mounted) setState(() {});
  }

  Future<void> _pickNetflixLogo() async {
    final cfg = _rpc.premidConfig;
    const options = [
      (0, 'Animated', 'Animated Netflix N logo'),
      (1, 'Still', 'Classic red Netflix card'),
      (2, 'Still (No Background)', 'Transparent Netflix N icon'),
    ];
    final selected = await AppDialog.show<int>(
      context,
      title: 'Netflix Icon',
      body: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final opt in options)
            ListTile(
              dense: true,
              title: Text(
                opt.$2,
                style: AppText.body.copyWith(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(opt.$3, style: AppText.caption),
              trailing: cfg.netflixLogoType == opt.$1
                  ? Icon(Icons.check_rounded, color: AppColors.accent, size: 20)
                  : null,
              onTap: () =>
                  Navigator.of(context, rootNavigator: true).pop(opt.$1),
            ),
        ],
      ),
      actions: [
        TvAlertAction(
          label: 'Cancel',
          onTap: () => Navigator.of(context, rootNavigator: true).pop(),
        ),
      ],
    );
    if (selected != null) {
      await _setPreMiD('premidNetflixLogoType', selected);
    }
  }

  Future<void> _pickStatusDisplayType() async {
    final cfg = _rpc.premidConfig;
    const options = [
      (0, 'Name', 'Shows activity name (e.g. Watching Crunchyroll)'),
      (1, 'State', 'Shows state line in Discord member list'),
      (2, 'Details', 'Shows title / episode details in member list'),
    ];
    final selected = await AppDialog.show<int>(
      context,
      title: 'Status Display Type',
      body: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final opt in options)
            ListTile(
              dense: true,
              title: Text(
                opt.$2,
                style: AppText.body.copyWith(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(opt.$3, style: AppText.caption),
              trailing: cfg.statusDisplayType == opt.$1
                  ? Icon(Icons.check_rounded, color: AppColors.accent, size: 20)
                  : null,
              onTap: () =>
                  Navigator.of(context, rootNavigator: true).pop(opt.$1),
            ),
        ],
      ),
      actions: [
        TvAlertAction(
          label: 'Cancel',
          onTap: () => Navigator.of(context, rootNavigator: true).pop(),
        ),
      ],
    );
    if (selected != null) {
      await _setPreMiD('premidStatusDisplayType', selected);
    }
  }

  Future<void> _editReadingEmoji() async {
    final controller = TextEditingController(
      text: _rpc.premidConfig.effectiveReadingEmoji,
    );
    final saved = await AppDialog.show<String>(
      context,
      title: 'Reading Prefix Emoji',
      body: StatefulBuilder(
        builder: (ctx, setInner) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              children: [
                for (final preset in ['📖', '📚', '📑', '🔖', '📝'])
                  ChoiceChip(
                    label: Text(preset),
                    selected: controller.text == preset,
                    onSelected: (_) => setInner(() => controller.text = preset),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              onChanged: (_) => setInner(() {}),
              decoration: const InputDecoration(
                labelText: 'Emoji / Prefix',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TvAlertAction(
          label: 'Cancel',
          onTap: () => Navigator.of(context, rootNavigator: true).pop(),
        ),
        TvAlertAction(
          label: 'Save',
          onTap: () => Navigator.of(
            context,
            rootNavigator: true,
          ).pop(controller.text.trim()),
        ),
      ],
    );
    controller.dispose();
    if (saved != null) {
      await _setPreMiD('premidReadingEmoji', saved.isEmpty ? '📖' : saved);
    }
  }

  Future<void> _editButtonLabel() async {
    final controller = TextEditingController(text: _rpc.presenceButtonLabel);
    final saved = await AppDialog.show<String>(
      context,
      title: 'Custom Button Label',
      body: TextField(
        controller: controller,
        decoration: const InputDecoration(
          labelText: 'Button label (leave blank for default)',
          border: OutlineInputBorder(),
        ),
      ),
      actions: [
        TvAlertAction(
          label: 'Cancel',
          onTap: () => Navigator.of(context, rootNavigator: true).pop(),
        ),
        TvAlertAction(
          label: 'Save',
          onTap: () => Navigator.of(
            context,
            rootNavigator: true,
          ).pop(controller.text.trim()),
        ),
      ],
    );
    controller.dispose();
    if (saved != null) {
      await _setShared('buttonLabel', saved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cfg = _rpc.premidConfig;
    final logoLabel = switch (cfg.netflixLogoType) {
      0 => 'Animated',
      2 => 'Still (No Background)',
      _ => 'Still',
    };
    final statusDisplayLabel = switch (cfg.statusDisplayType) {
      1 => 'State',
      2 => 'Details',
      _ => 'Name',
    };

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: settingsAppBar('PreMiD'),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 16),
            children: [
              SettingsCard(
                children: [
                  SettingsTile(
                    autofocus: true,
                    icon: Icons.extension_rounded,
                    iconAccent: true,
                    title: 'Enable PreMiD Integration',
                    subtitle:
                        'Spoof Anime as Crunchyroll, Movies/TV as Netflix, and Manga/Novels with ${cfg.effectiveReadingEmoji}',
                    subtitleMaxLines: null,
                    onTap: () => _setPreMiD('premidEnabled', !cfg.enabled),
                    trailing: Switch.adaptive(
                      value: cfg.enabled,
                      activeThumbColor: AppColors.accent,
                      onChanged: (v) => _setPreMiD('premidEnabled', v),
                    ),
                  ),
                  if (_rpc.platformSpoofer.hasUserToken)
                    SettingsTile(
                      icon: Icons.verified_user_outlined,
                      title: 'Authentic PreMiD App IDs (User Token)',
                      subtitle:
                          'Use your saved User Token to publish real Crunchyroll / Netflix App IDs',
                      subtitleMaxLines: null,
                      onTap: () => _setPreMiD(
                        'premidUseUserToken',
                        !cfg.useUserTokenForRpc,
                      ),
                      trailing: Switch.adaptive(
                        value: cfg.useUserTokenForRpc,
                        activeThumbColor: AppColors.accent,
                        onChanged: (v) => _setPreMiD('premidUseUserToken', v),
                      ),
                    ),
                ],
              ),
              const SettingsSectionLabel('Spoof Profiles'),
              SettingsCard(
                children: [
                  SettingsTile(
                    icon: Icons.live_tv_rounded,
                    title: 'Anime → Crunchyroll Spoof',
                    subtitle: 'Spoof anime playback & browsing as Crunchyroll',
                    subtitleMaxLines: null,
                    onTap: () => _setPreMiD(
                      'premidAnimeCrunchyroll',
                      !cfg.animeCrunchyrollSpoof,
                    ),
                    trailing: Switch.adaptive(
                      value: cfg.animeCrunchyrollSpoof,
                      activeThumbColor: AppColors.accent,
                      onChanged: (v) => _setPreMiD('premidAnimeCrunchyroll', v),
                    ),
                  ),
                  SettingsTile(
                    icon: Icons.movie_creation_outlined,
                    title: 'Movie & TV → Netflix Spoof',
                    subtitle: 'Spoof movies & TV series playback as Netflix',
                    subtitleMaxLines: null,
                    onTap: () => _setPreMiD(
                      'premidMovieNetflix',
                      !cfg.movieNetflixSpoof,
                    ),
                    trailing: Switch.adaptive(
                      value: cfg.movieNetflixSpoof,
                      activeThumbColor: AppColors.accent,
                      onChanged: (v) => _setPreMiD('premidMovieNetflix', v),
                    ),
                  ),
                  if (cfg.movieNetflixSpoof) ...[
                    SettingsTile(
                      icon: Icons.local_movies_outlined,
                      title: 'Netflix: Show Movies',
                      onTap: () => _setPreMiD(
                        'premidNetflixShowMovies',
                        !cfg.netflixShowMovies,
                      ),
                      trailing: Switch.adaptive(
                        value: cfg.netflixShowMovies,
                        activeThumbColor: AppColors.accent,
                        onChanged: (v) =>
                            _setPreMiD('premidNetflixShowMovies', v),
                      ),
                    ),
                    SettingsTile(
                      icon: Icons.tv_rounded,
                      title: 'Netflix: Show Series',
                      onTap: () => _setPreMiD(
                        'premidNetflixShowSeries',
                        !cfg.netflixShowSeries,
                      ),
                      trailing: Switch.adaptive(
                        value: cfg.netflixShowSeries,
                        activeThumbColor: AppColors.accent,
                        onChanged: (v) =>
                            _setPreMiD('premidNetflixShowSeries', v),
                      ),
                    ),
                    SettingsTile(
                      icon: Icons.style_outlined,
                      title: 'Netflix Icon Style',
                      subtitle: logoLabel,
                      onTap: _pickNetflixLogo,
                    ),
                  ],
                  SettingsTile(
                    icon: Icons.menu_book_rounded,
                    title:
                        'Manga & Novel → ${cfg.effectiveReadingEmoji} Reading Spoof',
                    subtitle:
                        'Show ${cfg.effectiveReadingEmoji} Reading status with chapter & page progress',
                    subtitleMaxLines: null,
                    onTap: () =>
                        _setPreMiD('premidReadingSpoof', !cfg.readingSpoof),
                    trailing: Switch.adaptive(
                      value: cfg.readingSpoof,
                      activeThumbColor: AppColors.accent,
                      onChanged: (v) => _setPreMiD('premidReadingSpoof', v),
                    ),
                  ),
                  if (cfg.readingSpoof)
                    SettingsTile(
                      icon: Icons.emoji_emotions_outlined,
                      title: 'Reading Prefix Emoji',
                      subtitle: cfg.effectiveReadingEmoji,
                      onTap: _editReadingEmoji,
                    ),
                ],
              ),
              const SettingsSectionLabel('PreMiD Features'),
              SettingsCard(
                children: [
                  SettingsTile(
                    icon: Icons.privacy_tip_outlined,
                    title: 'Privacy Mode',
                    subtitle:
                        'Hide exact titles, chapters, cover art, and timestamps',
                    subtitleMaxLines: null,
                    onTap: () =>
                        _setPreMiD('premidPrivacyMode', !cfg.privacyMode),
                    trailing: Switch.adaptive(
                      value: cfg.privacyMode,
                      activeThumbColor: AppColors.accent,
                      onChanged: (v) => _setPreMiD('premidPrivacyMode', v),
                    ),
                  ),
                  SettingsTile(
                    icon: Icons.title_rounded,
                    title: 'Show Title as Presence',
                    subtitle:
                        'Display media title in header instead of service name',
                    subtitleMaxLines: null,
                    onTap: () => _setPreMiD(
                      'premidTitleAsPresence',
                      !cfg.titleAsPresence,
                    ),
                    trailing: Switch.adaptive(
                      value: cfg.titleAsPresence,
                      activeThumbColor: AppColors.accent,
                      onChanged: (v) => _setPreMiD('premidTitleAsPresence', v),
                    ),
                  ),
                  SettingsTile(
                    icon: Icons.explore_outlined,
                    title: 'Show Browsing Activity',
                    subtitle: 'Synced with Discord "Show browsing title"',
                    subtitleMaxLines: null,
                    onTap: () =>
                        _setShared('browsingTitle', !_rpc.browsingShowsTitle),
                    trailing: Switch.adaptive(
                      value: _rpc.browsingShowsTitle,
                      activeThumbColor: AppColors.accent,
                      onChanged: (v) => _setShared('browsingTitle', v),
                    ),
                  ),
                  SettingsTile(
                    icon: Icons.pause_circle_outline_rounded,
                    title: 'Show When Paused',
                    subtitle: 'Synced with Discord (inverse of Hide When Paused)',
                    subtitleMaxLines: null,
                    onTap: () => _setShared('showPaused', !_rpc.showWhenPaused),
                    trailing: Switch.adaptive(
                      value: _rpc.showWhenPaused,
                      activeThumbColor: AppColors.accent,
                      onChanged: (v) => _setShared('showPaused', v),
                    ),
                  ),
                  SettingsTile(
                    icon: Icons.image_outlined,
                    title: 'Show Cover Art',
                    onTap: () => _setPreMiD('premidShowCover', !cfg.showCover),
                    trailing: Switch.adaptive(
                      value: cfg.showCover,
                      activeThumbColor: AppColors.accent,
                      onChanged: (v) => _setPreMiD('premidShowCover', v),
                    ),
                  ),
                  SettingsTile(
                    icon: Icons.play_circle_outline_rounded,
                    title: 'Show Small Status Icons',
                    subtitle: 'Display Play, Pause, and Reading corner badges',
                    subtitleMaxLines: null,
                    onTap: () => _setPreMiD(
                      'premidShowSmallImages',
                      !cfg.showSmallImages,
                    ),
                    trailing: Switch.adaptive(
                      value: cfg.showSmallImages,
                      activeThumbColor: AppColors.accent,
                      onChanged: (v) => _setPreMiD('premidShowSmallImages', v),
                    ),
                  ),
                  SettingsTile(
                    icon: Icons.timer_outlined,
                    title: 'Show Timestamps',
                    onTap: () =>
                        _setPreMiD('premidShowTimestamps', !cfg.showTimestamps),
                    trailing: Switch.adaptive(
                      value: cfg.showTimestamps,
                      activeThumbColor: AppColors.accent,
                      onChanged: (v) => _setPreMiD('premidShowTimestamps', v),
                    ),
                  ),
                  SettingsTile(
                    icon: Icons.smart_button_rounded,
                    title: 'Show Activity Button',
                    onTap: () =>
                        _setShared('showButton', !_rpc.showPresenceButton),
                    trailing: Switch.adaptive(
                      value: _rpc.showPresenceButton,
                      activeThumbColor: AppColors.accent,
                      onChanged: (v) => _setShared('showButton', v),
                    ),
                  ),
                  if (_rpc.showPresenceButton)
                    SettingsTile(
                      icon: Icons.edit_outlined,
                      title: 'Button Label',
                      subtitle: _rpc.presenceButtonLabel.isEmpty
                          ? 'Automatic (e.g. Watch Episode / Read Manga)'
                          : _rpc.presenceButtonLabel,
                      onTap: _editButtonLabel,
                    ),
                  SettingsTile(
                    icon: Icons.view_headline_rounded,
                    title: 'Status Display Type',
                    subtitle: statusDisplayLabel,
                    onTap: _pickStatusDisplayType,
                  ),
                ],
              ),
              const SettingsSectionLabel('Spoof Preview', muted: true),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final entry in [
                      (PreMiDMediaKind.anime, 'Anime (Crunchyroll)'),
                      (PreMiDMediaKind.movie, 'Movie (Netflix)'),
                      (PreMiDMediaKind.series, 'TV (Netflix)'),
                      (PreMiDMediaKind.manga, 'Manga (${cfg.effectiveReadingEmoji})'),
                      (PreMiDMediaKind.novel, 'Novel (${cfg.effectiveReadingEmoji})'),
                    ])
                      ChoiceChip(
                        label: Text(entry.$2),
                        selected: _previewKind == entry.$1,
                        onSelected: (_) =>
                            setState(() => _previewKind = entry.$1),
                      ),
                  ],
                ),
              ),
              _buildPreviewCard(cfg),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPreviewCard(PreMiDConfig cfg) {
    final spec = switch (_previewKind) {
      PreMiDMediaKind.anime => buildPreMiDWatchingSpec(
        cfg.copyWithEnabled(true),
        kind: PreMiDMediaKind.anime,
        title: 'BLEACH: Thousand-Year Blood War',
        episodeLabel: 'Episode 1 · The Blood Warfare',
        posterUrl:
            'https://images.metahub.space/poster/small/tt14986406/img',
        position: const Duration(minutes: 12),
        duration: const Duration(minutes: 24),
        openUrl: 'https://zangetsu.online',
      ),
      PreMiDMediaKind.movie => buildPreMiDWatchingSpec(
        cfg.copyWithEnabled(true),
        kind: PreMiDMediaKind.movie,
        title: 'Spider-Man: Across the Spider-Verse',
        posterUrl: DiscordConfig.netflixStillLogoUrl,
        position: const Duration(minutes: 42),
        duration: const Duration(minutes: 140),
        openUrl: 'https://zangetsu.online',
      ),
      PreMiDMediaKind.series => buildPreMiDWatchingSpec(
        cfg.copyWithEnabled(true),
        kind: PreMiDMediaKind.series,
        title: 'Arcane',
        episodeLabel: 'S2 E9 · The Dirt Under Your Nails',
        posterUrl: DiscordConfig.netflixStillLogoUrl,
        position: const Duration(minutes: 18),
        duration: const Duration(minutes: 41),
        openUrl: 'https://zangetsu.online',
      ),
      PreMiDMediaKind.manga => buildPreMiDReadingSpec(
        cfg.copyWithEnabled(true),
        mediaType: ProviderType.manga,
        title: 'One Piece',
        chapterLabel: 'Chapter 1100',
        page: 12,
        totalPages: 19,
        posterUrl: DiscordConfig.premidReadingIconUrl,
        openUrl: 'https://zangetsu.online',
      ),
      PreMiDMediaKind.novel || PreMiDMediaKind.unknown => buildPreMiDReadingSpec(
        cfg.copyWithEnabled(true),
        mediaType: ProviderType.novel,
        title: 'Shadow Slave',
        chapterLabel: 'Chapter 1420',
        page: 4,
        totalPages: 9,
        posterUrl: DiscordConfig.premidReadingIconUrl,
        openUrl: 'https://zangetsu.online',
      ),
    };

    if (spec == null) {
      return const SettingsCard(
        children: [
          Padding(
            padding: EdgeInsets.all(18),
            child: Text(
              'Hidden by current PreMiD filter settings.',
              style: AppText.caption,
            ),
          ),
        ],
      );
    }

    final prefix = spec.type == 3 ? 'Watching ' : 'Playing ';
    return SettingsCard(
      children: [
        Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$prefix${spec.name}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.body.copyWith(color: AppColors.textPrimary),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Image.network(
                      spec.largeImageUrl ?? DiscordConfig.appLogoUrl,
                      width: 68,
                      height: 68,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Container(
                        width: 68,
                        height: 68,
                        color: AppColors.surface2,
                        alignment: Alignment.center,
                        child: const Icon(Icons.extension_rounded),
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (spec.details != null)
                          Text(
                            spec.details!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.headline.copyWith(height: 1.3),
                          ),
                        if (spec.state != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            spec.state!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.body.copyWith(fontSize: 13),
                          ),
                        ],
                        const SizedBox(height: 4),
                        Text(
                          'Service: ${spec.serviceName} (${spec.applicationId})',
                          style: AppText.caption,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

extension on PreMiDConfig {
  PreMiDConfig copyWithEnabled(bool value) => PreMiDConfig(
    enabled: value,
    animeCrunchyrollSpoof: animeCrunchyrollSpoof,
    movieNetflixSpoof: movieNetflixSpoof,
    readingSpoof: readingSpoof,
    readingEmoji: readingEmoji,
    privacyMode: privacyMode,
    titleAsPresence: titleAsPresence,
    showBrowsingActivity: showBrowsingActivity,
    showCover: showCover,
    showTimestamps: showTimestamps,
    showSmallImages: showSmallImages,
    showWhenPaused: showWhenPaused,
    netflixShowMovies: netflixShowMovies,
    netflixShowSeries: netflixShowSeries,
    netflixLogoType: netflixLogoType,
    statusDisplayType: statusDisplayType,
    showButton: showButton,
    buttonLabel: buttonLabel,
    useUserTokenForRpc: useUserTokenForRpc,
  );
}
