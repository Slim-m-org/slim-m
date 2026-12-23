// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The owner's live call had no controls for a bot that was sharing a film:
/// the list was fetched while the bot was denied View, and nothing asked again
/// once the denial was lifted.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/bot_commands.dart';
import 'package:slimm_app/src/features/members/providers/bot_ui_uses.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';

import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'u-me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 4102444800000,
);

/// Past the settle a burst of access events waits out.
Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 600));

/// A channel whose bot may or may not be let in, and how often it was asked.
class _Channel {
  bool botAllowed = false;
  var uiFetches = 0;
  var commandFetches = 0;
  final events = StreamController<api.ServerEvent>.broadcast();

  late final container = ProviderContainer(
    overrides: [
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      liveEventsProvider.overrideWithValue(events.stream),
      mockApiOverride((request) async {
        final ui = request.url.path == '/channels/c1/bot-ui';
        ui ? uiFetches++ : commandFetches++;
        return http.Response(
          jsonEncode([
            if (botAllowed)
              {
                'bot_user_id': 'bot-1',
                'bot_username': 'b',
                'bot_display_name': 'B',
                if (ui) 'message_menu': <Object>[],
                if (ui) 'call_controls': <Object>[],
                if (!ui) 'prefix': '!',
                if (!ui) 'name': 'play',
                if (!ui) 'description': 'Play',
              },
          ]),
          200,
          headers: const {'content-type': 'application/json'},
        );
      }),
    ],
  );

  Future<(int, int)> bots() async => (
    (await container.read(channelBotUiProvider('c1').future)).length,
    (await container.read(channelBotCommandsProvider('c1').future)).length,
  );

  void open() {
    final ui = container.listen(channelBotUiProvider('c1'), (_, _) {});
    final commands = container.listen(
      channelBotCommandsProvider('c1'),
      (_, _) {},
    );
    addTearDown(events.close);
    addTearDown(container.dispose);
    addTearDown(ui.close);
    addTearDown(commands.close);
  }
}

const _changes = <String, api.ServerEvent>{
  'an overwrite of the channel': api.OverwriteChanged(channelId: 'c1'),
  'a role granted to the bot': api.MemberRoleChanged(
    userId: 'bot-1',
    roleId: 'r1',
  ),
  'my own role': api.MemberRoleChanged(userId: 'u-me', roleId: 'r1'),
  "a role's rights": api.RoleChanged(roleId: 'r1'),
  'a category change': api.CategoryChanged(),
  'a channel moving': api.ChannelUpdated(
    api.Channel(id: 'c1', name: 'c', kind: 'voice', createdAt: 0),
  ),
  'a bot joining': api.MemberJoined(userId: 'bot-1'),
};

void main() {
  for (final MapEntry(key: what, value: event) in _changes.entries) {
    test('$what refetches the open channel\'s bots, both ways', () async {
      final channel = _Channel()..open();
      expect(await channel.bots(), (0, 0));

      channel.botAllowed = true;
      channel.events.add(event);
      await _settle();
      expect(await channel.bots(), (1, 1), reason: 'the bot was let in');

      channel.botAllowed = false;
      channel.events.add(event);
      await _settle();
      expect(await channel.bots(), (0, 0), reason: 'and shut out again');
    });
  }

  test('a burst of changes asks once', () async {
    final channel = _Channel()..open();
    await channel.bots();

    for (var i = 0; i < 20; i++) {
      channel.events.add(const api.RoleChanged(roleId: 'r1'));
      channel.events.add(const api.OverwriteChanged(channelId: 'c1'));
    }
    await _settle();
    await channel.bots();

    expect((channel.uiFetches, channel.commandFetches), (2, 2));
  });

  test('another channel\'s changes and a closed channel ask nothing', () async {
    final channel = _Channel()..open();
    await channel.bots();

    channel.events.add(const api.OverwriteChanged(channelId: 'c2'));
    await _settle();
    await channel.bots();
    expect((channel.uiFetches, channel.commandFetches), (1, 1));

    channel.events.add(const api.OverwriteChanged(channelId: 'c3'));
    channel.events.add(const api.RoleChanged(roleId: 'r1'));
    await _settle();
    expect(
      channel.container.exists(channelBotUiProvider('c2')),
      isFalse,
      reason: 'nothing is loaded for a channel nobody opened',
    );
  });
}
