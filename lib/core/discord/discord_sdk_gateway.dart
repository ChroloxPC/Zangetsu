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
  DiscordSdkGateway(
    String token, {
    super.onAuthFailure,
    this.onUnavailable,
  }) : _token = token,
       super('');

  final Future<void> Function()? onUnavailable;

  static DiscordSdkGateway? _owner;
  static const _channel = MethodChannel('zangetsu/discord_presence');
  String _token;
  bool _started = false;
  bool _closed = false;
  bool _hasPending = false;
  String? _activeAppId;
  int _sessionGen = 0;
  DiscordActivity? _activity;
  String _status = 'online';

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
    final targetAppId =
        _activity?.applicationId ?? DiscordConfig.applicationId;
    _activeAppId = targetAppId;
    final gen = ++_sessionGen;
    unawaited(_start(targetAppId, gen));
  }

  Future<void> _start(String applicationId, int gen) async {
    _started = false;
    final started = await _invoke('start', {
      'applicationId': applicationId,
      'token': _token,
    });
    if (_closed ||
        !started ||
        gen != _sessionGen ||
        !identical(_owner, this)) {
      return;
    }
    _started = true;
    if (_hasPending) _send();
  }

  Future<void> _switchApplication(
    String targetAppId,
    int gen,
    bool wasStarted,
  ) async {
    if (wasStarted) {
      await _invoke('clear', {'status': _status});
      if (_closed || gen != _sessionGen || !identical(_owner, this)) return;
      await _invoke('close');
      if (_closed || gen != _sessionGen || !identical(_owner, this)) return;
    }
    await _start(targetAppId, gen);
  }

  Future<bool> _invoke(String method, [Object? arguments]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
      return true;
    } on PlatformException catch (e) {
      debugPrint('[discord] SDK $method failed: ${e.code}');
      if (e.code == 'DISCORD_SDK_UNAVAILABLE' &&
          method == 'start' &&
          !_closed &&
          identical(_owner, this)) {
        final cb = onUnavailable;
        if (cb != null) unawaited(cb());
      }
    } on MissingPluginException {
      debugPrint('[discord] SDK unavailable on this build');
      if (method == 'start' && !_closed && identical(_owner, this)) {
        final cb = onUnavailable;
        if (cb != null) unawaited(cb());
      }
    }
    return false;
  }

  @override
  void updateToken(String token) {
    if (_closed) return;
    _token = token.startsWith('Bearer ') ? token.substring(7) : token;
    final targetAppId =
        _activity?.applicationId ?? _activeAppId ?? DiscordConfig.applicationId;
    _activeAppId = targetAppId;
    final gen = ++_sessionGen;
    unawaited(_start(targetAppId, gen));
  }

  @override
  void setPresence(DiscordActivity? activity, {String status = 'online'}) {
    if (_closed) return;
    _activity = activity;
    _status = status;
    _hasPending = true;
    if (activity == null) {
      if (_started) _send();
      return;
    }
    final targetAppId = activity.applicationId ?? DiscordConfig.applicationId;
    if (_activeAppId != targetAppId) {
      final wasStarted = _started;
      _started = false;
      _activeAppId = targetAppId;
      final gen = ++_sessionGen;
      debugPrint(
        '[discord] SDK switching applicationId -> $targetAppId',
      );
      unawaited(_switchApplication(targetAppId, gen, wasStarted));
      return;
    }
    if (_started) _send();
  }

  void _send() {
    if (!identical(_owner, this)) return;
    final appId =
        _activity?.applicationId ?? _activeAppId ?? DiscordConfig.applicationId;
    unawaited(
      _invoke(_activity == null ? 'clear' : 'update', {
        'activity': _activity?.toJson(appId),
        'status': _status,
      }),
    );
  }

  @override
  Future<void> clearThenClose() async {
    if (_closed) return;
    setPresence(null, status: _status);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await close();
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _started = false;
    _activeAppId = null;
    ++_sessionGen;
    _activity = null;
    // A delayed close from an old toggle must not shut down its replacement.
    if (!identical(_owner, this)) return;
    _owner = null;
    _channel.setMethodCallHandler(null);
    await _invoke('close');
  }
}
