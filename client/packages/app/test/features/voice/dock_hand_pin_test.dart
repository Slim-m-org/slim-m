// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The hand as one of the person's own dock controls: there at first as before, in More once taken
/// out, and back in the bar for as long as it is up.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/voice/providers/live_call_transcript.dart';
import 'package:slimm_app/src/features/voice/providers/raised_hands.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/providers/voice_settings_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/call_dock_button.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/async_wait.dart';
import '../../support/canvas_call_dock_fixtures.dart';
import 'voice_call_controls_harness.dart';

const _voice = VoiceFlags(state: VoiceSessionState.connected, channelId: 'c1');

final _up = StateProvider((ref) => false);

const _speaker = Perm.connect | Perm.viewChannel | Perm.speak;

List<Override> _hands({
  int rights = _speaker | Perm.useSoundboard,
  bool offered = true,
}) => [
  handsOfferedProvider.overrideWith((ref, _) => offered),
  ownHandRaisedProvider.overrideWith((ref) => ref.watch(_up)),
  myChannelPermissionsProvider('c1').overrideWithValue(rights),
  liveCallTranscriptIdProvider('c1').overrideWithValue(null),
];

Finder _button(String tooltipStart) => find.byWidgetPredicate(
  (w) => w is CallDockButton && w.tooltip.startsWith(tooltipStart),
);

List<String> _bar(WidgetTester tester) => [
  for (final button in tester.widgetList<CallDockButton>(_button('')))
    button.tooltip,
];

void _window(WidgetTester tester, double width) {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<ProviderContainer> _pump(
  WidgetTester tester,
  double width, {
  VoiceFlags voice = _voice,
  String? canvas = 'c1',
  bool? touch,
  List<Override>? overrides,
}) async {
  final asPhone = touch ?? width < 600;
  _window(tester, touch == false ? 1280 : width);
  final container = await pumpVoiceCallDock(
    tester,
    voice,
    canvasChannelId: canvas,
    width: asPhone ? width - 24 : width,
    touch: asPhone,
    extraOverrides: overrides ?? _hands(),
  );
  await tester.pump();
  await tester.pump();
  return container;
}

Future<void> _leave(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 10));
}

Future<void> _openMore(WidgetTester tester) async {
  await tester.tap(_button('More'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _openPins(WidgetTester tester) async {
  await _openMore(tester);
  await tester.tap(find.text('Show in dock'));
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _closeMenu(WidgetTester tester) async {
  await tester.tapAt(const Offset(5, 5));
  await pumpFrames(tester);
}

Future<void> _pin(
  WidgetTester tester,
  ProviderContainer container,
  String id,
  bool pinned,
) async {
  await container
      .read(voiceSettingsControllerProvider.notifier)
      .setDockPinned(id, pinned);
  await tester.pump();
}

Future<Set<String>> _pinList(WidgetTester tester) async {
  await _openPins(tester);
  final rows = tester.widgetList<AppMenuSwitchRow>(
    find.byWidgetPredicate((w) => w is AppMenuSwitchRow && w.value),
  );
  final names = {for (final row in rows) row.label};
  await _closeMenu(tester);
  return names;
}

Future<void> _raise(
  WidgetTester tester,
  ProviderContainer container,
  bool up,
) async {
  container.read(_up.notifier).state = up;
  await tester.pump();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('taken out in the list it moves to More with words, and stays '
      'out after a restart', (tester) async {
    await _pump(tester, 1280);
    expect(_button('Raise hand'), findsOneWidget, reason: 'there at first');
    await _openPins(tester);
    await tester.tap(find.text('Raise hand').last);
    await tester.pump(const Duration(milliseconds: 400));
    expect(_button('Raise hand'), findsNothing);
    await _closeMenu(tester);
    await _openMore(tester);
    expect(find.text('Raise hand'), findsOneWidget);
    await _leave(tester);

    await _pump(tester, 1280);
    expect(_button('Raise hand'), findsNothing);
    expect(_button('Open canvas'), findsOneWidget, reason: 'its own choice');
    await _leave(tester);
  });

  testWidgets('a list saved before the hand was on it keeps the bar it had', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'slimm.voice.dock_pinned': ['soundboard'],
      'slimm.voice.dock_pinned_canvas_default': true,
    });
    final container = await _pump(tester, 1280);
    expect(_button('Raise hand'), findsOneWidget);
    expect(_button('Soundboard'), findsOneWidget);
    expect(_button('Open canvas'), findsNothing, reason: 'taken out before');
    await _pin(tester, container, 'call-hand', false);
    await _leave(tester);

    await _pump(tester, 1280);
    expect(_button('Raise hand'), findsNothing, reason: 'added only once');
    await _leave(tester);
  });

  testWidgets('taken out, it is in the bar for as long as it is up', (
    tester,
  ) async {
    final container = await _pump(tester, 1280);
    await _pin(tester, container, 'call-hand', false);
    await _raise(tester, container, true);
    expect(_button('Lower hand'), findsOneWidget);
    await _openPins(tester);
    expect(find.text('Raise hand'), findsOneWidget, reason: 'still listed');
    await _closeMenu(tester);
    await _raise(tester, container, false);
    expect(_button('Lower hand'), findsNothing);
    expect(_button('Raise hand'), findsNothing);
    await _leave(tester);
  });

  testWidgets('up, it takes the place of what is pinned and of the carets, and '
      'gives it back', (tester) async {
    SharedPreferences.setMockInitialValues({
      'slimm.voice.dock_pinned': ['soundboard', 'canvas'],
      'slimm.voice.dock_pinned_canvas_default': true,
    });
    var tookAPlace = false;
    for (var width = 640.0; width >= 370; width -= 10) {
      final container = await _pump(tester, width, touch: false);
      final before = _bar(tester);
      await _raise(tester, container, true);
      expect(tester.takeException(), isNull, reason: '$width');
      expect(_button('Lower hand'), findsOneWidget, reason: '$width');
      expect(_button('Turn on camera'), findsOneWidget, reason: '$width');
      if (before.any((name) => name.startsWith('Soundboard')) &&
          _button('Soundboard').evaluate().isEmpty) {
        tookAPlace = true;
        await _openMore(tester);
        expect(find.text('Soundboard'), findsOneWidget, reason: '$width');
        await _closeMenu(tester);
      }
      await _raise(tester, container, false);
      expect(_bar(tester), before, reason: '$width');
      await _leave(tester);
    }
    expect(tookAPlace, isTrue, reason: 'some width holds them only');

    final container = await _pump(tester, 360, touch: false);
    await _raise(tester, container, true);
    expect(tester.takeException(), isNull);
    expect(
      _button('Turn on camera'),
      findsOneWidget,
      reason: 'never its place',
    );
    await _openMore(tester);
    expect(find.text('Lower hand'), findsOneWidget);
    await _leave(tester);
  });

  testWidgets(
    'a pinned hand stays on the list where the bar has no room for it',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'slimm.voice.dock_pinned': ['soundboard', 'canvas'],
        'slimm.voice.dock_pinned_canvas_default': true,
      });
      var inMoreAndListed = false;
      for (var width = 640.0; width >= 440; width -= 20) {
        await _pump(tester, width);
        if (_button('Soundboard').evaluate().isNotEmpty) {
          expect(
            await _pinList(tester),
            contains('Raise hand'),
            reason: '$width',
          );
          inMoreAndListed |= _button('Raise hand').evaluate().isEmpty;
        }
        await _leave(tester);
      }
      expect(inMoreAndListed, isTrue, reason: 'some width has it in More');
    },
  );

  testWidgets('a bar that holds none of the list offers no list', (
    tester,
  ) async {
    await _pump(tester, 390, canvas: null);
    expect(_button('Raise hand'), findsNothing);
    await _openMore(tester);
    expect(find.text('Raise hand'), findsOneWidget);
    expect(find.text('Show in dock'), findsNothing, reason: 'a dead switch');
    await _leave(tester);
  });

  testWidgets('it never pushes out what else is pinned', (tester) async {
    SharedPreferences.setMockInitialValues({
      'slimm.voice.dock_pinned': ['soundboard', 'canvas'],
      'slimm.voice.dock_pinned_canvas_default': true,
    });
    var othersAlone = false;
    for (var width = 640.0; width >= 440; width -= 20) {
      await _pump(tester, width);
      expect(tester.takeException(), isNull, reason: '$width');
      final others = _button('Soundboard').evaluate().isNotEmpty;
      final hand = _button('Raise hand').evaluate().isNotEmpty;
      if (hand) expect(others, isTrue, reason: '$width');
      othersAlone = othersAlone || (others && !hand);
      await _leave(tester);
    }
    expect(othersAlone, isTrue, reason: 'some width has room for them only');
  });

  testWidgets('a phone with nothing else to offer keeps the hand and gets no '
      'More button', (tester) async {
    await _pump(tester, 390, canvas: null, overrides: _hands(rights: _speaker));
    expect(tester.takeException(), isNull);
    expect(_button('Raise hand'), findsOneWidget);
    expect(_button('More'), findsNothing);
    await _leave(tester);
  });

  testWidgets('a listener on a phone has it where the camera was, until it is '
      'taken out', (tester) async {
    final container = await _pump(
      tester,
      360,
      voice: const VoiceFlags(
        state: VoiceSessionState.connected,
        channelId: 'c1',
        canPublish: false,
        microphoneEnabled: false,
      ),
      overrides: _hands(rights: Perm.connect | Perm.viewChannel),
    );
    expect(_button('Raise hand'), findsOneWidget);
    await _pin(tester, container, 'call-hand', false);
    expect(_button('Raise hand'), findsNothing);
    await _openMore(tester);
    expect(find.text('Raise hand'), findsOneWidget);
    await _closeMenu(tester);
    await _raise(tester, container, true);
    expect(_button('Lower hand'), findsOneWidget);
    await _leave(tester);
  });

  testWidgets('without hands in the call there is no button, no row and no '
      'entry in the list', (tester) async {
    await _pump(tester, 1280, overrides: _hands(offered: false));
    expect(_button('Raise hand'), findsNothing);
    await _openPins(tester);
    expect(find.text('Raise hand'), findsNothing);
    await _leave(tester);
  });

  group('beside a canvas', () {
    Future<ProviderContainer> board(
      WidgetTester tester,
      double width, {
      bool compact = false,
    }) async {
      _window(tester, compact ? width : 1600);
      final pumped = await pumpCanvasCallDock(
        tester,
        withCall: true,
        callVoice: _voice,
        canvas: buildCanvasDockData(),
        width: width,
        touch: compact,
        compact: compact,
        overrides: _hands(),
      );
      await tester.pump();
      return pumped.container;
    }

    testWidgets('it starts in More, as before, and has a pin of its own', (
      tester,
    ) async {
      final container = await board(tester, 1500);
      expect(_button('Raise hand'), findsNothing);
      await _openPins(tester);
      await tester.tap(find.text('Raise hand').last);
      await tester.pump(const Duration(milliseconds: 400));
      expect(_button('Raise hand'), findsOneWidget);
      await _pin(tester, container, 'call-hand', false);
      expect(_button('Raise hand'), findsOneWidget);
      await _leave(tester);
    });

    testWidgets('a phone keeps it in More too, whatever the call bar has', (
      tester,
    ) async {
      final container = await board(tester, 560, compact: true);
      expect(_button('Raise hand'), findsNothing);
      await _openMore(tester);
      expect(find.text('Raise hand'), findsOneWidget);
      await _closeMenu(tester);
      await _raise(tester, container, true);
      expect(_button('Lower hand'), findsOneWidget);
      await _leave(tester);
    });

    testWidgets('it is in the bar while it is up, at every width', (
      tester,
    ) async {
      for (var width = 1500.0; width >= 440; width -= 53) {
        final container = await board(tester, width);
        await _raise(tester, container, true);
        expect(tester.takeException(), isNull, reason: '$width');
        expect(_button('Lower hand'), findsOneWidget, reason: '$width');
        await _leave(tester);
      }
    });
  });
}
