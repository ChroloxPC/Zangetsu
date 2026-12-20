import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../platform/apple_tv.dart';
import 'discord_config.dart';
import 'discord_gateway.dart';
import 'discord_presence.dart';

bool get supportsNativeDiscordPresence =>
    !kIsWeb &&
    !isAppleTv &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// Phone activity transport; the SDK owns authentication and reconnection.
class DiscordSdkGateway extends DiscordGateway {
  DiscordSdkGateway(String token, {super.onAuthFailure})
    : _token = token,
      super('');

  static DiscordSdkGateway? _owner;
  static const _channel = MethodChannel('zangetsu/discord_presence');
  String _token;
  bool _started = false;
  bool _closed = false;
  bool _hasPending = false;
  DiscordActivity? _activity;
  String _status = 'online';
  DiscordGateway? _fallback;

  @override
  void connect() {
    _closed = false;
    _owner = this;
    _channel.setMethodCallHandler((call) async {
      if (_closed) return;
      if (call.method == 'authFailed') {
        await onAuthFailure?.call();
      } else {
        debugPrint('[discord] SDK ${call.method}: ${call.arguments}');
      }
    });
    unawaited(_start());
  }

  Future<void> _start() async {
    _started = false;
    var unavailable = false;
    try {
      await _channel.invokeMethod<void>('start', {
        'applicationId': DiscordConfig.applicationId,
        'token': _token,
      });
    } on PlatformException catch (e) {
      debugPrint('[discord] SDK start failed: ${e.code}');
      unavailable = e.code == 'DISCORD_SDK_UNAVAILABLE';
      if (!unavailable) return;
    } on MissingPluginException {
      debugPrint('[discord] SDK unavailable on this build');
      unavailable = true;
    }
    if (_closed || !identical(_owner, this)) return;
    if (unavailable) {
      // Proprietary SDK is absent (e.g. ZANGETSU_NO_DISCORD=1 CI builds):
      // fall back to the pure-Dart OAuth2 WebSocket Gateway.
      final bearer = _token.startsWith('Bearer ') ? _token : 'Bearer $_token';
      _fallback ??= DiscordGateway(bearer, onAuthFailure: onAuthFailure);
      _fallback!.connect();
      if (_hasPending) _fallback!.setPresence(_activity, status: _status);
      return;
    }
    _started = true;
    if (_hasPending) _send();
  }

  Future<bool> _invoke(String method, [Object? arguments]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
      return true;
    } on PlatformException catch (e) {
      debugPrint('[discord] SDK $method failed: ${e.code}');
    } on MissingPluginException {
      debugPrint('[discord] SDK unavailable on this build');
    }
    return false;
  }

  @override
  void updateToken(String token) {
    if (_closed) return;
    _token = token.startsWith('Bearer ') ? token.substring(7) : token;
    if (_fallback != null) {
      _fallback!.updateToken(
        token.startsWith('Bearer ') ? token : 'Bearer $token',
      );
      return;
    }
    unawaited(_start());
  }

  @override
  void setPresence(DiscordActivity? activity, {String status = 'online'}) {
    if (_closed) return;
    _activity = activity;
    _status = status;
    _hasPending = true;
    if (_fallback != null) {
      _fallback!.setPresence(activity, status: status);
      return;
    }
    if (_started) _send();
  }

  void _send() {
    if (!identical(_owner, this)) return;
    unawaited(
      _invoke(_activity == null ? 'clear' : 'update', {
        'activity': _activity?.toJson(DiscordConfig.applicationId),
        'status': _status,
      }),
    );
  }

  @override
  Future<void> clearThenClose() async {
    if (_closed) return;
    if (_fallback != null) {
      _closed = true;
      await _fallback!.clearThenClose();
      _fallback = null;
      if (identical(_owner, this)) {
        _owner = null;
        _channel.setMethodCallHandler(null);
      }
      return;
    }
    setPresence(null, status: _status);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await close();
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _started = false;
    _activity = null;
    if (_fallback != null) {
      await _fallback!.close();
      _fallback = null;
    }
    // A delayed close from an old toggle must not shut down its replacement.
    if (!identical(_owner, this)) return;
    _owner = null;
    _channel.setMethodCallHandler(null);
    await _invoke('close');
  }
}
