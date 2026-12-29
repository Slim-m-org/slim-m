// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The card says a call once: one chip, marked when you are in it too.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/member_voice_channel.dart';

import '../../support/member_card_rig.dart' hide voiceChannel;
import '../voice/member_voice_channel_test.dart' show voiceChannel;

const _full = 'In voice, voice channel, in this call with you';

void main() {
  for (final compact in [false, true]) {
    final card = compact ? 'phone sheet' : 'pop-up card';

    testWidgets('$card: your call is one chip that says you are in it', (
      tester,
    ) async {
      final rig = MemberCardRig(member: maya);
      await rig.pumpCard(
        tester,
        compact: compact,
        size: Size(compact ? 390 : 800, 1600),
      );
      expect(find.text('voice'), findsOneWidget);
      expect(find.text('with you'), findsNothing);

      await rig.joinCall(tester);

      expect(find.text('voice'), findsOneWidget);
      expect(find.text('with you'), findsOneWidget);
      expect(find.textContaining('in this call'), findsNothing);
      expect(find.bySemanticsLabel(_full), findsOneWidget);
      await rig.leave(tester);
    });
  }

  testWidgets('a second call on another device keeps its own chip', (
    tester,
  ) async {
    final rig = MemberCardRig(
      member: maya,
      overrides: [
        memberVoiceChannelProvider(
          maya.id,
        ).overrideWithValue(voiceChannel('v2', 'lounge')),
      ],
    );
    await rig.pumpCard(tester);
    await rig.joinCall(tester);

    expect(find.text('lounge'), findsOneWidget);
    expect(find.text('voice'), findsOneWidget);
    expect(find.text('with you'), findsOneWidget);
    await rig.leave(tester);
  });
}
