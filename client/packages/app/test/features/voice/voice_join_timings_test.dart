// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A join leaves one debug-log line of stage timings and asks for its own token.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/voice/providers/join_timings_provider.dart';
import 'package:slimm_app/src/features/voice/providers/voice_join_muted.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

class _PreparedSession extends FakeSession {
  int prepared = 0;

  @override
  void prepareJoin() => prepared++;
}

void main() {
  final harness = VoiceHarness();
  late List<http.Request> tokenRequests;

  tearDown(harness.dispose);

  setUp(() => tokenRequests = []);

  http.Client api() => voiceApi(
    onRequest: (request) {
      if (request.url.path.endsWith('/voice/token')) tokenRequests.add(request);
    },
  );

  test('the join logs its stages in the order it reached them', () async {
    final controller = harness.controllerWith(FakeSession(), api());

    await controller.join('channel-1');
    final timings = harness.container.read(joinTimingsProvider)..finish();

    final millis = timings.last!.millis;
    final order = [
      JoinStage.click,
      JoinStage.tokenRequested,
      JoinStage.tokenReceived,
    ];
    expect(millis.keys.toList(), order);
    final values = [for (final stage in order) millis[stage]!];
    expect([...values]..sort(), values);
    final logged = harness
        .log(controller)
        .where((e) => e.message.startsWith('Join timings'));
    expect(logged, hasLength(1));
    expect(logged.single.source, 'voice');
  });

  test('every join asks for its own token', () async {
    final controller = harness.controllerWith(FakeSession(), api());

    await controller.join('channel-1');

    expect(tokenRequests, hasLength(1));
    await controller.leave();
    await controller.join('channel-1');
    expect(tokenRequests, hasLength(2));
  });

  test(
    'what a join reads on the device starts before the token is in',
    () async {
      final session = _PreparedSession();
      final asked = <String>[];
      (int, int)? readByThen;
      final controller = harness.controllerWith(
        session,
        voiceApi(
          onRequest: (request) {
            if (!request.url.path.endsWith('/voice/token')) return;
            readByThen = (session.prepared, asked.length);
          },
        ),
        extraOverrides: [
          channelJoinMutedProvider.overrideWithValue((channelId) async {
            asked.add(channelId);
            return false;
          }),
        ],
      );

      await controller.join('channel-1');

      expect(readByThen, (1, 1));
      expect(asked, ['channel-1']);
    },
  );
}
