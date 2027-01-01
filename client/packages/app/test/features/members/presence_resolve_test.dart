// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The single mapping from what the client knows about a person to the state
/// drawn, for every state including "not known yet".
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/presence_controller.dart';
import 'package:slimm_app/src/features/members/providers/presence_elsewhere.dart';
import 'package:slimm_app/src/features/members/providers/presence_view.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/sync/providers/shown_sync_status.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/call_header_fixture.dart' show FakePresence;

void main() {
  group('someone else', () {
    test('each reported state maps to its own state', () {
      expect(
        resolvePresence(reported: api.PresenceState.online, isSelf: false),
        AppPresence.online,
      );
      expect(
        resolvePresence(reported: api.PresenceState.away, isSelf: false),
        AppPresence.away,
      );
      expect(
        resolvePresence(reported: api.PresenceState.dnd, isSelf: false),
        AppPresence.dnd,
      );
      expect(
        resolvePresence(reported: api.PresenceState.offline, isSelf: false),
        AppPresence.offline,
      );
    });

    test('online with another Space on screen is a state of its own', () {
      expect(
        resolvePresence(
          reported: api.PresenceState.online,
          isSelf: false,
          elsewhere: true,
        ),
        AppPresence.elsewhere,
      );
    });

    test('away, do not disturb and offline look as they always did', () {
      for (final (reported, drawn) in [
        (api.PresenceState.away, AppPresence.away),
        (api.PresenceState.dnd, AppPresence.dnd),
        (api.PresenceState.offline, AppPresence.offline),
      ]) {
        expect(
          resolvePresence(reported: reported, isSelf: false, elsewhere: true),
          drawn,
        );
      }
    });

    test('not reported yet is unknown, never offline', () {
      expect(
        resolvePresence(reported: null, isSelf: false),
        AppPresence.unknown,
      );
    });

    test('a hidden person cannot be told from an offline one', () {
      expect(
        resolvePresence(reported: api.PresenceState.offline, isSelf: false),
        isNot(AppPresence.hidden),
      );
    });

    test('a choice belongs to the caller and never changes anyone else', () {
      expect(
        resolvePresence(
          reported: api.PresenceState.online,
          isSelf: false,
          chosen: api.PresenceVisibility.hidden,
        ),
        AppPresence.online,
      );
    });
  });

  group('the signed-in user', () {
    test('is never unknown to themself', () {
      expect(resolvePresence(reported: null, isSelf: true), AppPresence.online);
    });

    test('is online where they look, whatever the server still says', () {
      expect(
        resolvePresence(
          reported: api.PresenceState.online,
          isSelf: true,
          elsewhere: true,
        ),
        AppPresence.online,
      );
    });

    test('reads the server report when no choice was made', () {
      expect(
        resolvePresence(reported: api.PresenceState.away, isSelf: true),
        AppPresence.away,
      );
      expect(
        resolvePresence(reported: api.PresenceState.dnd, isSelf: true),
        AppPresence.dnd,
      );
    });

    test('a choice made this session wins over the report', () {
      expect(
        resolvePresence(
          reported: api.PresenceState.online,
          isSelf: true,
          chosen: api.PresenceVisibility.hidden,
        ),
        AppPresence.hidden,
      );
      expect(
        resolvePresence(
          reported: null,
          isSelf: true,
          chosen: api.PresenceVisibility.dnd,
        ),
        AppPresence.dnd,
      );
      expect(
        resolvePresence(
          reported: api.PresenceState.away,
          isSelf: true,
          chosen: api.PresenceVisibility.online,
        ),
        AppPresence.online,
      );
    });
  });

  group('words', () {
    test('every known state has one word and unknown has none', () {
      expect(
        {for (final s in AppPresence.values) s: s.word},
        {
          AppPresence.online: 'online',
          AppPresence.elsewhere: 'online in another Space',
          AppPresence.away: 'away',
          AppPresence.dnd: 'do not disturb',
          AppPresence.offline: 'offline',
          AppPresence.hidden: 'appearing offline',
          AppPresence.unknown: null,
        },
      );
    });
  });

  group('presenceForProvider', () {
    const tokens = api.TokenPair(
      userId: 'me',
      accessToken: 'a',
      refreshToken: 'r',
      accessExpiresAt: 0,
    );

    ProviderContainer container(
      Map<String, api.PresenceState> seed, {
      bool offline = false,
    }) => ProviderContainer(
      overrides: [
        sessionProvider.overrideWithValue(api.SessionStore(tokens: tokens)),
        presenceControllerProvider.overrideWith(
          (ref) => FakePresence(ref, seed),
        ),
        // No server is reached from here, which is not what is asked.
        saysOfflineProvider.overrideWithValue(offline),
      ],
    );

    test('offline, nobody sees a choice, and the menu keeps it', () {
      final c = container({'me': api.PresenceState.dnd}, offline: true);
      addTearDown(c.dispose);
      expect(c.read(presenceForProvider('me')), AppPresence.offline);
      expect(c.read(ownPresenceProvider), AppPresence.dnd);
    });

    test('one rule answers for the caller and for everybody else', () {
      final c = container({'other': api.PresenceState.away});
      addTearDown(c.dispose);
      expect(c.read(presenceForProvider('me')), AppPresence.online);
      expect(c.read(presenceForProvider('other')), AppPresence.away);
      expect(c.read(presenceForProvider('stranger')), AppPresence.unknown);
    });

    test('another Space on their screen is drawn, on ours it never is', () {
      final c = container({
        'me': api.PresenceState.online,
        'other': api.PresenceState.online,
      });
      addTearDown(c.dispose);
      c.read(presenceElsewhereProvider.notifier)
        ..apply('me', elsewhere: true)
        ..apply('other', elsewhere: true);
      expect(c.read(presenceForProvider('other')), AppPresence.elsewhere);
      expect(c.read(presenceForProvider('me')), AppPresence.online);
    });

    test('a live report and a local choice both reach it', () async {
      final c = container({});
      addTearDown(c.dispose);
      final seen = <AppPresence>[];
      c.listen(presenceForProvider('me'), (_, next) => seen.add(next));
      c.read(presenceControllerProvider.notifier).state = {
        'me': api.PresenceState.dnd,
      };
      await Future<void>.delayed(Duration.zero);
      c.read(presenceVisibilityDisplayProvider.notifier).state =
          api.PresenceVisibility.hidden;
      await Future<void>.delayed(Duration.zero);
      expect(seen, [AppPresence.dnd, AppPresence.hidden]);
    });
  });
}
