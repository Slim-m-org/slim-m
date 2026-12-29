// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The card says a call once: one chip, marked when you are in it too.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/member_voice_channel.dart';
import 'package:slimm_data/data.dart' as data;

import '../../support/member_card_rig.dart' hide voiceChannel;
import '../voice/member_voice_channel_test.dart' show voiceChannel;

const _full = 'In voice, voice channel, in this call with you';

data.Channel _dm(String kind, {String? participant, String? members}) =>
    data.Channel(
      id: voiceId,
      name: 'maya',
      kind: kind,
      dmParticipantId: participant,
      dmMemberIds: members,
      createdAt: 0,
      cursor: 0,
      lastReadSeq: 0,
      mentionedSeq: 0,
      isPersonalSpace: false,
      joinMuted: false,
      position: 0,
      slowModeSeconds: 0,
    );

void main() {
  for (final (what, channel) in [
    ('DM', _dm('dm', participant: maya.id)),
    ('group', _dm('dm', members: 'user-maya,user-bot')),
  ]) {
    testWidgets('a $what call is not named as a voice channel', (tester) async {
      final rig = MemberCardRig(
        member: maya,
        channel: channel,
        listed: false,
        overrides: [
          memberVoiceChannelProvider(maya.id).overrideWithValue(null),
        ],
      );
      await rig.pumpCard(tester);
      final before = find.text('maya').evaluate().length;

      await rig.joinCall(tester);

      expect(find.text('In this call with you'), findsOneWidget);
      expect(
        tester.getSemantics(find.text('In this call with you')).label,
        'In this call with you',
      );
      expect(find.text('maya'), findsNWidgets(before));
      await rig.leave(tester);
    });
  }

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
