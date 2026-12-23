// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A browser tab can take up another person's sign-in with no sign-out between:
/// the first session ends all the same, and the next one starts.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/auth/providers/new_device_alert.dart';
import 'package:slimm_app/src/features/channels/providers/last_text_channel.dart';
import 'package:slimm_app/src/features/channels/providers/threads.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/features/modules/providers/running_game.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/sync/providers/sync_session_follow.dart';

import '../support/fake_voice.dart';
import '../support/sync_harness.dart';
import '../support/sync_live_rig.dart';

const _carol = api.TokenPair(
  userId: 'carol',
  accessToken: 'access of carol',
  refreshToken: 'refresh of carol',
  accessExpiresAt: 0,
);

typedef _Asked = ({String path, String? as});

/// Bob signed in and live, with something of his in every place a session leaves things.
Future<(SyncLiveRig, List<_Asked>)> _bobLive() async {
  final asked = <_Asked>[];
  final rig = await SyncLiveRig.build(
    (router) {
      for (final (method, path, body) in <(String, String, Object)>[
        (
          'GET',
          '/me',
          {
            'id': 'bob',
            'username': 'bob',
            'display_name': 'Bob',
            'created_at': 0,
            'permissions': 0,
          },
        ),
        ('GET', '/dms', const <Object>[]),
        ('POST', '/sync', const {'scopes': <Object>[]}),
      ]) {
        router.on(method, path, (request) {
          asked.add((path: path, as: request.headers['authorization']));
          return jsonResponse(body);
        });
      }
    },
    seeded: const [],
    overrides: [
      voiceControllerProvider.overrideWith(
        (ref) => FakeVoiceController(ref, recording: true),
      ),
    ],
  );
  final container = rig.container;
  rig.signIn();
  await rig.waitFor(() => rig.status == SyncStatus.live);
  container.listen(meProvider, (_, _) {});
  container.listen(newDeviceAlertProvider, (_, _) {});
  container
      .read(messageExtrasProvider.notifier)
      .applyLocalReactionToggle('m1', 'x', true);
  container.read(lastTextChannelProvider.notifier).state = 'dm-bob';
  container.read(dockedThreadsProvider.notifier).state = {'c1': 't-bob'};
  container.read(runningGameProvider.notifier).enter('c1', 'chess');
  container
      .read(newDeviceAlertProvider.notifier)
      .state = const api.NewDeviceSignIn(
    deviceId: 'd1',
    deviceName: 'phone of bob',
    signedInAt: 0,
  );
  await rig.waitFor(() => container.read(meProvider).hasValue);
  asked.clear();
  return (rig, asked);
}

void _expectNothingOfBob(SyncLiveRig rig) {
  final container = rig.container;
  expect(container.read(messageExtrasProvider), isEmpty);
  expect(container.read(lastTextChannelProvider), isNull);
  expect(container.read(dockedThreadsProvider), isEmpty);
  expect(container.read(runningGameProvider), isNull);
  expect(container.read(newDeviceAlertProvider), isNull);
}

void main() {
  test("another tab's sign-in ends the first session at once and starts the "
      'next', () async {
    final (rig, asked) = await _bobLive();
    final voice =
        rig.container.read(voiceControllerProvider.notifier)
            as FakeVoiceController;

    rig.container.read(sessionProvider).adopt(_carol);
    await pumpEventQueue(times: 1);

    _expectNothingOfBob(rig);
    expect(voice.leaves, 1);
    await rig.waitFor(
      () =>
          {for (final a in asked) a.path}.containsAll({'/me', '/dms', '/sync'}),
    );
    await rig.waitFor(() => rig.status == SyncStatus.live);
    expect({for (final a in asked) a.as}, {'Bearer access of carol'});
    expect(
      [for (final c in await rig.store.allChannels()) c.id],
      ['c1'],
      reason: 'a store that is hers by now is left alone',
    );
  });

  test("a rotation of the same person's tokens ends nothing", () async {
    final (rig, asked) = await _bobLive();
    rig.container.read(sessionProvider)
      ..adopt(syncRigTokens)
      ..adopt(syncRigTokens);
    await pumpEventQueue();

    expect(rig.status, SyncStatus.live);
    expect(asked, isEmpty);
    expect(rig.container.read(lastTextChannelProvider), 'dm-bob');
    expect(rig.container.read(runningGameProvider), isNotNull);
    expect(rig.container.read(newDeviceAlertProvider), isNotNull);
  });

  test('a sign-out right after stays signed out', () async {
    final (rig, asked) = await _bobLive();
    rig.container.read(sessionProvider)
      ..adopt(_carol)
      ..adopt(null);
    await rig.waitFor(() => rig.status == SyncStatus.offline);
    await Future<void>.delayed(const Duration(milliseconds: 100));

    _expectNothingOfBob(rig);
    expect(rig.status, SyncStatus.offline);
    expect(asked.where((a) => a.path == '/sync'), isEmpty);
  });

  test('who left before the first session had ended is not started', () async {
    final session = api.SessionStore(tokens: syncRigTokens);
    final ending = Completer<void>();
    final heard = <String>[];
    final follow = SyncSessionFollow(
      session,
      onSignedIn: () async => heard.add('start'),
      onEnded: (_) {
        heard.add('end');
        return ending.future;
      },
    );
    addTearDown(follow.close);

    session.adopt(_carol);
    await pumpEventQueue();
    session.adopt(null);
    await pumpEventQueue();
    ending.complete();
    await pumpEventQueue();

    expect(heard, ['end', 'end']);
  });

  test('a sign-in right after a sign-out ends live', () async {
    final (rig, _) = await _bobLive();
    rig.container.read(sessionProvider)
      ..clear()
      ..set(_carol);
    await pumpEventQueue(times: 1);
    _expectNothingOfBob(rig);

    await rig.waitFor(() => rig.status == SyncStatus.live);
  });
}
