import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/di/injector.dart';
import '../../core/discord/discord_platform_spoofer.dart';
import '../../core/discord/discord_rpc.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/app_dialog.dart';
import '../../core/ui/settings_widgets.dart';

/// Multi-platform Discord Device Spoofer screen ported from
/// `https://github.com/unconsents/discord-platform-spoofer`.
///
/// Allows spoofing individual platforms (`desktop`, `web`, `ios`, `android`,
/// `xbox`, `playstation`, `vr`) or all of them simultaneously.
class DiscordPlatformSpooferScreen extends StatefulWidget {
  const DiscordPlatformSpooferScreen({super.key});

  @override
  State<DiscordPlatformSpooferScreen> createState() =>
      _DiscordPlatformSpooferScreenState();
}

class _DiscordPlatformSpooferScreenState
    extends State<DiscordPlatformSpooferScreen> {
  DiscordRpc get _rpc => sl<DiscordRpc>();
  DiscordPlatformSpoofer get _spoofer => _rpc.platformSpoofer;

  @override
  void initState() {
    super.initState();
    _spoofer.addListener(_onChanged);
  }

  @override
  void dispose() {
    _spoofer.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  IconData _iconFor(SpoofPlatform p) => switch (p) {
    SpoofPlatform.desktop => Icons.desktop_windows_rounded,
    SpoofPlatform.web => Icons.language_rounded,
    SpoofPlatform.ios => Icons.phone_iphone_rounded,
    SpoofPlatform.android => Icons.android_rounded,
    SpoofPlatform.xbox => Icons.sports_esports_rounded,
    SpoofPlatform.playstation => Icons.gamepad_rounded,
    SpoofPlatform.vr => Icons.vrpano_rounded,
  };

  (String, Color) _statusBadge(SpoofPlatform p) {
    if (!_spoofer.isPlatformEnabled(p)) {
      return ('Disabled', AppColors.textTertiary);
    }
    if (!_spoofer.enabled || !_spoofer.hasUserToken) {
      return ('Selected', AppColors.textSecondary);
    }
    return switch (_spoofer.stateFor(p)) {
      SpoofConnectionState.ready => ('Connected', const Color(0xFF23A55A)),
      SpoofConnectionState.connecting => (
        'Connecting…',
        const Color(0xFFF0B232),
      ),
      SpoofConnectionState.authFailed => (
        'Auth Failed',
        const Color(0xFFF23F43),
      ),
      SpoofConnectionState.error => ('Error', const Color(0xFFF23F43)),
      SpoofConnectionState.disconnected => ('Standby', AppColors.textSecondary),
    };
  }

  Future<void> _configureToken() async {
    final controller = TextEditingController();
    var obscure = true;
    final token = await AppDialog.show<String>(
      context,
      title: 'Discord User Token',
      body: StatefulBuilder(
        builder: (ctx, setInner) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Stored exclusively in the Android Keystore. Never shared or logged. '
              'Using a user token for gateway spoofing may violate Discord Terms of Service.',
              style: AppText.caption,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              obscureText: obscure,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'User Token',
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
    if (token == null || token.isEmpty) return;
    await _spoofer.setUserToken(token);
    await _rpc.refreshTransport();
  }

  Future<void> _clearToken() async {
    final ok = await AppDialog.confirm(
      context,
      title: 'Remove User Token?',
      message:
          'Stops all spoofed platform connections and removes the token from secure storage.',
      confirmLabel: 'Remove',
      destructive: true,
    );
    if (ok != true) return;
    await _spoofer.clearUserToken();
    await _rpc.refreshTransport();
  }

  @override
  Widget build(BuildContext context) {
    final hasToken = _spoofer.hasUserToken;
    final selectedCount = _spoofer.selectedPlatforms.length;
    final readyCount = _spoofer.readyCount;
    final clients = _spoofer.activeSessionClients;

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: settingsAppBar('Device Spoofer'),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 16),
            children: [
              SettingsCard(
                children: [
                  SettingsTile(
                    icon: Icons.warning_amber_rounded,
                    title: 'ToS Notice',
                    subtitle:
                        'Multi-device gateway spoofing uses Discord User Token IDENTIFY payloads (discord-platform-spoofer). Use at your own risk.',
                    subtitleMaxLines: null,
                  ),
                ],
              ),
              const SettingsSectionLabel('User Token'),
              SettingsCard(
                children: [
                  SettingsTile(
                    autofocus: true,
                    icon: Icons.key_rounded,
                    iconAccent: true,
                    title: hasToken
                        ? 'User Token Configured'
                        : 'Set Discord User Token',
                    subtitle: hasToken
                        ? (_spoofer.spoofedUsername != null
                              ? 'Keystore saved · @${_spoofer.spoofedUsername}'
                              : 'Saved securely in Android Keystore')
                        : 'Required to open simultaneous platform sessions',
                    subtitleMaxLines: null,
                    onTap: _configureToken,
                  ),
                  if (hasToken)
                    SettingsTile(
                      icon: Icons.delete_outline_rounded,
                      title: 'Remove User Token',
                      destructive: true,
                      onTap: _clearToken,
                    ),
                ],
              ),
              if (_spoofer.lastError != null) ...[
                const SizedBox(height: 12),
                SettingsCard(
                  children: [
                    SettingsTile(
                      icon: Icons.error_outline_rounded,
                      destructive: true,
                      title: 'Connection Error',
                      subtitle: _spoofer.lastError,
                      subtitleMaxLines: null,
                    ),
                  ],
                ),
              ],
              const SettingsSectionLabel('Spoofing Controls'),
              SettingsCard(
                children: [
                  SettingsTile(
                    icon: Icons.devices_rounded,
                    iconAccent: true,
                    title: 'Enable Device Spoofer',
                    subtitle: !hasToken
                        ? 'Add a User Token above to start'
                        : _spoofer.enabled
                        ? '$readyCount / $selectedCount platform sessions active'
                        : 'Inactive',
                    onTap: hasToken
                        ? () => _spoofer.setMasterEnabled(!_spoofer.enabled)
                        : _configureToken,
                    trailing: Switch.adaptive(
                      value: _spoofer.enabled,
                      activeThumbColor: AppColors.accent,
                      onChanged: hasToken
                          ? (v) => _spoofer.setMasterEnabled(v)
                          : null,
                    ),
                  ),
                  SettingsTile(
                    icon: Icons.select_all_rounded,
                    title: 'Spoof All Platforms',
                    subtitle:
                        'Toggle all ${SpoofPlatform.values.length} devices (Desktop, Web, iOS, Android, Xbox, PS5, VR)',
                    subtitleMaxLines: null,
                    onTap: () =>
                        _spoofer.setAllPlatforms(!_spoofer.allPlatformsSelected),
                    trailing: Switch.adaptive(
                      value: _spoofer.allPlatformsSelected,
                      activeThumbColor: AppColors.accent,
                      onChanged: (v) => _spoofer.setAllPlatforms(v),
                    ),
                  ),
                ],
              ),
              const SettingsSectionLabel('Individual Devices'),
              SettingsCard(
                children: [
                  for (final p in SpoofPlatform.values)
                    Builder(
                      builder: (context) {
                        final badge = _statusBadge(p);
                        return SettingsTile(
                          icon: _iconFor(p),
                          title: p.label,
                          subtitle: '${p.deviceLabel} · ${badge.$1}',
                          onTap: () => _spoofer.togglePlatform(
                            p,
                            !_spoofer.isPlatformEnabled(p),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                margin: const EdgeInsets.only(right: 10),
                                decoration: BoxDecoration(
                                  color: badge.$2,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              Switch.adaptive(
                                value: _spoofer.isPlatformEnabled(p),
                                activeThumbColor: AppColors.accent,
                                onChanged: (v) =>
                                    _spoofer.togglePlatform(p, v),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                ],
              ),
              const SettingsSectionLabel('Live Gateway Sessions', muted: true),
              SettingsCard(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      clients.isEmpty
                          ? (_spoofer.enabled && hasToken
                                ? 'Waiting for SESSIONS_REPLACE from Discord Gateway…'
                                : 'No active spoofed sessions.')
                          : 'Active clients: ${clients.join(', ')}',
                      style: AppText.caption.copyWith(
                        color: clients.isEmpty
                            ? AppColors.textSecondary
                            : AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }
}
