import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'discord_config.dart';
import 'discord_presence.dart';

enum DiscordGatewayState { disconnected, connecting, ready, authFailed, error }

typedef DiscordWebSocketFactory =
    WebSocketChannel Function(Uri uri, {Map<String, dynamic>? headers});

String _randomUuidV4() {
  final r = Random.secure();
  final bytes = List<int>.generate(16, (_) => r.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  String hex(int i) => bytes[i].toRadixString(16).padLeft(2, '0');
  return '${hex(0)}${hex(1)}${hex(2)}${hex(3)}-'
      '${hex(4)}${hex(5)}-'
      '${hex(6)}${hex(7)}-'
      '${hex(8)}${hex(9)}-'
      '${hex(10)}${hex(11)}${hex(12)}${hex(13)}${hex(14)}${hex(15)}';
}

/// Discord Gateway (v9) WebSocket client modeled after `discord.js-selfbot-v13`
/// (`roxy-plus-main`):
/// - Connects with desktop `User-Agent` header
/// - Sends `op: 2 IDENTIFY` with full Discord Client properties (`capabilities: 0`)
/// - Supports `op: 6 RESUME`, heartbeating, and `op: 3` Presence updates
///   carrying both Rich Presence (`PreMiD` / `Roxy+`) and Custom Status (`type: 4`).
class DiscordGateway {
  DiscordGateway(
    this._token, {
    this.onAuthFailure,
    this.onStateChanged,
    this.capabilities = 0,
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

  /// Exact desktop properties from `roxy-plus-main` (`discord.js-selfbot-v13`).
  static Map<String, dynamic> defaultDesktopProperties() => {
    'os': 'Windows',
    'browser': 'Discord Client',
    'release_channel': 'stable',
    'client_version': '1.0.9210',
    'os_version': '10.0.19044',
    'os_arch': 'x64',
    'app_arch': 'x64',
    'system_locale': 'en-US',
    'has_client_mods': false,
    'client_launch_id': _randomUuidV4(),
    'browser_user_agent': DiscordConfig.userAgent,
    'browser_version': '35.3.0',
    'os_sdk_version': '19044',
    'client_build_number': 455964,
    'native_build_number': 69976,
    'client_event_source': null,
    'launch_signature': _randomUuidV4(),
    'client_heartbeat_session_id': _randomUuidV4(),
    'client_app_state': 'focused',
  };

  String _token;
  final Future<void> Function()? onAuthFailure;
  final void Function(DiscordGatewayState state, {String? username, String? error})?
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
    final target = (useResumeUrl && _resumeGatewayUrl != null)
        ? '$_resumeGatewayUrl/?v=9&encoding=json'
        : DiscordConfig.gatewayUrl;
    _setState(DiscordGatewayState.connecting);
    debugPrint('[discord] gateway opening $target');
    try {
      _ch = _wsFactory(
        Uri.parse(target),
        headers: {'User-Agent': DiscordConfig.userAgent},
      );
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
        debugPrint('[discord] gateway invalid session (op 9, resumable=$resumable)');
        if (!resumable) {
          _sessionId = null;
          _seq = null;
        }
        Future<void>.delayed(const Duration(seconds: 2), () {
          if (!_closed) _open(useResumeUrl: resumable);
        });
      case 0: // DISPATCH
        final t = msg['t'] as String?;
        if (t == 'READY') {
          _ready = true;
          final d = msg['d'] as Map?;
          _sessionId = d?['session_id'] as String?;
          _resumeGatewayUrl = d?['resume_gateway_url'] as String?;
          final user = d?['user'] as Map?;
          final name = (user?['username'] ?? user?['global_name'] ?? '?')
              .toString();
          debugPrint('[discord] gateway READY as $name — pushing presence');
          _setState(DiscordGatewayState.ready, username: name);
          _sendPresence(_pending, _pendingStatus, _pendingExtra);
        } else if (t == 'RESUMED') {
          _ready = true;
          _setState(DiscordGatewayState.ready);
          _sendPresence(_pending, _pendingStatus, _pendingExtra);
        }
    }
  }

  void _identify() {
    debugPrint('[discord] gateway IDENTIFY');
    _send({
      'op': 2,
      'd': {
        'token': _token,
        'capabilities': capabilities,
        'properties': _properties,
        'presence': discordPresenceUpdate(
          _pending,
          _pending?.applicationId ?? DiscordConfig.applicationId,
          status: _pendingStatus,
          extraActivities: _pendingExtra,
        ),
        'compress': false,
        'client_state': {'guild_versions': <String, dynamic>{}},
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
    debugPrint(
      a == null
          ? '[discord] sending presence clear (extra=${extra.length}, status=$status)'
          : '[discord] sending presence appId=${a.applicationId} type=${a.type} '
              'name="${a.name}" details=${a.details} status=$status',
    );
    _send({
      'op': 3,
      'd': discordPresenceUpdate(
        a,
        a?.applicationId ?? DiscordConfig.applicationId,
        status: status,
        extraActivities: extra,
      ),
    });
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

  void _onDone() {
    final code = _ch?.closeCode;
    debugPrint(
      '[discord] gateway socket closed code=$code '
      'ready=$_ready closed=$_closed',
    );
    if (code == 4004) {
      _cleanupSocket();
      _closed = true;
      _setState(
        DiscordGatewayState.authFailed,
        error: 'Authentication failed (close code 4004). Check your Discord token.',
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
