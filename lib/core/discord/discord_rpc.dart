import 'dart:async';
import 'dart:io' show Socket;
import 'dart:math';

import 'package:app_links/app_links.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:watch_app/core/hive/safe_box.dart';
import 'package:hive/hive.dart';

import '../di/injector.dart';
import '../platform/apple_tv.dart';
import '../privacy/incognito_mode.dart';
import '../profiles/profile_scope.dart';
import '../profiles/viewer_profile.dart';
import 'discord_auth.dart';
import 'discord_config.dart';
import 'discord_desktop_ipc_gateway.dart';
import 'discord_gateway.dart';
import 'discord_sdk_gateway.dart';
import 'discord_presence.dart';
import 'discord_token_store.dart';

/// Orchestrates Discord Rich Presence: holds the Gateway connection, the opt-in
/// toggle, and builds the "watching" / "browsing" presence. Stays connected
/// through Android `paused` (the video player routinely fires that). Clears on
/// player exit, disable, incognito, or process detach.
///
/// Login is OAuth2 + PKCE in the external browser (same pattern as the MAL
/// tracker): no client secret, short-lived access token with a stored refresh
/// token, profile from /users/@me. The old WebView token scraper is gone —
/// scraping a user token breaks whenever Discord renames a webpack chunk, and
/// user tokens are one ToS complaint away from a banned account.
class DiscordRpc {
  DiscordRpc(this._dio);
  final Dio _dio;

  static const String boxName = 'discord';

  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) await openBoxSafely(boxName);
  }

  Box get _box => Hive.box(boxName);

  final AppLinks _appLinks = AppLinks();
  StreamSubscription<Uri>? _linkSub;
  Completer<bool>? _pendingAuth;
  bool _handlingRedirect = false;

  /// Last OAuth failure, human-readable for the settings screen to show.
  /// Null means "no error info" (e.g. the browser never came back).
  String? lastAuthError;

  /// Latest Discord SDK / RPC identity rejection reason, if any.
  String? lastIdentityRejection;

  /// Increments whenever connection or Application ID identity state changes.
  final ValueNotifier<int> stateVersion = ValueNotifier<int>(0);

  @visibleForTesting
  Future<Socket> Function(String path)? debugDesktopIpcSocketConnector;

  @visibleForTesting
  List<String> Function()? debugDesktopIpcPaths;

  DiscordIdentityStatus _identityStatus = DiscordIdentityStatus.normal;
  SpoofService? _localRpcFallbackFor;
  DiscordGateway? _gateway;
  String? _accessToken;
  bool _enabled = false;
  bool _foreground = true;
  DiscordActivity? _current;
  int _presenceRevision = 0;
  final Map<String, String> _assetCache = {}; // posterUrl -> "mp:..." key
  Timer? _clearTimer;
  Timer? _presenceSendTimer;
  VoidCallback? _profileListener;
  ({
    String title,
    String? episodeLabel,
    String? posterUrl,
    Duration position,
    Duration duration,
    bool playing,
    String? openUrl,
    DateTime updatedAt,
  })?
  _lastWatching;
  ({String? title, String? posterUrl})? _lastBrowsing;

  /// Android pauses (and sometimes disposes) the player when the native
  /// surface attaches. Immediate clear would wipe Watching; a short delay
  /// lets the next [setWatching] cancel it.
  static const Duration playerExitClearDelay = Duration(seconds: 2);

  bool get enabled => _enabled;
  bool get loggedIn => _accessToken != null && _accessToken!.isNotEmpty;

  /// Account profile from /users/@me (id, username, display name, avatar).
  String get userId => _box.get('userId', defaultValue: '') as String;
  String get username => _box.get('username', defaultValue: '') as String;
  String get displayName => _box.get('displayName', defaultValue: '') as String;
  String get avatarUrl => _box.get('avatarUrl', defaultValue: '') as String;

  /// Opt-in + credentials. Sending is not gated on Android `paused` — the
  /// player leaves Flutter paused for the whole episode.
  bool get _allowed =>
      _enabled && loggedIn && DiscordConfig.configured && !IncognitoMode.on;

  bool get _canRun => _allowed;

  String get _skipReason {
    if (!DiscordConfig.configured) return 'app id not configured';
    if (!loggedIn) return 'not logged in';
    if (!_enabled) return 'rich presence toggle off';
    if (IncognitoMode.on) return 'incognito';
    return 'ok';
  }

  /// Load persisted state + connect if everything's ready. Call at startup.
  /// Also retires any WebView-scraped user token left in secure storage: the
  /// OAuth session (Hive box) is the only credential now, and a leftover raw
  /// token must never silently keep self-botting.
  Future<void> start() async {
    _enabled = _box.get('enabled', defaultValue: false) as bool;
    _accessToken = _box.get('accessToken') as String?;
    await DiscordTokenStore.clear();
    // Incognito pauses presence: flipping it on drops the connection, off resumes.
    IncognitoMode.notifier.addListener(_onIncognitoChanged);
    if (_profileListener == null && sl.isRegistered<ViewerProfileStore>()) {
      _profileListener = () {
        if (_lastWatching != null && _allowed) {
          unawaited(_repushLastWatching(immediate: true));
        }
      };
      sl<ViewerProfileStore>().contextRevision.addListener(_profileListener!);
    }
    debugPrint(
      '[discord] start enabled=$_enabled loggedIn=$loggedIn '
      'configured=${DiscordConfig.configured} incognito=${IncognitoMode.on} '
      'foreground=$_foreground → $_skipReason',
    );
    if (_canRun) unawaited(_connect());
  }

  void _onIncognitoChanged() {
    debugPrint('[discord] incognito=${IncognitoMode.on}');
    if (_canRun) {
      unawaited(_connect());
    } else {
      unawaited(_disconnect());
    }
  }

  Future<void> setEnabled(bool value) async {
    _enabled = value;
    await _box.put('enabled', value);
    debugPrint('[discord] setEnabled $value');
    if (_canRun) {
      unawaited(_connect());
    } else {
      if (!value) {
        _current = null;
        _lastWatching = null;
        _lastBrowsing = null;
      }
      unawaited(_disconnect());
    }
  }

  // ── OAuth login ─────────────────────────────────────────────────────────
  // Browser flow (external application, never a WebView): the
  // discord-<appId>:/authorize/callback redirect comes back through the
  // manifest intent-filter into [_onLink], like the tracker OAuth logins.

  void _ensureLinkListener() {
    if (_linkSub != null || isAppleTv) return;
    _linkSub = _appLinks.uriLinkStream.listen(_onLink, onError: (_) {});
    _appLinks
        .getInitialLink()
        .then((u) {
          if (u != null) _onLink(u);
        })
        .catchError((_) {});
  }

  String _random(int len) {
    const chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';
    final r = Random.secure();
    return List.generate(len, (_) => chars[r.nextInt(chars.length)]).join();
  }

  /// Launch that never throws: some resolvers raise instead of returning
  /// false when nothing handles the URL.
  Future<bool> _tryLaunch(Uri url, LaunchMode mode) async {
    try {
      return await launchUrl(url, mode: mode);
    } catch (e) {
      debugPrint('[discord] launch ($mode) threw: $e');
      return false;
    }
  }

  /// Browser OAuth login. True when the session (tokens + profile) is stored.
  /// On false, [lastAuthError] says why (redirect mismatch, denied, timeout).
  Future<bool> connect() async {
    final active = _pendingAuth;
    if (active != null) return active.future;
    final pending = Completer<bool>();
    _pendingAuth = pending;
    lastAuthError = null;
    try {
      _ensureLinkListener();
      final verifier = _random(64);
      final state = _random(32);
      await _box.put('codeVerifier', verifier);
      await _box.put('oauthState', state);
      final url = DiscordAuth.authorizeUri(
        applicationId: DiscordConfig.applicationId,
        state: state,
        challenge: DiscordAuth.codeChallenge(verifier),
      );
      // Discord's Android app handles its action URI, not the web OAuth path.
      var opened = false;
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        opened = await _tryLaunch(
          DiscordAuth.nativeAuthorizeUri(url),
          LaunchMode.externalApplication,
        ).timeout(const Duration(seconds: 10), onTimeout: () => false);
      }
      opened =
          opened ||
          await _tryLaunch(
            url,
            LaunchMode.externalApplication,
          ).timeout(const Duration(seconds: 10), onTimeout: () => false);
      if (!opened) {
        lastAuthError = 'Could not open Discord or the browser.';
        return false;
      }
      // The redirect can arrive before launchUrl finishes; retain this future.
      return await pending.future.timeout(const Duration(minutes: 3));
    } on TimeoutException {
      lastAuthError = 'Discord login timed out. Please try connecting again.';
      return false;
    } catch (_) {
      lastAuthError ??= 'Could not start Discord login. Please try again.';
      return false;
    } finally {
      if (identical(_pendingAuth, pending)) {
        await _box.delete('codeVerifier');
        await _box.delete('oauthState');
        _pendingAuth = null;
      }
      if (!pending.isCompleted) pending.complete(false);
    }
  }

  void _onLink(Uri uri) {
    if (!DiscordAuth.isCallback(uri, DiscordConfig.applicationId)) return;
    unawaited(_handleRedirect(uri));
  }

  Future<void> _handleRedirect(Uri uri) async {
    // Ignore unrelated/stale links without cancelling the current login.
    final state = uri.queryParameters['state'];
    final saved = _box.get('oauthState') as String?;
    if (_handlingRedirect || state == null || saved == null || state != saved) {
      return;
    }
    _handlingRedirect = true;
    final pending = _pendingAuth;
    var ok = false;
    try {
      final error = uri.queryParameters['error'];
      if (error != null) {
        throw StateError(uri.queryParameters['error_description'] ?? error);
      }
      final code = uri.queryParameters['code'];
      if (code == null || code.isEmpty) {
        throw StateError('No authorization code received.');
      }
      final verifier = _box.get('codeVerifier') as String?;
      if (verifier == null || verifier.isEmpty) {
        throw StateError('Login expired. Please try again.');
      }
      ok = await _exchangeCode(code, verifier);
      if (!ok) {
        lastAuthError ??= 'Discord could not complete login. Please try again.';
      }
    } catch (e) {
      lastAuthError = '$e'.replaceFirst('Bad state: ', '');
    } finally {
      _handlingRedirect = false;
      if (pending != null && !pending.isCompleted) pending.complete(ok);
    }
  }

  Future<bool> _exchangeCode(String code, String verifier) async {
    try {
      final res = await _dio.post<dynamic>(
        DiscordAuth.tokenEndpoint,
        data: {
          'client_id': DiscordConfig.applicationId,
          'grant_type': 'authorization_code',
          'code': code,
          'redirect_uri': DiscordAuth.redirectUri(DiscordConfig.applicationId),
          'code_verifier': verifier,
        },
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          validateStatus: (s) => s != null && s < 500,
        ),
      );
      final d = res.data;
      if (d is! Map || d['access_token'] == null) {
        final error = d is Map ? d['error'] : null;
        lastAuthError = error == 'invalid_client'
            ? 'Discord app setup is incomplete. Enable Public Client in its OAuth2 settings.'
            : 'Discord could not complete login (HTTP ${res.statusCode}${error == null ? '' : ': $error'}).';
        return false;
      }
      await _storeSession(d, applicationId: DiscordConfig.applicationId);
      await _fetchAccount();
      _accessToken = _box.get('accessToken') as String?;
      debugPrint('[discord] oauth login stored');
      if (_canRun) unawaited(_connect());
      return true;
    } catch (e) {
      debugPrint('[discord] code exchange failed: $e');
      return false;
    }
  }

  Future<void> _storeSession(
    Map<dynamic, dynamic> d, {
    required String applicationId,
  }) async {
    await _box.put('accessToken', '${d['access_token']}');
    await _box.put('tokenApplicationId', applicationId);
    final refresh = d['refresh_token'];
    if (refresh != null && '$refresh'.isNotEmpty) {
      await _box.put('refreshToken', '$refresh');
    }
    final expiresIn = (d['expires_in'] as num?)?.toInt() ?? 0;
    await _box.put(
      'expiresAt',
      expiresIn > 0
          ? DateTime.now().millisecondsSinceEpoch + expiresIn * 1000
          : 0,
    );
  }

  /// A valid access token, refreshing first when it expires within 60s. This
  /// is what makes login survive: Discord access tokens live ~7 days, and the
  /// user never sees a re-login unless the refresh token itself dies.
  Future<String?> getValidAccessToken() async {
    var token = _accessToken ?? _box.get('accessToken') as String?;
    if (token == null || token.isEmpty) return null;
    final exp = (_box.get('expiresAt') as int?) ?? 0;
    if (exp == 0 || DateTime.now().millisecondsSinceEpoch < exp - 60000) {
      _accessToken = token;
      return token;
    }
    return _refreshNow();
  }

  /// Force a refresh (gateway invalid-session, or expiry). Null when the
  /// session is dead — the caller logs out and the settings show login again.
  Future<String?> _refreshNow() async {
    final refresh = _box.get('refreshToken') as String?;
    if (refresh == null || refresh.isEmpty) return null;
    try {
      final res = await _dio.post<dynamic>(
        DiscordAuth.tokenEndpoint,
        data: {
          'client_id': DiscordConfig.applicationId,
          'grant_type': 'refresh_token',
          'refresh_token': refresh,
        },
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          validateStatus: (s) => s != null && s < 500,
        ),
      );
      final d = res.data;
      if (d is! Map || d['access_token'] == null) return null;
      await _storeSession(d, applicationId: DiscordConfig.applicationId);
      _accessToken = _box.get('accessToken') as String?;
      debugPrint('[discord] token refreshed');
      return _accessToken;
    } catch (e) {
      debugPrint('[discord] refresh failed: $e');
      return null;
    }
  }

  Future<void> _fetchAccount() async {
    final token = _box.get('accessToken') as String?;
    if (token == null || token.isEmpty) return;
    try {
      final res = await _dio.get<dynamic>(
        DiscordAuth.meEndpoint,
        options: Options(
          headers: {'Authorization': 'Bearer $token'},
          validateStatus: (s) => s != null && s < 500,
        ),
      );
      final d = res.data;
      if (d is! Map) return;
      final id = '${d['id'] ?? ''}';
      final username = '${d['username'] ?? ''}';
      final display = '${d['global_name'] ?? d['username'] ?? ''}';
      await _box.put('userId', id);
      await _box.put('username', username);
      await _box.put('displayName', display);
      await _box.put(
        'avatarUrl',
        DiscordAuth.avatarUrl(id, d['avatar'] as String?) ?? '',
      );
    } catch (e) {
      debugPrint('[discord] profile fetch failed: $e');
    }
  }

  /// Log out: drop the session + tokens and disconnect. The account is
  /// untouched — reconnecting is one browser tap.
  Future<void> logout() async {
    await setEnabled(false);
    for (final k in const [
      'accessToken',
      'tokenApplicationId',
      'refreshToken',
      'expiresAt',
      'userId',
      'username',
      'displayName',
      'avatarUrl',
    ]) {
      await _box.delete(k);
    }
    _accessToken = null;
    lastIdentityRejection = null;
    _localRpcFallbackFor = null;
    _identityStatus = DiscordIdentityStatus.normal;
    _current = null;
    _lastWatching = null;
    _lastBrowsing = null;
    _notifyStateChanged();
    debugPrint('[discord] logged out');
  }

  // ── Lifecycle ─────────────────────────────────────────────────────────────
  void onForeground() {
    _foreground = true;
    debugPrint('[discord] foreground');
    if (_canRun) unawaited(_connect());
  }

  /// Flutter `paused` — keep the gateway. Native video surfaces trigger this
  /// for the entire playback session; clearing here made Watching vanish.
  void onPaused() {
    debugPrint('[discord] lifecycle paused — keeping gateway + presence');
  }

  /// Process is going away — flush an empty activity so the profile drops.
  void onDetached() {
    _foreground = false;
    debugPrint('[discord] detached — clearing presence + disconnect');
    unawaited(_disconnect());
  }

  // ── Presence ──────────────────────────────────────────────────────────────
  // Defaults keep the existing watching and browsing text.

  String get nameSrc => _box.get('nameSrc', defaultValue: 'title') as String;
  String get detailsSrc =>
      _box.get('detailsSrc', defaultValue: 'episode') as String;
  String get stateSrc => _box.get('stateSrc', defaultValue: 'app') as String;
  static const presenceStatuses = {'online', 'idle', 'dnd', 'invisible'};

  String get presenceStatus {
    final value = _box.get('presenceStatus', defaultValue: 'online');
    return presenceStatuses.contains(value) ? value as String : 'online';
  }

  String get largeImageSrc =>
      _box.get('largeImage', defaultValue: 'poster') as String;
  String get smallImageSrc =>
      _box.get('smallImage', defaultValue: 'logo') as String;
  bool get showPresenceButton =>
      _box.get('showButton', defaultValue: true) as bool;
  String get presenceButtonLabel =>
      _box.get('buttonLabel', defaultValue: '') as String;
  bool get showWhenPaused => _box.get('showPaused', defaultValue: true) as bool;
  bool get browsingShowsTitle =>
      _box.get('browsingTitle', defaultValue: true) as bool;

  Future<void> setPresencePref(String key, Object value) async {
    if (key == 'presenceStatus' && !presenceStatuses.contains(value)) {
      throw ArgumentError.value(value, key, 'Unknown Discord status');
    }
    await _box.put(key, value);
    if (key == 'presenceStatus' && _canRun) _queuePresenceSend();
  }

  String _spoofKey([String kind = 'service']) {
    final profileId = sl.isRegistered<ViewerProfileStore>()
        ? sl<ViewerProfileStore>().dataProfileId
        : kDefaultProfileId;
    final accountSuffix = userId.isNotEmpty
        ? userId
        : (username.isNotEmpty ? username : '');
    final baseKey = accountSuffix.isEmpty
        ? 'spoof_$kind'
        : 'spoof_$kind:$accountSuffix';
    return profileScopedKey(profileId, baseKey);
  }

  /// Master ON/OFF toggle for service identity switching.
  bool get spoofEnabled {
    if (!supportsProfileIdentitySwitching) return false;
    final stored = _box.get(_spoofKey('enabled'));
    if (stored is bool) return stored;
    // Back-compat: if a prior build saved a legacy single key, treat it as on.
    return SpoofService.fromKey(_box.get(_spoofKey('service')) as String?) !=
        null;
  }

  /// Selected spoof profile, preserved even when spoofing is toggled OFF.
  SpoofService get selectedSpoofProfile {
    final raw =
        (_box.get(_spoofKey('profile')) ?? _box.get(_spoofKey('service')))
            as String?;
    return SpoofService.fromKey(raw) ?? SpoofService.crunchyroll;
  }

  /// Application ID that issued the current OAuth session token.
  /// Never reuse this token with a different application ID.
  String get tokenApplicationId {
    if (!loggedIn) return '';
    if (!Hive.isBoxOpen(boxName)) return DiscordConfig.applicationId;
    final stored = _box.get('tokenApplicationId') as String?;
    return (stored != null && stored.isNotEmpty)
        ? stored
        : DiscordConfig.applicationId;
  }

  /// Target Application ID for the selected profile, or the build App ID.
  String get requestedApplicationId =>
      spoofService?.referenceAppId ?? DiscordConfig.applicationId;

  /// Whether [profile] has an OAuth session issued for its own App ID.
  bool isProfileIdentityAuthorized(SpoofService profile) =>
      loggedIn &&
      profile.supportsDedicatedOAuth &&
      tokenApplicationId == profile.referenceAppId;

  /// Current real Application ID status for the active connection.
  DiscordIdentityStatus get identityStatus =>
      spoofService == null ? DiscordIdentityStatus.normal : _identityStatus;

  /// True when local RPC failed/was rejected and presence fell back to
  /// showing the selected service's name and logo over the authorized App ID.
  bool get isUsingDisplayFallback =>
      spoofService != null &&
      _localRpcFallbackFor == spoofService &&
      !isSpoofIdentityApplied;

  /// Actual Application ID running on the active RPC/Gateway transport.
  String get activeApplicationId {
    final service = spoofService;
    if (service == null) {
      return tokenApplicationId.isNotEmpty
          ? tokenApplicationId
          : DiscordConfig.applicationId;
    }
    if (_identityStatus == DiscordIdentityStatus.active &&
        _gateway?.applicationId == service.referenceAppId) {
      return service.referenceAppId;
    }
    if (isUsingDisplayFallback && _gateway != null) {
      return _gateway!.applicationId;
    }
    return '';
  }

  /// True only when Discord confirmed the selected third-party Application ID
  /// connection (real header icon), never from changing activity name/artwork.
  bool get isSpoofIdentityApplied {
    final service = spoofService;
    return service != null &&
        _identityStatus == DiscordIdentityStatus.active &&
        _gateway?.applicationId == service.referenceAppId;
  }

  /// Exact authorization/protocol limitation when a service profile cannot
  /// switch or was rejected by Discord / local RPC.
  String? get identityLimitationReason {
    final service = spoofService;
    if (service == null) return null;
    if (lastIdentityRejection != null) {
      if (isUsingDisplayFallback) {
        return 'Local RPC rejected ${service.label} (${service.referenceAppId}): '
            '$lastIdentityRejection. Showing ${service.label} name and artwork '
            'over App ID $tokenApplicationId (header icon unchanged).';
      }
      return lastIdentityRejection;
    }
    return switch (_identityStatus) {
      DiscordIdentityStatus.active => null,
      DiscordIdentityStatus.connecting =>
        'Connecting App ID ${service.referenceAppId} (${service.label}) via '
            'local Discord RPC without reusing OAuth tokens.',
      DiscordIdentityStatus.normal => null,
      DiscordIdentityStatus.rejected || DiscordIdentityStatus.unavailable =>
        'Unable to switch header icon to ${service.label} '
            '(${service.referenceAppId}): third-party OAuth is unavailable and '
            'local Discord RPC was rejected or unavailable.',
    };
  }

  void _notifyStateChanged() {
    stateVersion.value++;
  }

  /// Effective active spoof service (null when OFF or switching unsupported).
  SpoofService? get spoofService =>
      spoofEnabled ? selectedSpoofProfile : null;

  /// Toggles spoofing ON/OFF without discarding the remembered profile.
  Future<void> setSpoofEnabled(bool enabled) async {
    if (!supportsProfileIdentitySwitching) return;
    _localRpcFallbackFor = null;
    await _box.put(_spoofKey('enabled'), enabled);
    if (!enabled) {
      await _box.delete(_spoofKey('service'));
    } else {
      await _box.put(_spoofKey('profile'), selectedSpoofProfile.name);
    }
    await _syncTransportAndRepush();
  }

  /// Selects Netflix or Crunchyroll and updates Discord immediately when ON.
  Future<void> setSelectedSpoofProfile(SpoofService profile) async {
    if (!supportsProfileIdentitySwitching) return;
    _localRpcFallbackFor = null;
    await _box.put(_spoofKey('profile'), profile.name);
    if (spoofEnabled) {
      await _syncTransportAndRepush();
    }
  }

  /// Convenience setter: non-null selects [service] and turns spoofing ON;
  /// null turns spoofing OFF while keeping the selected profile saved.
  Future<void> setSpoofService(SpoofService? service) async {
    if (!supportsProfileIdentitySwitching) return;
    if (service == null) {
      await setSpoofEnabled(false);
    } else {
      _localRpcFallbackFor = null;
      await _box.put(_spoofKey('profile'), service.name);
      await _box.put(_spoofKey('enabled'), true);
      await _syncTransportAndRepush();
    }
  }

  Future<void> _syncTransportAndRepush() async {
    await _repushActivePresence(reconnectIfNeeded: true);
    _notifyStateChanged();
  }

  Future<void> _repushActivePresence({bool reconnectIfNeeded = false}) async {
    if (!_allowed) return;
    if (reconnectIfNeeded && _gateway != null) {
      final service = spoofService;
      if (service == null) {
        lastIdentityRejection = null;
        _identityStatus = DiscordIdentityStatus.normal;
        final oauthAppId = tokenApplicationId.isNotEmpty
            ? tokenApplicationId
            : DiscordConfig.applicationId;
        if (_gateway!.applicationId != oauthAppId) {
          await _connect(forceReplace: true);
        }
      } else if (_localRpcFallbackFor != service &&
          _gateway!.applicationId != service.referenceAppId) {
        await _connect(forceReplace: true);
      }
    }
    if (_lastWatching != null) {
      await _repushLastWatching(immediate: true);
    } else if (_lastBrowsing != null) {
      await _repushLastBrowsing(immediate: true);
    }
  }

  Future<void> _repushLastBrowsing({bool immediate = false}) async {
    final b = _lastBrowsing;
    if (b == null || !_allowed) return;
    await setBrowsing(
      title: b.title,
      posterUrl: b.posterUrl,
      immediate: immediate,
    );
  }

  Future<void> _repushLastWatching({bool immediate = false}) async {
    final w = _lastWatching;
    if (w == null || !_allowed) return;
    var pos = w.position;
    if (w.playing) {
      final elapsed = DateTime.now().difference(w.updatedAt);
      if (elapsed > Duration.zero) {
        pos = pos + elapsed;
        if (w.duration > Duration.zero && pos > w.duration) {
          pos = w.duration;
        }
      }
    }
    await _applyWatching(
      title: w.title,
      episodeLabel: w.episodeLabel,
      posterUrl: w.posterUrl,
      position: pos,
      duration: w.duration,
      playing: w.playing,
      openUrl: w.openUrl,
      immediate: immediate,
    );
  }

  Future<void> setWatching({
    required String title,
    String? episodeLabel,
    String? posterUrl,
    Duration position = Duration.zero,
    Duration duration = Duration.zero,
    bool playing = true,
    // https open link for the "Open in Zangetsu" button (ShareLink.watchUrl).
    // Null omits the button — same payload as before.
    String? openUrl,
  }) async {
    if (!_allowed) {
      return;
    }
    if (!playing && !showWhenPaused) {
      clear();
      return;
    }
    _lastBrowsing = null;
    _lastWatching = (
      title: title,
      episodeLabel: episodeLabel,
      posterUrl: posterUrl,
      position: position,
      duration: duration,
      playing: playing,
      openUrl: openUrl,
      updatedAt: DateTime.now(),
    );
    await _applyWatching(
      title: title,
      episodeLabel: episodeLabel,
      posterUrl: posterUrl,
      position: position,
      duration: duration,
      playing: playing,
      openUrl: openUrl,
    );
  }

  Future<void> _applyWatching({
    required String title,
    String? episodeLabel,
    String? posterUrl,
    required Duration position,
    required Duration duration,
    required bool playing,
    String? openUrl,
    bool immediate = false,
  }) async {
    _cancelScheduledClear();
    final revision = ++_presenceRevision;
    final ts = discordPlaybackTimestamps(
      position: position,
      duration: duration,
      playing: playing,
    );
    final useSdk = supportsNativeDiscordPresence;
    final service = supportsProfileIdentitySwitching ? spoofService : null;
    final cleanProfileMode = useSdk || service != null;
    final large = (service != null)
        ? service.logoUrl
        : await _resolveLarge(posterUrl);
    final logo = cleanProfileMode ? null : await _appLogoKey();
    if (revision != _presenceRevision || !_allowed) return;
    if (cleanProfileMode) {
      if (service != null) {
        _current = DiscordActivity(
          name: service.label,
          type: 3, // Watching
          details: title,
          state: (episodeLabel != null && episodeLabel.isNotEmpty)
              ? episodeLabel
              : null,
          largeImage: large,
          largeText: title,
          smallImage: null,
          smallText: null,
          startMs: ts.startMs,
          endMs: ts.endMs,
          buttons: const [],
        );
      } else {
        final details = (episodeLabel == null && detailsSrc == 'episode')
            ? null
            : discordSourceLine(
                detailsSrc,
                title: title,
                episode: episodeLabel,
                appText: DiscordConfig.appName,
              );
        final state = stateSrc == 'app'
            ? null
            : discordSourceLine(
                stateSrc,
                title: title,
                episode: episodeLabel,
                appText: '',
              );
        _current = DiscordActivity(
          name: discordSourceLine(
            nameSrc,
            title: title,
            episode: episodeLabel,
            appText: DiscordConfig.appName,
          ),
          type: 3, // Watching
          details: details,
          state: (state != null && state.isNotEmpty) ? state : null,
          largeImage: large,
          largeText: title,
          smallImage: null,
          smallText: null,
          startMs: ts.startMs,
          endMs: ts.endMs,
          buttons: const [],
        );
      }
    } else {
      final details = (episodeLabel == null && detailsSrc == 'episode')
          ? null
          : discordSourceLine(
              detailsSrc,
              title: title,
              episode: episodeLabel,
              appText: DiscordConfig.appName,
            );
      var buttonLabel = presenceButtonLabel;
      if (buttonLabel.isEmpty) buttonLabel = 'Open in Zangetsu';
      _current = DiscordActivity(
        name: discordSourceLine(
          nameSrc,
          title: title,
          episode: episodeLabel,
          appText: DiscordConfig.appName,
        ),
        type: 3, // Watching
        details: details,
        state: discordSourceLine(
          stateSrc,
          title: title,
          episode: episodeLabel,
          appText: 'on ${DiscordConfig.appName}',
        ),
        largeImage: large,
        largeText: title,
        smallImage: smallImageSrc == 'logo' && large != null ? logo : null,
        smallText: 'Watching on ${DiscordConfig.appName}',
        startMs: ts.startMs,
        endMs: ts.endMs,
        buttons: showPresenceButton && openUrl != null
            ? [(label: buttonLabel, url: openUrl)]
            : const [],
      );
    }
    debugPrint(
      '[discord] setWatching "$title" ${episodeLabel ?? ''} '
      'service=${service?.label ?? 'off'} '
      'playing=$playing pos=${position.inSeconds}s dur=${duration.inSeconds}s '
      'bar=${ts.startMs != null && ts.endMs != null}'
      '${duration <= Duration.zero ? " (end=null until duration known)" : ""} '
      'openUrl=${openUrl != null} '
      'gateway=${_gateway != null} readySend=$_canRun',
    );
    if (_canRun) {
      if (immediate) {
        _presenceSendTimer?.cancel();
        _presenceSendTimer = null;
        _gateway?.setPresence(_current, status: presenceStatus);
      } else {
        _queuePresenceSend();
      }
    } else {
      debugPrint('[discord] setWatching held, not sent ($_skipReason)');
    }
  }

  Future<void> setBrowsing({
    String? title,
    String? posterUrl,
    bool immediate = false,
  }) async {
    if (!_allowed) {
      debugPrint('[discord] setBrowsing skipped ($_skipReason)');
      return;
    }
    _lastWatching = null;
    _lastBrowsing = (title: title, posterUrl: posterUrl);
    _cancelScheduledClear();
    final revision = ++_presenceRevision;
    final large = await _resolveLarge(posterUrl);
    final useSdk = supportsNativeDiscordPresence;
    final service = supportsProfileIdentitySwitching ? spoofService : null;
    final cleanProfileMode = useSdk || service != null;
    final logo = cleanProfileMode ? null : await _appLogoKey();
    if (revision != _presenceRevision || !_allowed) return;
    final effectiveLarge = large ?? service?.logoUrl;
    final activityName =
        service?.label ??
        (cleanProfileMode ? 'Streaming' : DiscordConfig.appName);
    _current = DiscordActivity(
      name: activityName,
      type: 0,
      details: (browsingShowsTitle && title != null)
          ? 'Reading $title'
          : 'Browsing',
      largeImage: effectiveLarge,
      largeText: title ?? activityName,
      smallImage: !cleanProfileMode && smallImageSrc == 'logo' && large != null
          ? logo
          : null,
    );
    debugPrint(
      '[discord] setBrowsing ${title ?? "(app)"} service=${service?.label ?? "off"} '
      'image=${_current!.largeImage} gateway=${_gateway != null} send=$_canRun',
    );
    if (_canRun) {
      if (immediate) {
        _presenceSendTimer?.cancel();
        _presenceSendTimer = null;
        _gateway?.setPresence(_current, status: presenceStatus);
      } else {
        _queuePresenceSend();
      }
    } else {
      debugPrint('[discord] setBrowsing held, not sent ($_skipReason)');
    }
  }

  /// Discord drops status updates that arrive too close together. A Watching
  /// line with no duration (end=null) followed ~1s later by the real bar would
  /// leave the profile stuck without a progress bar.
  void _queuePresenceSend() {
    _presenceSendTimer?.cancel();
    _presenceSendTimer = Timer(const Duration(milliseconds: 400), () {
      if (_canRun) _gateway?.setPresence(_current, status: presenceStatus);
    });
  }

  /// Drop the current activity. [delay] is for player teardown: Android
  /// disposes the player on `paused`, then immediately rebuilds it — a new
  /// [setWatching] cancels the timer so Watching survives. A real exit
  /// (no follow-up presence) still clears after the delay.
  void clear({Duration delay = Duration.zero}) {
    _presenceRevision++;
    _lastWatching = null;
    _lastBrowsing = null;
    _clearTimer?.cancel();
    if (delay <= Duration.zero) {
      _applyClear();
      return;
    }
    debugPrint('[discord] clear scheduled in ${delay.inMilliseconds}ms');
    _clearTimer = Timer(delay, _applyClear);
  }

  void _cancelScheduledClear() {
    if (_clearTimer == null) return;
    debugPrint('[discord] clear cancelled (new presence)');
    _clearTimer!.cancel();
    _clearTimer = null;
  }

  void _applyClear() {
    _clearTimer = null;
    _presenceSendTimer?.cancel();
    _presenceSendTimer = null;
    debugPrint('[discord] clear presence gateway=${_gateway != null}');
    _current = null;
    _lastWatching = null;
    _lastBrowsing = null;
    _gateway?.setPresence(null, status: presenceStatus);
  }

  // ── Internals ───────────────────────────────────────────────────────────
  Future<void> _connect({bool forceReplace = false}) async {
    final service = spoofService;
    final targetAppId = requestedApplicationId;
    if (_gateway != null && !forceReplace && _gateway!.applicationId == targetAppId) {
      debugPrint(
        '[discord] already connected — re-push current=${_current?.name}',
      );
      _presenceSendTimer?.cancel();
      _gateway!.setPresence(_current, status: presenceStatus);
      return;
    }
    // Third-party profile selected without per-app OAuth: try that profile's
    // Application ID via tokenless local RPC first (never reuse Zangetsu's token).
    if (service != null &&
        !isProfileIdentityAuthorized(service) &&
        _localRpcFallbackFor != service) {
      final oldGateway = _gateway;
      lastIdentityRejection = null;
      _identityStatus = DiscordIdentityStatus.connecting;
      _notifyStateChanged();
      debugPrint(
        '[discord] connecting profile local RPC appId=${service.referenceAppId} '
        '(${service.label})',
      );
      final DiscordGateway nextGateway = supportsNativeDiscordPresence
          ? DiscordSdkGateway(
              null,
              applicationId: service.referenceAppId,
              onPublished: () {
                if (spoofService != service || _localRpcFallbackFor == service) {
                  return;
                }
                lastIdentityRejection = null;
                _identityStatus = DiscordIdentityStatus.active;
                _notifyStateChanged();
              },
              onRejected: (reason) => _handleIdentityRejected(service, reason),
            )
          : DiscordDesktopIpcGateway(
              applicationId: service.referenceAppId,
              ipcPathsOverride: debugDesktopIpcPaths,
              socketConnectorOverride: debugDesktopIpcSocketConnector,
              onReady: () {
                if (spoofService != service || _localRpcFallbackFor == service) {
                  return;
                }
                lastIdentityRejection = null;
                _identityStatus = DiscordIdentityStatus.active;
                _notifyStateChanged();
              },
              onRejected: (reason) => _handleIdentityRejected(service, reason),
            );
      _gateway = nextGateway..connect();
      _gateway!.setPresence(_current, status: presenceStatus);
      if (oldGateway != null) {
        unawaited(oldGateway.clearThenClose());
      }
      return;
    }

    final token = await getValidAccessToken();
    if (token == null || token.isEmpty) {
      debugPrint('[discord] connect skipped (no valid token)');
      return;
    }
    final appId = (service != null && isProfileIdentityAuthorized(service))
        ? service.referenceAppId
        : (tokenApplicationId.isNotEmpty
              ? tokenApplicationId
              : DiscordConfig.applicationId);
    if (service == null) {
      lastIdentityRejection = null;
      _identityStatus = DiscordIdentityStatus.normal;
    }
    _notifyStateChanged();
    await _connectOAuthGateway(token, applicationId: appId);
  }

  Future<void> _connectOAuthGateway(
    String token, {
    required String applicationId,
  }) async {
    final oldGateway = _gateway;
    debugPrint(
      '[discord] connecting OAuth gateway appId=$applicationId '
      'tokenAppId=$tokenApplicationId requested=$requestedApplicationId',
    );
    _gateway =
        (supportsNativeDiscordPresence
              ? DiscordSdkGateway(
                  token,
                  applicationId: applicationId,
                  onAuthFailure: _onAuthFailure,
                  onPublished: () {
                    final s = spoofService;
                    if (s != null && isProfileIdentityAuthorized(s)) {
                      _identityStatus = DiscordIdentityStatus.active;
                      _notifyStateChanged();
                    }
                  },
                  onRejected: (reason) {
                    if (spoofService == null) {
                      lastIdentityRejection = reason;
                      _identityStatus = DiscordIdentityStatus.rejected;
                      _notifyStateChanged();
                    }
                  },
                )
              : DiscordGateway(
                  'Bearer $token',
                  applicationId: applicationId,
                  onAuthFailure: _onAuthFailure,
                ))
          ..connect();
    _gateway!.setPresence(_current, status: presenceStatus);
    if (oldGateway != null) {
      unawaited(oldGateway.clearThenClose());
    }
  }

  Future<void> _fallbackToAuthorizedOAuth(SpoofService service) async {
    if (!_canRun || spoofService != service || _localRpcFallbackFor == service) {
      return;
    }
    _localRpcFallbackFor = service;
    _notifyStateChanged();
    final token = await getValidAccessToken();
    if (!_canRun || spoofService != service || token == null || token.isEmpty) {
      return;
    }
    final fallbackAppId = tokenApplicationId.isNotEmpty
        ? tokenApplicationId
        : DiscordConfig.applicationId;
    await _connectOAuthGateway(token, applicationId: fallbackAppId);
  }

  /// Gateway rejected the session (op 9): refresh once and resume on the same
  /// socket; a dead refresh token means logout and the settings show login.
  Future<void> _onAuthFailure() async {
    debugPrint('[discord] session rejected — refreshing');
    final token = await _refreshNow();
    if (token == null || token.isEmpty) {
      debugPrint('[discord] refresh dead — logging out');
      await logout();
      return;
    }
    _gateway?.updateToken('Bearer $token');
  }

  void _handleIdentityRejected(SpoofService service, String reason) {
    if (spoofService != service || _localRpcFallbackFor == service) return;
    lastIdentityRejection = reason;
    final lower = reason.toLowerCase();
    _identityStatus =
        lower.contains('unavailable') ||
            lower.contains('no running discord') ||
            lower.contains('not installed') ||
            lower.contains('not implemented')
        ? DiscordIdentityStatus.unavailable
        : DiscordIdentityStatus.rejected;
    unawaited(_fallbackToAuthorizedOAuth(service));
  }

  Future<void> _disconnect() async {
    _presenceRevision++;
    _lastWatching = null;
    _lastBrowsing = null;
    _localRpcFallbackFor = null;
    lastIdentityRejection = null;
    _identityStatus = DiscordIdentityStatus.normal;
    _notifyStateChanged();
    final g = _gateway;
    _gateway = null;
    if (g == null) return;
    _cancelScheduledClear();
    _presenceSendTimer?.cancel();
    _presenceSendTimer = null;
    debugPrint('[discord] disconnect (flush clear first)');
    await g.clearThenClose();
  }

  /// Large image per the user's choice: the poster via external-assets, the
  /// app logo, or nothing. Unconfigured values fall back to the old behavior
  /// (poster, else logo) so an update never blanks existing presence.
  Future<String?> _resolveLarge(String? posterUrl) async {
    final src = largeImageSrc;
    if (src == 'off') return null;
    if (src == 'logo' || posterUrl == null) return _appLogoKey();
    return await _externalAsset(posterUrl) ?? await _appLogoKey();
  }

  /// App logo as a Discord-displayable image key (proxied URL, not the
  /// named `logo` portal asset — that one isn't uploaded, so Discord shows ?).
  Future<String> _appLogoKey() async {
    final key = await _externalAsset(DiscordConfig.appLogoUrl);
    return key ?? DiscordConfig.appLogoUrl;
  }

  /// Convert a poster URL into a Discord-displayable `mp:external/...` key via
  /// the external-assets API (so the real cover shows). Cached per URL.
  Future<String?> _externalAsset(String url) async {
    // The native SDK resolves artwork URLs itself.
    if (supportsNativeDiscordPresence) return url;
    final cached = _assetCache[url];
    if (cached != null) return cached;
    final token = await getValidAccessToken();
    if (token == null || token.isEmpty || !DiscordConfig.configured) {
      return null;
    }
    try {
      final r = await _dio.post<dynamic>(
        '${DiscordConfig.api}/applications/${DiscordConfig.applicationId}/external-assets',
        data: {
          'urls': [url],
        },
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final list = r.data as List<dynamic>;
      final path = (list.first as Map)['external_asset_path'] as String;
      final key = 'mp:$path';
      _assetCache[url] = key;
      return key;
    } catch (e) {
      debugPrint('[discord] external asset failed: $e');
      return null; // fall back to the app logo
    }
  }
}
