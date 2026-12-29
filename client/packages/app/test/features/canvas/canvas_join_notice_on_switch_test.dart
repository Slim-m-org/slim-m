// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Decision 0113: a member's first call in a Space that transcribes shows the
/// notice before the join, also when the join leaves another call, and a board's
/// Rejoin is that same confirmed join.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_by_id_provider.dart';
import 'package:slimm_app/src/features/voice/providers/join_when_back.dart';
import 'package:slimm_app/src/features/voice/providers/transcription_notice.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_elsewhere.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_data/data.dart';

import '../../support/fake_voice.dart';
import 'canvas_pane_harness.dart';

const _settle = Duration(milliseconds: 400);

const _board = Channel(
  id: 'c1',
  name: 'board',
  kind: 'canvas',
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

class _Unreadable extends _Due {
  const _Unreadable();

  @override
  Future<api.TranscriptionNotice?> dueNotice() async =>
      throw const api.ForbiddenException('no');
}

class _Acknowledged extends _Due {
  const _Acknowledged();

  @override
  Future<api.TranscriptionNotice?> dueNotice() async => null;
}

class _Due implements TranscriptionNoticeActions {
  const _Due();

  @override
  Future<bool> isDue() async => true;

  @override
  Future<api.TranscriptionNotice?> dueNotice() async =>
      const api.TranscriptionNotice(
        mode: api.CallTranscriptionMode.always,
        acknowledged: false,
      );

  @override
  Future<void> acknowledge() async {}
}

Future<FakeVoiceController> _boardInAnotherCall(
  WidgetTester tester, {
  TranscriptionNoticeActions notice = const _Due(),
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
      channelByIdProvider('c1').overrideWith((ref) => Stream.value(_board)),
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
  return container.read(voiceControllerProvider.notifier)
      as FakeVoiceController;
}

Future<void> _switch(WidgetTester tester) async {
  await tester.tap(find.text('Join call'));
  await tester.pump(_settle);
  await tester.tap(find.text('Switch to this call'));
  await tester.pump(_settle);
}

void main() {
  testWidgets('switching calls from a board shows the notice first', (
    tester,
  ) async {
    final voice = await _boardInAnotherCall(tester);
    voice.connect(channelId: 'other');
    await tester.pump(_settle);

    await _switch(tester);

    expect(voice.joins, isEmpty);
    expect(find.text('Calls in this Space are transcribed'), findsOneWidget);
  });

  testWidgets('a notice the board cannot read is said, and nothing joins', (
    tester,
  ) async {
    final voice = await _boardInAnotherCall(
      tester,
      notice: const _Unreadable(),
    );
    voice.connect(channelId: 'other');
    await tester.pump(_settle);

    await _switch(tester);

    expect(voice.joins, isEmpty);
    expect(find.text(JoinHold.noticeUnread.message), findsOneWidget);
    expect(find.text('Rejoin'), findsNothing);
  });

  testWidgets(
    'Rejoin on a board asks before taking a call from another device',
    (tester) async {
      final voice = await _boardInAnotherCall(
        tester,
        notice: const _Acknowledged(),
        elsewhere: 'c9',
      );
      voice.drop('c1');
      await tester.pump(_settle);

      await tester.tap(find.text('Rejoin'));
      await tester.pump(_settle);

      expect(voice.joins, isEmpty);
      expect(find.text('In a call on another device'), findsOneWidget);
    },
  );
}
