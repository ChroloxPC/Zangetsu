import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/discord/discord_desktop_ipc_gateway.dart';
import 'package:watch_app/core/discord/discord_presence.dart';

void main() {
  late Directory dir;
  ServerSocket? server;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('discord_desktop_ipc');
  });

  tearDown(() async {
    await server?.close();
    server = null;
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  List<(int, Map<String, dynamic>)> decodeFrames(BytesBuilder builder) {
    final bytes = builder.takeBytes();
    final out = <(int, Map<String, dynamic>)>[];
    var offset = 0;
    while (offset + 8 <= bytes.length) {
      final header = ByteData.sublistView(bytes, offset, offset + 8);
      final op = header.getUint32(0, Endian.little);
      final len = header.getUint32(4, Endian.little);
      if (offset + 8 + len > bytes.length) break;
      final jsonMap =
          jsonDecode(utf8.decode(Uint8List.sublistView(bytes, offset + 8, offset + 8 + len)))
              as Map<String, dynamic>;
      out.add((op, jsonMap));
      offset += 8 + len;
    }
    if (offset < bytes.length) {
      builder.add(Uint8List.sublistView(bytes, offset));
    }
    return out;
  }

  test('performs READY handshake with client_id and sends SET_ACTIVITY without smallImage/buttons', () async {
    final sockPath = '${dir.path}/discord-ipc-0';
    server = await ServerSocket.bind(
      InternetAddress(sockPath, type: InternetAddressType.unix),
      0,
    );

    final received = <(int, Map<String, dynamic>)>[];
    final clientConnected = Completer<Socket>();
    server!.listen((client) {
      clientConnected.complete(client);
      final buf = BytesBuilder(copy: false);
      client.listen((chunk) {
        buf.add(chunk);
        for (final frame in decodeFrames(buf)) {
          received.add(frame);
          if (frame.$1 == 0) {
            client.add(
              DiscordDesktopIpcGateway.encodeFrame(1, {
                'cmd': 'DISPATCH',
                'evt': 'READY',
                'data': {'v': 1},
              }),
            );
          }
        }
      });
    });

    var readyCount = 0;
    final rejections = <String>[];
    final gateway = DiscordDesktopIpcGateway(
      applicationId: SpoofService.netflix.referenceAppId,
      ipcPathsOverride: () => [sockPath],
      isWindowsOverride: false,
      onReady: () => readyCount++,
      onRejected: rejections.add,
    );

    try {
      gateway.connect();
      gateway.setPresence(
        DiscordActivity(
          name: SpoofService.netflix.label,
          type: 3,
          details: 'Dark',
          state: 'Episode 1 · Secrets',
          largeImage: SpoofService.netflix.logoUrl,
          largeText: 'Dark',
          startMs: 1_700_000_000_000,
          endMs: 1_700_003_600_000,
        ),
      );

      await clientConnected.future;
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(rejections, isEmpty);
      expect(readyCount, 1);
      expect(received.first.$1, 0);
      expect(received.first.$2['v'], 1);
      expect(received.first.$2['client_id'], '926541425682829352');

      final setAct = received.last;
      expect(setAct.$1, 1);
      expect(setAct.$2['cmd'], 'SET_ACTIVITY');
      final act = Map<String, dynamic>.from(
        (setAct.$2['args'] as Map)['activity'] as Map,
      );
      expect(act.containsKey('name'), isFalse);
      expect(act['type'], 3);
      expect(act['details'], 'Dark');
      expect(act['state'], 'Episode 1 · Secrets');
      expect(act['timestamps'], {'start': 1700000000, 'end': 1700003600});
      final assets = Map<String, dynamic>.from(act['assets'] as Map);
      expect(assets['large_image'], SpoofService.netflix.logoUrl);
      expect(assets.containsKey('small_image'), isFalse);
      expect(act.containsKey('buttons'), isFalse);

      await gateway.clearThenClose();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final clearFrame = received.last;
      expect(clearFrame.$2['cmd'], 'SET_ACTIVITY');
      expect((clearFrame.$2['args'] as Map).containsKey('activity'), isFalse);
    } finally {
      await gateway.close();
    }
  });

  test('reports rejection when Discord IPC returns ERROR or socket is unavailable', () async {
    final sockPath = '${dir.path}/discord-ipc-0';
    server = await ServerSocket.bind(
      InternetAddress(sockPath, type: InternetAddressType.unix),
      0,
    );
    server!.listen((client) {
      final buf = BytesBuilder(copy: false);
      client.listen((chunk) {
        buf.add(chunk);
        for (final frame in decodeFrames(buf)) {
          if (frame.$1 == 0) {
            client.add(
              DiscordDesktopIpcGateway.encodeFrame(1, {
                'cmd': 'DISPATCH',
                'evt': 'ERROR',
                'data': {'code': 4000, 'message': 'Invalid client ID'},
              }),
            );
          }
        }
      });
    });

    final rejections = <String>[];
    final gateway = DiscordDesktopIpcGateway(
      applicationId: SpoofService.crunchyroll.referenceAppId,
      ipcPathsOverride: () => [sockPath],
      isWindowsOverride: false,
      onRejected: rejections.add,
    );
    gateway.connect();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(rejections, isNotEmpty);
    expect(rejections.first, contains('Invalid client ID'));
    await gateway.close();

    // Missing socket reports unavailability.
    final missingRejections = <String>[];
    final missing = DiscordDesktopIpcGateway(
      applicationId: SpoofService.netflix.referenceAppId,
      ipcPathsOverride: () => ['${dir.path}/nonexistent-ipc-0'],
      isWindowsOverride: false,
      onRejected: missingRejections.add,
    );
    missing.connect();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(missingRejections, isNotEmpty);
    expect(missingRejections.first, contains('No running Discord desktop IPC socket'));
    await missing.close();
  });
}
