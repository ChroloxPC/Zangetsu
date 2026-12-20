import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/discord/discord_platform_spoofer.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class _FakeWebSocketSink extends Fake implements WebSocketSink {
  _FakeWebSocketSink(this._onAdd, this._onClose);

  final void Function(dynamic data) _onAdd;
  final Future<void> Function([int? closeCode, String? closeReason]) _onClose;

  @override
  void add(dynamic data) => _onAdd(data);

  @override
  Future<void> close([int? closeCode, String? closeReason]) =>
      _onClose(closeCode, closeReason);
}

class _FakeWebSocketChannel extends Fake implements WebSocketChannel {
  _FakeWebSocketChannel()
    : _incoming = StreamController<dynamic>.broadcast();

  final StreamController<dynamic> _incoming;
  final List<dynamic> sentMessages = [];
  int? _closeCode;

  late final WebSocketSink _sink = _FakeWebSocketSink(
    sentMessages.add,
    ([code, _]) async {
      _closeCode = code;
      await _incoming.close();
    },
  );

  void pushServerJson(Map<String, dynamic> data) {
    if (!_incoming.isClosed) _incoming.add(jsonEncode(data));
  }

  @override
  Stream<dynamic> get stream => _incoming.stream;

  @override
  WebSocketSink get sink => _sink;

  @override
  int? get closeCode => _closeCode;

  @override
  String? get closeReason => null;

  @override
  String? get protocol => null;

  @override
  Future<void> get ready => Future.value();
}

void main() {
  test('all 7 platforms expose expected discord-platform-spoofer properties', () {
    expect(SpoofPlatform.values.length, 7);
    expect(SpoofPlatform.desktop.properties['browser'], 'Discord Client');
    expect(SpoofPlatform.web.properties['browser'], 'Discord Web');
    expect(SpoofPlatform.ios.properties['os'], 'iOS');
    expect(SpoofPlatform.android.properties['device'], 'Pixel 8');
    expect(SpoofPlatform.xbox.properties['device'], 'Xbox Series X');
    expect(SpoofPlatform.playstation.properties['device'], 'PlayStation 5');
    expect(SpoofPlatform.vr.properties['browser'], 'Discord VR');
  });

  test('spoofer connects selected platforms and tracks SESSIONS_REPLACE', () async {
    final sockets = <_FakeWebSocketChannel>[];
    String? storedToken = 'user-token-123';

    final spoofer = DiscordPlatformSpoofer(
      webSocketFactory: (_, {headers}) {
        final ch = _FakeWebSocketChannel();
        sockets.add(ch);
        return ch;
      },
      readToken: () async => storedToken,
      writeToken: (t) async => storedToken = t,
      clearToken: () async => storedToken = null,
      getActivities: () => [
        {'name': 'Crunchyroll', 'type': 3},
      ],
      staggerDelay: Duration.zero,
    );

    await spoofer.init();
    await spoofer.setAllPlatforms(false);
    await spoofer.togglePlatform(SpoofPlatform.desktop, true);
    await spoofer.togglePlatform(SpoofPlatform.vr, true);
    await spoofer.setMasterEnabled(true);

    expect(sockets.length, 2);

    for (final ch in sockets) {
      ch.pushServerJson({
        'op': 10,
        'd': {'heartbeat_interval': 45000},
      });
    }
    await Future<void>.delayed(Duration.zero);

    final payloads = sockets
        .map((s) => jsonDecode(s.sentMessages.first as String) as Map)
        .toList();
    expect(payloads[0]['op'], 2);
    expect(payloads[0]['d']['token'], 'user-token-123');
    expect(payloads[0]['d']['capabilities'], 0);
    expect((payloads[0]['d']['presence']['activities'] as List).single['name'], 'Crunchyroll');
    expect(
      {payloads[0]['d']['properties']['browser'], payloads[1]['d']['properties']['browser']},
      {'Discord Client', 'Discord VR'},
    );

    sockets[0].pushServerJson({
      'op': 0,
      't': 'READY',
      'd': {
        'user': {'username': 'spyou_tester'},
      },
    });
    sockets[0].pushServerJson({
      'op': 0,
      't': 'SESSIONS_REPLACE',
      'd': [
        {
          'client_info': {'client': 'desktop'},
        },
        {
          'client_info': {'client': 'vr'},
        },
      ],
    });
    await Future<void>.delayed(Duration.zero);

    expect(spoofer.spoofedUsername, 'spyou_tester');
    expect(spoofer.readyCount, 1);
    expect(spoofer.activeSessionClients, ['desktop', 'vr']);

    await spoofer.setIncognito(true);
    expect(spoofer.readyCount, 0);
    expect(spoofer.activeSessionClients, isEmpty);

    await spoofer.stopAll();
  });

  test('spoofer selects zero platforms by default to avoid multi-socket token flags', () async {
    final spoofer = DiscordPlatformSpoofer(
      readToken: () async => 'user-token-123',
      writeToken: (_) async {},
      clearToken: () async {},
    );
    await spoofer.init();
    expect(spoofer.selectedPlatforms, isEmpty);
    await spoofer.setMasterEnabled(true);
    expect(spoofer.readyCount, 0);
    await spoofer.stopAll();
  });
}
