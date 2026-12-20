import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/discord/discord_rpc.dart';
import '../../core/discord/roxy_rpc.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/settings_widgets.dart';

/// Custom RPC, Custom Status & Emoji, Game Spoofing, and Application Spoofing
/// ported from `roxy-plus-main` (`commands/rpcManager.js`, `statusManager.js`,
/// `dashboard/views/cmd_rpc.ejs`).
class RoxyRpcSettingsScreen extends StatefulWidget {
  const RoxyRpcSettingsScreen({super.key});

  @override
  State<RoxyRpcSettingsScreen> createState() => _RoxyRpcSettingsScreenState();
}

class _RoxyRpcSettingsScreenState extends State<RoxyRpcSettingsScreen> {
  DiscordRpc get _rpc => sl<DiscordRpc>();

  late final TextEditingController _customStatusCtrl;
  late final TextEditingController _customEmojiCtrl;
  late final TextEditingController _nameCtrl;
  late final TextEditingController _appIdCtrl;
  late final TextEditingController _detailsCtrl;
  late final TextEditingController _stateCtrl;
  late final TextEditingController _streamUrlCtrl;
  late final TextEditingController _largeImgCtrl;
  late final TextEditingController _largeTextCtrl;
  late final TextEditingController _smallImgCtrl;
  late final TextEditingController _smallTextCtrl;
  late final TextEditingController _startMinCtrl;
  late final TextEditingController _endMinCtrl;
  late final TextEditingController _btn1TextCtrl;
  late final TextEditingController _btn1UrlCtrl;
  late final TextEditingController _btn2TextCtrl;
  late final TextEditingController _btn2UrlCtrl;

  late bool _customRpcEnabled;
  late bool _overrideMedia;
  late RoxyActivityType _type;
  late bool _progressBar;
  late bool _spoofEnabled;
  late RoxyAppSpoof _spoofType;
  late bool _gameSpoofing;
  late RoxySpoofGame _selectedGame;

  @override
  void initState() {
    super.initState();
    final cfg = _rpc.roxyConfig;
    _customRpcEnabled = cfg.customRpcEnabled;
    _overrideMedia = cfg.overrideMediaPresence;
    _type = cfg.type;
    _progressBar = cfg.enableProgressBar;
    _spoofEnabled = cfg.spoofEnabled;
    _spoofType = cfg.spoofType;
    _gameSpoofing = cfg.gameSpoofing;
    _selectedGame = cfg.selectedGame;

    _customStatusCtrl = TextEditingController(text: cfg.customStatus);
    _customEmojiCtrl = TextEditingController(text: cfg.customEmoji);
    _nameCtrl = TextEditingController(text: cfg.name);
    _appIdCtrl = TextEditingController(text: cfg.applicationId);
    _detailsCtrl = TextEditingController(text: cfg.details);
    _stateCtrl = TextEditingController(text: cfg.state);
    _streamUrlCtrl = TextEditingController(text: cfg.streamUrl);
    _largeImgCtrl = TextEditingController(text: cfg.largeImage);
    _largeTextCtrl = TextEditingController(text: cfg.largeText);
    _smallImgCtrl = TextEditingController(text: cfg.smallImage);
    _smallTextCtrl = TextEditingController(text: cfg.smallText);
    _startMinCtrl = TextEditingController(
      text: cfg.startTimestampMs > 0
          ? '${(cfg.startTimestampMs / 60000).round()}'
          : '',
    );
    _endMinCtrl = TextEditingController(
      text: cfg.endTimestampMs > 0
          ? '${(cfg.endTimestampMs / 60000).round()}'
          : '',
    );
    _btn1TextCtrl = TextEditingController(text: cfg.button1Text);
    _btn1UrlCtrl = TextEditingController(text: cfg.button1Url);
    _btn2TextCtrl = TextEditingController(text: cfg.button2Text);
    _btn2UrlCtrl = TextEditingController(text: cfg.button2Url);
  }

  @override
  void dispose() {
    for (final c in [
      _customStatusCtrl,
      _customEmojiCtrl,
      _nameCtrl,
      _appIdCtrl,
      _detailsCtrl,
      _stateCtrl,
      _streamUrlCtrl,
      _largeImgCtrl,
      _largeTextCtrl,
      _smallImgCtrl,
      _smallTextCtrl,
      _startMinCtrl,
      _endMinCtrl,
      _btn1TextCtrl,
      _btn1UrlCtrl,
      _btn2TextCtrl,
      _btn2UrlCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _saveAll() async {
    final startMin = int.tryParse(_startMinCtrl.text.trim()) ?? 0;
    final endMin = int.tryParse(_endMinCtrl.text.trim()) ?? 0;
    await _rpc.setRoxyPrefs({
      'roxyCustomStatus': _customStatusCtrl.text.trim(),
      'roxyCustomEmoji': _customEmojiCtrl.text.trim(),
      'roxyCustomRpcEnabled': _customRpcEnabled,
      'roxyOverrideMedia': _overrideMedia,
      'roxyType': _type.key,
      'roxyName': _nameCtrl.text.trim(),
      'roxyAppId': _appIdCtrl.text.trim(),
      'roxyDetails': _detailsCtrl.text.trim(),
      'roxyState': _stateCtrl.text.trim(),
      'roxyStreamUrl': _streamUrlCtrl.text.trim(),
      'roxyLargeImage': _largeImgCtrl.text.trim(),
      'roxyLargeText': _largeTextCtrl.text.trim(),
      'roxySmallImage': _smallImgCtrl.text.trim(),
      'roxySmallText': _smallTextCtrl.text.trim(),
      'roxyProgressBar': _progressBar,
      'roxyStartMs': startMin > 0 ? startMin * 60000 : 0,
      'roxyEndMs': endMin > 0 ? endMin * 60000 : 0,
      'roxyBtn1Text': _btn1TextCtrl.text.trim(),
      'roxyBtn1Url': _btn1UrlCtrl.text.trim(),
      'roxyBtn2Text': _btn2TextCtrl.text.trim(),
      'roxyBtn2Url': _btn2UrlCtrl.text.trim(),
      'roxySpoofEnabled': _spoofEnabled,
      'roxySpoofType': _spoofType.key,
      'roxyGameSpoofing': _gameSpoofing,
      'roxySelectedGame': _selectedGame.key,
    });
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(const SnackBar(content: Text('RPC settings applied')));
  }

  Widget _field(
    TextEditingController ctrl,
    String label, {
    String? hint,
    TextInputType? keyboardType,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: TextField(
        controller: ctrl,
        keyboardType: keyboardType,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: settingsAppBar(
        'Custom RPC & Status',
        actions: [
          TextButton(
            onPressed: _saveAll,
            child: Text(
              'Apply',
              style: AppText.button.copyWith(color: AppColors.accent),
            ),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 16),
            children: [
              const SettingsSectionLabel('Custom Status & Emoji', first: true),
              SettingsCard(
                children: [
                  const SizedBox(height: 8),
                  _field(
                    _customStatusCtrl,
                    'Custom Status Text',
                    hint: 'e.g. Watching anime',
                  ),
                  _field(
                    _customEmojiCtrl,
                    'Emoji (Unicode or <:name:id>)',
                    hint: 'e.g. 🔥 or <:pepe:123456>',
                  ),
                  const SizedBox(height: 8),
                ],
              ),
              const SettingsSectionLabel('Game Spoofing (PS5 Platform)'),
              SettingsCard(
                children: [
                  SettingsTile(
                    icon: Icons.sports_esports_rounded,
                    iconAccent: true,
                    title: 'Enable Game Spoofing',
                    subtitle:
                        'Shows a native game activity with PlayStation 5 icon & elapsed timer',
                    subtitleMaxLines: null,
                    onTap: () => setState(() => _gameSpoofing = !_gameSpoofing),
                    trailing: Switch.adaptive(
                      value: _gameSpoofing,
                      activeThumbColor: AppColors.accent,
                      onChanged: (v) => setState(() => _gameSpoofing = v),
                    ),
                  ),
                  if (_gameSpoofing)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          for (final game in RoxySpoofGame.values)
                            ChoiceChip(
                              label: Text(game.name),
                              selected: _selectedGame == game,
                              onSelected: (_) =>
                                  setState(() => _selectedGame = game),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
              const SettingsSectionLabel('Custom Rich Presence'),
              SettingsCard(
                children: [
                  SettingsTile(
                    icon: Icons.tune_rounded,
                    iconAccent: true,
                    title: 'Enable Custom RPC',
                    subtitle:
                        'Active when idle (or always if Override PreMiD is enabled)',
                    subtitleMaxLines: null,
                    onTap: () =>
                        setState(() => _customRpcEnabled = !_customRpcEnabled),
                    trailing: Switch.adaptive(
                      value: _customRpcEnabled,
                      activeThumbColor: AppColors.accent,
                      onChanged: (v) => setState(() => _customRpcEnabled = v),
                    ),
                  ),
                  SettingsTile(
                    icon: Icons.layers_outlined,
                    title: 'Override PreMiD Media Presence',
                    subtitle:
                        'Keep Custom RPC / Game Spoofing even while watching or reading',
                    subtitleMaxLines: null,
                    onTap: () =>
                        setState(() => _overrideMedia = !_overrideMedia),
                    trailing: Switch.adaptive(
                      value: _overrideMedia,
                      activeThumbColor: AppColors.accent,
                      onChanged: (v) => setState(() => _overrideMedia = v),
                    ),
                  ),
                  if (_customRpcEnabled) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          for (final t in RoxyActivityType.values)
                            ChoiceChip(
                              label: Text(t.label),
                              selected: _type == t,
                              onSelected: (_) => setState(() => _type = t),
                            ),
                        ],
                      ),
                    ),
                    _field(_nameCtrl, 'Activity Name', hint: 'PreMiD'),
                    _field(
                      _appIdCtrl,
                      'Application ID (optional)',
                      hint: 'Discord Snowflake ID',
                      keyboardType: TextInputType.number,
                    ),
                    _field(_detailsCtrl, 'Details (Line 1)'),
                    _field(_stateCtrl, 'State (Line 2)'),
                    if (_type == RoxyActivityType.streaming)
                      _field(
                        _streamUrlCtrl,
                        'Stream URL',
                        hint: 'https://twitch.tv/discord',
                      ),
                    SettingsTile(
                      icon: Icons.fingerprint_rounded,
                      title: 'Application Spoof Override',
                      subtitle: _spoofEnabled
                          ? _spoofType.label
                          : 'Disabled',
                      onTap: () =>
                          setState(() => _spoofEnabled = !_spoofEnabled),
                      trailing: Switch.adaptive(
                        value: _spoofEnabled,
                        activeThumbColor: AppColors.accent,
                        onChanged: (v) => setState(() => _spoofEnabled = v),
                      ),
                    ),
                    if (_spoofEnabled)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                        child: Wrap(
                          spacing: 8,
                          children: [
                            for (final s in [
                              RoxyAppSpoof.crunchyroll,
                              RoxyAppSpoof.playstation,
                            ])
                              ChoiceChip(
                                label: Text(s.label),
                                selected: _spoofType == s,
                                onSelected: (_) =>
                                    setState(() => _spoofType = s),
                              ),
                          ],
                        ),
                      ),
                    _field(_largeImgCtrl, 'Large Image URL', hint: 'https://...'),
                    _field(_largeTextCtrl, 'Large Image Text'),
                    _field(_smallImgCtrl, 'Small Image URL', hint: 'https://...'),
                    _field(_smallTextCtrl, 'Small Image Text'),
                    SettingsTile(
                      icon: Icons.linear_scale_rounded,
                      title: 'Enable Progress Bar',
                      onTap: () => setState(() => _progressBar = !_progressBar),
                      trailing: Switch.adaptive(
                        value: _progressBar,
                        activeThumbColor: AppColors.accent,
                        onChanged: (v) => setState(() => _progressBar = v),
                      ),
                    ),
                    _field(
                      _startMinCtrl,
                      _progressBar
                          ? 'Elapsed Time (minutes)'
                          : 'Start Offset (minutes)',
                      keyboardType: TextInputType.number,
                    ),
                    if (_progressBar)
                      _field(
                        _endMinCtrl,
                        'Duration (minutes)',
                        keyboardType: TextInputType.number,
                      ),
                    _field(_btn1TextCtrl, 'Button 1 Label'),
                    _field(_btn1UrlCtrl, 'Button 1 URL', hint: 'https://...'),
                    _field(_btn2TextCtrl, 'Button 2 Label'),
                    _field(_btn2UrlCtrl, 'Button 2 URL', hint: 'https://...'),
                    const SizedBox(height: 8),
                  ],
                ],
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: FilledButton.icon(
                  onPressed: _saveAll,
                  icon: const Icon(Icons.check_rounded),
                  label: const Text('Save & Apply RPC'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
