// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every surface says what a person is doing from the same facts, a reconnect included.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_pane.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_presence_bubble.dart';
import 'package:slimm_app/src/features/voice/widgets/call_facts.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

VoiceParticipant _p({
  bool muted = false,
  bool deafened = false,
  CallPresence presence = CallPresence.live,
}) => VoiceParticipant(
  identity: 'u1',
  name: 'Ada',
  isSpeaking: false,
  isMuted: muted,
  isDeafened: deafened,
  isLocal: false,
  isScreenSharing: false,
  presence: presence,
);

void main() {
  test('muted and deafened are both said, and deafened is the one picture', () {
    final person = _p(muted: true, deafened: true);
    expect(person.callFacts, [CallFact.muted, CallFact.deafened]);
    expect(person.callGlyph, AppIcons.headphonesOff);
  });

  test('somebody not delivered yet is only connecting', () {
    final person = _p(muted: true, presence: CallPresence.connecting);
    expect(person.callFacts, [CallFact.connecting]);
    expect(person.callGlyph, isNull);
  });

  test('a canvas rebuilds when somebody starts reconnecting', () {
    expect(
      CanvasCallParticipants([_p()]) ==
          CanvasCallParticipants([_p(presence: CallPresence.unconfirmed)]),
      isFalse,
    );
  });

  testWidgets('a camera on the board says its owner is reconnecting', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: Stack(
            children: [
              CanvasCameraBadge(
                participant: _p(presence: CallPresence.unconfirmed),
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('Ada, reconnecting'), findsOneWidget);
  });
}
