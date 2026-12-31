// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The show-once decision: a new member goes straight to the conversation with
/// setup waiting on the home, a returning account or an old member does not,
/// and skipping or finishing sticks across restarts.
library;

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/first_run/providers/first_run_controller.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';

import '../../support/fake_api.dart';
import '../../support/old_places_server.dart';

final _now = DateTime.utc(2026, 10, 18, 12);

class _Server extends ChosenServer {
  @override
  Uri? build() => Uri.parse('https://space.test');
}

api.Me _me({
  Duration age = const Duration(minutes: 5),
  String id = 'u1',
  bool trial = false,
  int permissions = 0,
  bool isOwner = false,
}) => api.Me(
  id: id,
  username: 'new',
  displayName: 'New',
  createdAt: _now.subtract(age).millisecondsSinceEpoch,
  permissions: permissions,
  isOwner: isOwner,
  trial: trial,
);

class _Rig {
  _Rig._(this.db, this.store);
  final SlimmDatabase db;
  final MessageStore store;

  static _Rig create() {
    final db = SlimmDatabase(NativeDatabase.memory());
    return _Rig._(db, MessageStore(db));
  }

  ProviderContainer container(api.Me me, {OldPlacesServer? places}) {
    final container = ProviderContainer(
      overrides: [
        meProvider.overrideWith((ref) => me),
        sessionProvider.overrideWithValue(
          api.SessionStore(
            tokens: api.TokenPair(
              userId: me.id,
              accessToken: 'a',
              refreshToken: 'r',
              accessExpiresAt: 0,
            ),
          ),
        ),
        storeProvider.overrideWith((ref) => store),
        chosenServerProvider.overrideWith(_Server.new),
        firstRunClockProvider.overrideWithValue(() => _now),
        mockApiOverride(
          (request) async =>
              (places ?? OldPlacesServer([])).answer(request) ??
              http.Response('{}', 404),
        ),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }
}

Future<FirstRunState> _settled(ProviderContainer c) async {
  c.read(firstRunControllerProvider);
  await c.read(meProvider.future);
  await c.read(preferencesProvider.future);
  await pumpEventQueue();
  return c.read(firstRunControllerProvider);
}

void main() {
  late _Rig rig;

  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    rig = _Rig.create();
  });
  tearDown(() => rig.db.close());

  test('a new member goes to the conversation, setup waiting', () async {
    final state = await _settled(rig.container(_me()));
    expect((state.active, state.offered, state.landing), (false, true, true));
  });

  test('somebody who runs the Space starts on its home', () async {
    final state = await _settled(
      rig.container(_me(permissions: Perm.manageServer)),
    );
    expect((state.active, state.offered, state.landing), (false, true, false));
  });

  group('in a Space with copied messages', () {
    late OldPlacesServer server;
    setUp(() => server = OldPlacesServer.discord());

    (bool, bool, bool) shown(FirstRunState s) =>
        (s.oldMessages, s.landing, s.hintsOldMessages);

    test('a new member is told first, then lands, once', () async {
      final c = rig.container(_me(), places: server);
      expect(shown(await _settled(c)), (true, false, false));
      await c.read(firstRunControllerProvider.notifier).answerOldMessages();
      final after = c.read(firstRunControllerProvider);
      expect(shown(after), (false, true, false));
      expect((after.active, after.offered), (false, true));

      final again = await _settled(rig.container(_me(), places: server));
      expect(shown(again), (false, true, false));
    });

    test('the page comes back after a restart in the middle', () async {
      await _settled(rig.container(_me(), places: server));
      server.link('discord');
      final late = _me(age: const Duration(days: 3));
      final again = await _settled(rig.container(late, places: server));
      expect(shown(again), (true, false, false));
    });

    test('one whose answer cannot be had stays asked', () async {
      await _settled(rig.container(_me(), places: server));
      server.fails = true;
      final again = await _settled(rig.container(_me(), places: server));
      expect(shown(again), (true, false, false));
    });

    test('not after linking, claiming or asking elsewhere', () async {
      server.link('discord');
      expect(shown(await _settled(rig.container(_me(), places: server))), (
        false,
        true,
        false,
      ));
      final claimed = OldPlacesServer.discord();
      claimed.places.single.isClaimed = true;
      expect(
        (await _settled(rig.container(_me(), places: claimed))).oldMessages,
        isFalse,
      );
      final asking = OldPlacesServer.discord()
        ..request = {
          'id': 'r1',
          'person_id': 'p1',
          'display_name': 'Priya',
          'state': 'waiting',
          'created_at': 1,
        };
      expect(
        (await _settled(rig.container(_me(), places: asking))).oldMessages,
        isFalse,
      );
    });

    test('nor where nobody is left to claim, or nothing was copied', () async {
      server.places.single.claimable = false;
      for (final places in [server, OldPlacesServer([])]) {
        final state = await _settled(rig.container(_me(), places: places));
        expect(shown(state), (false, true, false));
      }
    });

    test('the owner gets the hint, below the news that it is done', () async {
      final owner = _me(permissions: Perm.manageServer, isOwner: true);
      final c = rig.container(owner, places: server);
      final state = await _settled(c);
      expect(shown(state), (false, false, true));
      expect((state.active, state.offered), (false, true));
      // Asked for, it stays through the sign-in at Discord as for anybody.
      await c.read(firstRunControllerProvider.notifier).askOldMessages();
      final again = await _settled(rig.container(owner, places: server));
      expect(shown(again), (true, false, false));
    });

    test('an old member gets the hint instead, once', () async {
      final old = _me(age: const Duration(days: 30));
      final c = rig.container(old, places: server);
      final state = await _settled(c);
      expect((state.active, state.hintsOldMessages), (false, true));
      await c.read(firstRunControllerProvider.notifier).answerOldMessages();
      expect(
        c.read(firstRunControllerProvider).landing,
        isFalse,
        reason: 'putting the hint away leaves them where they are',
      );
      final again = await _settled(rig.container(old, places: server));
      expect(again.hintsOldMessages, isFalse);
    });

    test('a trial account is asked again once it is kept', () async {
      final trial = _me(trial: true, age: const Duration(days: 2));
      final c = rig.container(trial, places: server);
      final before = await _settled(c);
      expect((before.active, before.hintsOldMessages), (false, false));
      c.read(firstRunControllerProvider.notifier).kept();
      expect(c.read(firstRunControllerProvider).oldMessages, isTrue);
    });

    test('a kept trial with nothing to claim gets the setup', () async {
      final c = rig.container(_me(trial: true));
      await _settled(c);
      c.read(firstRunControllerProvider.notifier).kept();
      final state = c.read(firstRunControllerProvider);
      expect((state.active, state.oldMessages), (true, false));
    });
  });

  test(
    'a new trial account goes to the conversation, offered nothing',
    () async {
      final state = await _settled(rig.container(_me(trial: true)));
      expect(
        (state.active, state.offered, state.landing),
        (false, false, true),
      );
    },
  );

  test('an account older than a day is not', () async {
    final state = await _settled(
      rig.container(_me(age: const Duration(days: 3))),
    );
    expect(state.landing, isFalse);
  });

  test('an account that already wrote a message is not', () async {
    await rig.store.addPending(
      id: 'm1',
      channelId: 'c1',
      authorId: 'u1',
      content: 'hi',
    );
    final state = await _settled(rig.container(_me()));
    expect((state.offered, state.landing), (false, false));
  });

  test('skipping persists across a restart', () async {
    final first = rig.container(_me());
    expect((await _settled(first)).offered, isTrue);
    await first.read(firstRunControllerProvider.notifier).complete();
    expect(first.read(firstRunControllerProvider).offered, isFalse);

    final restarted = await _settled(rig.container(_me()));
    expect((restarted.offered, restarted.landing), (false, false));
  });

  test('setup is tracked per account on the same device', () async {
    final first = rig.container(_me());
    await _settled(first);
    await first.read(firstRunControllerProvider.notifier).complete();

    final other = await _settled(rig.container(_me(id: 'u2')));
    expect(other.offered, isTrue);
  });

  test('running setup again writes nothing', () async {
    final c = rig.container(_me(age: const Duration(days: 9)));
    await _settled(c);
    final controller = c.read(firstRunControllerProvider.notifier);
    controller.replay();
    expect(c.read(firstRunControllerProvider).replay, isTrue);
    await controller.complete();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys(), isEmpty);
  });
}
