// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A wave of first messages from new people: three alert as usual, the rest
/// share one banner and one sound, and nobody already talked to is held.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/audio/notification_sound.dart';
import 'package:slimm_app/src/features/accounts/providers/account.dart';
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/accounts/providers/notification_target.dart';
import 'package:slimm_app/src/features/messages/providers/new_conversation_bundler.dart';
import 'package:slimm_app/src/features/settings/providers/notification_sound_controller.dart';
import 'package:slimm_app/src/push/providers/notification_tap_router.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_data/data.dart';

import '../../support/desktop_message_notifier_harness.dart';
import '../../support/fake_sound_player.dart';

var _now = DateTime.utc(2026, 1, 1, 12);

/// The message time of [minute] on the fake clock.
int _at(Duration since) => _now.add(since).millisecondsSinceEpoch;

api.Message _from(
  int person, {
  int seq = 1,
  int? createdAt,
  bool mentionsMe = false,
}) => api.Message(
  id: 'm-$person-$seq',
  channelId: 'dm-$person',
  authorId: 'p-$person',
  authorDisplayName: 'Person $person',
  seq: seq,
  content: 'hello',
  createdAt: createdAt ?? _now.millisecondsSinceEpoch,
  editedAt: null,
  mentionsMe: mentionsMe,
);

class _Wave {
  _Wave(this.setup, this.player, this.store);

  final NotifierSetup setup;
  final RecordingSoundPlayer player;
  final MessageStore store;

  List<String> get banners => setup.notifications.shown;

  Future<void> arrive(api.Message message) async {
    await store.applyMessage(message);
    setup.events.add(api.MessageCreated(message));
    await pumpEventQueue(times: 50);
  }

  Future<void> dms(int count) async {
    await store.upsertChannels([
      for (var i = 0; i < count; i++)
        api.Channel(
          id: 'dm-$i',
          name: 'Person $i',
          kind: 'dm',
          createdAt: 0,
          dmParticipantId: 'p-$i',
        ),
    ]);
  }
}

Future<_Wave> _wave({int people = 10}) async {
  final player = RecordingSoundPlayer();
  final setup = await wireNotifier(
    extra: [
      newConversationClockProvider.overrideWithValue(() => _now),
      // The tap target is only written for a known server.
      accountSlotProvider.overrideWithValue(
        AccountSlot(
          account: Account.forServer(Uri.parse('https://one.example')),
          chooseServer: (_, _) => throw StateError('unused'),
        ),
      ),
      notificationSoundControllerProvider.overrideWith(
        (ref) => NotificationSoundController(ref, player: player),
      ),
    ],
  );
  setup.container.read(notificationSoundControllerProvider);
  final store = await setup.container.read(storeProvider.future);
  final wave = _Wave(setup, player, store);
  await wave.dms(people);
  return wave;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    SharedPreferences.setMockInitialValues({});
    _now = DateTime.utc(2026, 1, 1, 12);
  });

  test(
    'the first three banner as usual, the rest share one with one sound',
    () async {
      final wave = await _wave();
      addTearDown(wave.setup.dispose);
      for (var i = 0; i < 6; i++) {
        await wave.arrive(_from(i));
      }

      expect(wave.banners.length, 6);
      expect(wave.banners.sublist(3), [
        '1 new conversation',
        '2 new conversations',
        '3 new conversations',
      ]);
      expect(wave.setup.notifications.ids.sublist(3).toSet().length, 1);
      expect(wave.setup.notifications.quiet, [
        false,
        false,
        false,
        false,
        true,
        true,
      ]);
      expect(
        wave.player.played,
        List.filled(4, NotificationSound.directMessage),
      );
    },
  );

  test(
    'more from a counted one is silent, from one of the first three is not',
    () async {
      final wave = await _wave();
      addTearDown(wave.setup.dispose);
      for (var i = 0; i < 4; i++) {
        await wave.arrive(_from(i));
      }
      await wave.arrive(_from(3, seq: 2));
      expect(wave.banners.length, 4);
      expect(wave.player.played.length, 4);

      await wave.arrive(_from(0, seq: 2));
      expect(wave.banners.length, 5);
      expect(wave.player.played.length, 5);
    },
  );

  test('a minute on, the next wave alerts from the start', () async {
    final wave = await _wave();
    addTearDown(wave.setup.dispose);
    for (var i = 0; i < 5; i++) {
      await wave.arrive(_from(i));
    }
    _now = _now.add(newConversationWindow);
    await wave.arrive(_from(5));

    expect(wave.banners.last, isNot(contains('new conversation')));
    expect(wave.player.played.length, 5);
  });

  test('people already talked to, and mentions, are never held', () async {
    final wave = await _wave();
    addTearDown(wave.setup.dispose);
    // Read before, written to before, and writing since before this wave.
    await wave.store.setReadMarker('dm-4', 1);
    await wave.store.applyMessage(
      api.Message(
        id: 'mine',
        channelId: 'dm-5',
        authorId: 'me',
        authorDisplayName: 'Me',
        seq: 1,
        content: 'hi',
        createdAt: _at(Duration.zero),
        editedAt: null,
      ),
    );
    await wave.store.applyMessage(
      _from(6, createdAt: _at(const Duration(hours: -1))),
    );
    for (var i = 0; i < 4; i++) {
      await wave.arrive(_from(i));
    }
    for (final known in [
      _from(4, seq: 2),
      _from(5, seq: 2),
      _from(6, seq: 2),
      _from(7, mentionsMe: true),
    ]) {
      final before = wave.banners.length;
      await wave.arrive(known);
      expect(wave.banners.length, before + 1, reason: known.channelId);
      expect(wave.banners.last, isNot(contains('new conversation')));
    }
  });

  test('messages missed while offline are bundled the same way', () async {
    final wave = await _wave();
    addTearDown(wave.setup.dispose);
    final missed = [for (var i = 0; i < 8; i++) _from(i)];
    for (final message in missed) {
      await wave.store.applyMessage(message);
    }
    wave.setup.caughtUp.add(missed);
    await pumpEventQueue(times: 200);

    expect(wave.banners.length, 8);
    expect(wave.banners.last, '5 new conversations');
    expect(wave.setup.notifications.ids.sublist(3).toSet().length, 1);
  });

  test('a tap on the shared banner opens All messages', () async {
    final wave = await _wave();
    addTearDown(wave.setup.dispose);
    for (var i = 0; i < 4; i++) {
      await wave.arrive(_from(i));
    }
    final target = NotificationTarget.decode(
      wave.setup.notifications.payloads.last,
    );
    expect(channelRouteForTap(target?.channelId), Routes.directMessages);
  });
}
