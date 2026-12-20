import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'discord_config.dart';
import 'discord_token_store.dart';

/// Supported spoofed Discord client platforms ported from
/// `https://github.com/unconsents/discord-platform-spoofer`.
enum SpoofPlatform {
  desktop(
    key: 'desktop',
    label: 'Desktop',
    deviceLabel: 'Windows · Discord Client',
    properties: {
      'os': 'Windows',
      'browser': 'Discord Client',
      'device': '',
      'system_locale': 'en-US',
      'browser_user_agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
      'browser_version': '124.0.0.0',
      'os_version': '10',
      'referrer': '',
      'referring_domain': '',
    },
  ),
  web(
    key: 'web',
    label: 'Web',
    deviceLabel: 'Chrome · Discord Web',
    properties: {
      'os': 'Windows',
      'browser': 'Discord Web',
      'device': '',
      'system_locale': 'en-US',
      'browser_user_agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
      'browser_version': '124.0.0.0',
      'os_version': '10',
      'referrer': '',
      'referring_domain': '',
    },
  ),
  ios(
    key: 'ios',
    label: 'iOS',
    deviceLabel: 'iPhone16,2 · Discord iOS',
    properties: {
      'os': 'iOS',
      'browser': 'Discord iOS',
      'device': 'iPhone16,2',
      'system_locale': 'en-US',
      'browser_user_agent': 'Discord/268.0 CFNetwork/1474 Darwin/23.0.0',
      'browser_version': '268.0',
      'os_version': '17.4.1',
      'referrer': '',
      'referring_domain': '',
    },
  ),
  android(
    key: 'android',
    label: 'Android',
    deviceLabel: 'Pixel 8 · Discord Android',
    properties: {
      'os': 'Android',
      'browser': 'Discord Android',
      'device': 'Pixel 8',
      'system_locale': 'en-US',
      'browser_user_agent': 'Discord-Android/214116;ROM:13;Device:Pixel 8',
      'browser_version': '214.116',
      'os_version': '13',
      'referrer': '',
      'referring_domain': '',
    },
  ),
  xbox(
    key: 'xbox',
    label: 'Xbox',
    deviceLabel: 'Xbox Series X · Console',
    properties: {
      'os': 'Console',
      'browser': 'Discord Embedded',
      'device': 'Xbox Series X',
      'system_locale': 'en-US',
      'browser_user_agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64; Xbox; Xbox Series X) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/46.0.2486.0 Safari/537.36 Edge/13.10586',
      'browser_version': '',
      'os_version': '',
      'referrer': '',
      'referring_domain': '',
    },
  ),
  playstation(
    key: 'playstation',
    label: 'PlayStation',
    deviceLabel: 'PlayStation 5 · Console',
    properties: {
      'os': 'Console',
      'browser': 'Discord Embedded',
      'device': 'PlayStation 5',
      'system_locale': 'en-US',
      'browser_user_agent':
          'Mozilla/5.0 (PlayStation 5 3.11) AppleWebKit/605.1.15 (KHTML, like Gecko)',
      'browser_version': '',
      'os_version': '',
      'referrer': '',
      'referring_domain': '',
    },
  ),
  vr(
    key: 'vr',
    label: 'VR',
    deviceLabel: 'VR-Headset · Discord VR',
    properties: {
      'os': 'Console',
      'browser': 'Discord VR',
      'device': 'VR-Headset',
      'system_locale': 'en-US',
      'browser_user_agent': 'DiscordVR/12.45',
      'browser_version': '23.7.91',
      'os_version': '10.0.45',
      'referrer': '',
      'referring_domain': '',
    },
  );

  const SpoofPlatform({
    required this.key,
    required this.label,
    required this.deviceLabel,
    required this.properties,
  });

  final String key;
  final String label;
  final String deviceLabel;
  final Map<String, String> properties;

  static SpoofPlatform? fromKey(String key) {
    for (final p in values) {
      if (p.key == key) return p;
    }
    return null;
  }
}

enum SpoofConnectionState { disconnected, connecting, ready, authFailed, error }

typedef SpoofWebSocketFactory =
    WebSocketChannel Function(Uri uri, {Map<String, dynamic>? headers});

/// Builds the Discord Gateway `op: 2 IDENTIFY` payload for a spoofed platform.
Map<String, dynamic> buildSpoofIdentifyPayload({
  required String token,
  required SpoofPlatform platform,
  String status = 'online',
  List<Map<String, dynamic>> activities = const [],
}) {
  return {
    'op': 2,
    'd': {
      'token': token,
      'capabilities': 0,
      'properties': Map<String, String>.from(platform.properties),
      'compress': false,
      'presence': {
        'status': status,
        'since': 0,
        'activities': activities,
        'afk': false,
      },
      'client_state': {
        'guild_versions': <String, dynamic>{},
      },
    },
  };
}

class _SpoofSession {
  _SpoofSession({
    required this.platform,
    required this.token,
    required this.status,
    required this.wsFactory,
    required this.getActivities,
    required this.onUpdate,
    required this.onSessionsReplace,
    required this.onAuthRejected,
  });

  final SpoofPlatform platform;
  String token;
  String status;
  final SpoofWebSocketFactory wsFactory;
  final List<Map<String, dynamic>> Function() getActivities;
  final void Function(SpoofPlatform, SpoofConnectionState, {String? username})
  onUpdate;
  final void Function(List<String> clients) onSessionsReplace;
  final void Function(SpoofPlatform) onAuthRejected;

  WebSocketChannel? _ch;
  StreamSubscription<dynamic>? _sub;
  Timer? _heartbeat;
  Timer? _reconnectTimer;
  Timer? _startDelayTimer;
  int? _seq;
  bool _acked = true;
  bool _ready = false;
  bool _closed = false;

  void start({Duration delay = Duration.zero}) {
    _closed = false;
    _startDelayTimer?.cancel();
    if (delay <= Duration.zero) {
      _open();
    } else {
      onUpdate(platform, SpoofConnectionState.connecting);
      _startDelayTimer = Timer(delay, () {
        if (!_closed) _open();
      });
    }
  }

  void _open() {
    _cleanupSocket();
    if (_closed) return;
    _ready = false;
    onUpdate(platform, SpoofConnectionState.connecting);
    try {
      _ch = wsFactory(Uri.parse(DiscordConfig.gatewayUrl));
      _sub = _ch!.stream.listen(
        _onMessage,
        onDone: _onDone,
        onError: (e, st) {
          debugPrint('[spoofer:${platform.key}] socket error: $e');
          onUpdate(platform, SpoofConnectionState.error);
          _onDone();
        },
        cancelOnError: true,
      );
    } catch (e) {
      debugPrint('[spoofer:${platform.key}] connect failed: $e');
      onUpdate(platform, SpoofConnectionState.error);
      _scheduleReconnect();
    }
  }

  void _extractSessions(dynamic rawList) {
    if (rawList is! List) return;
    final clients = <String>[];
    for (final item in rawList) {
      if (item is Map) {
        final info = item['client_info'];
        if (info is Map && info['client'] != null) {
          clients.add('${info['client']}');
        }
      }
    }
    onSessionsReplace(clients);
  }

  int _invalidSessionCount = 0;

  void _onMessage(dynamic raw) {
    if (_closed) return;
    Map<String, dynamic> msg;
    try {
      final text = raw is String ? raw : utf8.decode(raw as List<int>);
      msg = jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    if (msg['s'] != null) _seq = (msg['s'] as num).toInt();
    switch (msg['op'] as int?) {
      case 10: // HELLO
        final interval =
            ((msg['d'] as Map)['heartbeat_interval'] as num).toInt();
        _startHeartbeat(interval);
        _send(
          buildSpoofIdentifyPayload(
            token: token,
            platform: platform,
            status: status,
            activities: getActivities(),
          ),
        );
      case 11: // HEARTBEAT ACK
        _acked = true;
      case 1: // HEARTBEAT REQUEST
        _sendHeartbeat();
      case 7: // RECONNECT
        _open();
      case 9: // INVALID SESSION
        _invalidSessionCount++;
        if (_invalidSessionCount >= 2) {
          _closed = true;
          _cleanupSocket();
          onUpdate(platform, SpoofConnectionState.authFailed);
          onAuthRejected(platform);
          return;
        }
        _reconnectTimer?.cancel();
        _reconnectTimer = Timer(const Duration(seconds: 5), () {
          if (!_closed) _open();
        });
      case 0: // DISPATCH
        final t = msg['t'] as String?;
        if (t == 'READY') {
          _ready = true;
          _invalidSessionCount = 0;
          final d = msg['d'] as Map?;
          final user = d?['user'] as Map?;
          final name = (user?['username'] ?? user?['global_name'])?.toString();
          onUpdate(platform, SpoofConnectionState.ready, username: name);
          _extractSessions(d?['sessions']);
        } else if (t == 'SESSIONS_REPLACE') {
          _extractSessions(msg['d']);
        }
    }
  }

  void updatePresence(String nextStatus) {
    status = nextStatus;
    if (_ready) {
      _send({
        'op': 3,
        'd': {
          'since': 0,
          'activities': getActivities(),
          'status': nextStatus,
          'afk': false,
        },
      });
    }
  }

  void _startHeartbeat(int intervalMs) {
    _heartbeat?.cancel();
    _acked = true;
    _heartbeat = Timer.periodic(Duration(milliseconds: intervalMs), (_) {
      if (!_acked) {
        _open();
        return;
      }
      _sendHeartbeat();
    });
  }

  void _sendHeartbeat() {
    _acked = false;
    _send({'op': 1, 'd': _seq});
  }

  void _send(Map<String, dynamic> data) {
    try {
      _ch?.sink.add(jsonEncode(data));
    } catch (e) {
      debugPrint('[spoofer:${platform.key}] send failed: $e');
    }
  }

  static const Set<int> _fatalCloseCodes = {
    4004,
    4010,
    4011,
    4012,
    4013,
    4014,
  };

  void _onDone() {
    final code = _ch?.closeCode;
    if (code != null && _fatalCloseCodes.contains(code)) {
      _cleanupSocket();
      _closed = true;
      onUpdate(platform, SpoofConnectionState.authFailed);
      onAuthRejected(platform);
      return;
    }
    if (!_closed) _scheduleReconnect();
  }

  void _scheduleReconnect() {
    _cleanupSocket();
    if (_closed) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 5), () {
      if (!_closed) _open();
    });
  }

  void _cleanupSocket() {
    _startDelayTimer?.cancel();
    _startDelayTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _heartbeat?.cancel();
    _heartbeat = null;
    _sub?.cancel();
    _sub = null;
    try {
      _ch?.sink.close();
    } catch (_) {}
    _ch = null;
    _ready = false;
  }

  Future<void> close() async {
    _closed = true;
    _cleanupSocket();
    onUpdate(platform, SpoofConnectionState.disconnected);
  }
}

/// Manages simultaneous multi-platform Discord Gateway sessions (desktop, web,
/// ios, android, xbox, playstation, vr) using a user-supplied Discord token.
class DiscordPlatformSpoofer extends ChangeNotifier {
  DiscordPlatformSpoofer({
    SpoofWebSocketFactory? webSocketFactory,
    Future<String?> Function()? readToken,
    Future<void> Function(String token)? writeToken,
    Future<void> Function()? clearToken,
    List<Map<String, dynamic>> Function()? getActivities,
    Duration staggerDelay = const Duration(seconds: 2),
  }) : _wsFactory = webSocketFactory ?? _defaultConnect,
       _readToken = readToken ?? DiscordTokenStore.read,
       _writeToken = writeToken ?? DiscordTokenStore.write,
       _clearToken = clearToken ?? DiscordTokenStore.clear,
       _getActivities = getActivities ?? (() => const []),
       _staggerDelay = staggerDelay;

  static WebSocketChannel _defaultConnect(
    Uri uri, {
    Map<String, dynamic>? headers,
  }) {
    return IOWebSocketChannel.connect(uri, headers: headers);
  }

  static const String boxName = 'discord';
  static const String _enabledKey = 'spooferEnabled';
  static const String _platformsKey = 'spooferPlatforms';

  final SpoofWebSocketFactory _wsFactory;
  final Future<String?> Function() _readToken;
  final Future<void> Function(String token) _writeToken;
  final Future<void> Function()? _clearToken;
  List<Map<String, dynamic>> Function() _getActivities;
  final Duration _staggerDelay;

  final Map<SpoofPlatform, _SpoofSession> _sessions = {};
  final Map<SpoofPlatform, SpoofConnectionState> _states = {
    for (final p in SpoofPlatform.values) p: SpoofConnectionState.disconnected,
  };

  bool _enabled = false;
  bool _incognito = false;
  bool _suspended = false;
  String _status = 'online';
  String? _userToken;
  String? _spoofedUsername;
  String? _lastError;
  Set<SpoofPlatform> _selectedPlatforms = <SpoofPlatform>{};
  List<String> _activeSessionClients = const [];

  Box? get _box => Hive.isBoxOpen(boxName) ? Hive.box(boxName) : null;

  bool get enabled => _enabled;
  bool get hasUserToken => _userToken != null && _userToken!.isNotEmpty;
  String? get userToken => _userToken;
  String? get spoofedUsername => _spoofedUsername;
  String? get lastError => _lastError;
  Set<SpoofPlatform> get selectedPlatforms =>
      Set<SpoofPlatform>.unmodifiable(_selectedPlatforms);
  bool get allPlatformsSelected =>
      _selectedPlatforms.length == SpoofPlatform.values.length;
  List<String> get activeSessionClients =>
      List<String>.unmodifiable(_activeSessionClients);

  void attachActivitiesProvider(List<Map<String, dynamic>> Function() fn) {
    _getActivities = fn;
  }

  SpoofConnectionState stateFor(SpoofPlatform p) =>
      _states[p] ?? SpoofConnectionState.disconnected;

  int get readyCount => _states.values
      .where((state) => state == SpoofConnectionState.ready)
      .length;

  bool isPlatformEnabled(SpoofPlatform p) => _selectedPlatforms.contains(p);

  Future<void> init({String status = 'online', bool incognito = false}) async {
    _status = status;
    _incognito = incognito;
    final box = _box;
    if (box != null) {
      _enabled = box.get(_enabledKey, defaultValue: false) as bool;
      final saved = box.get(_platformsKey);
      if (saved is List) {
        _selectedPlatforms = saved
            .map((e) => SpoofPlatform.fromKey('$e'))
            .whereType<SpoofPlatform>()
            .toSet();
      }
    }
    try {
      final token = await _readToken();
      _userToken = token?.trim();
    } catch (e) {
      debugPrint('[spoofer] token read failed: $e');
      _userToken = null;
    }
    await _reconcile();
    notifyListeners();
  }

  Future<void> setUserToken(String token) async {
    final cleaned = token.trim().replaceAll('"', '');
    if (cleaned.isEmpty) {
      await clearUserToken();
      return;
    }
    _userToken = cleaned;
    _lastError = null;
    await _writeToken(cleaned);
    await _reconcile(forceReconnect: true);
    notifyListeners();
  }

  Future<void> clearUserToken() async {
    _userToken = null;
    _spoofedUsername = null;
    _lastError = null;
    _activeSessionClients = const [];
    await _clearToken?.call();
    await _stopAll();
    notifyListeners();
  }

  Future<void> setMasterEnabled(bool value) async {
    _enabled = value;
    _lastError = null;
    await _box?.put(_enabledKey, value);
    await _reconcile();
    notifyListeners();
  }

  Future<void> togglePlatform(SpoofPlatform platform, bool value) async {
    if (value) {
      _selectedPlatforms.add(platform);
    } else {
      _selectedPlatforms.remove(platform);
    }
    await _persistPlatforms();
    await _reconcile();
    notifyListeners();
  }

  Future<void> setAllPlatforms(bool value) async {
    if (value) {
      _selectedPlatforms = Set<SpoofPlatform>.from(SpoofPlatform.values);
    } else {
      _selectedPlatforms.clear();
    }
    await _persistPlatforms();
    await _reconcile();
    notifyListeners();
  }

  Future<void> syncPresence(String status) async {
    _status = status;
    for (final s in _sessions.values) {
      s.updatePresence(status);
    }
  }

  Future<void> syncOnlineStatus(String status) => syncPresence(status);

  Future<void> setIncognito(bool incognito) async {
    if (_incognito == incognito) return;
    _incognito = incognito;
    await _reconcile();
    notifyListeners();
  }

  Future<void> setSuspended(bool suspended) async {
    if (_suspended == suspended) return;
    _suspended = suspended;
    await _reconcile();
    notifyListeners();
  }

  Future<void> stopAll() async {
    await _stopAll();
    notifyListeners();
  }

  Future<void> _persistPlatforms() async {
    await _box?.put(
      _platformsKey,
      [for (final p in _selectedPlatforms) p.key],
    );
  }

  Future<void> _reconcile({bool forceReconnect = false}) async {
    final token = _userToken;
    final active =
        _enabled &&
        !_incognito &&
        !_suspended &&
        token != null &&
        token.isNotEmpty;
    if (!active) {
      await _stopAll();
      return;
    }

    if (forceReconnect) {
      await _stopAll();
    }

    final toRemove = _sessions.keys
        .where((p) => !_selectedPlatforms.contains(p))
        .toList();
    for (final p in toRemove) {
      await _sessions.remove(p)?.close();
    }

    var idx = 0;
    for (final p in _selectedPlatforms) {
      if (_sessions.containsKey(p)) continue;
      final session = _SpoofSession(
        platform: p,
        token: token,
        status: _status,
        wsFactory: _wsFactory,
        getActivities: _getActivities,
        onUpdate: _onSessionUpdate,
        onSessionsReplace: _onSessionsReplace,
        onAuthRejected: _onAuthRejected,
      );
      _sessions[p] = session;
      session.start(delay: _staggerDelay * idx);
      idx++;
    }
  }

  Future<void> _stopAll() async {
    final sessions = _sessions.values.toList();
    _sessions.clear();
    for (final s in sessions) {
      await s.close();
    }
    for (final p in SpoofPlatform.values) {
      _states[p] = SpoofConnectionState.disconnected;
    }
    _activeSessionClients = const [];
  }

  void _onSessionUpdate(
    SpoofPlatform platform,
    SpoofConnectionState state, {
    String? username,
  }) {
    _states[platform] = state;
    if (username != null && username.isNotEmpty) {
      _spoofedUsername = username;
    }
    notifyListeners();
  }

  void _onSessionsReplace(List<String> clients) {
    _activeSessionClients = clients;
    notifyListeners();
  }

  void _onAuthRejected(SpoofPlatform platform) {
    _lastError =
        'Discord rejected the user token on ${platform.label}. Check that your token is valid.';
    notifyListeners();
  }
}
