// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The show-once decision: a new member goes straight to the conversation with
/// setup waiting on the home, a returning account or an old member does not,
/// and skipping or finishing sticks across restarts.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/first_run/providers/first_run_controller.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_data/data.dart';

import '../../support/fake_api.dart';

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
}) => api.Me(
  id: id,
  username: 'new',
  displayName: 'New',
  createdAt: _now.subtract(age).millisecondsSinceEpoch,
  permissions: permissions,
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

  ProviderContainer container(
    api.Me me, {
    bool claimCodes = false,
    List<String> copied = const [],
  }) {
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
        serverInfoProvider.overrideWith(
          (ref) async => api.Version(
            name: 'slim-m',
            version: '1',
            protocol: 1,
            capabilities: [if (claimCodes) api.discordClaimCodes],
          ),
        ),
        mockApiOverride(
          (request) async => http.Response(
            jsonEncode([
              for (final name in copied)
                {
                  'id': name,
                  'username': name,
                  'display_name': name,
                  'created_at': 0,
                },
            ]),
            200,
            headers: const {'content-type': 'application/json'},
          ),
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

  test(
    'where people copied from Discord wait, the welcome comes first',
    () async {
      final told = await _settled(
        rig.container(_me(), claimCodes: true, copied: const ['ada']),
      );
      expect((told.active, told.landing), (true, false));

      final nobody = await _settled(rig.container(_me(), claimCodes: true));
      expect((nobody.active, nobody.landing), (false, true));
    },
  );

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
