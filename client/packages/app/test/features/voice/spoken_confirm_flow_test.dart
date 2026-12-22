// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The spoken kick and timeout card under a press in flight, a held screen,
/// an account off screen and a screen reader.
library;

import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/voice/providers/call_audio_ask.dart';
import 'package:slimm_app/src/features/voice/providers/call_mini_player.dart';
import 'package:slimm_app/src/features/voice/providers/dm_call_ring_controller.dart';
import 'package:slimm_app/src/features/voice/providers/picture_in_picture.dart';
import 'package:slimm_app/src/features/voice/providers/spoken_confirm.dart';
import 'package:slimm_app/src/features/voice/widgets/spoken_confirm_prompt.dart';
import 'package:slimm_app/src/providers/app_lock_controller.dart';
import 'package:slimm_platform/platform.dart' show BiometricAuthChannel;
import 'package:slimm_rtc/rtc.dart';

import '../../support/spoken_confirm_rig.dart';

final _card = find.byKey(SpokenConfirmPrompt.cardKey);
final _action = find.byKey(SpokenConfirmPrompt.actionKey);

const _second = Duration(seconds: 1);

Future<void> _arrive(
  WidgetTester tester,
  SpokenRig rig,
  api.VoiceCommandConfirm frame,
) async {
  rig.send(frame);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _ready(WidgetTester tester) => tester.pump(_second);

class _Ring extends DmCallRingController {
  _Ring(super.ref);

  void ring(bool on) => state = on
      ? state.copyWith(
          incoming: const IncomingDmCallRing(
            channelId: 'dm',
            ringId: 'r',
            callerId: 'c',
          ),
        )
      : state.copyWith(clearIncoming: true);
}

final _ask = (
  channelId: 'v1',
  session: api.CallAudioState.fromJson(const {
    'module_id': 'transcript',
    'module_name': 'Transcript',
    'purpose': 'Writes down what is said.',
    'keeps': 'The text.',
    'status': 'asking',
    'asked_by': 'asker',
    'included': ['asker'],
    'pending': ['me'],
    'expires_at_ms': 4102444800000,
    'full': false,
  }),
  key: 'v1/transcript/4102444800000',
);

final _askOn = StateProvider<bool>((ref) => false);
final _signedIn = StreamController<bool>.broadcast();

typedef _Hold = (List<Override>, void Function(ProviderContainer, bool));

/// Each condition that holds the card back: how it is set up, then lifted.
final _holds = <String, _Hold>{
  'a ringing call': (
    [dmCallRingControllerProvider.overrideWith(_Ring.new)],
    (c, on) =>
        (c.read(dmCallRingControllerProvider.notifier) as _Ring).ring(on),
  ),
  'a question': (
    [
      pendingCallAudioAskProvider.overrideWith(
        (ref) => ref.watch(_askOn) ? _ask : null,
      ),
    ],
    (c, on) => c.read(_askOn.notifier).state = on,
  ),
  'the app lock': (
    [
      appLockControllerProvider.overrideWith(
        (ref) => AppLockController(
          AppLockHost(
            enabled: () => true,
            signedIn: () => true,
            signedInChanges: _signedIn.stream,
            channel: BiometricAuthChannel.new,
            disable: () async {},
          ),
        ),
      ),
    ],
    (c, on) {
      if (on) {
        c.read(appLockControllerProvider.notifier).armOnLaunch();
      } else {
        _signedIn.add(false);
      }
    },
  ),
};

Future<SpokenRig> _pressAndCancel(
  WidgetTester tester,
  Completer<void> gate, {
  required bool fail,
}) async {
  final rig = await pumpSpokenCard(tester, fail: fail, gate: gate.future);
  await _arrive(tester, rig, spokenFrame());
  await _ready(tester);
  await tester.tap(find.text('Ada Lovelace'));
  await tester.pump();
  await tester.tap(_action);
  await tester.pump();
  rig.container.read(spokenConfirmProvider.notifier).close();
  await tester.pump();
  return rig;
}

void main() {
  test('a floating feed holds the card back', () {
    final feed = pickMiniPlayerFeed(const [
      VoiceParticipant(
        identity: 'a',
        name: 'a',
        isLocal: false,
        isSpeaking: false,
        isMuted: false,
        isScreenSharing: true,
      ),
    ]);
    final container = ProviderContainer(
      overrides: [pictureInPictureFeedProvider.overrideWithValue(feed)],
    );
    addTearDown(container.dispose);
    expect(container.read(spokenConfirmHeldProvider), isTrue);
  });

  for (final hold in _holds.entries) {
    spokenTest('it waits behind ${hold.key} and is drawn afterwards', (
      tester,
    ) async {
      final rig = await pumpSpokenCard(tester, extra: hold.value.$1);
      hold.value.$2(rig.container, true);
      await tester.pump();
      await _arrive(tester, rig, spokenFrame());
      expect(_card, findsNothing);
      await tester.pump(const Duration(seconds: 90));
      hold.value.$2(rig.container, false);
      await tester.pump(const Duration(milliseconds: 400));
      expect(_card, findsOneWidget, reason: 'its clock did not run while held');
    });
  }

  spokenTest('a new command during a press does not replace the prompt', (
    tester,
  ) async {
    final gate = Completer<void>();
    final rig = await pumpSpokenCard(tester, gate: gate.future);
    await _arrive(tester, rig, spokenFrame());
    await _ready(tester);
    await tester.tap(find.text('Ada Lovelace'));
    await tester.pump();
    await tester.tap(_action);
    await tester.pump();
    await _arrive(
      tester,
      rig,
      spokenFrame(people: const [('u2', 'Aida', 'aida')]),
    );
    expect(find.text('Aida'), findsNothing);
    gate.complete();
    await tester.pump();
    await tester.pump();
  });

  spokenTest('a failure after the card was cancelled leaves nothing behind', (
    tester,
  ) async {
    final gate = Completer<void>();
    final rig = await _pressAndCancel(tester, gate, fail: true);
    gate.complete();
    await tester.pump();
    await tester.pump();
    expect(rig.container.read(spokenConfirmProvider).error, isNull);
    await _arrive(tester, rig, spokenFrame());
    expect(_card, findsOneWidget);
  });

  for (final fail in [true, false]) {
    spokenTest(
      'the answer to a cancelled press never touches a new prompt (fails: '
      '$fail)',
      (tester) async {
        final gate = Completer<void>();
        final rig = await _pressAndCancel(tester, gate, fail: fail);
        await _arrive(
          tester,
          rig,
          spokenFrame(people: const [('u2', 'Aida', 'aida')]),
        );
        gate.complete();
        await tester.pump();
        await tester.pump();
        expect(_card, findsOneWidget);
        expect(find.text('Aida'), findsOneWidget);
        expect(rig.container.read(spokenConfirmProvider).error, isNull);
      },
    );
  }

  spokenTest('picking someone else after a failure drops the old error', (
    tester,
  ) async {
    final rig = await pumpSpokenCard(tester, fail: true);
    await _arrive(
      tester,
      rig,
      spokenFrame(people: const [('u1', 'Ada', 'ada'), ('u2', 'Aida', 'aida')]),
    );
    await _ready(tester);
    await tester.tap(find.text('Ada'));
    await tester.pump();
    await tester.tap(_action);
    await tester.pump();
    await tester.pump();
    expect(find.text('Try again'), findsOneWidget);
    await tester.tap(find.text('Aida'));
    await tester.pump();
    expect(find.text('Try again'), findsNothing);
    expect(rig.container.read(spokenConfirmProvider).error, isNull);
  });

  spokenTest('Try again inside the guard keeps the error and sends nothing', (
    tester,
  ) async {
    final rig = await pumpSpokenCard(tester, fail: true);
    await _arrive(tester, rig, spokenFrame());
    await _ready(tester);
    await tester.tap(find.text('Ada Lovelace'));
    await tester.pump();
    await tester.tap(_action);
    await tester.pump();
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Try again'));
    await tester.pump();
    expect(rig.requests, hasLength(1));
    expect(find.text('Try again'), findsOneWidget);
  });

  spokenTest('a failed press whose row then turns disabled drops the stale '
      'error and takes the next command', (tester) async {
    final late = StateProvider<bool>((ref) => false);
    final rig = await pumpSpokenCard(
      tester,
      fail: true,
      extra: [
        userProfileProvider.overrideWith(
          (ref, id) async => spokenProfile(
            id,
            timedOutUntil: ref.watch(late) ? 4102444800000 : null,
          ),
        ),
      ],
    );
    await _arrive(
      tester,
      rig,
      spokenFrame(action: api.VoiceCommandAction.timeOut),
    );
    await _ready(tester);
    await tester.tap(find.text('Ada Lovelace'));
    await tester.pump();
    await tester.tap(_action);
    await tester.pump();
    await tester.pump();
    expect(find.text('Try again'), findsOneWidget);
    rig.container.read(late.notifier).state = true;
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.text('Try again'), findsNothing);
    expect(rig.container.read(spokenConfirmProvider).error, isNull);
    await _arrive(
      tester,
      rig,
      spokenFrame(
        action: api.VoiceCommandAction.timeOut,
        people: const [('u2', 'Aida', 'aida')],
      ),
    );
    expect(find.text('Aida'), findsOneWidget);
  });

  spokenTest('a command replacing the card keeps focus in the new card and '
      'Escape then gives it back', (tester) async {
    final rig = await pumpSpokenCard(tester);
    await _arrive(tester, rig, spokenFrame());
    await _ready(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.f6);
    await tester.pump();
    await _arrive(
      tester,
      rig,
      spokenFrame(people: const [('u2', 'Aida', 'aida')]),
    );
    expect(find.text('Aida'), findsOneWidget);
    expect(rig.composer.hasPrimaryFocus, isFalse);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'spoken-confirm-cancel',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(_card, findsNothing);
    expect(rig.composer.hasPrimaryFocus, isTrue);
  });

  spokenTest('a card on an account not on screen waits and is not ready', (
    tester,
  ) async {
    final rig = await pumpSpokenCard(tester);
    rig.container.read(accountActiveProvider.notifier).state = false;
    await tester.pump();
    await _arrive(tester, rig, spokenFrame());
    await tester.pump(const Duration(seconds: 62));
    expect(rig.container.read(spokenConfirmProvider).request, isNotNull);
    rig.container.read(accountActiveProvider.notifier).state = true;
    await tester.pump(const Duration(milliseconds: 400));
    expect(_card, findsOneWidget);
    expect(rig.container.read(spokenConfirmProvider).ready, isFalse);
    await _ready(tester);
    expect(rig.container.read(spokenConfirmProvider).ready, isTrue);
  });

  spokenTest('with a screen reader a notice still goes by itself', (
    tester,
  ) async {
    final rig = await pumpSpokenCard(tester, accessible: true);
    await _arrive(tester, rig, spokenFrame());
    rig.container.read(spokenConfirmProvider.notifier).close();
    await tester.pump();
    await _arrive(tester, rig, spokenFrame(people: const [], heard: 'zed'));
    expect(find.byKey(SpokenConfirmPrompt.noticeKey), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    expect(find.byKey(SpokenConfirmPrompt.noticeKey), findsNothing);
  });

  spokenTest('a row keeps its focus and its was-name for a screen reader', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final rig = await pumpSpokenCard(tester);
    await _arrive(tester, rig, spokenFrame(was: 'Aida'));
    await _ready(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.f6);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final data = tester
        .getSemantics(find.text('Ada Lovelace'))
        .getSemanticsData();
    expect(data.flagsCollection.isFocused, Tristate.isTrue);
    expect(data.label, contains('was Aida'));
    handle.dispose();
    expect(rig.requests, isEmpty);
  });
}
