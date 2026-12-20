import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/discord/discord_config.dart';
import '../../core/discord/discord_gateway.dart';
import '../../core/discord/discord_login_channel.dart';
import '../../core/discord/discord_rpc.dart';
import '../../core/discord/premid_presence.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/settings_widgets.dart';
import '../../l10n/l10n.dart';
import 'discord_platform_spoofer_screen.dart';
import 'premid_settings_screen.dart';
import 'roxy_rpc_settings_screen.dart';

/// Unified PreMiD + Roxy+ Activity Sharing hub (replaces Zangetsu's OAuth2/SDK RPC).
class DiscordSettingsScreen extends StatefulWidget {
  const DiscordSettingsScreen({super.key});

  @override
  State<DiscordSettingsScreen> createState() => _DiscordSettingsScreenState();
}

class _DiscordSettingsScreenState extends State<DiscordSettingsScreen> {
  DiscordRpc get _rpc => sl<DiscordRpc>();
  bool get _isTv => sl.isRegistered<AppMode>() && sl<AppMode>().isTv;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _rpc.addListener(_onRpcChanged);
  }

  @override
  void dispose() {
    _rpc.removeListener(_onRpcChanged);
    super.dispose();
  }

  void _onRpcChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _connectWithReturnedToken(String token) async {
    if (_busy || token.trim().isEmpty || !mounted) return;
    setState(() => _busy = true);
    var ok = false;
    try {
      ok = await _rpc.connectWithToken(token);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? context.l10n.discordConnected
              : (_rpc.lastAuthError ?? 'Discord authentication failed'),
        ),
      ),
    );
  }

  Future<void> _connectViaWebView() async {
    if (_busy) return;
    if (!DiscordLoginChannel.supportsWebViewLogin) {
      await _connectToken();
      return;
    }
    final token = await DiscordLoginChannel.openLogin(isTv: _isTv);
    if (token == null || token.isEmpty || !mounted) return;
    await _connectWithReturnedToken(token);
  }

  Future<void> _connectToken() async {
    if (_busy) return;
    final controller = TextEditingController();
    var obscure = true;
    final token = await AppDialog.show<String>(
      context,
      title: 'Connect Discord (Token)',
      body: StatefulBuilder(
        builder: (ctx, setInner) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'PreMiD, Roxy+ RPC, and Device Spoofer authenticate directly via your Discord user token '
              '(stored securely in Android Keystore).',
              style: AppText.caption,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              obscureText: obscure,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'Discord Token',
                border: const OutlineInputBorder(),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Paste',
                      icon: const Icon(Icons.paste_rounded, size: 18),
                      onPressed: () async {
                        final clip = await Clipboard.getData('text/plain');
                        if (clip?.text != null) {
                          controller.text = clip!.text!.trim();
                        }
                      },
                    ),
                    IconButton(
                      tooltip: obscure ? 'Show' : 'Hide',
                      icon: Icon(
                        obscure
                            ? Icons.visibility_rounded
                            : Icons.visibility_off_rounded,
                        size: 18,
                      ),
                      onPressed: () => setInner(() => obscure = !obscure),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TvAlertAction(
          label: context.l10n.cancel,
          onTap: () => Navigator.of(context, rootNavigator: true).pop(),
        ),
        TvAlertAction(
          label: 'Connect',
          onTap: () => Navigator.of(
            context,
            rootNavigator: true,
          ).pop(controller.text.trim()),
        ),
      ],
    );
    controller.dispose();
    if (token == null || token.isEmpty || !mounted) return;
    await _connectWithReturnedToken(token);
  }

  Future<void> _disconnect() async {
    final ok = await AppDialog.confirm(
      context,
      title: context.l10n.disconnectDiscord,
      message: context.l10n.disconnectDiscordBody,
      confirmLabel: context.l10n.disconnect,
      destructive: true,
    );
    if (ok != true) return;
    await _rpc.logout();
    if (mounted) setState(() {});
  }

  (String, Color) _gatewayBadge() {
    if (!_rpc.loggedIn) return ('Not connected', AppColors.textSecondary);
    if (!_rpc.enabled) return ('Paused (Activity Sharing off)', AppColors.textSecondary);
    return switch (_rpc.gatewayState) {
      DiscordGatewayState.ready => ('Gateway Connected', const Color(0xFF23A55A)),
      DiscordGatewayState.connecting => ('Connecting Gateway…', const Color(0xFFF0B232)),
      DiscordGatewayState.authFailed => ('Token Rejected', const Color(0xFFF23F43)),
      DiscordGatewayState.error => ('Gateway Error', const Color(0xFFF23F43)),
      DiscordGatewayState.disconnected => ('Disconnected', AppColors.textSecondary),
    };
  }

  @override
  Widget build(BuildContext context) {
    final connected = _rpc.loggedIn;
    final gwBadge = _gatewayBadge();
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: settingsAppBar(context.l10n.discord),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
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
                      subtitle: _rpc.username.isNotEmpty
                          ? '@${_rpc.username} · ${gwBadge.$1}'
                          : gwBadge.$1,
                      leading: _rpc.avatarUrl.isNotEmpty
                          ? ClipOval(
                              child: Image.network(
                                _rpc.avatarUrl,
                                width: 42,
                                height: 42,
                                fit: BoxFit.cover,
                                errorBuilder: (_, error, stackTrace) =>
                                    const SizedBox(
                                      width: 42,
                                      height: 42,
                                      child: Icon(Icons.person_rounded),
                                    ),
                              ),
                            )
                          : null,
                      onTap: _busy ? null : _connectViaWebView,
                    )
                  else ...[
                    SettingsTile(
                      autofocus: true,
                      icon: _isTv ? Icons.qr_code_scanner_rounded : Icons.login_rounded,
                      iconAccent: true,
                      title: _busy
                          ? context.l10n.connectingEllipsis
                          : context.l10n.connectDiscord,
                      subtitle: _busy
                          ? null
                          : _isTv
                          ? 'Scan Discord QR code on screen with your phone (or sign in) to power PreMiD'
                          : 'Sign in with Discord Browser / QR to power PreMiD, Custom RPC & Device Spoofer',
                      subtitleMaxLines: null,
                      onTap: _busy ? null : _connectViaWebView,
                      trailing: _busy
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.arrow_forward_rounded),
                    ),
                    SettingsTile(
                      icon: Icons.key_rounded,
                      title: 'Connect with Token (Manual)',
                      subtitle: 'Paste an existing Discord user token instead of browser sign-in',
                      subtitleMaxLines: null,
                      onTap: _busy ? null : _connectToken,
                    ),
                  ],
                  if (connected)
                    SettingsTile(
                      autofocus: true,
                      icon: Icons.extension_rounded,
                      iconAccent: true,
                      title: context.l10n.richPresence,
                      subtitle:
                          'PreMiD activity sharing (Crunchyroll, Netflix & 📖 Reading)',
                      subtitleMaxLines: null,
                      onTap: () => _setEnabled(!_rpc.enabled),
                      trailing: Switch.adaptive(
                        value: _rpc.enabled,
                        activeThumbColor: AppColors.accent,
                        onChanged: _setEnabled,
                      ),
                    ),
                ],
              ),
              if (_rpc.lastAuthError != null) ...[
                const SizedBox(height: 12),
                SettingsCard(
                  children: [
                    SettingsTile(
                      icon: Icons.error_outline_rounded,
                      destructive: true,
                      title: 'Connection Error',
                      subtitle: _rpc.lastAuthError,
                      subtitleMaxLines: null,
                    ),
                  ],
                ),
              ],
              if (connected) ...[
                const SizedBox(height: 12),
                SettingsCard(
                  children: [
                    _statusRow(),
                    _switchRow(
                      icon: Icons.pause_circle_outline_rounded,
                      title: context.l10n.presenceShowWhenPaused,
                      value: _rpc.showWhenPaused,
                      preference: 'showPaused',
                    ),
                    _switchRow(
                      icon: Icons.explore_outlined,
                      title: context.l10n.presenceBrowsingTitle,
                      value: _rpc.browsingShowsTitle,
                      preference: 'browsingTitle',
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              SettingsCard(
                children: [
                  SettingsTile(
                    icon: Icons.extension_rounded,
                    title: 'PreMiD',
                    subtitle: _rpc.premidEnabled
                        ? 'Active · Crunchyroll (Anime), Netflix (Movie/TV), ${_rpc.premidConfig.effectiveReadingEmoji} Reading'
                        : 'Disabled',
                    subtitleMaxLines: 2,
                    onTap: () async {
                      await Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) => const PreMiDSettingsScreen(),
                        ),
                      );
                      if (mounted) setState(() {});
                    },
                  ),
                  SettingsTile(
                    icon: Icons.tune_rounded,
                    title: 'Custom RPC & Status (Roxy+)',
                    subtitle: _rpc.roxyConfig.gameSpoofing
                        ? 'Game Spoof: ${_rpc.roxyConfig.selectedGame.name}'
                        : _rpc.roxyConfig.customRpcEnabled
                        ? 'Custom RPC: ${_rpc.roxyConfig.name}'
                        : _rpc.roxyConfig.customStatus.isNotEmpty
                        ? 'Status: ${_rpc.roxyConfig.customStatus}'
                        : 'Custom status, emoji, game spoofing & buttons',
                    subtitleMaxLines: 2,
                    onTap: () async {
                      await Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) => const RoxyRpcSettingsScreen(),
                        ),
                      );
                      if (mounted) setState(() {});
                    },
                  ),
                  SettingsTile(
                    icon: Icons.devices_rounded,
                    title: 'Device Spoofer',
                    subtitle: _rpc.platformSpoofer.enabled
                        ? 'Active · ${_rpc.platformSpoofer.readyCount}/${_rpc.platformSpoofer.selectedPlatforms.length} platforms'
                        : 'Spoof individual or all Discord platforms',
                    subtitleMaxLines: 2,
                    onTap: () async {
                      await Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) => const DiscordPlatformSpooferScreen(),
                        ),
                      );
                      if (mounted) setState(() {});
                    },
                  ),
                ],
              ),
              SettingsSectionLabel(context.l10n.presencePreview, muted: true),
              _preview(),
              if (connected) ...[
                const SizedBox(height: 16),
                SettingsCard(
                  children: [
                    SettingsTile(
                      icon: Icons.logout_rounded,
                      title: context.l10n.disconnect,
                      destructive: true,
                      onTap: _disconnect,
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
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
              child: Material(
                color: option.$1 == _rpc.presenceStatus
                    ? AppColors.accent.withValues(alpha: 0.10)
                    : AppColors.surface2,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(
                    color: option.$1 == _rpc.presenceStatus
                        ? AppColors.accent.withValues(alpha: 0.35)
                        : Colors.transparent,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  selected: option.$1 == _rpc.presenceStatus,
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  minLeadingWidth: 28,
                  horizontalTitleGap: 12,
                  leading: Container(
                    width: 30,
                    height: 30,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: option.$4.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(option.$3, color: option.$4, size: 17),
                  ),
                  title: Text(
                    option.$2,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.body.copyWith(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  trailing: option.$1 == _rpc.presenceStatus
                      ? Icon(
                          Icons.check_rounded,
                          color: AppColors.accent,
                          size: 20,
                        )
                      : const SizedBox(width: 20),
                  onTap: () =>
                      Navigator.of(context, rootNavigator: true).pop(option.$1),
                ),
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
    await _rpc.setPresencePref('presenceStatus', selected);
    if (mounted) setState(() {});
  }

  Future<void> _setEnabled(bool value) async {
    await _rpc.setEnabled(value);
    if (mounted) setState(() {});
  }

  SettingsTile _switchRow({
    required IconData icon,
    required String title,
    required bool value,
    required String preference,
  }) {
    Future<void> save(bool next) async {
      await _rpc.setPresencePref(preference, next);
      if (mounted) setState(() {});
    }

    return SettingsTile(
      icon: icon,
      title: title,
      onTap: () => save(!value),
      trailing: Switch.adaptive(
        value: value,
        activeThumbColor: AppColors.accent,
        onChanged: save,
      ),
    );
  }

  Widget _preview() {
    final spec = buildPreMiDWatchingSpec(
      _rpc.premidConfig,
      kind: PreMiDMediaKind.anime,
      title: 'BLEACH: Thousand-Year Blood War',
      episodeLabel: 'Episode 1 · The Blood Warfare',
      posterUrl: 'https://images.metahub.space/poster/small/tt14986406/img',
      position: const Duration(minutes: 12),
      duration: const Duration(minutes: 24),
      openUrl: 'https://zangetsu.online',
    );
    final header = spec?.name ?? 'Crunchyroll';
    final details = spec?.details ?? 'Episode 1 · The Blood Warfare';
    final state = spec?.state ?? 'on Crunchyroll';
    return SettingsCard(
      children: [
        Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Watching $header',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.body.copyWith(color: AppColors.textPrimary),
              ),
              const SizedBox(height: 18),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 88,
                    height: 88,
                    child: Stack(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Image.network(
                            'https://images.metahub.space/poster/small/tt14986406/img',
                            width: 80,
                            height: 80,
                            fit: BoxFit.cover,
                            cacheWidth: 240,
                            excludeFromSemantics: true,
                            errorBuilder: (_, error, stackTrace) => Container(
                              width: 80,
                              height: 80,
                              color: AppColors.surface2,
                              alignment: Alignment.center,
                              child: const Icon(
                                Icons.movie_outlined,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          right: 0,
                          bottom: 0,
                          child: Container(
                            padding: const EdgeInsets.all(2),
                            decoration: BoxDecoration(
                              color: AppColors.settingsCard,
                              shape: BoxShape.circle,
                            ),
                            child: ClipOval(
                              child: Image.network(
                                DiscordConfig.crunchyrollLogoUrl,
                                width: 28,
                                height: 28,
                                excludeFromSemantics: true,
                                errorBuilder: (_, _, _) => const Icon(
                                  Icons.extension_rounded,
                                  size: 24,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          details,
                          style: AppText.headline.copyWith(height: 1.3),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          state,
                          style: AppText.body.copyWith(fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              LinearProgressIndicator(
                value: 0.5,
                minHeight: 3,
                borderRadius: BorderRadius.circular(4),
                color: AppColors.accent,
                backgroundColor: AppColors.surface2,
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('12:00', style: AppText.caption),
                  Text('24:00', style: AppText.caption),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
