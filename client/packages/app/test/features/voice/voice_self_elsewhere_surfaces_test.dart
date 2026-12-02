// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// In a call on the PC, a phone opening that channel still says so: the voice
/// screen, its join bar and the member chip all count this account while it
/// is in the room on another device, not only the channel list row.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/voice/providers/member_voice_channel.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/screens/voice_idle/voice_channel_empty.dart';
import 'package:slimm_app/src/features/voice/screens/voice_idle/voice_join_bar.dart';
import 'package:slimm_design_system/design_system.dart';

import 'member_voice_channel_test.dart' show voiceChannel;
import 'voice_controller_harness.dart';

const _channel = 'c1';
const _me = api.VoiceRosterParticipant(userId: 'me', displayName: 'Nick');
const _ann = api.VoiceRosterParticipant(userId: 'ann', displayName: 'Ann');

List<Override> _room(List<api.VoiceRosterParticipant> others) => [
  voiceRosterProvider(_channel).overrideWith((ref) => Stream.value(others)),
  voiceSelfElsewhereProvider(_channel).overrideWith((ref) => _me),
  channelMembersProvider(_channel).overrideWith((ref) async => const []),
  presenceSeedProvider(_channel).overrideWith((ref) async {}),
];

Future<void> _pump(WidgetTester tester, List<Override> overrides, Widget body) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  return tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(body: body),
      ),
    ),
  );
}

const _bar = VoiceJoinBar(
  channelId: _channel,
  compact: true,
  lastCallAt: null,
  now: 0,
  onJoin: _noop,
);

void _noop() {}

void main() {
  testWidgets('alone on the PC, the phone join bar says you are in the call', (
    tester,
  ) async {
    await _pump(tester, _room(const []), _bar);
    await tester.pump();

    expect(find.textContaining("Nobody's here"), findsNothing);
    expect(find.text(voiceSelfElsewhereTitle), findsOneWidget);
  });

  testWidgets('with others, the phone join bar counts you among them', (
    tester,
  ) async {
    await _pump(tester, _room(const [_ann]), _bar);
    await tester.pump();

    expect(find.text('Ann is here'), findsOneWidget);
    expect(find.textContaining(voiceSelfElsewhereLine), findsOneWidget);
  });

  testWidgets('the phone voice screen says you are in the call', (
    tester,
  ) async {
    await _pump(
      tester,
      _room(const []),
      const VoiceChannelEmpty(channelId: _channel, onJoinMuted: _noop),
    );
    await tester.pump();

    expect(find.textContaining("Nobody's here"), findsNothing);
    expect(find.text(voiceSelfElsewhereTitle), findsOneWidget);
  });

  test('your own member chip names the call on your other device', () async {
    final lounge = voiceChannel(_channel, 'lounge');
    final c = ProviderContainer(
      overrides: [
        visibleVoiceChannelsProvider.overrideWith(
          (_) => Stream.value([lounge]),
        ),
        voiceRosterProvider.overrideWith((ref, id) => Stream.value(const [])),
        voiceSelfElsewhereProvider(_channel).overrideWith((ref) => _me),
        voiceControllerProvider.overrideWith(
          (ref) => FixedVoiceController(ref, const VoiceState()),
        ),
      ],
    );
    addTearDown(c.dispose);
    c.listen(memberVoiceChannelProvider('me'), (_, _) {});
    await pumpEventQueue();

    expect(c.read(memberVoiceChannelProvider('me'))?.name, 'lounge');
  });
}
