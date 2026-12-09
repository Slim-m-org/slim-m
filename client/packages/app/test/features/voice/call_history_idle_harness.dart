// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The idle voice pane over a pinned call history, roster and clock, shared by
/// the call history tests.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/voice/providers/call_recap.dart';
import 'package:slimm_app/src/features/voice/providers/voice_call_history.dart';
import 'package:slimm_app/src/features/voice/screens/voice_idle/voice_channel_idle.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/call_header_fixture.dart';

const historyMin = 60000;

/// "Now" for the idle pane tests: a Tuesday afternoon.
final historyNow = DateTime(2026, 12, 8, 15, 0).millisecondsSinceEpoch;

const historyNames = {
  'nick': 'Nick',
  'kiki': 'Kiki',
  'long':
      'Bartholomew Maximilian Featherstonehaugh-Cholmondeley the Third of Nowhere in Particular',
};

api.VoiceCallEvent historyEvent(
  int at,
  String who,
  api.VoiceCallEventKind kind,
) => api.VoiceCallEvent(at: at, userId: who, kind: kind);

/// A call by [who] from [start], ending at [end] or going on when null.
api.VoiceCall historyCall(
  int start,
  int? end, {
  List<String> who = const ['kiki'],
}) => api.VoiceCall(
  startedAt: start,
  endedAt: end,
  canvas: const [],
  events: [
    for (final id in who)
      historyEvent(start, id, api.VoiceCallEventKind.joined),
    if (end != null)
      for (final id in who) historyEvent(end, id, api.VoiceCallEventKind.left),
  ],
);

CallRecap historyRecap({required bool callEnded, required int endedAt}) =>
    CallRecap(
      channelId: 'voice-1',
      startedAt: DateTime.fromMillisecondsSinceEpoch(endedAt - 5 * historyMin),
      endedAt: DateTime.fromMillisecondsSinceEpoch(endedAt),
      sharedScreen: false,
      others: [
        CallParticipantActivity(
          identity: 'kiki',
          name: 'Kiki',
          joinedAt: DateTime.fromMillisecondsSinceEpoch(
            endedAt - 5 * historyMin,
          ),
          leftAt: callEnded
              ? DateTime.fromMillisecondsSinceEpoch(endedAt - historyMin)
              : null,
        ),
      ],
    );

Future<ProviderContainer> pumpHistoryIdle(
  WidgetTester tester, {
  required api.VoiceCallHistory history,
  List<String> roster = const [],
  CallRecap? recap,
  int? deviceNow,
  double width = 1100,
}) async {
  tester.view.physicalSize = Size(width, 1100);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(
        api.SessionStore(
          tokens: const api.TokenPair(
            userId: 'nick',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 0,
          ),
        ),
      ),
      ...callPeople(
        const [],
        const {},
        roster: [
          for (final id in roster)
            api.VoiceRosterParticipant(
              userId: id,
              displayName: historyNames[id] ?? id,
            ),
        ],
      ),
      userProfileProvider.overrideWith(
        (ref, id) async => api.UserProfile(
          id: id,
          username: id,
          displayName: historyNames[id] ?? id,
          createdAt: 0,
        ),
      ),
      voiceCallHistoryProvider.overrideWith((ref, channelId) async => history),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: VoiceChannelIdle(
            channelId: 'voice-1',
            onJoin: () {},
            onJoinWithMic: () {},
            onOpenCanvas: () {},
            recap: recap,
            clock: () => deviceNow ?? historyNow,
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  return container;
}
