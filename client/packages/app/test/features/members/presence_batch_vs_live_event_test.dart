// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/features/members/providers/presence_activity.dart';
import 'package:slimm_app/src/features/members/providers/presence_controller.dart';
import 'package:slimm_app/src/features/members/providers/presence_elsewhere.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_platform/testing.dart';
import '../../support/fake_api.dart';

const _tokens = TokenPair(
  userId: 'me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

void main() {
  test('a live presence.changed that lands while GET /presence is in flight '
      'is not overwritten by the older snapshot', () async {
    final events = StreamController<ServerEvent>.broadcast();
    addTearDown(events.close);
    final response = Completer<http.Response>();
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
        liveEventsProvider.overrideWithValue(events.stream),
        mockApiOverride((request) => response.future),
      ],
    );
    addTearDown(container.dispose);
    container.listen(presenceControllerProvider, (_, __) {});
    final controller = container.read(presenceControllerProvider.notifier);

    final refresh = controller.refresh(['u1']);
    await pumpEventQueue();

    // u1 goes offline after the server built its snapshot but before we read it.
    events.add(
      const PresenceChanged(userId: 'u1', status: PresenceState.offline),
    );
    await pumpEventQueue();
    expect(
      container.read(presenceControllerProvider)['u1'],
      PresenceState.offline,
    );

    response.complete(
      http.Response(
        jsonEncode([
          {
            'user_id': 'u1',
            'status': 'online',
            'activity': {'kind': 'listening', 'title': 'Old song'},
          },
        ]),
        200,
        headers: {'content-type': 'application/json'},
      ),
    );
    await refresh;

    expect(
      container.read(presenceControllerProvider)['u1'],
      PresenceState.offline,
      reason: 'the older snapshot put u1 back online',
    );
    expect(
      container.read(presenceActivityProvider)['u1'],
      isNull,
      reason: 'the live event cleared the activity; the snapshot restored it',
    );
  });

  test('an older GET /presence that answers last cannot overwrite a newer '
      'one, as a resync on connect overlapping the first seed would', () async {
    final answers = [Completer<http.Response>(), Completer<http.Response>()];
    var asked = 0;
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
        liveEventsProvider.overrideWithValue(const Stream.empty()),
        mockApiOverride((request) => answers[asked++].future),
      ],
    );
    addTearDown(container.dispose);
    container.listen(presenceControllerProvider, (_, __) {});
    final controller = container.read(presenceControllerProvider.notifier);
    http.Response says(String status) => http.Response(
      jsonEncode([
        {'user_id': 'u1', 'status': status},
      ]),
      200,
      headers: {'content-type': 'application/json'},
    );

    final older = controller.seed(['u1']);
    await pumpEventQueue();
    final newer = controller.resync();
    await pumpEventQueue();
    answers[1].complete(says('online'));
    await newer;
    answers[0].complete(says('offline'));
    await older;

    expect(
      container.read(presenceControllerProvider)['u1'],
      PresenceState.online,
    );
  });

  test('somebody who only turns to another Space changes no status map, which '
      'every list of members would go through again', () async {
    final events = StreamController<ServerEvent>.broadcast();
    addTearDown(events.close);
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
        liveEventsProvider.overrideWithValue(events.stream),
      ],
    );
    addTearDown(container.dispose);
    var changes = 0;
    container.listen(presenceControllerProvider, (_, _) => changes++);
    for (final elsewhere in [false, true, false]) {
      events.add(
        PresenceChanged(
          userId: 'u1',
          status: PresenceState.online,
          elsewhere: elsewhere,
        ),
      );
      await pumpEventQueue();
      expect(
        container.read(presenceElsewhereProvider),
        elsewhere ? {'u1'} : isEmpty,
      );
    }
    expect(changes, 1);
  });
}
