// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call stage's one notice slot: a notice coming or going moves nothing,
/// covers no button or person, one shows at a time, and the most urgent wins.
/// It may hang over the top of a shared screen (call_band_gap_test.dart).
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAnimatedOpacity;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/voice/providers/call_audio.dart';
import 'package:slimm_app/src/features/voice/providers/call_roster_gap.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_health.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_app/src/features/voice/widgets/call_audio_banner.dart';
import 'package:slimm_app/src/widgets/status_pill.dart';
import 'package:slimm_app/src/features/voice/widgets/call_dock_hint.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/auto_watch_prefs.dart';
import '../../ui_snapshot_support.dart'
    show loadRealFonts, snapshotBoundary, writeSnapshot;
import 'voice_controller_harness.dart';

VoiceParticipant _who(String id, {bool sharing = false}) => VoiceParticipant(
  identity: id,
  name: id,
  isLocal: id == 'user-1',
  isSpeaking: false,
  isMuted: false,
  isScreenSharing: sharing,
);

const _micSilent = 'The microphone is sending no sound.';
const _poor = 'Your connection is unstable.';
final _pill = find.byKey(StatusPill.surfaceKey);
final _silent = find.textContaining(_micSilent);

final _gap = StateProvider((ref) => const CallRosterGap());

class _Gap extends CallRosterGapNotifier {
  @override
  CallRosterGap build() => ref.watch(_gap);
}

/// A module that everyone agreed may hear the call, or nothing while [moduleId] is null.
class _Audio extends CallAudioController {
  _Audio(this.moduleId);

  final String? moduleId;

  @override
  CallAudioModel build(String arg) {
    channelId = arg;
    return CallAudioModel(
      status: CallAudioStatus(
        transcribable: false,
        session: moduleId == null
            ? null
            : CallAudioState(
                moduleId: moduleId!,
                moduleName: 'Soundboard',
                purpose: 'Reacts to what is said.',
                keeps: 'Nothing.',
                isOn: true,
                askedBy: 'user-1',
                included: const ['user-1', 'user-2', 'user-3'],
                pending: const [],
                expiresAtMs: 4102444800000,
                full: false,
                always: false,
              ),
      ),
    );
  }
}

class _Call {
  _Call(this.tester, this.session);

  final WidgetTester tester;
  final FakeSession session;
  final harness = VoiceHarness();
  final poor = ValueNotifier<ConnectionCause?>(null);
  late final VoiceController controller;

  Future<void> start(Size size, {double textScale = 1, String? heardBy}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    controller = harness.controllerWith(
      session,
      voiceApi(),
      extraOverrides: [
        voiceRosterProvider.overrideWith(
          (ref, channelId) =>
              const Stream<List<VoiceRosterParticipant>>.empty(),
        ),
        connectionCauseProvider.overrideWith((ref) => ListenableState(poor)),
        callRosterGapProvider.overrideWith(_Gap.new),
        callAudioProvider.overrideWith(() => _Audio(heardBy)),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: RepaintBoundary(
          key: snapshotBoundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildTheme(Brightness.light, AppTokens.light),
            builder: (context, child) => MediaQuery.withClampedTextScaling(
              minScaleFactor: textScale,
              maxScaleFactor: textScale,
              child: child!,
            ),
            home: const Scaffold(body: VoiceScreen(channelId: 'channel-1')),
          ),
        ),
      ),
    );
    await controller.join('channel-1');
    session.emitState(VoiceSessionState.connected);
    session.emitParticipants([
      _who('user-1', sharing: true),
      _who('user-2', sharing: true),
      _who('user-3'),
    ]);
    await settle();
    // The dock's one-time cue keeps its own room, which is not what these tests move.
    await tester.pump(dockHintDuration);
    await settle();
  }

  Future<void> settle() async {
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> micSilent(bool silent) =>
      micFails(silent ? MicFailureReason.stalled : null);

  Future<void> micFails(MicFailureReason? reason) async {
    session.micFailure = reason;
    session.micFailureChanges.add(session.micFailure);
    await settle();
  }

  Future<void> tapDock(Pattern tooltip) async {
    await tester.tap(find.byTooltip(tooltip));
    await settle();
  }

  Future<void> close() async {
    await tester.tap(find.byKey(StatusPill.dismissKey));
    await settle();
  }

  Future<void> connecting(String name) async {
    harness.container.read(_gap.notifier).state = CallRosterGap(
      connecting: [(id: 'x', name: name)],
    );
    await settle();
  }

  Rect rect(Finder finder) => tester.getRect(finder);

  /// What a notice keeps clear of: every button, and the middle of a person's tile.
  /// It may reach over the top of a share or of a large tile.
  Map<String, Rect> get clear => {
    for (final MapEntry(:key, :value) in targets.entries)
      if (key == 'user-3')
        key: Rect.fromCenter(center: value.center, width: 1, height: 1)
      else if (key != 'user-1' && key != 'user-2')
        key: value,
  };

  /// Everything on the stage a person can aim at.
  Map<String, Rect> get targets => {
    for (final id in ['user-1', 'user-2'])
      id: rect(find.byKey(ValueKey('share:$id'))),
    'user-3': rect(find.byKey(const ValueKey('person:user-3'))),
    'stop sharing': rect(find.bySemanticsLabel('Stop sharing')),
    'dock': rect(find.byTooltip(RegExp('^Leave call'))),
  };

  Future<void> end() async {
    await controller.leave();
    await tester.pumpWidget(const SizedBox.shrink());
    harness.dispose();
  }
}

void _onCall(
  String name,
  Size size,
  Future<void> Function(_Call call) body, {
  double textScale = 1,
  String? heardBy,
  FakeSession? session,
  TestVariant<Object?> variant = const DefaultTestVariant(),
}) => testWidgets('at ${size.width.toInt()} wide $name', variant: variant, (
  tester,
) async {
  final handle = tester.ensureSemantics();
  final call = _Call(tester, session ?? FakeSession());
  try {
    await call.start(size, textScale: textScale, heardBy: heardBy);
    await body(call);
  } finally {
    await call.end();
    handle.dispose();
  }
});

void main() {
  setUpAll(loadRealFonts);
  setUp(autoWatchPrefs);

  const phone = Size(390, 844);
  const narrow = Size(700, 800);
  const wide = Size(1280, 800);

  for (final size in const [phone, narrow, wide]) {
    for (final scale in const [1.0, 1.6]) {
      _onCall(
        'text x$scale a silent mic moves nothing and covers no button',
        size,
        textScale: scale,
        (call) async {
          final before = call.targets;
          final clear = call.clear;

          await call.micSilent(true);
          expect(_silent, findsOneWidget);
          expect(call.targets, before);
          await writeSnapshot(
            call.tester,
            'call-stage-notice-mic-${size.width.toInt()}-x$scale',
          );
          final pill = call.rect(_pill);
          for (final MapEntry(:key, :value) in clear.entries) {
            expect(pill.overlaps(value), isFalse, reason: '$pill on $key');
          }
          expect(pill.top, greaterThanOrEqualTo(0));

          await call.micSilent(false);
          expect(_silent, findsNothing);
          expect(call.targets, before);
          await writeSnapshot(
            call.tester,
            'call-stage-notice-none-${size.width.toInt()}-x$scale',
          );
        },
      );
    }

    _onCall('a long message stays whole or is a tap away', size, (call) async {
      final name = 'Maximiliana Featherstonehaugh ' * 6;
      await call.connecting(name);
      final pill = call.rect(_pill);
      expect(
        pill.bottom,
        lessThan(call.clear.values.map((r) => r.top).reduce(_least)),
      );

      final message = find.textContaining('is in the call but not connected');
      await call.tester.tapAt(call.tester.getCenter(message));
      await call.tester.pump(const Duration(milliseconds: 300));
      expect(message, findsNWidgets(2), reason: 'the whole of it, in a tip');
      await call.tester.pump(const Duration(seconds: 5));
      await call.settle();
      expect(message, findsNWidgets(2), reason: 'long enough to read');
      final tip = call.rect(message.last);
      expect(tip.left, greaterThan(AppSpacing.s16));
      expect(tip.right, lessThan(size.width - AppSpacing.s16));
      expect(tip.width, lessThanOrEqualTo(kStatusBannerMaxWidth));
      await writeSnapshot(
        call.tester,
        'call-stage-notice-tip-${size.width.toInt()}',
      );
      await call.tester.tapAt(call.targets['user-3']!.center);
      await call.settle();
      expect(message, findsOneWidget, reason: 'a tap elsewhere closes it');
    });
  }

  const large = [
    (phone, 2.0),
    (Size(375, 812), 2.76),
    (phone, 3.1),
    (Size(320, 568), 2.0),
  ];
  for (final (size, scale) in large) {
    _onCall(
      'text x$scale a blocked microphone keeps its words, its tip and its button',
      size,
      textScale: scale,
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      (call) async {
        await call.micFails(MicFailureReason.permissionDenied);
        await writeSnapshot(
          call.tester,
          'call-stage-notice-blocked-${size.width.toInt()}-x$scale',
        );
        expect(call.tester.takeException(), isNull, reason: 'overflow');
        final pill = call.rect(_pill);
        final message = find.textContaining('Microphone access is off');
        expect(call.rect(message).width, greaterThan(5 * 12 * scale));
        for (final label in ['Open settings', 'Dismiss']) {
          final button = find.bySemanticsLabel(label);
          expect(button, findsOneWidget);
          expect(pill.expandToInclude(call.rect(button)), pill);
        }

        final icon = find.descendant(
          of: _pill,
          matching: find.byIcon(AppIcons.failed),
        );
        await call.tester.tapAt(call.rect(icon).center);
        await call.settle();
        expect(message, findsNWidgets(2), reason: 'the whole of it, in a tip');
        await writeSnapshot(
          call.tester,
          'call-stage-notice-blocked-tip-${size.width.toInt()}-x$scale',
        );
      },
    );
  }

  for (final size in const [phone, wide]) {
    _onCall(
      'a blocked microphone keeps the words on its button at the usual text size',
      size,
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      (call) async {
        await call.micFails(MicFailureReason.permissionDenied);
        await writeSnapshot(
          call.tester,
          'call-stage-notice-blocked-${size.width.toInt()}-x1.0',
        );
        expect(find.text('Open settings'), findsOneWidget);
      },
    );
  }

  _onCall('one shows at a time, and closing it gives the next its turn', wide, (
    call,
  ) async {
    call.poor.value = ConnectionCause.connection;
    await call.settle();
    expect(find.text(_poor), findsOneWidget);

    await call.micSilent(true);
    expect(_pill, findsOneWidget);
    expect(_silent, findsOneWidget);

    await call.tester.tap(find.byKey(StatusPill.dismissKey));
    await call.settle();
    expect(_silent, findsNothing);
    expect(find.text(_poor), findsOneWidget);

    await call.micSilent(false);
    await call.micSilent(true);
    expect(_silent, findsOneWidget, reason: 'a new failure is a new notice');
  });

  for (final size in const [phone, wide]) {
    _onCall(
      'a closed error shows again when the same thing fails again',
      size,
      session: FakeSession(cameraGranted: false),
      (call) async {
        final refused = find.textContaining('Could not turn the camera on.');
        await call.tapDock(RegExp('^Turn on camera'));
        expect(refused, findsOneWidget);
        await call.close();
        expect(refused, findsNothing);

        await call.tapDock(RegExp('^Turn on camera'));
        expect(refused, findsOneWidget);
        await writeSnapshot(
          call.tester,
          'call-stage-notice-again-${size.width.toInt()}',
        );
      },
    );

    _onCall(
      'a closed microphone notice shows again when an unmute is refused',
      size,
      session: FakeSession(microphoneGranted: false),
      (call) async {
        await call.micSilent(true);
        await call.close();
        expect(_silent, findsNothing);
        // The call's own retries fail the same way, and nobody asked for those.
        await call.micSilent(true);
        expect(_silent, findsNothing);

        await call.tapDock(RegExp('^(Unm|M)ute'));
        expect(_silent, findsOneWidget);

        await call.close();
        await call.controller.input.setPushToTalkHeld(true);
        await call.settle();
        expect(_silent, findsOneWidget, reason: 'a push-to-talk press');
      },
    );
  }

  _onCall('no sound at all comes before what only failed or is slow', wide, (
    call,
  ) async {
    call.poor.value = ConnectionCause.connection;
    await call.connecting('Ada');
    expect(find.textContaining('Ada is in the call'), findsOneWidget);
    expect(find.text(_poor), findsNothing);

    await call.micSilent(true);
    expect(_silent, findsOneWidget);
    expect(find.textContaining('Ada is in the call'), findsNothing);

    call.harness.container.read(_gap.notifier).state = const CallRosterGap(
      selfMissing: true,
    );
    await call.settle();
    expect(_pill, findsOneWidget);
    expect(find.textContaining('The call server lost you'), findsOneWidget);
  });

  for (final size in const [phone, wide]) {
    _onCall('a module hearing the call is never hidden', size, heardBy: 'm', (
      call,
    ) async {
      final banner = find.textContaining('Soundboard');
      final stop = find.byKey(CallAudioBanner.stopKey).hitTestable();
      final before = call.rect(stop);
      await call.micSilent(true);
      await writeSnapshot(
        call.tester,
        'call-stage-notice-heard-${size.width.toInt()}',
      );
      expect(banner, findsOneWidget);
      expect(call.rect(stop), before);
      expect(_silent, findsOneWidget);
      // The notice hangs under the banner, so the row above keeps its count.
      expect(find.textContaining('3 in call').hitTestable(), findsOneWidget);
      final pill = call.rect(find.ancestor(of: _silent, matching: _pill));
      expect(pill.center.dx, moreOrLessEquals(size.width / 2, epsilon: 1));
    });
  }

  _onCall(
    'the transcription mark stays in sight beside a notice',
    phone,
    heardBy: CallAudioState.serverConsumerId,
    (call) async {
      final mark = find.byKey(const Key('call-transcribed-mark'));
      final pill = find.ancestor(of: _silent, matching: _pill);
      expect(mark.hitTestable(), findsOneWidget);
      await call.micSilent(true);
      expect(mark.hitTestable(), findsOneWidget);
      expect(call.rect(mark.hitTestable()).overlaps(call.rect(pill)), isFalse);
      await writeSnapshot(call.tester, 'call-stage-notice-mark-390');
    },
  );

  _onCall('it fades in and out over the base duration', wide, (call) async {
    // The opacity the pill is painted with: the nearest fade above it.
    double shown() {
      RenderObject? box = call.tester.renderObject(_pill);
      while (box != null && box is! RenderAnimatedOpacity) {
        box = box.parent;
      }
      return (box! as RenderAnimatedOpacity).opacity.value;
    }

    call.poor.value = ConnectionCause.connection;
    await call.tester.pump();
    await call.tester.pump();
    expect(shown(), lessThan(0.1));
    await call.settle();
    expect(shown(), 1);

    call.poor.value = null;
    await call.tester.pump();
    await call.tester.pump(AppMotion.base ~/ 2);
    expect(shown(), allOf(greaterThan(0), lessThan(1)));
    await call.settle();
    expect(_pill, findsNothing);
  });

  _onCall('the count and timer stay beside a notice', wide, (call) async {
    final facts = find.textContaining('3 in call');
    final before = call.rect(facts);
    await call.micSilent(true);
    expect(call.rect(facts), before);
    expect(call.rect(_pill).overlaps(before), isFalse);
  });

  _onCall('a notice takes the place of the count, and gives it back', phone, (
    call,
  ) async {
    final facts = find.textContaining('3 in call').hitTestable();
    expect(facts, findsOneWidget);
    await call.micSilent(true);
    expect(facts, findsNothing);
    await call.micSilent(false);
    expect(facts, findsOneWidget);
  });
}

double _least(double a, double b) => a < b ? a : b;
