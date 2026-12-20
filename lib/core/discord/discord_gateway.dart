import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'discord_config.dart';
import 'discord_presence.dart';

enum DiscordGatewayState { disconnected, connecting, ready, authFailed, error }

class DiscordReadyUser {
  const DiscordReadyUser({
    required this.id,
    required this.username,
    required this.displayName,
    this.avatarHash,
  });

  final String id;
  final String username;
  final String displayName;
  final String? avatarHash;
}

typedef DiscordWebSocketFactory =
    WebSocketChannel Function(Uri uri, {Map<String, dynamic>? headers});

/// Discord Gateway (`v=10`) WebSocket client modeled after `dead8309/Kizzy`:
/// - Authenticates purely over Gateway without bare REST `/users/@me` calls
/// - Sends minimal `Kizzy` `op: 2 IDENTIFY` (`capabilities: 65`) with no fake
///   outdated Electron build numbers or random launch UUIDs
/// - Applies `op: 3` Presence ONLY after `READY` (deduplicated)
/// - Stops cleanly on `4004`/fatal close codes without reconnect spam.
class DiscordGateway {
  DiscordGateway(
    this._token, {
    this.onAuthFailure,
    this.onReadyUser,
    this.onStateChanged,
    this.capabilities = 65,
    Map<String, dynamic>? properties,
    DiscordWebSocketFactory? webSocketFactory,
  }) : _properties = properties ?? defaultDesktopProperties(),
       _wsFactory = webSocketFactory ?? _defaultConnect;

  static WebSocketChannel _defaultConnect(
    Uri uri, {
    Map<String, dynamic>? headers,
  }) {
    return IOWebSocketChannel.connect(uri, headers: headers);
  }

  /// Minimal Kizzy-proven Identify properties that avoid token-stealer flags
  /// on Android mobile connections.
  static Map<String, dynamic> defaultDesktopProperties() => {
    'os': 'Windows',
    'browser': 'Discord Client',
    'device': 'ktor',
  };

  String _token;
  final Future<void> Function()? onAuthFailure;
  final void Function(DiscordReadyUser user)? onReadyUser;
  final void Function(
    DiscordGatewayState state, {
    String? username,
    String? error,
  })?
  onStateChanged;
  final int capabilities;
  final Map<String, dynamic> _properties;
  final DiscordWebSocketFactory _wsFactory;

  WebSocketChannel? _ch;
  StreamSubscription<dynamic>? _sub;
  Timer? _heartbeat;
  Timer? _reconnectTimer;
  int? _seq;
  String? _sessionId;
  String? _resumeGatewayUrl;
  bool _acked = true;
  bool _ready = false;
  bool _closed = false;
  int _invalidSessionCount = 0;
  String? _lastSentPresenceJson;

  DiscordGatewayState _state = DiscordGatewayState.disconnected;
  String? _connectedUsername;
  String? _lastError;

  DiscordGatewayState get state => _state;
  String? get connectedUsername => _connectedUsername;
  String? get lastError => _lastError;

  /// Latest presence to (re)apply once READY / after a reconnect.
  DiscordActivity? _pending;
  String _pendingStatus = 'online';
  List<Map<String, dynamic>> _pendingExtra = const [];

  void connect() {
    _closed = false;
    _open();
  }

  void _setState(
    DiscordGatewayState next, {
    String? username,
    String? error,
  }) {
    _state = next;
    if (username != null) _connectedUsername = username;
    _lastError = error;
    onStateChanged?.call(next, username: _connectedUsername, error: error);
  }

  void _open({bool useResumeUrl = false}) {
    _cleanupSocket();
    if (_closed) return;
    _ready = false;
    final baseResume = _resumeGatewayUrl?.replaceFirst(RegExp(r'/+$'), '');
    final target = (useResumeUrl && baseResume != null && baseResume.isNotEmpty)
        ? '$baseResume/?v=10&encoding=json'
        : DiscordConfig.gatewayUrl;
    _setState(DiscordGatewayState.connecting);
    debugPrint('[discord] gateway opening $target');
    try {
      _ch = _wsFactory(Uri.parse(target));
      _sub = _ch!.stream.listen(
        _onMessage,
        onDone: _onDone,
        onError: (e, st) {
          debugPrint('[discord] gateway socket error: $e');
          _setState(DiscordGatewayState.error, error: '$e');
          _onDone();
        },
        cancelOnError: true,
      );
    } catch (e) {
      debugPrint('[discord] gateway connect failed: $e');
      _setState(DiscordGatewayState.error, error: '$e');
      _scheduleReconnect();
    }
  }

  void _onMessage(dynamic raw) {
    if (_closed) return;
    Map<String, dynamic> msg;
    try {
      final text = raw is String ? raw : utf8.decode(raw as List<int>);
      msg = jsonDecode(text) as Map<String, dynamic>;
    } catch (e) {
      debugPrint('[discord] gateway bad json: $e');
      return;
    }
    if (msg['s'] != null) _seq = (msg['s'] as num).toInt();
    switch (msg['op'] as int?) {
      case 10: // HELLO
        final interval =
            ((msg['d'] as Map)['heartbeat_interval'] as num).toInt();
        debugPrint(
          '[discord] gateway HELLO heartbeat=${interval}ms — identifying',
        );
        _startHeartbeat(interval);
        if (_sessionId != null && _seq != null) {
          _resume();
        } else {
          _identify();
        }
      case 11: // HEARTBEAT ACK
        _acked = true;
      case 1: // HEARTBEAT REQUEST
        _sendHeartbeat();
      case 7: // RECONNECT
        debugPrint('[discord] gateway requested reconnect (op 7)');
        _open(useResumeUrl: true);
      case 9: // INVALID SESSION
        final resumable = msg['d'] == true;
        debugPrint(
          '[discord] gateway invalid session (op 9, resumable=$resumable)',
        );
        if (!resumable) {
          _sessionId = null;
          _seq = null;
          _invalidSessionCount++;
          if (_invalidSessionCount >= 2) {
            _closed = true;
            _cleanupSocket();
            _setState(
              DiscordGatewayState.authFailed,
              error: 'Discord rejected the gateway session (op 9).',
            );
            if (onAuthFailure != null) unawaited(onAuthFailure!());
            return;
          }
        }
        _reconnectTimer?.cancel();
        _reconnectTimer = Timer(const Duration(seconds: 4), () {
          if (!_closed) _open(useResumeUrl: resumable);
        });
      case 0: // DISPATCH
        final t = msg['t'] as String?;
        if (t == 'READY') {
          _ready = true;
          _invalidSessionCount = 0;
          _lastSentPresenceJson = null;
          final d = msg['d'] as Map?;
          _sessionId = d?['session_id'] as String?;
          _resumeGatewayUrl = d?['resume_gateway_url'] as String?;
          final user = d?['user'] as Map?;
          final id = '${user?['id'] ?? ''}';
          final username = '${user?['username'] ?? ''}';
          final globalName = '${user?['global_name'] ?? ''}';
          final displayName = globalName.isNotEmpty ? globalName : username;
          final avatarHash = user?['avatar'] as String?;
          final name = username.isNotEmpty
              ? username
              : (displayName.isNotEmpty ? displayName : '?');
          debugPrint('[discord] gateway READY as $name');
          if (onReadyUser != null && user != null) {
            onReadyUser!(
              DiscordReadyUser(
                id: id,
                username: username,
                displayName: displayName,
                avatarHash: avatarHash,
              ),
            );
          }
          _setState(DiscordGatewayState.ready, username: name);
          if (_pending != null ||
              _pendingStatus != 'online' ||
              _pendingExtra.isNotEmpty) {
            _sendPresence(_pending, _pendingStatus, _pendingExtra);
          }
        } else if (t == 'RESUMED') {
          _ready = true;
          _invalidSessionCount = 0;
          _lastSentPresenceJson = null;
          _setState(DiscordGatewayState.ready);
          if (_pending != null ||
              _pendingStatus != 'online' ||
              _pendingExtra.isNotEmpty) {
            _sendPresence(_pending, _pendingStatus, _pendingExtra);
          }
        }
    }
  }

  void _identify() {
    debugPrint('[discord] gateway IDENTIFY (v10)');
    _send({
      'op': 2,
      'd': {
        'token': _token,
        'capabilities': capabilities,
        'compress': false,
        'large_threshold': 100,
        'properties': _properties,
      },
    });
  }

  void _resume() {
    debugPrint('[discord] gateway RESUME');
    _send({
      'op': 6,
      'd': {
        'token': _token,
        'session_id': _sessionId,
        'seq': _seq,
      },
    });
  }

  /// Set (or clear, with null) the presence. Buffered until READY.
  void setPresence(
    DiscordActivity? activity, {
    String status = 'online',
    List<Map<String, dynamic>> extraActivities = const [],
  }) {
    _pending = activity;
    _pendingStatus = status;
    _pendingExtra = extraActivities;
    if (_ready) {
      _sendPresence(activity, status, extraActivities);
    } else {
      debugPrint(
        '[discord] presence queued until READY: ${activity == null ? "clear" : "type=${activity.type} ${activity.name}"}',
      );
    }
  }

  /// Push an empty activity list, wait for the frame to flush, then drop the
  /// socket.
  Future<void> clearThenClose() async {
    if (_closed) return;
    setPresence(null, status: _pendingStatus);
    await Future<void>.delayed(const Duration(milliseconds: 250));
    await close();
  }

  void _sendPresence(
    DiscordActivity? a,
    String status,
    List<Map<String, dynamic>> extra,
  ) {
    final payload = discordPresenceUpdate(
      a,
      a?.applicationId ?? DiscordConfig.applicationId,
      status: status,
      extraActivities: extra,
    );
    final encoded = jsonEncode(payload);
    if (encoded == _lastSentPresenceJson) return;
    _lastSentPresenceJson = encoded;
    debugPrint(
      a == null
          ? '[discord] sending presence clear (extra=${extra.length}, status=$status)'
          : '[discord] sending presence appId=${a.applicationId} type=${a.type} '
              'name="${a.name}" details=${a.details} status=$status',
    );
    _send({'op': 3, 'd': payload});
  }

  void _startHeartbeat(int intervalMs) {
    _heartbeat?.cancel();
    _acked = true;
    _heartbeat = Timer.periodic(Duration(milliseconds: intervalMs), (_) {
      if (!_acked) {
        debugPrint('[discord] gateway heartbeat missed — reconnecting');
        _open(useResumeUrl: true);
        return;
      }
      _sendHeartbeat();
    });
  }

  void updateToken(String token) {
    _token = token;
    _sessionId = null;
    _seq = null;
    debugPrint('[discord] gateway token updated — re-identifying');
    if (!_closed) _open();
  }

  void _sendHeartbeat() {
    _acked = false;
    _send({'op': 1, 'd': _seq});
  }

  void _send(Map<String, dynamic> data) {
    try {
      _ch?.sink.add(jsonEncode(data));
    } catch (e) {
      debugPrint('[discord] gateway send failed: $e');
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
    debugPrint(
      '[discord] gateway socket closed code=$code '
      'ready=$_ready closed=$_closed',
    );
    if (code != null && _fatalCloseCodes.contains(code)) {
      _cleanupSocket();
      _closed = true;
      _setState(
        DiscordGatewayState.authFailed,
        error:
            'Authentication failed (close code $code). Check your Discord token.',
      );
      if (onAuthFailure != null) unawaited(onAuthFailure!());
      return;
    }
    if (!_closed) _scheduleReconnect();
  }

  void _scheduleReconnect() {
    _cleanupSocket();
    if (_closed) return;
    debugPrint('[discord] gateway reconnect in 4s');
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 4), () {
      if (!_closed) _open(useResumeUrl: _sessionId != null);
    });
  }

  void _cleanupSocket() {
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
    _sessionId = null;
    _seq = null;
    _cleanupSocket();
    _pending = null;
    _pendingExtra = const [];
    _setState(DiscordGatewayState.disconnected);
  }
}
