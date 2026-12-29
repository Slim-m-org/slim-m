// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the call shows of raised hands: the way to keep one's own up, a press that failed, and no
/// button at all where a call has no hands.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/channels/providers/channel_by_id_provider.dart';
import 'package:slimm_app/src/features/voice/providers/own_hand.dart';
import 'package:slimm_app/src/features/voice/providers/call_arrivals.dart';
import 'package:slimm_app/src/features/voice/providers/raised_hands.dart';
import 'package:slimm_app/src/features/voice/providers/voice_sfu_connect.dart';
import 'package:slimm_app/src/features/voice/widgets/raised_hand_notices.dart';
import 'package:slimm_app/src/features/voice/widgets/raised_hands_list.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';
import 'raised_hand_rig.dart';

/// The notices as the call stage and the shell mount them.
class _Surface extends ConsumerWidget {
  const _Surface();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    listenToRaisedHands(context, ref);
    final notice = ownHandNotice(ref) ?? handNewsNotice(ref);
    return notice?.child ?? const SizedBox.shrink();
  }
}

Future<(HandRig, ProviderContainer)> _pump(WidgetTester tester) async {
  final rig = HandRig();
  final container = await pumpInApp(
    tester,
    const _Surface(),
    overrides: rig.overrides,
    settle: false,
  );
  return (rig, container);
}

void main() {
  testWidgets('Keep it up is offered and said, and keeps the hand up', (
    tester,
  ) async {
    final said = <String>[];
    tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<Object?>(
      SystemChannels.accessibility,
      (message) async {
        final data = (message as Map?)?['data'];
        if (data is Map && data['message'] is String) {
          said.add(data['message'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger
          .setMockDecodedMessageHandler<Object?>(
            SystemChannels.accessibility,
            null,
          ),
    );
    final (rig, container) = await _pump(tester);
    await container.read(ownHandProvider.notifier).set(handCall, raised: true);
    rig.speak(true);
    await tester.pump(kHandAnsweredAfter);
    await tester.pump();
    expect(find.text('Lowering your hand.'), findsOneWidget);
    expect(said, ['Lowering your hand']);

    await tester.tap(find.text('Keep it up'));
    await tester.pump();
    expect(find.text('Lowering your hand.'), findsNothing);
    await tester.pump(kHandKeepOffered * 2);
    expect(rig.sent, [true]);

    rig.others([handPerson('Ada', hand: 7), handPerson('Bo')]);
    await tester.pump();
    await tester.pump();
    expect(find.text('Ada raised a hand.'), findsOneWidget);
    expect(said.last, 'Ada raised a hand');
    await tester.pump(kArrivalShown);
    await tester.pump();
    expect(find.text('Ada raised a hand.'), findsNothing);
    // The controller's speaking report repeats until the call ends.
    rig.voice.hangUp();
    await tester.pump();
  });

  testWidgets('a refused raise stays on screen until it is closed', (
    tester,
  ) async {
    final (rig, container) = await _pump(tester);
    rig.refusals.add((409, 'join the call to raise a hand'));
    await container.read(ownHandProvider.notifier).set(handCall, raised: true);
    await tester.pump();
    const line = 'Could not raise your hand. Join the call to raise a hand.';
    expect(find.text(line), findsOneWidget);
    await tester.pump(const Duration(minutes: 1));
    expect(find.text(line), findsOneWidget);
    container.read(ownHandProvider.notifier).dismissFailure();
    await tester.pump();
    expect(find.text(line), findsNothing);
  });

  testWidgets('lowering every hand is a button of its own to a screen reader', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final rig = HandRig();
    await pumpInApp(
      tester,
      const RaisedHandsChip(channelId: handCall),
      overrides: [
        ...rig.overrides,
        mayLowerHandsProvider.overrideWith((ref, _) => true),
      ],
      settle: false,
    );
    rig.others([handPerson('Ada', hand: 1), handPerson('Bo', hand: 2)]);
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(raisedHandsChipKey));
    await pumpFrames(tester);
    expect(
      tester.getSemantics(find.text('Lower all hands')).label,
      'Lower all hands',
    );
    semantics.dispose();
  });

  group('a call has hands', () {
    Future<bool> offered({
      List<String> capabilities = const ['raised_hands'],
      String? afk,
    }) async {
      final container = ProviderContainer(
        overrides: [
          mockApiOverride(
            (request) async => http.Response(
              jsonEncode({
                'name': 'slim-m',
                'version': '0.0.0',
                'protocol': 1,
                'capabilities': capabilities,
              }),
              200,
              headers: const {'content-type': 'application/json'},
            ),
          ),
          channelByIdProvider.overrideWith((ref, id) => Stream.value(null)),
        ],
      );
      addTearDown(container.dispose);
      container.read(afkCallProvider.notifier).state = afk;
      final held = container.listen(handsOfferedProvider(handCall), (_, _) {});
      await pumpEventQueue();
      return held.read();
    }

    test('where the server knows them', () async {
      expect(await offered(), isTrue);
    });

    test('and not on an older one', () async {
      expect(await offered(capabilities: const []), isFalse);
    });

    test('and not in the AFK channel', () async {
      expect(await offered(afk: handCall), isFalse);
      expect(await offered(afk: 'c-other'), isTrue);
    });
  });
}
