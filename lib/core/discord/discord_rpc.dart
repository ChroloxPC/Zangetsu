import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/hive/safe_box.dart';

import '../models/provider_info.dart';
import '../privacy/incognito_mode.dart';
import 'discord_config.dart';
import 'discord_gateway.dart';
import 'discord_platform_spoofer.dart';
import 'discord_presence.dart';
import 'premid_presence.dart';
import 'roxy_rpc.dart';

/// Orchestrates PreMiD + Roxy+ Discord Rich Presence and Multi-Platform Device
/// Spoofing over the Discord User Gateway (`v10`, Kizzy-style Identify).
///
/// Replaces Zangetsu's OAuth2/native-SDK RPC completely:
/// - **Anime** -> PreMiD Crunchyroll spoof
/// - **Movie / TV** -> PreMiD Netflix spoof
/// - **Manga / Novel** -> PreMiD `📖` Reading spoof
/// - **Other RPC features (from Roxy+)** -> Custom RPC (all 5 types, buttons,
///   progress bar, streaming URL), Game Spoofing (9 presets + PS5 platform),
///   App/PS5 Spoofing, and Custom Status + Emoji (`type: 4`).
class DiscordRpc extends ChangeNotifier {
  DiscordRpc(
    this._dio, {
    DiscordPlatformSpoofer? platformSpoofer,
    DiscordWebSocketFactory? webSocketFactory,
  }) : platformSpoofer = platformSpoofer ?? DiscordPlatformSpoofer(),
       _wsFactory = webSocketFactory {
    this.platformSpoofer.attachActivitiesProvider(_currentSerializedActivities);
  }

  final Dio _dio;
  final DiscordPlatformSpoofer platformSpoofer;
  final DiscordWebSocketFactory? _wsFactory;

  static const String boxName = 'discord';

  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) await openBoxSafely(boxName);
  }

  Box? get _maybeBox => Hive.isBoxOpen(boxName) ? Hive.box(boxName) : null;

  String? lastAuthError;

  DiscordGateway? _gateway;
  bool _enabled = false;
  bool _foreground = true;
  DiscordActivity? _mediaActivity;
  DiscordActivity? _effectiveActivity;
  int _presenceRevision = 0;
  int? _readingSessionStartMs;
  String? _readingSessionKey;
  int? _roxyGameStartMs;
  String? _roxySelectedGameKey;
  final Map<String, String> _assetCache = {}; // "appId|url" -> "mp:..."
  final Set<String> _failedAssets = {}; // "appId|url" that returned an error
  Timer? _clearTimer;
  Timer? _presenceSendTimer;

  static const Duration playerExitClearDelay = Duration(seconds: 2);

  bool get enabled => _enabled;
  bool get loggedIn => platformSpoofer.hasUserToken;

  String get username =>
      _maybeBox?.get('username', defaultValue: '') as String? ?? '';
  String get displayName =>
      _maybeBox?.get('displayName', defaultValue: '') as String? ?? '';
  String get avatarUrl =>
      _maybeBox?.get('avatarUrl', defaultValue: '') as String? ?? '';

  DiscordGatewayState get gatewayState =>
      _gateway?.state ?? DiscordGatewayState.disconnected;
  String? get gatewayError => _gateway?.lastError;
  DiscordActivity? get currentActivity => _effectiveActivity;

  bool get _allowed => _enabled && loggedIn && !IncognitoMode.on;
  bool get _canRun => _allowed;

  String get _skipReason {
    if (!loggedIn) return 'no user token';
    if (!_enabled) return 'activity sharing off';
    if (IncognitoMode.on) return 'incognito';
    return 'ok';
  }

  /// Restore persisted token + settings and start Gateway / Spoofer if active.
  Future<void> start() async {
    _enabled = _maybeBox?.get('enabled', defaultValue: true) as bool? ?? true;
    await platformSpoofer.init(
      status: presenceStatus,
      incognito: IncognitoMode.on,
    );
    IncognitoMode.notifier.addListener(_onIncognitoChanged);
    debugPrint(
      '[discord] start enabled=$_enabled loggedIn=$loggedIn '
      'incognito=${IncognitoMode.on} foreground=$_foreground → $_skipReason',
    );
    if (_canRun) {
      await _applyIdleOrMedia();
      unawaited(_connect());
    }
  }

  void _onIncognitoChanged() {
    debugPrint('[discord] incognito=${IncognitoMode.on}');
    unawaited(platformSpoofer.setIncognito(IncognitoMode.on));
    if (_canRun) {
      unawaited(_connect());
    } else {
      unawaited(_disconnect());
    }
    notifyListeners();
  }

  Future<void> setEnabled(bool value) async {
    _enabled = value;
    await _maybeBox?.put('enabled', value);
    debugPrint('[discord] setEnabled $value');
    if (_canRun) {
      await _applyIdleOrMedia();
      unawaited(_connect());
    } else {
      if (!value) {
        _mediaActivity = null;
        _effectiveActivity = null;
      }
      unawaited(_disconnect());
    }
    notifyListeners();
  }

  // ── User Token Authentication ────────────────────────────────────────────

  /// Sanitizes user-pasted token strings (strips whitespace and surrounding quotes).
  static String cleanUserToken(String rawToken) {
    var token = rawToken.trim();
    while (token.length >= 2 &&
        ((token.startsWith('"') && token.endsWith('"')) ||
            (token.startsWith("'") && token.endsWith("'")))) {
      token = token.substring(1, token.length - 1).trim();
    }
    return token;
  }

  /// Validates [rawToken] directly through the Discord Gateway (`v10` Kizzy
  /// `IDENTIFY` -> `READY`), avoiding bare `/users/@me` REST hits that cause
  /// Discord to flag & reset tokens on mobile connections. Persists the token
  /// in Android Keystore via [DiscordTokenStore] once `READY` succeeds.
  Future<bool> connectWithToken(
    String rawToken, {
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final token = cleanUserToken(rawToken);
    if (token.isEmpty) {
      lastAuthError = 'Please enter your Discord token.';
      notifyListeners();
      return false;
    }
    if (token.toLowerCase().startsWith('bot ')) {
      lastAuthError =
          'Please enter your personal Discord user token, not a Bot token.';
      notifyListeners();
      return false;
    }
    if (RegExp(r'\s').hasMatch(token)) {
      lastAuthError =
          'Invalid token format (contains spaces or line breaks).';
      notifyListeners();
      return false;
    }

    lastAuthError = null;
    await _disconnect();

    final authCompleter = Completer<DiscordReadyUser?>();
    DiscordReadyUser? capturedUser;

    void finishAuth(DiscordReadyUser? user) {
      if (!authCompleter.isCompleted) {
        authCompleter.complete(user);
      }
    }

    debugPrint('[discord] verifying token over v10 user gateway');
    final gw = DiscordGateway(
      token,
      capabilities: 65,
      webSocketFactory: _wsFactory,
      onReadyUser: (user) {
        capturedUser = user;
        unawaited(_storeReadyUser(user));
        finishAuth(user);
      },
      onStateChanged: (state, {username, error}) {
        if (state == DiscordGatewayState.ready) {
          final fallback = DiscordReadyUser(
            id: capturedUser?.id ?? '',
            username: username ?? capturedUser?.username ?? '',
            displayName: capturedUser?.displayName ?? username ?? '',
            avatarHash: capturedUser?.avatarHash,
          );
          if (capturedUser == null && (username?.isNotEmpty ?? false)) {
            unawaited(_maybeBox?.put('username', username));
          }
          finishAuth(capturedUser ?? fallback);
        } else if (state == DiscordGatewayState.authFailed) {
          lastAuthError =
              error ??
              'Discord rejected the token (Authentication failed).';
          finishAuth(null);
        } else if (state == DiscordGatewayState.error &&
            !authCompleter.isCompleted) {
          lastAuthError = error ?? 'Could not reach Discord Gateway.';
          finishAuth(null);
        }
        notifyListeners();
      },
      onAuthFailure: () async {
        lastAuthError ??=
            'Discord rejected the user token. Please check and re-enter it.';
        finishAuth(null);
        notifyListeners();
      },
    );

    _gateway = gw;
    gw.connect();

    DiscordReadyUser? readyUser;
    try {
      readyUser = await authCompleter.future.timeout(timeout);
    } on TimeoutException {
      lastAuthError ??=
          'Timed out waiting for Discord Gateway response. Check your internet connection.';
      readyUser = null;
    }

    if (readyUser == null) {
      if (identical(_gateway, gw)) {
        _gateway = null;
      }
      await gw.close();
      notifyListeners();
      return false;
    }

    _enabled = true;
    await _storeReadyUser(readyUser);
    await _maybeBox?.put('enabled', true);
    await platformSpoofer.setUserToken(token);
    if (_canRun && identical(_gateway, gw)) {
      await _applyIdleOrMedia();
      gw.setPresence(
        _effectiveActivity,
        status: presenceStatus,
        extraActivities: _extraActivities(),
      );
    }
    notifyListeners();
    return true;
  }

  Future<void> _storeReadyUser(DiscordReadyUser user) async {
    if (user.username.isNotEmpty) {
      await _maybeBox?.put('username', user.username);
    }
    if (user.displayName.isNotEmpty) {
      await _maybeBox?.put('displayName', user.displayName);
    }
    final avatar = DiscordConfig.avatarUrl(user.id, user.avatarHash);
    if (avatar != null) {
      await _maybeBox?.put('avatarUrl', avatar);
    }
  }

  /// Signs out: clears the stored token, stops Gateway & Device Spoofer.
  Future<void> logout() async {
    await setEnabled(false);
    await platformSpoofer.clearUserToken();
    for (final k in const ['username', 'displayName', 'avatarUrl']) {
      await _maybeBox?.delete(k);
    }
    _mediaActivity = null;
    _effectiveActivity = null;
    _assetCache.clear();
    _failedAssets.clear();
    lastAuthError = null;
    await _disconnect();
    notifyListeners();
  }

  // ── Lifecycle ─────────────────────────────────────────────────────────────
  void onForeground() {
    _foreground = true;
    debugPrint('[discord] foreground');
    if (_canRun) unawaited(_connect());
    unawaited(platformSpoofer.setSuspended(false));
  }

  void onPaused() {
    debugPrint('[discord] lifecycle paused — keeping gateway + presence');
  }

  void onDetached() {
    _foreground = false;
    debugPrint('[discord] detached — clearing presence + disconnect');
    unawaited(_disconnect());
    unawaited(platformSpoofer.setSuspended(true));
  }

  // ── Shared & PreMiD & Roxy+ Preferences ───────────────────────────────────
  static const presenceStatuses = {'online', 'idle', 'dnd', 'invisible'};

  String get presenceStatus {
    final value = _maybeBox?.get('presenceStatus', defaultValue: 'online');
    return presenceStatuses.contains(value) ? value as String : 'online';
  }

  bool get showPresenceButton =>
      _maybeBox?.get('showButton', defaultValue: true) as bool? ?? true;
  String get presenceButtonLabel =>
      _maybeBox?.get('buttonLabel', defaultValue: '') as String? ?? '';
  bool get showWhenPaused =>
      _maybeBox?.get('showPaused', defaultValue: true) as bool? ?? true;
  bool get browsingShowsTitle =>
      _maybeBox?.get('browsingTitle', defaultValue: true) as bool? ?? true;

  bool get premidEnabled =>
      _maybeBox?.get('premidEnabled', defaultValue: true) as bool? ?? true;

  PreMiDConfig get premidConfig {
    final b = _maybeBox;
    return PreMiDConfig(
      enabled: premidEnabled,
      animeCrunchyrollSpoof:
          b?.get('premidAnimeCrunchyroll', defaultValue: true) as bool? ?? true,
      movieNetflixSpoof:
          b?.get('premidMovieNetflix', defaultValue: true) as bool? ?? true,
      readingSpoof:
          b?.get('premidReadingSpoof', defaultValue: true) as bool? ?? true,
      readingEmoji:
          b?.get('premidReadingEmoji', defaultValue: '📖') as String? ?? '📖',
      privacyMode:
          b?.get('premidPrivacyMode', defaultValue: false) as bool? ?? false,
      titleAsPresence:
          b?.get('premidTitleAsPresence', defaultValue: true) as bool? ?? true,
      showBrowsingActivity: browsingShowsTitle,
      showCover: b?.get('premidShowCover', defaultValue: true) as bool? ?? true,
      showTimestamps:
          b?.get('premidShowTimestamps', defaultValue: true) as bool? ?? true,
      showSmallImages:
          b?.get('premidShowSmallImages', defaultValue: true) as bool? ?? true,
      showWhenPaused: showWhenPaused,
      netflixShowMovies:
          b?.get('premidNetflixShowMovies', defaultValue: true) as bool? ??
          true,
      netflixShowSeries:
          b?.get('premidNetflixShowSeries', defaultValue: true) as bool? ??
          true,
      netflixLogoType:
          (b?.get('premidNetflixLogoType', defaultValue: 1) as num?)?.toInt() ??
          1,
      statusDisplayType:
          (b?.get('premidStatusDisplayType', defaultValue: 0) as num?)
              ?.toInt() ??
          0,
      showButton: showPresenceButton,
      buttonLabel: presenceButtonLabel,
    );
  }

  RoxyRpcConfig get roxyConfig {
    final b = _maybeBox;
    final selectedGameKey =
        b?.get('roxySelectedGame', defaultValue: 'minecraft') as String? ??
        'minecraft';
    return RoxyRpcConfig(
      customRpcEnabled:
          b?.get('roxyCustomRpcEnabled', defaultValue: false) as bool? ?? false,
      overrideMediaPresence:
          b?.get('roxyOverrideMedia', defaultValue: false) as bool? ?? false,
      type: RoxyActivityType.fromKey(
        b?.get('roxyType', defaultValue: 'PLAYING') as String? ?? 'PLAYING',
      ),
      name: b?.get('roxyName', defaultValue: 'PreMiD') as String? ?? 'PreMiD',
      applicationId:
          b?.get('roxyAppId', defaultValue: '') as String? ?? '',
      details: b?.get('roxyDetails', defaultValue: '') as String? ?? '',
      state: b?.get('roxyState', defaultValue: '') as String? ?? '',
      streamUrl:
          b?.get('roxyStreamUrl', defaultValue: 'https://twitch.tv/discord')
              as String? ??
          'https://twitch.tv/discord',
      largeImage:
          b?.get('roxyLargeImage', defaultValue: '') as String? ?? '',
      largeText: b?.get('roxyLargeText', defaultValue: '') as String? ?? '',
      smallImage:
          b?.get('roxySmallImage', defaultValue: '') as String? ?? '',
      smallText: b?.get('roxySmallText', defaultValue: '') as String? ?? '',
      enableProgressBar:
          b?.get('roxyProgressBar', defaultValue: false) as bool? ?? false,
      startTimestampMs:
          (b?.get('roxyStartMs', defaultValue: 0) as num?)?.toInt() ?? 0,
      endTimestampMs:
          (b?.get('roxyEndMs', defaultValue: 0) as num?)?.toInt() ?? 0,
      button1Text:
          b?.get('roxyBtn1Text', defaultValue: '') as String? ?? '',
      button1Url: b?.get('roxyBtn1Url', defaultValue: '') as String? ?? '',
      button2Text:
          b?.get('roxyBtn2Text', defaultValue: '') as String? ?? '',
      button2Url: b?.get('roxyBtn2Url', defaultValue: '') as String? ?? '',
      spoofEnabled:
          b?.get('roxySpoofEnabled', defaultValue: false) as bool? ?? false,
      spoofType: RoxyAppSpoof.fromKey(
        b?.get('roxySpoofType', defaultValue: 'none') as String? ?? 'none',
      ),
      gameSpoofing:
          b?.get('roxyGameSpoofing', defaultValue: false) as bool? ?? false,
      selectedGame:
          RoxySpoofGame.fromKey(selectedGameKey) ?? RoxySpoofGame.minecraft,
      customStatus:
          b?.get('roxyCustomStatus', defaultValue: '') as String? ?? '',
      customEmoji:
          b?.get('roxyCustomEmoji', defaultValue: '') as String? ?? '',
    );
  }

  Future<void> setPresencePref(String key, Object value) async {
    if (key == 'presenceStatus' && !presenceStatuses.contains(value)) {
      throw ArgumentError.value(value, key, 'Unknown Discord status');
    }
    await _maybeBox?.put(key, value);
    if (key == 'presenceStatus') {
      if (_canRun) _queuePresenceSend();
    }
    notifyListeners();
  }

  Future<void> setPreMiDPref(String key, Object value) async {
    await _maybeBox?.put(key, value);
    if (_canRun) {
      await _applyIdleOrMedia();
      _queuePresenceSend();
    }
    notifyListeners();
  }

  Future<void> setRoxyPref(String key, Object value) async {
    await _maybeBox?.put(key, value);
    await _applyIdleOrMedia();
    if (_canRun) _queuePresenceSend();
    notifyListeners();
  }

  Future<void> setRoxyPrefs(Map<String, Object> entries) async {
    await _maybeBox?.putAll(entries);
    await _applyIdleOrMedia();
    if (_canRun) _queuePresenceSend();
    notifyListeners();
  }

  // ── Media Activity Entrypoints (PreMiD + Roxy+ Override) ─────────────────

  Future<void> setWatching({
    required String title,
    String? episodeLabel,
    String? posterUrl,
    Duration position = Duration.zero,
    Duration duration = Duration.zero,
    bool playing = true,
    String? openUrl,
    ProviderType? mediaType,
    bool isSeries = false,
  }) async {
    if (!_allowed) return;
    if (!playing && !showWhenPaused) {
      clear();
      return;
    }

    final kind = PreMiDMediaKind.fromProvider(mediaType, isSeries: isSeries);
    final cfg = premidConfig;
    if (cfg.shouldSpoof(kind)) {
      final spec = buildPreMiDWatchingSpec(
        cfg,
        kind: kind,
        title: title,
        episodeLabel: episodeLabel,
        posterUrl: posterUrl,
        position: position,
        duration: duration,
        playing: playing,
        openUrl: openUrl,
      );
      if (spec == null) {
        clear();
        return;
      }
      await _applyPreMiDSpec(spec, logTag: 'setWatching');
      return;
    }

    // Even when a specific spoof profile is toggled off, fall back to PreMiD
    // generic watching (never Zangetsu's old RPC).
    final fallbackSpec = buildPreMiDWatchingSpec(
      PreMiDConfig(
        enabled: true,
        titleAsPresence: cfg.titleAsPresence,
        privacyMode: cfg.privacyMode,
        showCover: cfg.showCover,
        showTimestamps: cfg.showTimestamps,
        showSmallImages: cfg.showSmallImages,
        showWhenPaused: cfg.showWhenPaused,
        showButton: cfg.showButton,
        buttonLabel: cfg.buttonLabel,
        statusDisplayType: cfg.statusDisplayType,
      ),
      kind: kind == PreMiDMediaKind.unknown ? PreMiDMediaKind.anime : kind,
      title: title,
      episodeLabel: episodeLabel,
      posterUrl: posterUrl,
      position: position,
      duration: duration,
      playing: playing,
      openUrl: openUrl,
    );
    if (fallbackSpec != null) {
      await _applyPreMiDSpec(fallbackSpec, logTag: 'setWatching');
    } else {
      clear();
    }
  }

  Future<void> setReading({
    required String title,
    required ProviderType mediaType,
    String? chapterLabel,
    int? page,
    int? totalPages,
    String? posterUrl,
    String? openUrl,
  }) async {
    if (!_allowed) return;
    final sessionKey = '${mediaType.name}:$title';
    if (_readingSessionKey != sessionKey) {
      _readingSessionKey = sessionKey;
      _readingSessionStartMs = DateTime.now().millisecondsSinceEpoch;
    }

    final cfg = premidConfig;
    final spec = buildPreMiDReadingSpec(
      cfg,
      mediaType: mediaType,
      title: title,
      chapterLabel: chapterLabel,
      page: page,
      totalPages: totalPages,
      posterUrl: posterUrl,
      openUrl: openUrl,
      sessionStartMs: _readingSessionStartMs,
    );
    await _applyPreMiDSpec(spec, logTag: 'setReading');
  }

  Future<void> setBrowsing({
    String? title,
    String? posterUrl,
    ProviderType? mediaType,
    bool isSeries = false,
  }) async {
    if (!_allowed) {
      debugPrint('[discord] setBrowsing skipped ($_skipReason)');
      return;
    }
    final kind = PreMiDMediaKind.fromProvider(mediaType, isSeries: isSeries);
    final cfg = premidConfig;
    if (!cfg.enabled) {
      clear();
      return;
    }
    final spec = buildPreMiDBrowsingSpec(
      cfg,
      kind: kind,
      title: title,
      posterUrl: posterUrl,
      browsingShowsTitle: browsingShowsTitle,
    );
    if (spec == null) {
      clear();
      return;
    }
    await _applyPreMiDSpec(spec, logTag: 'setBrowsing');
  }

  Future<void> _applyPreMiDSpec(
    PreMiDActivitySpec spec, {
    required String logTag,
  }) async {
    _cancelScheduledClear();
    final revision = ++_presenceRevision;
    final resolvedLarge = await _resolveAsset(
      spec.largeImageUrl,
      applicationId: spec.applicationId,
    );
    final resolvedSmall = await _resolveAsset(
      spec.smallImageUrl,
      applicationId: spec.applicationId,
    );
    if (revision != _presenceRevision || !_allowed) return;
    _mediaActivity = spec.toActivity(
      resolvedLarge: resolvedLarge,
      resolvedSmall: resolvedSmall,
    );
    await _applyIdleOrMedia();
    debugPrint(
      '[discord] PreMiD $logTag service=${spec.serviceName} '
      'appId=${spec.applicationId} name="${_effectiveActivity?.name}"',
    );
    if (_canRun) _queuePresenceSend();
  }

  Future<void> _applyIdleOrMedia() async {
    final roxy = roxyConfig;
    if (roxy.gameSpoofing) {
      if (_roxySelectedGameKey != roxy.selectedGame.key ||
          _roxyGameStartMs == null) {
        _roxySelectedGameKey = roxy.selectedGame.key;
        _roxyGameStartMs = DateTime.now().millisecondsSinceEpoch;
      }
    } else {
      _roxySelectedGameKey = null;
      _roxyGameStartMs = null;
    }

    if (roxy.hasActiveActivity &&
        (roxy.overrideMediaPresence || _mediaActivity == null)) {
      final raw = buildRoxyRpcActivity(
        roxy,
        fallbackAppId: DiscordConfig.applicationId,
        gameStartMs: _roxyGameStartMs,
      );
      if (raw != null) {
        final appId = raw.applicationId ?? DiscordConfig.applicationId;
        final large = await _resolveAsset(raw.largeImage, applicationId: appId);
        final small = await _resolveAsset(raw.smallImage, applicationId: appId);
        _effectiveActivity = DiscordActivity(
          applicationId: raw.applicationId,
          name: raw.name,
          type: raw.type,
          details: raw.details,
          state: raw.state,
          url: raw.url,
          platform: raw.platform,
          largeImage: large,
          largeText: raw.largeText,
          smallImage: small,
          smallText: raw.smallText,
          startMs: raw.startMs,
          endMs: raw.endMs,
          buttons: raw.buttons,
          statusDisplayType: raw.statusDisplayType,
        );
        return;
      }
    }
    _effectiveActivity = _mediaActivity;
  }

  List<Map<String, dynamic>> _extraActivities() {
    final roxy = roxyConfig;
    final customStatus = buildCustomStatusActivity(
      customStatus: roxy.customStatus,
      emoji: roxy.customEmoji,
    );
    return [?customStatus];
  }

  List<Map<String, dynamic>> _currentSerializedActivities() {
    if (!_canRun) return const [];
    return discordActivitiesList(
      _effectiveActivity,
      _effectiveActivity?.applicationId ?? DiscordConfig.applicationId,
      extraActivities: _extraActivities(),
    );
  }

  void _queuePresenceSend() {
    _presenceSendTimer?.cancel();
    _presenceSendTimer = Timer(const Duration(milliseconds: 300), () {
      if (!_canRun) return;
      final extra = _extraActivities();
      _gateway?.setPresence(
        _effectiveActivity,
        status: presenceStatus,
        extraActivities: extra,
      );
      unawaited(platformSpoofer.syncPresence(presenceStatus));
    });
  }

  void clear({Duration delay = Duration.zero}) {
    _presenceRevision++;
    _clearTimer?.cancel();
    if (delay <= Duration.zero) {
      unawaited(_applyClear());
      return;
    }
    debugPrint('[discord] clear scheduled in ${delay.inMilliseconds}ms');
    _clearTimer = Timer(delay, () => unawaited(_applyClear()));
  }

  void _cancelScheduledClear() {
    if (_clearTimer == null) return;
    debugPrint('[discord] clear cancelled (new presence)');
    _clearTimer!.cancel();
    _clearTimer = null;
  }

  Future<void> _applyClear() async {
    _clearTimer = null;
    _presenceSendTimer?.cancel();
    _presenceSendTimer = null;
    _readingSessionKey = null;
    _readingSessionStartMs = null;
    _mediaActivity = null;
    await _applyIdleOrMedia();
    if (_canRun) {
      final extra = _extraActivities();
      _gateway?.setPresence(
        _effectiveActivity,
        status: presenceStatus,
        extraActivities: extra,
      );
      unawaited(platformSpoofer.syncPresence(presenceStatus));
    }
  }

  // ── Gateway Internals ────────────────────────────────────────────────────
  Future<void> _connect() async {
    if (_gateway != null) {
      _presenceSendTimer?.cancel();
      _gateway!.setPresence(
        _effectiveActivity,
        status: presenceStatus,
        extraActivities: _extraActivities(),
      );
      return;
    }
    final token = platformSpoofer.userToken;
    if (token == null || token.isEmpty) {
      debugPrint('[discord] connect skipped (no user token)');
      return;
    }
    debugPrint('[discord] connecting v10 user gateway');
    _gateway = DiscordGateway(
      token,
      capabilities: 65,
      webSocketFactory: _wsFactory,
      onReadyUser: (user) => unawaited(_storeReadyUser(user)),
      onStateChanged: (state, {username, error}) {
        if (username != null && username.isNotEmpty) {
          unawaited(_maybeBox?.put('username', username));
        }
        if (state == DiscordGatewayState.authFailed) {
          lastAuthError = error;
        } else if (state == DiscordGatewayState.ready) {
          lastAuthError = null;
        }
        notifyListeners();
      },
      onAuthFailure: () async {
        lastAuthError ??=
            'Discord rejected the user token. Please re-enter a valid token.';
        notifyListeners();
      },
    )..connect();
    _gateway!.setPresence(
      _effectiveActivity,
      status: presenceStatus,
      extraActivities: _extraActivities(),
    );
    notifyListeners();
  }

  Future<void> _disconnect() async {
    _presenceRevision++;
    final g = _gateway;
    _gateway = null;
    if (g == null) return;
    _cancelScheduledClear();
    _presenceSendTimer?.cancel();
    _presenceSendTimer = null;
    debugPrint('[discord] disconnect');
    await g.clearThenClose();
  }

  /// Resolves an image URL into a Discord-accepted `mp:...` key.
  /// - `mp:...` and numeric asset IDs pass through untouched
  /// - `cdn.discordapp.com` / `media.discordapp.net` URLs convert to `mp:...`
  /// - Other `http(s)` URLs are proxied via `/api/v10/applications/{appId}/external-assets`
  ///   with full `X-Super-Properties` + browser headers, and failures are cached
  ///   so Discord is never hammered repeatedly.
  /// - Never returns an unproxied `https://` URL (Discord drops raw URLs).
  Future<String?> _resolveAsset(
    String? url, {
    required String applicationId,
  }) async {
    if (url == null || url.trim().isEmpty) return null;
    final normalized = normalizeDiscordAssetUrl(url);
    if (normalized != null) return normalized;

    final cacheKey = '$applicationId|$url';
    final cached = _assetCache[cacheKey];
    if (cached != null) return cached;
    if (_failedAssets.contains(cacheKey)) return null;

    final token = platformSpoofer.userToken;
    if (token == null || token.isEmpty) return null;

    for (final appId in {applicationId, DiscordConfig.applicationId}) {
      try {
        final r = await _dio.post<dynamic>(
          '${DiscordConfig.api}/applications/$appId/external-assets',
          data: {
            'urls': [url],
          },
          options: Options(
            headers: DiscordConfig.restHeaders(token),
            validateStatus: (s) => s != null && s < 500,
          ),
        );
        if (r.statusCode != null && r.statusCode! >= 200 && r.statusCode! < 300) {
          final list = r.data;
          if (list is List && list.isNotEmpty && list.first is Map) {
            final path = (list.first as Map)['external_asset_path'] as String?;
            if (path != null && path.isNotEmpty) {
              final key = 'mp:$path';
              _assetCache[cacheKey] = key;
              return key;
            }
          }
        } else if (r.statusCode == 401 ||
            r.statusCode == 403 ||
            r.statusCode == 429) {
          debugPrint(
            '[discord] external-assets ($appId) HTTP ${r.statusCode} — skipping proxy',
          );
          _failedAssets.add(cacheKey);
          return null;
        }
      } catch (e) {
        debugPrint('[discord] external-assets ($appId) failed: $e');
      }
    }
    _failedAssets.add(cacheKey);
    return null;
  }
}
