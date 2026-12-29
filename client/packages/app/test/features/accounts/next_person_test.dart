// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/providers/canvas_typed_text.dart';
import 'package:slimm_app/src/features/auth/providers/account_state_refresh.dart';
import 'package:slimm_app/src/features/first_run/providers/first_run_controller.dart';
import 'package:slimm_app/src/features/settings/providers/notification_preference_controller.dart';
import 'package:slimm_app/src/features/settings/providers/notification_schedule_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_notification_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';

api.TokenPair _as(String user) => api.TokenPair(
  userId: user,
  accessToken: user,
  refreshToken: 'r',
  accessExpiresAt: 9999999999999,
);

final _refProvider = Provider<Ref>((ref) => ref);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('the next person can still post a canvas comment', () async {
    final session = api.SessionStore(tokens: _as('ann'));
    final container = ProviderContainer(
      overrides: [sessionProvider.overrideWithValue(session)],
    );
    addTearDown(container.dispose);
    container.read(canvasCommentOutboxProvider);
    session.clear();
    await pumpEventQueue();
    session.set(_as('bob'));
    await pumpEventQueue();
    var sent = 0;
    container.read(canvasCommentOutboxProvider).submit(
      't',
      (threadId: 't', id: 'i', body: 'hello', isNew: true),
      (text, held) async {
        sent++;
        return true;
      },
    );
    await pumpEventQueue();
    expect(sent, 1);
  });

  test("the next person does not get the last one's voice notices", () async {
    final session = api.SessionStore(tokens: _as('ann'));
    final asked = <String>[];
    final puts = <String>[];
    final client = api.SlimmApi(
      baseUrl: Uri.parse('https://first.example'),
      session: session,
      httpClient: MockClient((r) async {
        final who = r.headers['authorization'] ?? '';
        if (r.method != 'GET') {
          puts.add('$who ${r.body}');
          // As the server: the answer is whole, whichever fields were sent.
          return http.Response(
            jsonEncode({
              'channel_id': 'v1',
              'joins': 'off',
              'streams': false,
              ...jsonDecode(r.body) as Map,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        asked.add(who);
        return http.Response(
          jsonEncode([
            if (who.endsWith('ann'))
              {'channel_id': 'v1', 'joins': 'every', 'streams': true},
          ]),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    final container = ProviderContainer(
      overrides: [
        sessionProvider.overrideWithValue(session),
        apiProvider.overrideWithValue(client),
      ],
    );
    addTearDown(container.dispose);
    container.listen(voiceNotificationProvider, (_, _) {});
    await pumpEventQueue(times: 50);
    session.clear();
    await pumpEventQueue(times: 50);
    session.set(_as('bob'));
    await pumpEventQueue(times: 50);
    refreshAccountNotificationState(
      container.read(_refProvider),
      reconnect: false,
    );
    await pumpEventQueue(times: 50);
    printOnFailure('$asked');
    expect(container.read(voiceNotificationProvider).byChannel, isEmpty);
    await container
        .read(voiceNotificationProvider.notifier)
        .setStreams('v1', streams: true);
    expect(puts.single, 'Bearer bob {"streams":true}');
  });

  test('what a sign-up wrote lasts until somebody leaves', () async {
    final session = api.SessionStore();
    final container = ProviderContainer(
      overrides: [sessionProvider.overrideWithValue(session)],
    );
    addTearDown(container.dispose);
    container.listen(firstRunInviterProvider, (_, _) {});
    container.read(firstRunInviterProvider.notifier).state = 'sam';
    session.set(_as('ann'));
    await pumpEventQueue();
    expect(container.read(firstRunInviterProvider), 'sam');
    session.clear();
    await pumpEventQueue();
    expect(container.read(firstRunInviterProvider), isNull);
  });

  test(
    "the next person's alerts do not go by the last one's settings",
    () async {
      final session = api.SessionStore(tokens: _as('ann'));
      final asked = <String>[];
      final client = api.SlimmApi(
        baseUrl: Uri.parse('https://first.example'),
        session: session,
        httpClient: MockClient((r) async {
          final who = r.headers['authorization'] ?? '';
          asked.add('${r.url.path} $who');
          if (!who.endsWith('ann')) return http.Response('{"error":"x"}', 500);
          return http.Response(
            jsonEncode(
              r.url.path == '/push/preference'
                  ? {'preference': 'mentions'}
                  : {
                      'schedule': {
                        'timezone': 'UTC',
                        'off_hours_mode': 'mentions',
                        'days': <Object>[],
                        'allowed_channel_ids': ['v1'],
                        'allowed_user_ids': <Object>[],
                      },
                    },
            ),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      final container = ProviderContainer(
        overrides: [
          sessionProvider.overrideWithValue(session),
          apiProvider.overrideWithValue(client),
        ],
      );
      addTearDown(container.dispose);
      container
        ..listen(notificationPreferenceProvider, (_, _) {})
        ..listen(notificationScheduleProvider, (_, _) {});
      await pumpEventQueue(times: 50);
      final anns = container.read(notificationPreferenceProvider).valueOrNull;
      expect(anns, isNot(api.NotificationPreference.everything));
      expect(
        container.read(notificationScheduleProvider).valueOrNull,
        isNotNull,
      );

      session.clear();
      await pumpEventQueue(times: 50);
      session.set(_as('bob'));
      await pumpEventQueue(times: 50);

      expect(asked.where((a) => a.endsWith('bob')), hasLength(2));
      expect(
        container.read(notificationPreferenceProvider).valueOrNull,
        isNot(anns),
      );
      expect(container.read(notificationScheduleProvider).valueOrNull, isNull);
    },
  );
}
