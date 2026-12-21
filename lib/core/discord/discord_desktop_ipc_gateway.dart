import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'discord_config.dart';
import 'discord_gateway.dart';
import 'discord_presence.dart';

/// Discord Desktop Local IPC RPC transport (`discord-ipc-0`..`9`).
///
/// Connects to a locally running Discord desktop client without reusing OAuth
/// tokens from another application. The handshake passes `client_id` directly
/// (`op = 0`), allowing Discord to display the selected application's
/// registered header icon and name when accepted.
class DiscordDesktopIpcGateway extends DiscordGateway {
  DiscordDesktopIpcGateway({
    super.applicationId = DiscordConfig.applicationId,
    super.onAuthFailure,
    this.onReady,
    this.onRejected,
    this.ipcPathsOverride,
    this.socketConnectorOverride,
    this.isWindowsOverride,
  }) : super('');

  static const int _opHandshake = 0;
  static const int _opFrame = 1;
  static const int _opClose = 2;

  final void Function()? onReady;
  final void Function(String reason)? onRejected;
  final List<String> Function()? ipcPathsOverride;
  final Future<Socket> Function(String path)? socketConnectorOverride;
  final bool? isWindowsOverride;

  Socket? _socket;
  StreamSubscription<Uint8List>? _sub;
  final BytesBuilder _rxBuffer = BytesBuilder(copy: false);
  bool _ready = false;
  bool _closed = false;
  bool _hasPending = false;
  bool _rejectedNotified = false;
  int _nonce = 0;
  DiscordActivity? _pending;

  /// Encodes one Discord IPC frame (`[uint32 op][uint32 len][utf8 json]`).
  static Uint8List encodeFrame(int op, Map<String, dynamic> payload) {
    final body = utf8.encode(jsonEncode(payload));
    final out = Uint8List(8 + body.length);
    final header = ByteData.sublistView(out, 0, 8);
    header.setUint32(0, op, Endian.little);
    header.setUint32(4, body.length, Endian.little);
    out.setRange(8, out.length, body);
    return out;
  }

  /// Candidate POSIX Unix domain socket paths checked for `discord-ipc-0..9`.
  static List<String> candidateSocketPaths({Map<String, String>? env}) {
    final e = env ?? Platform.environment;
    final dirs = <String>[
      if (e['XDG_RUNTIME_DIR'] case final xdg? when xdg.isNotEmpty) ...[
        xdg,
        '$xdg/app/com.discordapp.Discord',
        '$xdg/snap.discord',
      ],
      if (e['TMPDIR'] case final tmp? when tmp.isNotEmpty) tmp,
      '/tmp',
    ];
    final seen = <String>{};
    final out = <String>[];
    for (final rawDir in dirs) {
      final dir = rawDir.endsWith('/')
          ? rawDir.substring(0, rawDir.length - 1)
          : rawDir;
      if (!seen.add(dir)) continue;
      for (var i = 0; i < 10; i++) {
        out.add('$dir/discord-ipc-$i');
      }
    }
    return out;
  }

  @override
  void connect() {
    _closed = false;
    _rejectedNotified = false;
    unawaited(_open());
  }

  Future<void> _open() async {
    if (_closed) return;
    if (kIsWeb) {
      _notifyRejected('Local Discord IPC is unavailable on web.');
      return;
    }
    final isWindows = isWindowsOverride ?? Platform.isWindows;
    if (isWindows && socketConnectorOverride == null) {
      _notifyRejected(
        'Windows named-pipe local IPC (\\\\.\\pipe\\discord-ipc-0) is not '
        'implemented in pure Dart without Win32 FFI; desktop IPC requires '
        'POSIX Unix domain sockets (Linux/macOS).',
      );
      return;
    }

    final paths = ipcPathsOverride?.call() ?? candidateSocketPaths();
    Socket? connected;
    for (final path in paths) {
      if (_closed) return;
      try {
        connected = socketConnectorOverride != null
            ? await socketConnectorOverride!(path)
            : await Socket.connect(
                InternetAddress(path, type: InternetAddressType.unix),
                0,
                timeout: const Duration(milliseconds: 800),
              );
        break;
      } catch (_) {
        // Try next discord-ipc slot.
      }
    }
    if (_closed) {
      await connected?.close();
      return;
    }
    if (connected == null) {
      _notifyRejected(
        'No running Discord desktop IPC socket (discord-ipc-0..9) found for '
        'App ID $applicationId.',
      );
      return;
    }

    _socket = connected;
    _sub = connected.listen(
      _onData,
      onError: (Object e, StackTrace st) {
        if (!_ready && !_closed) {
          _notifyRejected('Discord IPC handshake error for App ID $applicationId: $e');
        }
        unawaited(close());
      },
      onDone: () {
        if (!_ready && !_closed) {
          _notifyRejected(
            'Discord closed the local IPC connection for App ID $applicationId '
            'before completing the READY handshake.',
          );
        }
        unawaited(close());
      },
      cancelOnError: true,
    );

    try {
      connected.add(
        encodeFrame(_opHandshake, {'v': 1, 'client_id': applicationId}),
      );
    } catch (e) {
      _notifyRejected('Failed to send Discord IPC handshake: $e');
      await close();
    }
  }

  void _onData(Uint8List chunk) {
    if (_closed) return;
    _rxBuffer.add(chunk);
    var buffered = _rxBuffer.takeBytes();
    var offset = 0;
    while (offset + 8 <= buffered.length) {
      final header = ByteData.sublistView(buffered, offset, offset + 8);
      final op = header.getUint32(0, Endian.little);
      final len = header.getUint32(4, Endian.little);
      if (len > 1024 * 1024) {
        _notifyRejected('Discord IPC sent oversized frame ($len bytes).');
        unawaited(close());
        return;
      }
      if (offset + 8 + len > buffered.length) break;
      final payloadBytes = Uint8List.sublistView(
        buffered,
        offset + 8,
        offset + 8 + len,
      );
      offset += 8 + len;
      _handleFrame(op, payloadBytes);
    }
    if (offset < buffered.length) {
      _rxBuffer.add(Uint8List.sublistView(buffered, offset));
    }
  }

  void _handleFrame(int op, Uint8List payloadBytes) {
    if (op == _opClose) {
      _notifyRejected(
        'Discord rejected or closed local IPC session for App ID $applicationId.',
      );
      unawaited(close());
      return;
    }
    Map<String, dynamic> msg;
    try {
      final decoded = jsonDecode(utf8.decode(payloadBytes));
      if (decoded is! Map<String, dynamic>) return;
      msg = decoded;
    } catch (e) {
      debugPrint('[discord] desktop IPC bad json: $e');
      return;
    }

    final cmd = msg['cmd'] as String?;
    final evt = msg['evt'] as String?;
    if (evt == 'ERROR') {
      final data = msg['data'];
      final message = data is Map ? (data['message'] ?? data['code']) : data;
      _notifyRejected(
        'Discord IPC rejected App ID $applicationId ($cmd): ${message ?? 'unknown error'}',
      );
      return;
    }
    if (cmd == 'DISPATCH' && evt == 'READY') {
      _ready = true;
      onReady?.call();
      if (_hasPending) {
        _sendSetActivity(_pending);
      }
    }
  }

  @override
  void setPresence(DiscordActivity? activity, {String status = 'online'}) {
    if (_closed) return;
    _pending = activity;
    _hasPending = true;
    if (_ready) {
      _sendSetActivity(activity);
    }
  }

  void _sendSetActivity(DiscordActivity? activity) {
    final socket = _socket;
    if (socket == null || _closed || !_ready) return;
    final args = <String, dynamic>{
      'pid': pid,
      if (activity != null) 'activity': activity.toLocalRpcJson(),
    };
    try {
      socket.add(
        encodeFrame(_opFrame, {
          'cmd': 'SET_ACTIVITY',
          'args': args,
          'nonce': 'z-${++_nonce}',
        }),
      );
    } catch (e) {
      _notifyRejected('Failed to send SET_ACTIVITY over Discord IPC: $e');
    }
  }

  @override
  void updateToken(String token) {
    // Local desktop IPC authorizes by client_id on the socket, not OAuth tokens.
  }

  @override
  Future<void> clearThenClose() async {
    if (_closed) return;
    if (_ready) {
      _sendSetActivity(null);
      try {
        await _socket?.flush().timeout(const Duration(milliseconds: 250));
      } catch (_) {}
    }
    await close();
  }

  void _notifyRejected(String reason) {
    if (_rejectedNotified) return;
    _rejectedNotified = true;
    debugPrint('[discord] desktop IPC rejected: $reason');
    onRejected?.call(reason);
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _ready = false;
    _hasPending = false;
    _pending = null;
    final sub = _sub;
    final socket = _socket;
    _sub = null;
    _socket = null;
    await sub?.cancel();
    try {
      await socket?.close();
    } catch (_) {
      socket?.destroy();
    }
  }
}
