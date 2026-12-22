import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/discord/discord_config.dart';
import 'package:watch_app/core/discord/discord_presence.dart';
import 'package:watch_app/core/discord/discord_rpc.dart';
import 'package:watch_app/core/discord/discord_sdk_gateway.dart';
import 'package:watch_app/features/settings/discord_settings_screen.dart';

class _Discord extends DiscordRpc {
  _Discord() : super(Dio());
  bool connected = true;
  bool active = true;
  bool spoofOn = false;
  SpoofService spoofChoice = SpoofService.crunchyroll;
  DiscordPresenceConnectionState connState =
      DiscordPresenceConnectionState.connected;
  String? sdkError;
  final preferences = <String, Object>{};

  @override
  bool get loggedIn => connected;
  @override
  bool get enabled => active;
  @override
  String get displayName => 'Krishna';
  @override
  String get username => 'krishna';
  @override
  String get avatarUrl => '';
  @override
  String get nameSrc => 'title';
  @override
  String get detailsSrc => 'episode';
  @override
  String get stateSrc => 'app';
  @override
  String get presenceStatus =>
      preferences['presenceStatus'] as String? ?? 'online';
  @override
  String get largeImageSrc => 'poster';
  @override
  String get smallImageSrc => 'logo';
  @override
  bool get showPresenceButton => true;
  @override
  String get presenceButtonLabel => '';
  @override
  bool get showWhenPaused => preferences['showPaused'] as bool? ?? true;
  @override
  bool get browsingShowsTitle => preferences['browsingTitle'] as bool? ?? true;
  @override
  bool get spoofEnabled => supportsProfileIdentitySwitching && spoofOn;
  @override
  SpoofService get selectedSpoofProfile => spoofChoice;
  @override
  SpoofService? get spoofService => spoofEnabled ? spoofChoice : null;
  @override
  DiscordPresenceConnectionState get connectionState =>
      active ? connState : DiscordPresenceConnectionState.disabled;
  @override
  String? get lastSdkError => sdkError;
  @override
  Future<void> setSpoofEnabled(bool enabled) async {
    if (!supportsProfileIdentitySwitching) return;
    spoofOn = enabled;
    stateVersion.value++;
  }
  @override
  Future<void> setSelectedSpoofProfile(SpoofService profile) async {
    if (!supportsProfileIdentitySwitching) return;
    spoofChoice = profile;
    stateVersion.value++;
  }
  @override
  Future<void> setSpoofService(SpoofService? service) async {
    if (!supportsProfileIdentitySwitching) return;
    if (service == null) {
      spoofOn = false;
    } else {
      spoofChoice = service;
      spoofOn = true;
    }
    stateVersion.value++;
  }
  @override
  Future<void> setEnabled(bool value) async {
    active = value;
    connState = value
        ? DiscordPresenceConnectionState.connected
        : DiscordPresenceConnectionState.disabled;
    stateVersion.value++;
  }
  @override
  Future<void> setPresencePref(String key, Object value) async {
    preferences[key] = value;
  }
}

void main() {
  late _Discord rpc;
  setUp(() async {
    debugSupportsNativeDiscordPresenceOverride = true;
    await sl.reset();
    rpc = _Discord();
    sl.registerSingleton<DiscordRpc>(rpc);
  });
  tearDown(() async {
    debugSupportsNativeDiscordPresenceOverride = null;
    await sl.reset();
  });

  Widget screen() => const MaterialApp(home: DiscordSettingsScreen());

  testWidgets(
    'simple settings retain useful switches and remove advanced rows',
    (tester) async {
      await tester.pumpWidget(screen());
      await tester.pumpAndSettle();
      for (final label in [
        'Large image',
        'Small image',
        'State shows',
        'Name shows',
        'Details show',
        'Activity status',
        'Open button',
        'Button label',
      ]) {
        expect(find.text(label), findsNothing);
      }
      expect(find.byType(Switch), findsNWidgets(4));
      expect(find.text('Enabled — connected to Discord.'), findsOneWidget);
      rpc.connState = DiscordPresenceConnectionState.failed;
      rpc.sdkError = 'Discord native library could not load';
      rpc.stateVersion.value++;
      await tester.pumpAndSettle();
      expect(
        find.textContaining('SDK error: Discord native library could not load'),
        findsOneWidget,
      );
      rpc.connState = DiscordPresenceConnectionState.connected;
      rpc.sdkError = null;
      rpc.stateVersion.value++;
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      expect(rpc.enabled, isFalse);
      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      expect(rpc.enabled, isTrue);
      await tester.tap(find.byType(Switch).at(1));
      await tester.pumpAndSettle();
      expect(rpc.preferences['showPaused'], isFalse);

      await tester.ensureVisible(find.text('Show as another service'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show as another service'));
      await tester.pumpAndSettle();
      expect(rpc.spoofService, SpoofService.crunchyroll);
      expect(find.text('Watching Crunchyroll'), findsOneWidget);
      expect(
        find.textContaining(DiscordConfig.applicationId),
        findsOneWidget,
      );
      await tester.ensureVisible(find.text('Netflix'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Netflix'));
      await tester.pumpAndSettle();
      expect(rpc.spoofService, SpoofService.netflix);
      expect(find.text('Watching Netflix'), findsOneWidget);
      expect(find.textContaining('Zangetsu'), findsNothing);

      // Toggling OFF then ON preserves Netflix.
      await tester.ensureVisible(find.text('Show as another service'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show as another service'));
      await tester.pumpAndSettle();
      expect(rpc.spoofEnabled, isFalse);
      expect(rpc.spoofService, isNull);
      await tester.ensureVisible(find.text('Show as another service'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show as another service'));
      await tester.pumpAndSettle();
      expect(rpc.spoofEnabled, isTrue);
      expect(rpc.spoofService, SpoofService.netflix);
      expect(find.text('Watching Netflix'), findsOneWidget);
    },
  );

  testWidgets('hides service switch when Social SDK is unavailable', (
    tester,
  ) async {
    debugSupportsNativeDiscordPresenceOverride = false;
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();
    expect(find.byType(Switch), findsNWidgets(3));
    expect(find.text('Show as another service'), findsNothing);
  });

  testWidgets('Discord status offers four choices and saves the selection', (
    tester,
  ) async {
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discord status'));
    await tester.pumpAndSettle();
    for (final label in ['Online', 'Idle', 'Do not disturb', 'Invisible']) {
      expect(find.text(label), findsWidgets);
    }
    await tester.tap(find.text('Idle').last);
    await tester.pumpAndSettle();
    expect(rpc.presenceStatus, 'idle');
    expect(find.text('Idle'), findsOneWidget);
    await tester.tap(find.text('Discord status'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Invisible').last);
    await tester.pumpAndSettle();
    expect(rpc.presenceStatus, 'invisible');
    expect(find.text('Invisible'), findsOneWidget);
  });

  for (final width in [320.0, 800.0]) {
    testWidgets(
      'status dialog fits width $width with large text and can cancel',
      (tester) async {
        tester.view.physicalSize = Size(width, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.5)),
              child: child!,
            ),
            home: const DiscordSettingsScreen(),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Discord status'));
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), findsOneWidget);
        expect(
          tester.getSize(find.byType(Dialog)).width,
          lessThanOrEqualTo(width),
        );
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(rpc.presenceStatus, 'online');
        expect(rpc.preferences, isEmpty);
      },
    );
  }

  for (final width in [320.0, 800.0]) {
    testWidgets('Bleach preview fits width $width with large text', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: const DiscordSettingsScreen(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Watching BLEACH: Thousand-Year Blood War'),
        250,
        scrollable: find.byType(Scrollable).last,
      );
      final heading = find.text('Watching BLEACH: Thousand-Year Blood War');
      final episode = find.text('Episode 1 · The Blood Warfare');
      expect(episode, findsOneWidget);
      expect(
        tester.getTopLeft(heading).dy,
        lessThan(tester.getTopLeft(episode).dy),
      );
      expect(find.text('12:00'), findsOneWidget);
      expect(find.text('24:00'), findsOneWidget);
      expect(find.text('on Zangetsu'), findsNothing);
      expect(find.text('Open in Zangetsu'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (widget) => widget is Image && widget.image is AssetImage,
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('signed-out screen offers connection without account controls', (
    tester,
  ) async {
    rpc.connected = false;
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();
    expect(find.text('Connect Discord'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    expect(find.text('Krishna'), findsNothing);
    expect(find.text('Discord status'), findsNothing);
  });
}
