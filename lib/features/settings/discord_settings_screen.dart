import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:watch_app/core/cache/app_image_cache.dart';
import 'package:watch_app/core/ui/sized_cached_image.dart';

import '../../core/di/injector.dart';
import '../../core/discord/discord_rpc.dart';
import '../../core/discord/premid_profile.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/settings_search_target.dart';
import '../../core/ui/settings_widgets.dart';
import '../../l10n/l10n.dart';
import 'settings_scaffold.dart';

/// PreMiD Discord Activity Sharing settings.
///
/// Zangetsu's built-in activity hooks only collect playback and browsing data;
/// this screen forwards that state solely through PreMiD Gateway v10 using the
/// selected spoofing application (Netflix or Crunchyroll).
class DiscordSettingsScreen extends StatefulWidget {
  const DiscordSettingsScreen({super.key});

  @override
  State<DiscordSettingsScreen> createState() => _DiscordSettingsScreenState();
}

class _DiscordSettingsScreenState extends State<DiscordSettingsScreen> {
  DiscordRpc get _rpc => sl<DiscordRpc>();
  bool _busy = false;

  Future<void> _connectToken() async {
    if (_busy) return;
    final token = await showDialog<String>(
      context: context,
      builder: (_) => const _PreMiDTokenDialog(),
    );
    if (token == null || token.trim().isEmpty || !mounted) return;
    setState(() => _busy = true);
    var ok = false;
    try {
      ok = await _rpc.saveToken(token);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_rpc.lastAuthError ?? 'Could not verify Discord token'),
        ),
      );
      return;
    }
    await _rpc.setEnabled(true);
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('PreMiD connected to Discord')),
    );
  }

  Future<void> _disconnect() async {
    final ok = await AppDialog.confirm(
      context,
      title: 'Disconnect PreMiD',
      message:
          'Removes your saved Discord token from secure storage and stops PreMiD activity sharing.',
      confirmLabel: context.l10n.disconnect,
      destructive: true,
    );
    if (ok != true) return;
    await _rpc.logout();
    if (mounted) setState(() {});
  }

  Future<void> _setEnabled(bool value) async {
    await _rpc.setEnabled(value);
    if (mounted) setState(() {});
  }

  Future<void> _setProfile(PreMiDProfile next) async {
    await _rpc.setProfile(next);
    if (mounted) setState(() {});
  }

  Future<void> _savePref(String key, Object value) async {
    await _rpc.setPresencePref(key, value);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final connected = _rpc.loggedIn;
    final profile = _rpc.profile;
    return SettingsScaffold(
      backgroundColor: AppColors.bg,
      title: 'PreMiD (Discord)',
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ValueListenableBuilder<PreMiDConnectionStatus>(
            valueListenable: _rpc.connectionStatus,
            builder: (context, connState, _) => SettingsSearchList(
              padding: const EdgeInsets.symmetric(vertical: 16),
              children: [
                SettingsCard(
                  children: [
                    if (connected)
                      SettingsTile(
                        icon: Icons.person_rounded,
                        title: _rpc.displayName.isNotEmpty
                            ? _rpc.displayName
                            : _rpc.username.isNotEmpty
                            ? _rpc.username
                            : context.l10n.discord,
                        subtitle: _accountSubtitle(connState),
                        subtitleMaxLines: 2,
                        leading: _rpc.avatarUrl.isNotEmpty
                            ? ClipRRect(
                                borderRadius: BorderRadius.circular(
                                  useMobileSettings ? 12 : 21,
                                ),
                                child: SizedCachedImage(
                                  imageUrl: _rpc.avatarUrl,
                                  cacheManager: AppImageCache.manager,
                                  width: useMobileSettings ? 40 : 42,
                                  height: useMobileSettings ? 40 : 42,
                                  fit: BoxFit.cover,
                                  fadeInDuration: Duration.zero,
                                  errorWidget: (_, error, stackTrace) =>
                                      SizedBox(
                                        width: useMobileSettings ? 40 : 42,
                                        height: useMobileSettings ? 40 : 42,
                                        child: const Icon(Icons.person_rounded),
                                      ),
                                ),
                              )
                            : null,
                        trailing: _connectionDot(connState),
                      )
                    else
                      SettingsTile(
                        autofocus: true,
                        icon: Icons.key_rounded,
                        iconAccent: true,
                        searchId: 'connectDiscord',
                        title: _busy
                            ? 'Verifying token…'
                            : 'Connect Discord token',
                        subtitle: _busy
                            ? null
                            : 'Required for PreMiD Gateway v10 (Netflix / Crunchyroll IDs)',
                        subtitleMaxLines: null,
                        onTap: _busy ? null : _connectToken,
                        trailing: _busy
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.arrow_forward_rounded),
                      ),
                    if (connected)
                      SettingsTile(
                        autofocus: true,
                        icon: Icons.podcasts_rounded,
                        iconAccent: true,
                        searchId: 'premidEnabled',
                        title: 'PreMiD activity sharing',
                        subtitle:
                            'Share collected playback as ${profile.appName}',
                        subtitleMaxLines: null,
                        onTap: () => _setEnabled(!_rpc.enabled),
                        trailing: Switch.adaptive(
                          value: _rpc.enabled,
                          activeThumbColor: useMobileSettings
                              ? null
                              : Color(profile.brandColorValue),
                          onChanged: _setEnabled,
                        ),
                      ),
                  ],
                ),
                SettingsSectionLabel('Spoofing application', muted: true),
                _profileToggleCard(profile),
                const SizedBox(height: 12),
                if (connected) ...[
                  SettingsSectionLabel('PreMiD options', muted: true),
                  SettingsCard(
                    children: [
                      _statusRow(),
                      _switchRow(
                        icon: Icons.badge_outlined,
                        searchId: 'premidUsePresenceName',
                        title: 'Show title as presence',
                        value: _rpc.usePresenceName,
                        preference: 'premidUsePresenceName',
                      ),
                      _switchRow(
                        icon: Icons.image_outlined,
                        searchId: 'premidShowCover',
                        title: 'Show cover artwork',
                        value: _rpc.showCover,
                        preference: 'premidShowCover',
                      ),
                      _switchRow(
                        icon: Icons.explore_outlined,
                        searchId: 'premidShowBrowsing',
                        title: 'Show browsing status',
                        value: _rpc.showBrowsing,
                        preference: 'premidShowBrowsing',
                      ),
                      _switchRow(
                        icon: Icons.pause_circle_outline_rounded,
                        searchId: 'premidShowPaused',
                        title: context.l10n.presenceShowWhenPaused,
                        value: _rpc.showWhenPaused,
                        preference: 'premidShowPaused',
                      ),
                      _switchRow(
                        icon: Icons.timer_outlined,
                        searchId: 'premidShowTimestamps',
                        title: 'Show timestamps',
                        value: _rpc.showTimestamps,
                        preference: 'premidShowTimestamps',
                      ),
                      _switchRow(
                        icon: Icons.play_circle_outline_rounded,
                        searchId: 'premidShowSmallImages',
                        title: 'Show play / pause icon',
                        value: _rpc.showSmallImages,
                        preference: 'premidShowSmallImages',
                      ),
                      _switchRow(
                        icon: Icons.visibility_off_outlined,
                        searchId: 'premidPrivacy',
                        title: 'Privacy mode',
                        value: _rpc.privacyMode,
                        preference: 'premidPrivacy',
                      ),
                      if (profile == PreMiDProfile.netflix)
                        SettingsTile(
                          icon: Icons.style_outlined,
                          searchId: 'premidNetflixLogoType',
                          title: 'Netflix icon style',
                          subtitle: _netflixLogoLabel(_rpc.netflixLogoType),
                          onTap: _pickNetflixLogo,
                        ),
                    ],
                  ),
                ],
                SettingsSectionLabel('PreMiD preview', muted: true),
                _preview(profile),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
                  child: Text(
                    'Zangetsu’s built-in Discord activity tracker is used only to collect what show you are playing or browsing. Direct Zangetsu Rich Presence is disabled; status is shared solely through PreMiD (${profile.appName} • ${profile.clientId}). Using a Discord user token violates Discord’s ToS — use at your own risk.',
                    style: AppText.caption.copyWith(
                      color: useMobileSettings
                          ? SettingsPresentation.subtitleColor(context)
                          : AppColors.textTertiary,
                    ),
                  ),
                ),
                if (connected)
                  SettingsCard(
                    children: [
                      SettingsTile(
                        icon: Icons.swap_horiz_rounded,
                        searchId: 'replaceDiscordToken',
                        title: 'Replace Discord token',
                        onTap: _busy ? null : _connectToken,
                      ),
                      SettingsTile(
                        icon: Icons.logout_rounded,
                        searchId: 'disconnect',
                        title: context.l10n.disconnect,
                        destructive: true,
                        onTap: _disconnect,
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _accountSubtitle(PreMiDConnectionStatus status) {
    final handle = _rpc.username.isNotEmpty ? '@${_rpc.username}' : 'Discord';
    final stateLabel = switch (status) {
      PreMiDConnectionStatus.connected => 'Gateway connected',
      PreMiDConnectionStatus.connecting => 'Connecting…',
      PreMiDConnectionStatus.error => _rpc.lastAuthError ?? 'Auth error',
      PreMiDConnectionStatus.disconnected =>
        _rpc.enabled ? 'Standby' : 'Paused',
    };
    return '$handle • $stateLabel';
  }

  Widget _connectionDot(PreMiDConnectionStatus status) {
    final color = switch (status) {
      PreMiDConnectionStatus.connected => const Color(0xFF23A55A),
      PreMiDConnectionStatus.connecting => const Color(0xFFF0B232),
      PreMiDConnectionStatus.error => const Color(0xFFF23F43),
      PreMiDConnectionStatus.disconnected => AppColors.textTertiary,
    };
    return Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }

  Widget _profileToggleCard(PreMiDProfile active) {
    return SettingsCard(
      children: [
        Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Expanded(
                child: _ProfileChip(
                  profile: PreMiDProfile.netflix,
                  selected: active == PreMiDProfile.netflix,
                  onTap: () => _setProfile(PreMiDProfile.netflix),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _ProfileChip(
                  profile: PreMiDProfile.crunchyroll,
                  selected: active == PreMiDProfile.crunchyroll,
                  onTap: () => _setProfile(PreMiDProfile.crunchyroll),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _netflixLogoLabel(int value) => switch (value) {
    1 => 'Still',
    2 => 'Still, no background',
    _ => 'Animated',
  };

  Future<void> _pickNetflixLogo() async {
    final options = const [
      (0, 'Animated'),
      (1, 'Still'),
      (2, 'Still, no background'),
    ];
    final selected = await AppDialog.show<int>(
      context,
      title: 'Netflix icon style',
      body: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final opt in options)
            ListTile(
              title: Text(opt.$2, style: AppText.body),
              trailing: opt.$1 == _rpc.netflixLogoType
                  ? Icon(Icons.check_rounded, color: AppColors.accent)
                  : null,
              onTap: () => Navigator.of(context, rootNavigator: true).pop(opt.$1),
            ),
        ],
      ),
      actions: [
        TvAlertAction(
          label: context.l10n.cancel,
          onTap: () => Navigator.of(context, rootNavigator: true).pop(),
        ),
      ],
    );
    if (selected == null || selected == _rpc.netflixLogoType) return;
    await _savePref('premidNetflixLogoType', selected);
  }

  List<(String, String, IconData, Color)> get _statusOptions => [
    (
      'online',
      context.l10n.presenceOnline,
      Icons.circle,
      const Color(0xFF23A55A),
    ),
    (
      'idle',
      context.l10n.presenceIdle,
      Icons.dark_mode_rounded,
      const Color(0xFFF0B232),
    ),
    (
      'dnd',
      context.l10n.presenceDnd,
      Icons.do_not_disturb_on_rounded,
      const Color(0xFFF23F43),
    ),
    (
      'invisible',
      context.l10n.presenceInvisible,
      Icons.radio_button_unchecked_rounded,
      AppColors.textSecondary,
    ),
  ];

  SettingsTile _statusRow() {
    final option = _statusOptions.firstWhere(
      (item) => item.$1 == _rpc.presenceStatus,
    );
    return SettingsTile(
      icon: option.$3,
      searchId: 'discordOnlineStatus',
      title: context.l10n.discordOnlineStatus,
      subtitle: option.$2,
      onTap: _pickStatus,
    );
  }

  Future<void> _pickStatus() async {
    final selected = await AppDialog.show<String>(
      context,
      title: context.l10n.discordOnlineStatus,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final option in _statusOptions)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: Icon(option.$3, color: option.$4),
                title: Text(option.$2, style: AppText.body),
                trailing: option.$1 == _rpc.presenceStatus
                    ? Icon(Icons.check_rounded, color: AppColors.accent)
                    : null,
                onTap: () =>
                    Navigator.of(context, rootNavigator: true).pop(option.$1),
              ),
            ),
        ],
      ),
      actions: [
        TvAlertAction(
          label: context.l10n.cancel,
          onTap: () => Navigator.of(context, rootNavigator: true).pop(),
        ),
      ],
    );
    if (selected == null || selected == _rpc.presenceStatus) return;
    await _savePref('presenceStatus', selected);
  }

  SettingsTile _switchRow({
    required IconData icon,
    required String title,
    required bool value,
    required String preference,
    required String searchId,
  }) {
    return SettingsTile(
      icon: icon,
      title: title,
      searchId: searchId,
      onTap: () => _savePref(preference, !value),
      trailing: Switch.adaptive(
        value: value,
        activeThumbColor: useMobileSettings ? null : AppColors.accent,
        onChanged: (next) => _savePref(preference, next),
      ),
    );
  }

  Widget _preview(PreMiDProfile profile) {
    const sampleTitle = 'BLEACH: Thousand-Year Blood War';
    const sampleEpisode = 'Episode 1 • The Blood Warfare';
    const samplePoster =
        'https://images.metahub.space/poster/small/tt14986406/img';

    final snap = _rpc.lastSnapshot;
    final sample = snap ??
        const PreMiDWatchingSnapshot(
          title: sampleTitle,
          episodeLabel: sampleEpisode,
          posterUrl: samplePoster,
          position: Duration(minutes: 12),
          duration: Duration(minutes: 24),
          playing: true,
        );
    final opts = _rpc.options;
    final activity = buildPreMiDActivity(
      profile: profile,
      snapshot: sample,
      options: opts,
      resolvedLargeImage: preMiDLargeImageUrl(
        profile: profile,
        snapshot: sample,
        options: opts,
      ),
      resolvedSmallImage: preMiDSmallImageUrl(sample, opts),
    );
    final brand = Color(profile.brandColorValue);

    return Builder(
      builder: (context) {
        final mobile = useMobileSettings;
        final scheme = Theme.of(context).colorScheme;
        final cardBg = mobile
            ? SettingsPresentation.cardColor(context)
            : AppColors.settingsCard;
        final primary = mobile ? scheme.onSurface : AppColors.textPrimary;
        final secondary = mobile
            ? SettingsPresentation.subtitleColor(context)
            : AppColors.textSecondary;
        final mutedFill = mobile
            ? SettingsPresentation.iconBadgeFill(context)
            : AppColors.surface2;

        final headerName = activity?.name ?? profile.appName;
        final line1 = activity?.details ?? profile.privacyWatchingText;
        final line2 = activity?.state;
        final largeUrl = activity?.largeImage ??
            profile.logoUrl(netflixLogoType: opts.netflixLogoType);
        final smallUrl = activity?.smallImage;

        return SettingsCard(
          children: [
            Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Watching $headerName',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.body.copyWith(
                            color: primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: brand.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          profile.appName,
                          style: AppText.caption.copyWith(
                            color: brand,
                            fontWeight: FontWeight.w700,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 84,
                        height: 84,
                        child: Stack(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: SizedCachedImage(
                                imageUrl: largeUrl,
                                cacheManager: AppImageCache.manager,
                                width: 78,
                                height: 78,
                                fit: BoxFit.cover,
                                fadeInDuration: Duration.zero,
                                errorWidget: (_, error, stackTrace) =>
                                    Container(
                                      width: 78,
                                      height: 78,
                                      color: brand.withValues(alpha: 0.18),
                                      alignment: Alignment.center,
                                      child: Icon(
                                        Icons.movie_outlined,
                                        color: brand,
                                      ),
                                    ),
                              ),
                            ),
                            if (smallUrl != null)
                              Positioned(
                                right: 0,
                                bottom: 0,
                                child: Container(
                                  width: 26,
                                  height: 26,
                                  padding: const EdgeInsets.all(2),
                                  decoration: BoxDecoration(
                                    color: cardBg,
                                    shape: BoxShape.circle,
                                  ),
                                  child: ClipOval(
                                    child: SizedCachedImage(
                                      imageUrl: smallUrl,
                                      cacheManager: AppImageCache.manager,
                                      width: 22,
                                      height: 22,
                                      fit: BoxFit.cover,
                                      fadeInDuration: Duration.zero,
                                      errorWidget: (_, error, stackTrace) =>
                                          Icon(
                                            Icons.play_arrow_rounded,
                                            size: 16,
                                            color: brand,
                                          ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              line1,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.headline.copyWith(
                                height: 1.3,
                                color: primary,
                              ),
                            ),
                            if (line2 != null && line2.isNotEmpty) ...[
                              const SizedBox(height: 5),
                              Text(
                                line2,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppText.body.copyWith(
                                  fontSize: 13,
                                  color: secondary,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (activity?.endMs != null) ...[
                    const SizedBox(height: 16),
                    LinearProgressIndicator(
                      value: 0.5,
                      minHeight: 3,
                      borderRadius: BorderRadius.circular(4),
                      color: brand,
                      backgroundColor: mutedFill,
                    ),
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '12:00',
                          style: AppText.caption.copyWith(color: secondary),
                        ),
                        Text(
                          '24:00',
                          style: AppText.caption.copyWith(color: secondary),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ProfileChip extends StatelessWidget {
  const _ProfileChip({
    required this.profile,
    required this.selected,
    required this.onTap,
  });

  final PreMiDProfile profile;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final brand = Color(profile.brandColorValue);
    final mobile = useMobileSettings;
    final cardBg = mobile
        ? SettingsPresentation.iconBadgeFill(context)
        : AppColors.surface2;
    return Material(
      color: selected ? brand.withValues(alpha: 0.16) : cardBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: selected ? brand : Colors.transparent,
          width: 1.5,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: brand,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      profile.appName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.body.copyWith(
                        fontWeight: FontWeight.w700,
                        color: selected ? brand : AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                profile.clientId,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.caption.copyWith(
                  fontSize: 10,
                  color: AppColors.textTertiary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PreMiDTokenDialog extends StatefulWidget {
  const _PreMiDTokenDialog();

  @override
  State<_PreMiDTokenDialog> createState() => _PreMiDTokenDialogState();
}

class _PreMiDTokenDialogState extends State<_PreMiDTokenDialog> {
  final _ctrl = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    final text = clip?.text?.trim();
    if (text != null && text.isNotEmpty) {
      _ctrl.text = text;
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.surface,
      title: Text('Connect Discord Token', style: AppText.headline),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Stored only in the Android secure keystore (never Hive, never logged). '
              'Note: Using a user token with Gateway v10 violates Discord’s ToS.',
              style: AppText.caption.copyWith(color: AppColors.textSecondary),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _ctrl,
              obscureText: _obscure,
              autocorrect: false,
              enableSuggestions: false,
              cursorColor: AppColors.accent,
              style: AppText.body.copyWith(color: AppColors.textPrimary),
              decoration: InputDecoration(
                labelText: 'Discord user token',
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Paste',
                      icon: const Icon(Icons.content_paste_rounded, size: 18),
                      onPressed: _paste,
                    ),
                    IconButton(
                      tooltip: _obscure ? 'Show' : 'Hide',
                      icon: Icon(
                        _obscure
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 18,
                      ),
                      onPressed: () => setState(() => _obscure = !_obscure),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(
            context.l10n.cancel,
            style: AppText.body.copyWith(color: AppColors.textSecondary),
          ),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.accent,
            foregroundColor: Colors.white,
          ),
          onPressed: () => Navigator.of(context).pop(_ctrl.text.trim()),
          child: const Text('Connect'),
        ),
      ],
    );
  }
}
