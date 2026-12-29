// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A microphone that is on but sends no sound: every button that mutes says so
/// and a tap tries again, as the call dock and the footer panel do.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/desktop/tray/desktop_tray_controller.dart';
import 'package:slimm_app/src/features/voice/providers/call_mini_player.dart';
import 'package:slimm_app/src/features/voice/providers/mic_status.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/widgets/popout_window_view.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../desktop/support/fake_desktop_window_port.dart';
import '../../support/fake_voice.dart';
import '../../support/reduced_motion_harness.dart';
import '../../ui_snapshot_support.dart';
import 'voice_controller_harness.dart';
import 'voice_call_controls_harness.dart' show pumpControls;

const _said = 'Microphone unavailable, tap to retry';

const _tray = MethodChannel('tray_manager');
const _lockScreen = MethodChannel('top.npcserver.slimm/call_lifecycle');

const _call = VoiceState(
  channelId: 'c-main',
  state: VoiceSessionState.connected,
  microphoneEnabled: true,
);

final _deadMic = micStatusProvider.overrideWith(
  (ref) => Stream.value(MicStatus.unavailable),
);

/// The buttons on screen by the words a screen reader hears.
List<String> _buttons(WidgetTester tester) => [
  for (final button in tester.widgetList<AppIconButton>(
    find.byWidgetPredicate((w) => w is AppIconButton && w.onPressed != null),
  ))
    button.semanticLabel,
];

void _expectRetryOffered(WidgetTester tester) {
  final buttons = _buttons(tester);
  expect(buttons, isNot(contains('Mute')));
  expect(buttons, contains(startsWith(_said)));
}

const _noRight = "You can't speak in this channel";

const _mutedByRight = VoiceState(
  channelId: 'c-main',
  state: VoiceSessionState.connected,
  microphoneEnabled: false,
  canPublish: false,
);

void _expectRefused(WidgetTester tester) {
  expect(_buttons(tester), isNot(contains('Unmute')));
  final refused = tester.widget<AppIconButton>(
    find.byWidgetPredicate(
      (w) => w is AppIconButton && w.semanticLabel == _noRight,
    ),
  );
  expect(refused.onPressed, isNull);
}

Future<void> _pumpPhone(
  WidgetTester tester, {
  required double keyboard,
  VoiceState call = _call,
  FakeSession? session,
  Future<void> Function(FakeVoiceController)? then,
  void Function(WidgetTester) expectations = _expectRetryOffered,
}) async {
  late FakeVoiceController controller;
  final fixture = await fixtureContainer(
    extraOverrides: [
      _deadMic,
      voiceControllerProvider.overrideWith(
        (ref) => controller = FakeVoiceController(
          ref,
          session: session ?? FakeSession(),
          recording: true,
          initial: call,
        ),
      ),
    ],
  );
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  addTearDown(tester.view.reset);
  await withFixtureTeardown(tester, fixture, () async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: fixture.container,
        child: MaterialApp.router(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          routerConfig: fixtureRouter('/channels/c-general'),
          builder: appChromeBuilder,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expectations(tester);
    await then?.call(controller);
  });
}

/// Joins a real controller on [session], with the lock screen wired up.
Future<VoiceController> _joined(FakeSession session) async {
  final harness = VoiceHarness();
  final lifecycle = CallLifecycleChannel(isIOS: false, isAndroid: true);
  final controller = harness.controllerWith(
    session,
    voiceApi(),
    callLifecycle: lifecycle,
  );
  addTearDown(() {
    harness.dispose();
    lifecycle.dispose();
  });
  await controller.join('channel-1');
  session.emitState(VoiceSessionState.connected);
  await Future<void>.delayed(Duration.zero);
  expect(
    harness.container.read(voiceControllerProvider).state,
    VoiceSessionState.connected,
  );
  _containers[controller] = harness.container;
  return controller;
}

final _containers = Expando<ProviderContainer>();

ProviderContainer _containerOf(VoiceController controller) =>
    _containers[controller]!;

/// The tray's menu as last set, over [container]'s call.
Future<List<Map<Object?, Object?>>> _trayItems(
  ProviderContainer container,
) async => (await _trayMenus(container))();

Future<List<Map<Object?, Object?>> Function()> _trayMenus(
  ProviderContainer container,
) async {
  final menus = <List<Object?>>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_tray, (call) async {
    if (call.method == 'setContextMenu') {
      menus.add(((call.arguments as Map)['menu'] as Map)['items'] as List);
    }
    return true;
  });
  final tray = DesktopTrayController(
    port: FakeDesktopWindowPort(),
    container: container,
  );
  await tray.start();
  addTearDown(() {
    tray.dispose();
    messenger.setMockMethodCallHandler(_tray, null);
  });
  return () => menus.last.cast<Map<Object?, Object?>>();
}

Future<void> _fromPlatform(
  MethodChannel channel,
  String method,
  Object arguments,
) => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
    .handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, arguments),
      ),
      (_) {},
    );

void main() {
  testWidgets('a tap on the strip retries, and nothing else does', (
    tester,
  ) async {
    final session = FakeSession()..micStatus = MicStatus.unavailable;
    await _pumpPhone(
      tester,
      keyboard: 0,
      session: session,
      then: (controller) async {
        expect(session.microphoneResets, 0);
        await tester.tap(
          find.byWidgetPredicate(
            (w) => w is AppIconButton && w.semanticLabel == _said,
          ),
        );
        await tester.pump();
        expect(session.microphoneResets, 1);
        expect(controller.calls, isNot(contains('mute')));
      },
    );
  });

  for (final (place, keyboard) in [('strip', 0.0), ('keyboard pill', 300.0)]) {
    testWidgets('the $place says why without the right to speak', (
      tester,
    ) async {
      await _pumpPhone(
        tester,
        keyboard: keyboard,
        call: _mutedByRight,
        expectations: _expectRefused,
      );
    });
  }

  testWidgets('the tray entry that says retry retries', (tester) async {
    await tester.runAsync(() async {
      final session = FakeSession()..micStatus = MicStatus.unavailable;
      final controller = await _joined(session);
      final container = _containerOf(controller);
      final items = await _trayItems(container);
      final mute = items.singleWhere((i) => i['label'] == _said);
      expect(session.microphoneResets, 0);

      await _fromPlatform(_tray, 'onTrayMenuItemClick', {'id': mute['id']!});
      expect(session.microphoneResets, 1);
    });
  });

  testWidgets('the lock screen, which cannot show the trouble, only mutes', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final session = FakeSession()..micStatus = MicStatus.unavailable;
      final container = _containerOf(await _joined(session));

      await _fromPlatform(_lockScreen, 'callControl', {'action': 'toggleMute'});
      await Future<void>.delayed(Duration.zero);

      expect(session.microphoneResets, 0);
      expect(
        container.read(voiceControllerProvider).microphoneEnabled,
        isFalse,
      );
    });
  });

  testWidgets('the tray entry follows the right to speak', (tester) async {
    await tester.runAsync(() async {
      final session = FakeSession();
      final container = _containerOf(await _joined(session));
      List<Object?> labels(List<Map<Object?, Object?>> items) => [
        for (final item in items) item['label'],
      ];
      final menu = await _trayMenus(container);

      session.publishPermissions.add(false);
      await Future<void>.delayed(Duration.zero);
      expect(labels(menu()), contains(_noRight));
      session.publishPermissions.add(true);
      await Future<void>.delayed(Duration.zero);
      expect(labels(menu()), isNot(contains(_noRight)));
    });
  });

  testWidgets('the tray says why without the right to speak', (tester) async {
    await tester.runAsync(() async {
      final session = FakeSession();
      final controller = await _joined(session);
      session.publishPermissions.add(false);
      await Future<void>.delayed(Duration.zero);
      final items = await _trayItems(_containerOf(controller));

      final mute = items.singleWhere((i) => i['label'] == _noRight);
      expect(mute['disabled'], isTrue);
      expect(
        items.map((i) => i['label']),
        isNot(contains('Unmute microphone')),
      );
    });
  });

  testWidgets('the call dock', (tester) async {
    await pumpControls(
      tester,
      const VoiceFlags(
        state: VoiceSessionState.connected,
        channelId: 'c1',
        microphoneEnabled: true,
      ),
      extraOverrides: [_deadMic],
    );
    await tester.pump();
    expect(find.byTooltip(_said), findsOneWidget);
  });

  testWidgets('the call strip', (tester) => _pumpPhone(tester, keyboard: 0));

  testWidgets(
    'the pill above the keyboard',
    (tester) => _pumpPhone(tester, keyboard: 300),
  );

  testWidgets('the pop-out window', (tester) async {
    final container = ProviderContainer(
      overrides: [
        _deadMic,
        voiceControllerProvider.overrideWith(
          (ref) => FakeVoiceController(
            ref,
            session: FakeSession(),
            recording: true,
            initial: _call,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      reducedMotionApp(
        container: container,
        disableAnimations: true,
        child: const PopOutWindowView(
          feed: (identity: 'u-ada', name: 'Ada', kind: FeedKind.screenShare),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    _expectRetryOffered(tester);
  });
}
