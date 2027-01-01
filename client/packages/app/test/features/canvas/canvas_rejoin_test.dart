// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The board's Rejoin while the server is away, pressed twice, and after the
/// call was reached another way: it stays on offer, says why, and asks once.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_by_id_provider.dart';
import 'package:slimm_app/src/features/voice/providers/join_press.dart';
import 'package:slimm_app/src/features/voice/providers/join_when_back.dart';
import 'package:slimm_app/src/features/voice/providers/transcription_notice.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_elsewhere.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/widgets/confirmed_join.dart'
    show joinHereConfirm;
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/chrome_cover.dart';
import 'package:slimm_app/src/widgets/status_pill.dart';
import 'package:slimm_data/data.dart';

import '../../support/fake_voice.dart';
import 'canvas_pane_harness.dart';

const _settle = Duration(milliseconds: 400);

const _waiting = "The server can't be reached. You'll join when it's back.";

/// Past what still counts as the press itself.
const _late = Duration(seconds: 3);

Channel _board(String kind) => Channel(
  id: 'c1',
  name: 'board',
  kind: kind,
  createdAt: 0,
  position: 0,
  cursor: 0,
  lastReadSeq: 0,
  mentionedSeq: 0,
  slowModeSeconds: 0,
  joinMuted: false,
  isPersonalSpace: false,
  voiceEnabled: true,
);

class _Notice implements TranscriptionNoticeActions {
  bool away = true;
  bool due = false;
  Completer<void>? gate;
  @override
  Future<bool> isDue() async => due;
  @override
  Future<api.TranscriptionNotice?> dueNotice() async {
    await gate?.future;
    if (away) throw const api.TransportException('offline');
    return due
        ? const api.TranscriptionNotice(
            mode: api.CallTranscriptionMode.always,
            acknowledged: false,
          )
        : null;
  }

  @override
  Future<void> acknowledge() async => due = false;
}

Future<FakeVoiceController> _pump(
  WidgetTester tester,
  _Notice notice,
  String kind, {
  String? elsewhere,
}) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final fixture = CanvasPaneFixture(
    channelPermissions: Perm.viewChannel | Perm.useCanvas,
  );
  final container = fixture.container(
    extraOverrides: [
      channelByIdProvider(
        'c1',
      ).overrideWith((ref) => Stream.value(_board(kind))),
      voiceControllerProvider.overrideWith(
        (ref) => FakeVoiceController(ref, recording: true),
      ),
      voiceElsewhereCheckProvider.overrideWithValue((_) async => elsewhere),
      transcriptionNoticeActionsProvider.overrideWithValue(notice),
      voiceRosterProvider.overrideWith((ref, id) => Stream.value(const [])),
    ],
  );
  addTearDown(container.dispose);
  addTearDown(fixture.events.close);
  await pumpCanvasPane(tester, container);
  final voice =
      container.read(voiceControllerProvider.notifier) as FakeVoiceController;
  voice.drop('c1');
  await tester.pump(_settle);
  return voice;
}

void main() {
  testWidgets('Join call while the server is away says so and joins when it '
      'is back', (tester) async {
    final notice = _Notice();
    final voice = await _pump(tester, notice, 'canvas');
    await voice.leave();
    await tester.pump(_settle);

    await tester.tap(find.text('Join call'));
    await tester.pump(_settle);
    await tester.pump(_settle);
    expect(find.text(_waiting), findsOneWidget);
    expect(voice.joins, isEmpty);

    notice.away = false;
    await tester.pump(const Duration(seconds: 17));
    await tester.pump(_settle);
    expect(voice.joins, ['c1']);
    expect(find.text(_waiting), findsNothing);
  });

  testWidgets('Join here after a wait for the server is a press of its own', (
    tester,
  ) async {
    final notice = _Notice();
    final voice = await _pump(tester, notice, 'canvas', elsewhere: 'c1');
    await tester.tap(find.text('Rejoin'));
    await tester.pump(_settle);
    await tester.pump(_settle);
    notice.away = false;
    await tester.pump(const Duration(seconds: 17));
    await tester.pump(_settle);
    expect(voice.joins, isEmpty);

    await tester.tap(find.text(joinHereConfirm));
    await tester.pump(_settle);
    await tester.pump(_settle);

    expect(voice.joins, ['c1']);
    expect(voice.calls, isNot(contains('waited')));
  });

  for (final kind in ['canvas', 'voice']) {
    testWidgets('$kind: Rejoin while the server is away can be pressed again', (
      tester,
    ) async {
      final notice = _Notice();
      final voice = await _pump(tester, notice, kind);
      await tester.tap(find.text('Rejoin'));
      await tester.pump(_settle);
      await tester.pump(_settle);
      expect(find.text(_waiting), findsOneWidget);
      expect(voice.joins, isEmpty);
      expect(find.text('Rejoin'), findsOneWidget);
      // The waiting join's timers go with the container, which a teardown closes too late.
      final container = ProviderScope.containerOf(
        tester.element(find.text('Rejoin')),
        listen: false,
      );
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await tester.pump(_settle);
    });

    testWidgets('$kind: a held join is forgotten once in the call', (
      tester,
    ) async {
      final notice = _Notice();
      final voice = await _pump(tester, notice, kind);
      await tester.tap(find.text('Rejoin'));
      await tester.pump(_settle);
      voice.connect(channelId: 'c1');
      await tester.pump(_settle);
      await tester.pump(_settle);
      expect(find.text(_waiting), findsNothing);

      voice.drop('c1');
      await tester.pump(_settle);
      await tester.pump(_settle);
      expect(find.text(_waiting), findsNothing);
      expect(find.text('Connection lost.'), findsOneWidget);
    });
  }

  testWidgets('two presses of Rejoin ask once', (tester) async {
    final notice = _Notice()
      ..away = false
      ..due = true
      ..gate = Completer<void>();
    await _pump(tester, notice, 'canvas');
    await tester.tap(find.text('Rejoin'));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(find.text('Rejoin'));
    await tester.pump(const Duration(milliseconds: 150));
    notice.gate!.complete();
    await tester.pump(_settle);
    await tester.pump(_settle);
    expect(find.text('Calls in this Space are transcribed'), findsOneWidget);
  });

  testWidgets('a Join call under way holds Rejoin back too', (tester) async {
    final notice = _Notice()
      ..away = false
      ..due = true
      ..gate = Completer<void>();
    await _pump(tester, notice, 'canvas');
    await tester.tap(find.text('Join call'));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(find.text('Rejoin'), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 150));
    notice.gate!.complete();
    await tester.pump(_settle);
    await tester.pump(_settle);
    expect(find.text('Calls in this Space are transcribed'), findsOneWidget);
  });

  testWidgets('a closed failure comes back when the next try fails', (
    tester,
  ) async {
    final notice = _Notice();
    final voice = await _pump(tester, notice, 'canvas');
    voice.connect(channelId: 'other');
    await tester.pump(_settle);
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text('Join call'));
      await tester.pump(_settle);
      await tester.tap(find.text('Switch to this call'));
      await tester.pump(_settle);
      await tester.pump(_settle);
      expect(find.text(JoinHold.serverAway.message), findsOneWidget);
      await tester.tap(find.byKey(StatusPill.dismissKey));
      await tester.pump(_settle);
      await tester.pump(_settle);
    }
  });

  testWidgets('somebody who accepted joins with Rejoin', (tester) async {
    final notice = _Notice()..away = false;
    final voice = await _pump(tester, notice, 'canvas');
    await tester.tap(find.text('Rejoin'));
    await tester.pump(_settle);
    expect(voice.joins, ['c1']);
  });

  testWidgets('somebody who accepted switches calls from the board', (
    tester,
  ) async {
    final notice = _Notice()..away = false;
    final voice = await _pump(tester, notice, 'canvas');
    voice.connect(channelId: 'other');
    await tester.pump(_settle);
    await tester.tap(find.text('Join call'));
    await tester.pump(_settle);
    await tester.tap(find.text('Switch to this call'));
    await tester.pump(_settle);
    expect(voice.joins, ['c1']);
  });

  /// Rejoin pressed while the notice takes [_late] to be read.
  Future<(FakeVoiceController, _Notice)> pressed(WidgetTester tester) async {
    final notice = _Notice()
      ..away = false
      ..gate = Completer<void>();
    final voice = await _pump(tester, notice, 'canvas');
    await tester.tap(find.text('Rejoin'));
    await tester.pump(_settle);
    return (voice, notice);
  }

  Future<void> answerLate(WidgetTester tester, _Notice notice) async {
    await tester.pump(_late);
    notice.gate!.complete();
    await tester.pump(_settle);
    await tester.pump(_settle);
  }

  testWidgets('a board still looked at joins however long the notice took', (
    tester,
  ) async {
    final (voice, notice) = await pressed(tester);
    await answerLate(tester, notice);
    expect(voice.joins, ['c1']);
  });

  testWidgets('a menu of the board opened meanwhile takes no press back', (
    tester,
  ) async {
    final (voice, notice) = await pressed(tester);
    ProviderScope.containerOf(
      tester.element(find.text('Rejoin')),
      listen: false,
    ).read(pageCoversProvider.notifier).state++;
    await answerLate(tester, notice);
    expect(voice.joins, ['c1']);
  });

  testWidgets('a board covered meanwhile joins nothing and says so', (
    tester,
  ) async {
    final (voice, notice) = await pressed(tester);
    final navigator = Navigator.of(tester.element(find.text('Rejoin')));
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => const Text('settings')),
    );
    await tester.pump(_settle);
    await answerLate(tester, notice);
    expect(voice.joins, isEmpty);

    navigator.pop();
    await tester.pump(_settle);
    await tester.pump(_settle);
    expect(find.text(JoinHold.leftPage.message), findsOneWidget);
  });

  testWidgets('a tap in the list that took a while joins from the open board', (
    tester,
  ) async {
    final notice = _Notice()..away = false;
    final voice = await _pump(tester, notice, 'voice');
    final container = ProviderScope.containerOf(
      tester.element(find.text('Rejoin')),
    );
    final press = JoinPress();
    await tester.pump(_late);
    container.read(voiceRejoinRequestProvider.notifier).state = (
      channelId: 'c1',
      n: 1,
      press: press,
    );
    await tester.pump(_settle);
    await tester.pump(_settle);
    expect(voice.joins, ['c1']);
  });
}
