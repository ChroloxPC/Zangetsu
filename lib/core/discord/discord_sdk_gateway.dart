import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../platform/apple_tv.dart';
import 'discord_config.dart';
import 'discord_gateway.dart';
import 'discord_presence.dart';

@visibleForTesting
bool? debugSupportsNativeDiscordPresenceOverride;

@visibleForTesting
bool? debugSupportsDesktopDiscordIpcOverride;

bool get supportsNativeDiscordPresence =>
    debugSupportsNativeDiscordPresenceOverride ??
    (!kIsWeb &&
        !isAppleTv &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS));

bool get supportsDesktopDiscordIpc =>
    debugSupportsDesktopDiscordIpcOverride ??
    (!kIsWeb &&
        !isAppleTv &&
        (defaultTargetPlatform == TargetPlatform.linux ||
            defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.windows));

/// True where either Social SDK (mobile) or Desktop local IPC supports
/// selecting Crunchyroll/Netflix Rich Presence profiles.
bool get supportsProfileIdentitySwitching =>
    supportsNativeDiscordPresence || supportsDesktopDiscordIpc;

/// Phone activity transport; supports both OAuth gateway mode (matching token
/// required) and tokenless Android local RPC IPC (`IDiscordRpcService`).
class DiscordSdkGateway extends DiscordGateway {
  DiscordSdkGateway(
    String? token, {
    super.onAuthFailure,
    super.applicationId = DiscordConfig.applicationId,
    this.onPublished,
    this.onRejected,
  }) : _token = (token != null && token.isNotEmpty) ? token : null,
       super('');

  static DiscordSdkGateway? _owner;
  static const _channel = MethodChannel('zangetsu/discord_presence');
  final void Function()? onPublished;
  final void Function(String reason)? onRejected;
  String? _token;
  bool get useLocalRpc => _token == null || _token!.isEmpty;
  bool _started = false;
  bool _closed = false;
  bool _hasPending = false;
  DiscordActivity? _activity;
  String _status = 'online';

  @override
  void connect() {
    _closed = false;
    _owner = this;
    _channel.setMethodCallHandler((call) async {
      if (_closed) return;
      if (call.method == 'authFailed') {
        onRejected?.call(
          'Discord rejected authorization for App ID $applicationId.',
        );
        if (!useLocalRpc) {
          await onAuthFailure?.call();
        }
      } else {
        final msg = '${call.arguments ?? ''}';
        if (call.method == 'status') {
          if (msg == 'published:ok' ||
              (!useLocalRpc && msg.startsWith('connection:Ready'))) {
            onPublished?.call();
          } else if (msg.contains(':error=') ||
              msg.contains('detail=4004') ||
              msg.contains('handshake rejected') ||
              msg.contains('handshake failed') ||
              msg.contains('client not installed') ||
              msg.contains('unavailable')) {
            onRejected?.call(msg);
          }
        }
        debugPrint('[discord] SDK ${call.method}: ${call.arguments}');
      }
    });
    unawaited(_start());
  }

  Future<void> _start() async {
    _started = false;
    final started = await _invoke('start', {
      'applicationId': applicationId,
      if (!useLocalRpc) 'token': _token,
    });
    if (_closed || !started || !identical(_owner, this)) return;
    _started = true;
    if (_hasPending) _send();
  }

  Future<bool> _invoke(String method, [Object? arguments]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
      return true;
    } on PlatformException catch (e) {
      onRejected?.call(e.message ?? e.code);
      debugPrint('[discord] SDK $method failed: ${e.code}');
    } on MissingPluginException {
      if (useLocalRpc) {
        onRejected?.call(
          'Native Discord Social SDK bridge is unavailable in this build.',
        );
      }
      debugPrint('[discord] SDK unavailable on this build');
    }
    return false;
  }

  @override
  void updateToken(String token) {
    if (_closed || useLocalRpc) return;
    _token = token.startsWith('Bearer ') ? token.substring(7) : token;
    unawaited(_start());
  }

  @override
  void setPresence(DiscordActivity? activity, {String status = 'online'}) {
    if (_closed) return;
    _activity = activity;
    _status = status;
    _hasPending = true;
    if (_started) _send();
  }

  void _send() {
    if (!identical(_owner, this)) return;
    unawaited(
      _invoke(_activity == null ? 'clear' : 'update', {
        'activity': _activity?.toJson(applicationId),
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
    _activity = null;
    // A delayed close from an old toggle must not shut down its replacement.
    if (!identical(_owner, this)) return;
    _owner = null;
    _channel.setMethodCallHandler(null);
    await _invoke('close');
  }
}
