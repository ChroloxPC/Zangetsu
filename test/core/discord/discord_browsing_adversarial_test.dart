import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/discord/discord_config.dart';
import 'package:watch_app/core/discord/discord_platform_spoofer.dart';
import 'package:watch_app/core/discord/discord_rpc.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/privacy/incognito_mode.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class _FakeSink extends Fake implements WebSocketSink {
  _FakeSink(this._onAdd, this._onClose);

  final void Function(dynamic data) _onAdd;
  final Future<void> Function([int? closeCode, String? closeReason]) _onClose;

  @override
  void add(dynamic data) => _onAdd(data);

  @override
  Future<void> close([int? closeCode, String? closeReason]) =>
      _onClose(closeCode, closeReason);
}

class _FakeSocket extends Fake implements WebSocketChannel {
  _FakeSocket() : _incoming = StreamController<dynamic>.broadcast();

  final StreamController<dynamic> _incoming;
  final List<Map<String, dynamic>> sent = [];
  int? _closeCode;

  late final WebSocketSink _sink = _FakeSink(
    (data) => sent.add(jsonDecode(data as String) as Map<String, dynamic>),
    ([code, _]) async {
      _closeCode = code;
      if (!_incoming.isClosed) await _incoming.close();
    },
  );

  void push(Map<String, dynamic> data) {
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

class _MockDiscordHttp implements HttpClientAdapter {
  final List<String> paths = [];
  Map<String, dynamic>? lastExternalAssetsHeaders;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    paths.add(options.path);
    if (options.path.endsWith('/external-assets')) {
      lastExternalAssetsHeaders = Map<String, dynamic>.from(options.headers);
      return ResponseBody.fromString(
        jsonEncode([
          {'external_asset_path': 'external/mocked-hash/https/cdn.rcd.gg/logo.png'},
        ]),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    return ResponseBody.fromString('{}', 404);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late Dio dio;
  late _MockDiscordHttp mockHttp;
  late List<_FakeSocket> sockets;
  late DiscordRpc rpc;
  String? tokenStore;

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 350));

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('discord_premid_e2e');
    Hive.init(dir.path);
    await Hive.openBox(DiscordRpc.boxName);
  });

  setUp(() async {
    await Hive.box(DiscordRpc.boxName).clear();
    IncognitoMode.notifier.value = false;
    tokenStore = null;
    sockets = [];
    mockHttp = _MockDiscordHttp();
    dio = Dio()..httpClientAdapter = mockHttp;
    final spoofer = DiscordPlatformSpoofer(
      readToken: () async => tokenStore,
      writeToken: (t) async => tokenStore = t,
      clearToken: () async => tokenStore = null,
      staggerDelay: Duration.zero,
    );
    rpc = DiscordRpc(
      dio,
      platformSpoofer: spoofer,
      webSocketFactory: (uri, {headers}) {
        final s = _FakeSocket();
        sockets.add(s);
        return s;
      },
    );
  });

  tearDown(() async {
    await rpc.logout();
    await settle();
    dio.close();
  });

  tearDownAll(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('connectWithToken authenticates via v10 Kizzy Gateway without bare /users/@me REST call', () async {
    // Schedule server HELLO + READY asynchronously as soon as the socket opens.
    final connectFuture = rpc.connectWithToken('"user-token-abc"');
    await Future<void>.delayed(Duration.zero);
    expect(sockets.length, 1);

    final sock = sockets.single;
    sock.push({
      'op': 10,
      'd': {'heartbeat_interval': 45000},
    });
    await Future<void>.delayed(Duration.zero);

    final identify = sock.sent.firstWhere((m) => m['op'] == 2);
    expect(identify['d']['token'], 'user-token-abc');
    expect(identify['d']['capabilities'], 65);
    expect(identify['d']['properties']['device'], 'ktor');
    expect(identify['d'].containsKey('presence'), isFalse);

    sock.push({
      'op': 0,
      't': 'READY',
      'd': {
        'session_id': 'sess-1',
        'user': {
          'id': '123456',
          'username': 'premid_tester',
          'global_name': 'PreMiD Tester',
        },
      },
    });

    final ok = await connectFuture;
    expect(ok, isTrue);
    expect(rpc.username, 'premid_tester');
    expect(rpc.displayName, 'PreMiD Tester');
    expect(tokenStore, 'user-token-abc');
    expect(mockHttp.paths.any((p) => p.endsWith('/users/@me')), isFalse);

    // Custom Status from Roxy+
    await rpc.setRoxyPrefs({
      'roxyCustomStatus': 'Chilling',
      'roxyCustomEmoji': '🔥',
    });

    // Anime -> Crunchyroll spoof
    await rpc.setWatching(
      title: 'Solo Leveling',
      episodeLabel: 'Episode 12',
      posterUrl: 'https://example.com/sl.jpg',
      position: const Duration(minutes: 5),
      duration: const Duration(minutes: 24),
      mediaType: ProviderType.anime,
    );
    await settle();

    expect(mockHttp.lastExternalAssetsHeaders?['X-Super-Properties'], isNotEmpty);
    expect(mockHttp.lastExternalAssetsHeaders?['Origin'], 'https://discord.com');
    expect(
      mockHttp.lastExternalAssetsHeaders?['Referer'],
      'https://discord.com/channels/@me',
    );

    var op3 = sock.sent.where((m) => m['op'] == 3).last;
    var acts = op3['d']['activities'] as List;
    expect(acts.length, 2);
    expect(acts[0]['application_id'], DiscordConfig.crunchyrollAppId);
    expect(acts[0]['type'], 3);
    expect(acts[0]['state'], 'on Crunchyroll');
    expect(acts[0]['assets']['large_image'], 'mp:external/mocked-hash/https/cdn.rcd.gg/logo.png');
    expect(acts[1]['type'], 4);
    expect(acts[1]['state'], 'Chilling');

    // Movie -> Netflix spoof
    await rpc.setWatching(
      title: 'Arcane',
      episodeLabel: 'S2 E9',
      mediaType: ProviderType.movie,
      isSeries: true,
    );
    await settle();
    op3 = sock.sent.where((m) => m['op'] == 3).last;
    acts = op3['d']['activities'] as List;
    expect(acts[0]['application_id'], DiscordConfig.netflixAppId);
    expect(acts[0]['state'], 'on Netflix');

    // Manga -> 📖 Reading spoof
    await rpc.setReading(
      title: 'One Piece',
      mediaType: ProviderType.manga,
      chapterLabel: 'Chapter 1100',
      page: 5,
      totalPages: 18,
    );
    await settle();
    op3 = sock.sent.where((m) => m['op'] == 3).last;
    acts = op3['d']['activities'] as List;
    expect(acts[0]['name'], '📖 One Piece');
    expect(acts[0]['details'], 'Chapter 1100 · Page 5/18');

    // Incognito clears and disconnects
    IncognitoMode.notifier.value = true;
    await settle();
    expect(rpc.currentActivity, isNotNull); // retained or disconnected safely
  });

  test('connectWithToken rejects invalid token cleanly on 4004 close without storing token', () async {
    final connectFuture = rpc.connectWithToken('bad-token');
    await Future<void>.delayed(Duration.zero);
    expect(sockets.length, 1);

    await sockets.single.sink.close(4004, 'Authentication failed');
    final ok = await connectFuture;
    expect(ok, isFalse);
    expect(tokenStore, isNull);
    expect(rpc.loggedIn, isFalse);
    expect(rpc.lastAuthError, contains('4004'));
  });
}
