import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'discord_config.dart';
import 'discord_presence.dart';

/// User identity parsed from Discord Gateway `READY`.
class DiscordGatewayUser {
  const DiscordGatewayUser({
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

/// Minimal Discord Gateway (v10) client for pushing PreMiD Rich Presence
/// updates using a user-supplied Discord token.
///
/// Connects, IDENTIFYs, heartbeats, and sends `op: 3` presence updates whose
/// `application_id` comes from each [DiscordActivity] (Netflix or Crunchyroll
/// PreMiD Application IDs). Never logs the token.
class DiscordGateway {
  DiscordGateway(
    this._token, {
    this.onAuthFailure,
    this.onReady,
    this.onStateChange,
    this.defaultApplicationId = DiscordConfig.applicationId,
  });

  String _token;
  final Future<void> Function()? onAuthFailure;
  final void Function(DiscordGatewayUser user)? onReady;
  final void Function({required bool connected, String? error})? onStateChange;
  final String defaultApplicationId;

  WebSocketChannel? _ch;
  StreamSubscription<dynamic>? _sub;
  Timer? _heartbeat;
  Timer? _reconnectTimer;
  int? _seq;
  bool _acked = true;
  bool _ready = false;
  bool _closed = false;
  bool _authRejected = false;

  /// Latest presence to (re)apply once READY / after a reconnect. null = clear.
  DiscordActivity? _pending;
  String _pendingStatus = 'online';

  bool get isReady => _ready;

  void connect() {
    _closed = false;
    _authRejected = false;
    onStateChange?.call(connected: false);
    _open();
  }

  void _open() {
    _cleanupSocket();
    _ready = false;
    debugPrint('[premid] gateway opening ${DiscordConfig.gatewayUrl}');
    try {
      _ch = WebSocketChannel.connect(Uri.parse(DiscordConfig.gatewayUrl));
      _sub = _ch!.stream.listen(
        _onMessage,
        onDone: _onDone,
        onError: (e, st) {
          debugPrint('[premid] gateway socket error: $e');
          _onDone();
        },
        cancelOnError: true,
      );
    } catch (e) {
      debugPrint('[premid] gateway connect failed: $e');
      onStateChange?.call(connected: false, error: 'Connection failed: $e');
      _scheduleReconnect();
    }
  }

  void _onMessage(dynamic raw) {
    Map<String, dynamic> msg;
    try {
      msg = jsonDecode(raw as String) as Map<String, dynamic>;
    } catch (e) {
      debugPrint('[premid] gateway bad json: $e');
      return;
    }
    if (msg['s'] != null) _seq = (msg['s'] as num).toInt();
    switch (msg['op'] as int?) {
      case 10: // HELLO
        final interval =
            ((msg['d'] as Map)['heartbeat_interval'] as num).toInt();
        debugPrint(
          '[premid] gateway HELLO heartbeat=${interval}ms — identifying',
        );
        _startHeartbeat(interval);
        _identify();
      case 11: // heartbeat ACK
        _acked = true;
      case 1: // server requested a heartbeat
        _sendHeartbeat();
      case 7: // must reconnect
        debugPrint('[premid] gateway requested reconnect (op 7)');
        _reconnect();
      case 9: // invalid session
        debugPrint('[premid] gateway invalid session (op 9)');
        unawaited(_onInvalidSession());
        return;
      case 0: // dispatch
        final t = msg['t'] as String?;
        if (t == 'READY') {
          _ready = true;
          final user = (msg['d'] as Map?)?['user'] as Map?;
          final id = '${user?['id'] ?? ''}';
          final username = '${user?['username'] ?? ''}';
          final display = '${user?['global_name'] ?? username}';
          final avatarHash = user?['avatar'] as String?;
          debugPrint('[premid] gateway READY as $username — pushing presence');
          if (id.isNotEmpty || username.isNotEmpty) {
            onReady?.call(
              DiscordGatewayUser(
                id: id,
                username: username,
                displayName: display,
                avatarHash: avatarHash,
              ),
            );
          }
          onStateChange?.call(connected: true);
          _sendPresence(_pending, _pendingStatus);
        }
    }
  }

  void _identify() {
    debugPrint('[premid] gateway IDENTIFY');
    _send({
      'op': 2,
      'd': {
        'token': _token,
        'capabilities': 0,
        'properties': {
          'os': 'Android',
          'browser': 'Discord Android',
          'device': 'Android',
        },
        'presence': {
          'status': _pendingStatus,
          'since': 0,
          'activities': [],
          'afk': false,
        },
        'compress': false,
      },
    });
  }

  /// Set (or clear, with null) the presence. Buffered until READY.
  void setPresence(DiscordActivity? activity, {String status = 'online'}) {
    _pending = activity;
    _pendingStatus = status;
    if (_ready) {
      _sendPresence(activity, status);
    } else {
      debugPrint(
        '[premid] presence queued until READY: '
        '${activity == null ? "clear" : "app=${activity.applicationId} ${activity.name}"}',
      );
    }
  }

  /// Push an empty activity list, wait briefly for the frame to flush, then
  /// close the socket so no stale activity lingers on the profile.
  Future<void> clearThenClose() async {
    if (_closed) return;
    setPresence(null, status: _pendingStatus);
    await Future<void>.delayed(const Duration(milliseconds: 350));
    await close();
  }

  void _sendPresence(DiscordActivity? a, String status) {
    final appId = a?.applicationId ?? defaultApplicationId;
    debugPrint(
      a == null
          ? '[premid] sending presence clear'
          : '[premid] sending presence app=$appId type=${a.type} '
                'name="${a.name}" details=${a.details} state=${a.state} '
                'start=${a.startMs} end=${a.endMs}',
    );
    _send({
      'op': 3,
      'd': discordPresenceUpdate(a, appId, status: status),
    });
  }

  void _startHeartbeat(int intervalMs) {
    _heartbeat?.cancel();
    _acked = true;
    _heartbeat = Timer.periodic(Duration(milliseconds: intervalMs), (_) {
      if (!_acked) {
        debugPrint('[premid] gateway heartbeat missed — reconnecting');
        _reconnect();
        return;
      }
      _sendHeartbeat();
    });
  }

  Future<void> _onInvalidSession() async {
    if (onAuthFailure != null) {
      await onAuthFailure!();
      if (_closed || _gatewayDropped()) return;
    }
    _reconnect();
  }

  bool _gatewayDropped() => _closed || _ch == null;

  void updateToken(String token) {
    _token = token;
    _authRejected = false;
    debugPrint('[premid] gateway token updated — re-identifying');
    _reconnect();
  }

  void _sendHeartbeat() {
    _acked = false;
    _send({'op': 1, 'd': _seq});
  }

  void _send(Map<String, dynamic> data) {
    try {
      _ch?.sink.add(jsonEncode(data));
    } catch (e) {
      debugPrint('[premid] gateway send failed: $e');
    }
  }

  void _onDone() {
    final code = _ch?.closeCode;
    debugPrint(
      '[premid] gateway socket closed code=$code ready=$_ready closed=$_closed',
    );
    if (_closed) return;
    // 4004 = Authentication failed; 4010/4011/4012/4013/4014 = fatal config.
    if (code == 4004) {
      _authRejected = true;
      _cleanupSocket();
      onStateChange?.call(
        connected: false,
        error: 'Invalid Discord token (code 4004).',
      );
      unawaited(onAuthFailure?.call());
      return;
    }
    onStateChange?.call(
      connected: false,
      error: code != null ? 'Disconnected (code $code). Reconnecting…' : null,
    );
    if (!_authRejected) _scheduleReconnect();
  }

  void _scheduleReconnect() {
    _cleanupSocket();
    if (_closed || _authRejected) return;
    _reconnectTimer?.cancel();
    debugPrint('[premid] gateway reconnect in 5s');
    _reconnectTimer = Timer(const Duration(seconds: 5), () {
      if (!_closed && !_authRejected) _open();
    });
  }

  void _reconnect() {
    if (_closed || _authRejected) return;
    _open();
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
    _cleanupSocket();
    _pending = null;
    onStateChange?.call(connected: false);
  }
}
