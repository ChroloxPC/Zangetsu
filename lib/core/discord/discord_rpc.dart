import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/hive/safe_box.dart';

import '../privacy/incognito_mode.dart';
import 'discord_auth.dart';
import 'discord_config.dart';
import 'discord_gateway.dart';
import 'discord_token_store.dart';
import 'premid_profile.dart';

/// Live connection state exposed to the PreMiD settings UI.
enum PreMiDConnectionStatus { disconnected, connecting, connected, error }

/// Collects playback/browsing data from Zangetsu's existing built-in Discord
/// activity hooks and forwards it ONLY through PreMiD (Gateway v10 using the
/// selected PreMiD Application ID: Netflix or Crunchyroll).
///
/// The built-in direct Zangetsu Rich Presence sender is removed — callers
/// (`setWatching`, `setBrowsing`, `clear`) act strictly as the data collector.
class DiscordRpc {
  DiscordRpc(this._dio);
  final Dio _dio;

  static const String boxName = 'discord';

  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) await openBoxSafely(boxName);
  }

  Box get _box => Hive.box(boxName);

  final ValueNotifier<PreMiDConnectionStatus> connectionStatus = ValueNotifier(
    PreMiDConnectionStatus.disconnected,
  );

  /// Last token validation or Gateway failure (never contains the token itself).
  String? lastAuthError;

  DiscordGateway? _gateway;
  String? _userToken;
  bool _enabled = false;
  bool _foreground = true;
  PreMiDProfile _profile = PreMiDProfile.netflix;
  PreMiDSnapshot? _lastSnapshot;
  PreMiDProfile? _activeSentProfile;
  int _presenceRevision = 0;
  int _browsingStartMs = DateTime.now().millisecondsSinceEpoch;

  /// Cache key: `"$clientId|$url"` → `"mp:external/..."`.
  final Map<String, String> _assetCache = {};
  Timer? _clearTimer;
  Timer? _presenceSendTimer;

  /// Android pauses (and sometimes disposes) the player when the native
  /// surface attaches. Immediate clear would wipe Watching; a short delay
  /// lets the next [setWatching] cancel it.
  static const Duration playerExitClearDelay = Duration(seconds: 2);

  bool get enabled => _enabled;
  bool get loggedIn => _userToken != null && _userToken!.isNotEmpty;
  PreMiDProfile get profile => _profile;
  PreMiDSnapshot? get lastSnapshot => _lastSnapshot;

  /// Account profile from `/users/@me` or Gateway `READY`.
  String get username => _box.get('username', defaultValue: '') as String;
  String get displayName => _box.get('displayName', defaultValue: '') as String;
  String get avatarUrl => _box.get('avatarUrl', defaultValue: '') as String;

  bool get _allowed => _enabled && loggedIn && !IncognitoMode.on;

  String get _skipReason {
    if (!loggedIn) return 'no discord token';
    if (!_enabled) return 'premid sharing off';
    if (IncognitoMode.on) return 'incognito';
    return 'ok';
  }

  /// Load persisted settings + secure user token at startup.
  Future<void> start() async {
    _enabled = _box.get('premidEnabled', defaultValue: false) as bool;
    _profile = PreMiDProfile.fromId(_box.get('premidProfile') as String?);
    // Drop any legacy OAuth tokens from Hive — PreMiD uses DiscordTokenStore.
    for (final legacy in const [
      'accessToken',
      'refreshToken',
      'expiresAt',
      'enabled',
    ]) {
      if (_box.containsKey(legacy)) await _box.delete(legacy);
    }
    try {
      final stored = await DiscordTokenStore.read();
      _userToken = _normalizeToken(stored);
    } catch (e) {
      debugPrint('[premid] secure storage read failed: $e');
      _userToken = null;
    }
    IncognitoMode.notifier.addListener(_onIncognitoChanged);
    debugPrint(
      '[premid] start enabled=$_enabled profile=${_profile.id} '
      'loggedIn=$loggedIn incognito=${IncognitoMode.on} '
      'foreground=$_foreground → $_skipReason',
    );
    if (_allowed) unawaited(_connect());
  }

  void _onIncognitoChanged() {
    debugPrint('[premid] incognito=${IncognitoMode.on}');
    if (_allowed) {
      unawaited(_connect());
      _pushCurrentSnapshot();
    } else {
      unawaited(_disconnect());
    }
  }

  /// Strips whitespace and accidental surrounding quotes from a pasted token.
  static String? _normalizeToken(String? raw) {
    if (raw == null) return null;
    var t = raw.trim();
    if ((t.startsWith('"') && t.endsWith('"')) ||
        (t.startsWith("'") && t.endsWith("'"))) {
      t = t.substring(1, t.length - 1).trim();
    }
    if (t.toLowerCase().startsWith('bearer ')) {
      t = t.substring(7).trim();
    }
    return t.isEmpty ? null : t;
  }

  Future<void> setEnabled(bool value) async {
    _enabled = value;
    await _box.put('premidEnabled', value);
    debugPrint('[premid] setEnabled $value');
    if (_allowed) {
      unawaited(_connect());
      _pushCurrentSnapshot();
    } else {
      unawaited(_disconnect());
    }
  }

  /// Switches the active PreMiD spoofing app (Netflix ↔ Crunchyroll) and
  /// immediately re-publishes the currently collected show if enabled.
  Future<void> setProfile(PreMiDProfile next) async {
    if (_profile == next) return;
    _profile = next;
    await _box.put('premidProfile', next.id);
    debugPrint('[premid] profile switched → ${next.id} (${next.clientId})');
    if (_allowed) {
      // Clear the previous application_id first so Discord replaces cleanly.
      if (_activeSentProfile != null && _activeSentProfile != next) {
        _gateway?.setPresence(null, status: presenceStatus);
        _activeSentProfile = null;
      }
      _pushCurrentSnapshot();
    }
  }

  /// Validates and saves a Discord user token in the platform keystore.
  /// Returns `true` on success; sets [lastAuthError] on failure.
  Future<bool> saveToken(String rawToken) async {
    final token = _normalizeToken(rawToken);
    if (token == null) {
      lastAuthError = 'Please enter a valid Discord token.';
      return false;
    }
    lastAuthError = null;
    try {
      final res = await _dio.get<dynamic>(
        DiscordAuth.meEndpoint,
        options: Options(
          headers: {'Authorization': token},
          validateStatus: (s) => s != null && s < 600,
        ),
      );
      if (res.statusCode == 401 || res.statusCode == 403) {
        lastAuthError =
            'Discord rejected this token (HTTP ${res.statusCode}). Check that you copied the full user token.';
        return false;
      }
      final d = res.data;
      if (res.statusCode != 200 || d is! Map) {
        lastAuthError =
            'Could not verify token with Discord (HTTP ${res.statusCode}).';
        return false;
      }
      await DiscordTokenStore.write(token);
      _userToken = token;
      await _persistProfile(
        id: '${d['id'] ?? ''}',
        username: '${d['username'] ?? ''}',
        displayName: '${d['global_name'] ?? d['username'] ?? ''}',
        avatarHash: d['avatar'] as String?,
      );
      debugPrint('[premid] token verified and saved');
      if (_enabled && !IncognitoMode.on) {
        if (_gateway != null) {
          _gateway!.updateToken(token);
        } else {
          unawaited(_connect());
        }
        _pushCurrentSnapshot();
      }
      return true;
    } catch (e) {
      lastAuthError = 'Network error while verifying token.';
      debugPrint('[premid] token verify failed: $e');
      return false;
    }
  }

  Future<void> _persistProfile({
    required String id,
    required String username,
    required String displayName,
    String? avatarHash,
  }) async {
    await _box.put('username', username);
    await _box.put('displayName', displayName);
    await _box.put('avatarUrl', DiscordAuth.avatarUrl(id, avatarHash) ?? '');
  }

  /// Removes the token from secure storage, clears presence, and disconnects.
  Future<void> logout() async {
    await setEnabled(false);
    await DiscordTokenStore.clear();
    for (final k in const ['username', 'displayName', 'avatarUrl']) {
      await _box.delete(k);
    }
    _userToken = null;
    _activeSentProfile = null;
    lastAuthError = null;
    connectionStatus.value = PreMiDConnectionStatus.disconnected;
    debugPrint('[premid] logged out');
  }

  // ── Lifecycle ─────────────────────────────────────────────────────────────
  void onForeground() {
    _foreground = true;
    if (_allowed) {
      unawaited(_connect());
      _pushCurrentSnapshot();
    }
  }

  /// Flutter `paused` — keep the gateway alive while native video surfaces run.
  void onPaused() {
    debugPrint('[premid] lifecycle paused — keeping gateway + presence');
  }

  /// Process detaching — flush an empty activity so no ghost status sticks.
  void onDetached() {
    _foreground = false;
    unawaited(_disconnect());
  }

  // ── PreMiD preferences ────────────────────────────────────────────────────
  static const presenceStatuses = {'online', 'idle', 'dnd', 'invisible'};

  String get presenceStatus {
    final value = _box.get('presenceStatus', defaultValue: 'online');
    return presenceStatuses.contains(value) ? value as String : 'online';
  }

  bool get privacyMode => _box.get('premidPrivacy', defaultValue: false) as bool;
  bool get usePresenceName =>
      _box.get('premidUsePresenceName', defaultValue: true) as bool;
  bool get showCover => _box.get('premidShowCover', defaultValue: true) as bool;
  bool get showBrowsing =>
      _box.get('premidShowBrowsing', defaultValue: true) as bool;
  bool get showWhenPaused =>
      _box.get('premidShowPaused', defaultValue: true) as bool;
  bool get showTimestamps =>
      _box.get('premidShowTimestamps', defaultValue: true) as bool;
  bool get showSmallImages =>
      _box.get('premidShowSmallImages', defaultValue: true) as bool;
  int get netflixLogoType =>
      (_box.get('premidNetflixLogoType', defaultValue: 0) as int).clamp(0, 2);

  /// Kept for compatibility with any existing references.
  bool get browsingShowsTitle => showBrowsing;

  PreMiDOptions get options => PreMiDOptions(
    privacyMode: privacyMode,
    usePresenceName: usePresenceName,
    showCover: showCover,
    showBrowsing: showBrowsing,
    showWhenPaused: showWhenPaused,
    showTimestamps: showTimestamps,
    showSmallImages: showSmallImages,
    netflixLogoType: netflixLogoType,
  );

  Future<void> setPresencePref(String key, Object value) async {
    if (key == 'presenceStatus' && !presenceStatuses.contains(value)) {
      throw ArgumentError.value(value, key, 'Unknown Discord status');
    }
    final mappedKey = switch (key) {
      'showPaused' => 'premidShowPaused',
      'browsingTitle' => 'premidShowBrowsing',
      _ => key,
    };
    await _box.put(mappedKey, value);
    if (_allowed) _pushCurrentSnapshot();
  }

  // ── Data collection hooks (from players & detail screens) ─────────────────
  // These ONLY collect playback/browsing state and route it to PreMiD.
  Future<void> setWatching({
    required String title,
    String? episodeLabel,
    String? posterUrl,
    Duration position = Duration.zero,
    Duration duration = Duration.zero,
    bool playing = true,
    // Intentionally unused: Zangetsu's own open button is not sent via PreMiD.
    String? openUrl,
  }) async {
    _cancelScheduledClear();
    _browsingStartMs = DateTime.now().millisecondsSinceEpoch;
    _lastSnapshot = PreMiDWatchingSnapshot(
      title: title,
      episodeLabel: episodeLabel,
      posterUrl: posterUrl,
      position: position,
      duration: duration,
      playing: playing,
    );
    debugPrint(
      '[premid] collected watching "$title" ${episodeLabel ?? ''} '
      'playing=$playing pos=${position.inSeconds}s dur=${duration.inSeconds}s '
      'profile=${_profile.id} allowed=$_allowed',
    );
    if (!_allowed) return;
    _pushCurrentSnapshot();
  }

  Future<void> setBrowsing({String? title, String? posterUrl}) async {
    _cancelScheduledClear();
    _lastSnapshot = PreMiDBrowsingSnapshot(
      title: title,
      posterUrl: posterUrl,
      startedAtMs: _browsingStartMs,
    );
    debugPrint(
      '[premid] collected browsing ${title ?? "(app)"} '
      'profile=${_profile.id} allowed=$_allowed',
    );
    if (!_allowed) return;
    _pushCurrentSnapshot();
  }

  void clear({Duration delay = Duration.zero}) {
    _presenceRevision++;
    _clearTimer?.cancel();
    if (delay <= Duration.zero) {
      _applyClear();
      return;
    }
    _clearTimer = Timer(delay, _applyClear);
  }

  void _cancelScheduledClear() {
    _clearTimer?.cancel();
    _clearTimer = null;
  }

  void _applyClear() {
    _clearTimer = null;
    _presenceSendTimer?.cancel();
    _presenceSendTimer = null;
    _lastSnapshot = null;
    _activeSentProfile = null;
    _gateway?.setPresence(null, status: presenceStatus);
  }

  // ── PreMiD dispatch ───────────────────────────────────────────────────────
  void _pushCurrentSnapshot() {
    _presenceSendTimer?.cancel();
    _presenceSendTimer = Timer(const Duration(milliseconds: 350), () {
      if (!_allowed) return;
      unawaited(_sendSnapshotNow());
    });
  }

  Future<void> _sendSnapshotNow() async {
    final snapshot = _lastSnapshot;
    if (snapshot == null) {
      _activeSentProfile = null;
      _gateway?.setPresence(null, status: presenceStatus);
      return;
    }
    final profile = _profile;
    final opts = options;
    final revision = ++_presenceRevision;

    final largeUrl = preMiDLargeImageUrl(
      profile: profile,
      snapshot: snapshot,
      options: opts,
    );
    final smallUrl = preMiDSmallImageUrl(snapshot, opts);

    final results = await Future.wait<String?>([
      _externalAsset(profile.clientId, largeUrl),
      smallUrl != null
          ? _externalAsset(profile.clientId, smallUrl)
          : Future<String?>.value(null),
    ]);
    String? largeKey = results[0];
    final smallKey = results[1];

    // If a third-party poster URL fails external-asset proxying, fall back to
    // the active PreMiD service logo so the activity still has rich artwork.
    final fallbackUrl = profile.logoUrl(netflixLogoType: opts.netflixLogoType);
    if (largeKey == null && largeUrl != fallbackUrl) {
      largeKey = await _externalAsset(profile.clientId, fallbackUrl);
    }

    if (revision != _presenceRevision || !_allowed || profile != _profile) {
      return;
    }

    final activity = buildPreMiDActivity(
      profile: profile,
      snapshot: snapshot,
      options: opts,
      resolvedLargeImage: largeKey,
      resolvedSmallImage: smallKey,
    );
    _activeSentProfile = activity == null ? null : profile;
    if (_gateway == null) {
      unawaited(_connect());
    }
    _gateway?.setPresence(activity, status: presenceStatus);
  }

  // ── Gateway internals ─────────────────────────────────────────────────────
  Future<void> _connect() async {
    if (_gateway != null) {
      if (_lastSnapshot != null) _pushCurrentSnapshot();
      return;
    }
    final token = _userToken;
    if (token == null || token.isEmpty) {
      connectionStatus.value = PreMiDConnectionStatus.disconnected;
      return;
    }
    connectionStatus.value = PreMiDConnectionStatus.connecting;
    lastAuthError = null;
    _gateway = DiscordGateway(
      token,
      defaultApplicationId: _profile.clientId,
      onAuthFailure: _onAuthFailure,
      onReady: (user) {
        unawaited(
          _persistProfile(
            id: user.id,
            username: user.username,
            displayName: user.displayName,
            avatarHash: user.avatarHash,
          ),
        );
      },
      onStateChange: ({required bool connected, String? error}) {
        if (connected) {
          lastAuthError = null;
          connectionStatus.value = PreMiDConnectionStatus.connected;
        } else if (error != null) {
          lastAuthError = error;
          connectionStatus.value = error.contains('4004')
              ? PreMiDConnectionStatus.error
              : PreMiDConnectionStatus.connecting;
        } else if (_gateway == null) {
          connectionStatus.value = PreMiDConnectionStatus.disconnected;
        }
      },
    )..connect();
    if (_lastSnapshot != null) _pushCurrentSnapshot();
  }

  Future<void> _onAuthFailure() async {
    debugPrint('[premid] gateway rejected token');
    lastAuthError = 'Discord rejected the saved token. Please reconnect.';
    connectionStatus.value = PreMiDConnectionStatus.error;
    _enabled = false;
    await _box.put('premidEnabled', false);
    await _disconnect();
  }

  Future<void> _disconnect() async {
    _presenceRevision++;
    final g = _gateway;
    _gateway = null;
    _activeSentProfile = null;
    if (g == null) {
      connectionStatus.value = PreMiDConnectionStatus.disconnected;
      return;
    }
    _cancelScheduledClear();
    _presenceSendTimer?.cancel();
    _presenceSendTimer = null;
    await g.clearThenClose();
    connectionStatus.value = PreMiDConnectionStatus.disconnected;
  }

  /// Resolves an `https://` image URL to a Discord `mp:external/...` asset key
  /// scoped to [clientId] (PreMiD's Netflix or Crunchyroll application ID).
  Future<String?> _externalAsset(String clientId, String url) async {
    if (url.startsWith('mp:')) return url;
    final cacheKey = '$clientId|$url';
    final cached = _assetCache[cacheKey];
    if (cached != null) return cached;
    final token = _userToken;
    if (token == null || token.isEmpty) return null;
    try {
      final r = await _dio.post<dynamic>(
        '${DiscordConfig.api}/applications/$clientId/external-assets',
        data: {
          'urls': [url],
        },
        options: Options(headers: {'Authorization': token}),
      );
      final data = r.data;
      if (data is List && data.isNotEmpty && data.first is Map) {
        final path = (data.first as Map)['external_asset_path'] as String?;
        if (path != null && path.isNotEmpty) {
          final key = 'mp:$path';
          _assetCache[cacheKey] = key;
          return key;
        }
      }
      return null;
    } catch (e) {
      debugPrint('[premid] external asset failed for $clientId: $e');
      return null;
    }
  }
}
