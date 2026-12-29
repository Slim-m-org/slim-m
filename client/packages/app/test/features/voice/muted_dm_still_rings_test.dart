// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Nothing" for a conversation, or for the whole account, silences a call as
/// it silences a message: the open app does not ring and raises no notice.
/// The server applies that to the phone push only; the live frame always comes.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/audio/notification_sound.dart';
import 'package:slimm_app/src/desktop/providers/desktop_call_notifier.dart';
import 'package:slimm_app/src/features/channels/providers/channel_notification_overrides_controller.dart';
import 'package:slimm_app/src/features/settings/providers/notification_preference_controller.dart';
import 'package:slimm_app/src/features/settings/providers/notification_sound_controller.dart';
import 'package:slimm_app/src/features/voice/providers/dm_call_ring_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_settings_controller.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/push/providers/push_controller.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';

const _me = api.TokenPair(
  userId: 'me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

class _Player implements SoundPlayer {
  final looped = <NotificationSound>[];

  @override
  Future<void> play(NotificationSound sound) async {}

  @override
  Future<void> loop(NotificationSound sound) async => looped.add(sound);

  @override
  Future<void> stopLoop() async {}

  @override
  Future<void> stopAll() async {}

  @override
  Future<void> dispose() async {}
}

class _Notices implements LocalNotifications {
  final shown = <LocalAlertChannel>[];

  @override
  Future<void> show(
    String text, {
    required LocalAlertChannel channel,
    String? title,
    String? payload,
    int? id,
    bool quiet = false,
  }) async => shown.add(channel);

  @override
  Future<void> cancel(LocalAlertChannel channel) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

http.Response _json(String body) =>
    http.Response(body, 200, headers: {'content-type': 'application/json'});

/// Rings from `dm-1` with the account's and the conversation's own choice.
Future<({_Player player, _Notices notices})> _ring({
  String account = 'everything',
  String? conversation,
  bool afterReconnect = false,
}) async {
  final events = StreamController<api.ServerEvent>.broadcast();
  final player = _Player();
  final notices = _Notices();
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _me)),
      liveEventsProvider.overrideWithValue(events.stream),
      localNotificationsProvider.overrideWithValue(notices),
      notificationSoundControllerProvider.overrideWith(
        (ref) => NotificationSoundController(ref, player: player),
      ),
      mockApiOverride(
        (request) async => switch (request.url.path) {
          '/push/preference' => _json('{"preference":"$account"}'),
          '/notification-preferences/channels' when conversation != null =>
            _json('[{"channel_id":"dm-1","preference":"$conversation"}]'),
          '/users' => _json(
            '[{"id":"alice","username":"alice","display_name":"Alice",'
            '"created_at":0}]',
          ),
          '/voice/rings/incoming' => _json(
            '{"rings":[{"channel_id":"dm-1","ring_id":"ring-1",'
            '"caller_id":"alice","remaining_ms":20000}]}',
          ),
          _ => _json('[]'),
        },
      ),
    ],
  );
  addTearDown(container.dispose);
  addTearDown(events.close);
  container
    ..read(notificationSoundControllerProvider)
    ..read(voiceSettingsControllerProvider)
    ..read(desktopCallNotifierProvider)
    ..listen(channelNotificationOverridesProvider, (_, _) {})
    ..listen(notificationPreferenceProvider, (_, _) {});
  await container.read(notificationPreferenceProvider.future);
  await pumpEventQueue(times: 100);
  if (afterReconnect) {
    await container
        .read(dmCallRingControllerProvider.notifier)
        .restoreAfterLive();
  } else {
    events.add(
      const api.CallRinging(
        channelId: 'dm-1',
        ringId: 'ring-1',
        callerId: 'alice',
      ),
    );
  }
  await pumpEventQueue(times: 100);
  return (player: player, notices: notices);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('control: a call rings and raises a notice', () async {
    final heard = await _ring();
    expect(heard.player.looped, [NotificationSound.callRing]);
    expect(heard.notices.shown, [LocalAlertChannel.calls]);
  });

  test('control: "mentions" still rings, as a direct message would', () async {
    final heard = await _ring(account: 'mentions');
    expect(heard.player.looped, [NotificationSound.callRing]);
  });

  test('a ring read again after a reconnect follows the same rule', () async {
    final rung = await _ring(afterReconnect: true);
    expect(rung.player.looped, [NotificationSound.callRing]);
    final muted = await _ring(conversation: 'nothing', afterReconnect: true);
    expect(muted.player.looped, isEmpty);
  });

  test('a conversation asking for more than "nothing" still rings', () async {
    final heard = await _ring(account: 'nothing', conversation: 'mentions');
    expect(heard.player.looped, [NotificationSound.callRing]);
  });

  for (final (name, account, conversation) in [
    ('a muted conversation', 'everything', 'nothing'),
    ('an account set to nothing', 'nothing', null),
  ]) {
    test('$name does not ring', () async {
      final heard = await _ring(account: account, conversation: conversation);
      expect(heard.player.looped, isEmpty);
    });

    test('$name raises no notice', () async {
      final heard = await _ring(account: account, conversation: conversation);
      expect(heard.notices.shown, isEmpty);
    });
  }
}
