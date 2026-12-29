// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Voice channel notices follow the account's other devices, so turning on
/// one notice here never writes back an old copy of the other.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/auth/providers/account_state_refresh.dart';
import 'package:slimm_app/src/features/voice/providers/voice_notification_controller.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';

import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

final _refProvider = Provider<Ref>((ref) => ref);

/// One account's choices; a PUT changes the fields it names, as `set` in
/// http/voice/voice_notify_prefs.rs does. A device is a container over it.
class _Account {
  final choices = <String, Map<String, dynamic>>{};

  ProviderContainer device() {
    final container = ProviderContainer(
      overrides: [
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        liveEventsProvider.overrideWithValue(const Stream.empty()),
        mockApiOverride((request) async {
          Object answer = [
            for (final e in choices.entries) {'channel_id': e.key, ...e.value},
          ];
          if (request.method == 'PUT') {
            final channel = request.url.pathSegments.firstWhere(
              (s) => s == 'lounge',
            );
            choices[channel] = {
              'joins': 'off',
              'streams': false,
              ...?choices[channel],
              ...jsonDecode(request.body) as Map<String, dynamic>,
            };
            answer = {'channel_id': channel, ...choices[channel]!};
          }
          return http.Response(
            jsonEncode(answer),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      ],
    );
    addTearDown(container.dispose);
    container.listen(voiceNotificationProvider, (_, _) {});
    return container;
  }
}

void main() {
  test('control: a device opened after the change keeps it', () async {
    final account = _Account();
    final phone = account.device();
    await pumpEventQueue();
    await phone
        .read(voiceNotificationProvider.notifier)
        .setJoins('lounge', api.VoiceJoinMode.every);
    final computer = account.device();
    await pumpEventQueue();
    await computer
        .read(voiceNotificationProvider.notifier)
        .setStreams('lounge', streams: true);
    expect(account.choices['lounge'], {'joins': 'every', 'streams': true});
  });

  test('a device that was open all along keeps it too', () async {
    final account = _Account();
    final phone = account.device();
    final computer = account.device();
    await pumpEventQueue();
    await phone
        .read(voiceNotificationProvider.notifier)
        .setJoins('lounge', api.VoiceJoinMode.every);
    refreshAccountNotificationScope(computer.read(_refProvider), 'voice');
    await pumpEventQueue();
    await computer
        .read(voiceNotificationProvider.notifier)
        .setStreams('lounge', streams: true);
    expect(account.choices['lounge'], {'joins': 'every', 'streams': true});
  });
}
