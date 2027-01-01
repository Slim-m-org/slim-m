// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Adding one of slim-m's own bots: choosing it fills the form, what it needs
/// is asked for, and the card hands out one compose file with all of it.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/settings/providers/ready_bots.dart';
import 'package:slimm_app/src/features/settings/providers/theme_file_io.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/widgets/labeled_field.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:yaml/yaml.dart';

import '../../support/bot_menu.dart';
import '../../support/fake_api.dart';
import '../../support/space_screens.dart';

const _bots = [
  ReadyBot(
    id: 'greeter',
    name: 'Greeter',
    summary: 'Welcomes new members.',
    next: 'Type !welcome here in the channel.',
    permissions: Perm.viewChannel | Perm.sendMessages,
    image: 'registry.example/greeter:0.32',
  ),
  ReadyBot(
    id: 'watcher',
    name: 'Watcher',
    summary: 'Watches one channel.',
    next: 'Wait.',
    permissions: Perm.viewChannel | Perm.manageRoles,
    image: 'registry.example/watcher:0.32',
    settings: [
      ReadyBotSetting(name: 'WATCH_KEY', label: 'Watch key', secret: true),
      ReadyBotSetting(
        name: 'SLIMM_CHANNELS',
        label: 'Channel to watch',
        channel: true,
      ),
    ],
  ),
  ReadyBot(
    id: 'films',
    name: 'Films',
    summary: 'Announces films.',
    next: 'Wait.',
    permissions: Perm.viewChannel,
    image: 'registry.example/films:0.32',
    settings: [
      ReadyBotSetting(
        name: 'FILMS_URL',
        label: 'Address of your films',
        example: 'https://films.example.com',
        isAddress: true,
        allowHttp: 'FILMS_ALLOW_HTTP',
      ),
    ],
  ),
];

Map<String, dynamic> _bot(String username) => {
  'user_id': 'bot-1',
  'username': username,
  'display_name': username,
  'created_at': 0,
  'token_name': username,
  'role_id': null,
  'permissions': 0,
  'prefix': '?',
};

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: const {'content-type': 'application/json'},
);

const _channels = [
  ('chan-1', 'general', 'text'),
  ('chan-2', 'lounge', 'voice'),
  ('chan-3', 'side talk', 'thread'),
  ('chan-4', 'Rooms', 'category'),
];

class _Rig {
  final created = <Map<String, dynamic>>[];
  final saved = <String, String>{};
  bool saves = true;
  String? copied;
}

Future<_Rig> _pump(
  WidgetTester tester, {
  String server = 'https://space.example',
  int mine = ~0,
  List<Map<String, dynamic>> listed = const [],
  bool opensForm = true,
}) async {
  tester.view.physicalSize = const Size(900, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final rig = _Rig();
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      rig.copied = (call.arguments as Map)['text'] as String;
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      myPermissionsProvider.overrideWithValue(mine),
      serverUrlProvider.overrideWithValue(Uri.parse(server)),
      readyBotsProvider.overrideWith((ref) => _bots),
      themeFileSaverProvider.overrideWithValue((name, bytes) async {
        if (!rig.saves) throw StateError('disk full');
        rig.saved[name] = utf8.decode(bytes);
        return true;
      }),
      sessionProvider.overrideWithValue(
        SessionStore(
          tokens: const TokenPair(
            userId: 'user-1',
            accessToken: 'access',
            refreshToken: 'refresh',
            accessExpiresAt: 0,
          ),
        ),
      ),
      mockApiOverride(
        withSpaceSettings((request) async {
          final path = request.url.path;
          if (request.method == 'POST' && path == '/bots') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            rig.created.add(body);
            return _json({
              'bot': _bot(body['username'] as String),
              'token': 'slimbot_new',
              'discord_token': 'discord.shaped',
            }, 201);
          }
          if (request.method == 'POST' && path.endsWith('/token')) {
            return _json({'bot': _bot('welcomer'), 'token': 'slimbot_again'});
          }
          return _json(switch (path) {
            '/bots' => listed,
            '/channels' => [
              for (final (id, name, kind) in _channels)
                {'id': id, 'name': name, 'kind': kind, 'created_at': 0},
            ],
            _ => const <Object>[],
          });
        }),
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const BotsScreen(),
      ),
    ),
  );
  await _settle(tester);
  if (opensForm) await openCreateSheet(tester, 'Create bot');
  return rig;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await _settle(tester);
}

Future<void> _pick(WidgetTester tester, String row, String choice) async {
  await _tap(tester, find.text(row).last);
  await _tap(tester, find.text(choice).last);
}

Finder _button(String label) => find.widgetWithText(AppButton, label);
Finder _field(String label) => find.widgetWithText(TextField, label);

bool _canCreate(WidgetTester tester) =>
    !tester.widget<AppButton>(createSubmit('Create bot')).disabled;

Map<String, dynamic> _environment(String file, String service) =>
    (jsonDecode(jsonEncode(loadYaml(file)))
            as Map)['services'][service]['environment']
        as Map<String, dynamic>;

void main() {
  testWidgets('picking a bot fills in its name and exactly its permissions', (
    tester,
  ) async {
    final rig = await _pump(tester);
    expect(_canCreate(tester), isFalse);

    await _pick(tester, 'Bot', 'Greeter');

    expect(find.text('Welcomes new members.'), findsOneWidget);
    expect(find.text('2 granted'), findsOneWidget);
    expect(
      find.text('It gets: View channels and Send messages.'),
      findsOneWidget,
    );
    await _tap(tester, createSubmit('Create bot'));
    expect(rig.created.single, {
      'username': 'greeter',
      'display_name': 'Greeter',
      'permissions': Perm.viewChannel | Perm.sendMessages,
    });
  });

  testWidgets('a changed name is the only name the bot gets', (tester) async {
    final rig = await _pump(tester);
    await _pick(tester, 'Bot', 'Greeter');
    await tester.enterText(_field('greeter'), 'welcomer');
    await _tap(tester, createSubmit('Create bot'));

    expect(rig.created.single['username'], 'welcomer');
    expect(rig.created.single.containsKey('display_name'), isFalse);
  });

  testWidgets('the card copies and saves one file, then says what to do', (
    tester,
  ) async {
    final rig = await _pump(tester);
    await _pick(tester, 'Bot', 'Greeter');
    await _tap(tester, createSubmit('Create bot'));

    await tester.tap(_button('Copy compose file'));
    await tester.pump();
    expect(_button('Copied'), findsOneWidget);
    expect(_environment(rig.copied!, 'greeter'), {
      'SLIMM_URL': 'https://space.example',
      'SLIMM_BOT_TOKEN': 'slimbot_new',
    });
    await tester.pump(const Duration(seconds: 3));

    await tester.tap(_button('Save'));
    await tester.pump();
    await tester.pump();
    expect(rig.saved, {'compose.yaml': rig.copied});
    expect(_button('Saved'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));

    expect(find.textContaining('docker compose up -d'), findsOneWidget);
    expect(find.text('Type ?welcome here in the channel.'), findsOneWidget);
    expect(find.byTooltip('Copy token'), findsOneWidget);
    expect(find.byTooltip('Copy .env lines'), findsNothing);
    expect(find.byTooltip('Copy Discord token'), findsNothing);
  });

  testWidgets('a file that cannot be saved is said, and copying still works', (
    tester,
  ) async {
    final rig = await _pump(tester);
    rig.saves = false;
    await _pick(tester, 'Bot', 'Greeter');
    await _tap(tester, createSubmit('Create bot'));
    await _tap(tester, _button('Save'));

    expect(find.text('Could not save. Copy it instead.'), findsOneWidget);
    await tester.tap(_button('Copy compose file'));
    await tester.pump();
    expect(rig.copied, contains('slimbot_new'));
    expect(find.text('Could not save. Copy it instead.'), findsNothing);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('what a bot needs is asked for and goes only into the file', (
    tester,
  ) async {
    final rig = await _pump(tester);
    await _pick(tester, 'Bot', 'Watcher');
    await _tap(tester, createSubmit('Create bot'));

    expect(rig.created, isEmpty);
    expect(find.text('The bot needs this to start.'), findsNWidgets(2));

    await tester.enterText(find.bySemanticsLabel('Watch key'), r'a$b"c');
    await _pick(tester, 'Channel to watch', 'general');
    expect(find.text('The bot needs this to start.'), findsNothing);
    await _tap(tester, createSubmit('Create bot'));

    expect(jsonEncode(rig.created.single), isNot(contains('chan-1')));
    expect(jsonEncode(rig.created.single), isNot(contains(r'a$b')));
    await tester.tap(_button('Copy compose file'));
    await tester.pump();
    final environment = _environment(rig.copied!, 'watcher');
    expect(environment['WATCH_KEY'], r'a$$b"c');
    expect(environment['SLIMM_CHANNELS'], 'chan-1');
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('an address the bot would refuse is said before it is made', (
    tester,
  ) async {
    final rig = await _pump(tester);
    await _pick(tester, 'Bot', 'Films');
    expect(find.text('e.g. https://films.example.com'), findsOneWidget);
    final address = find.widgetWithText(LabeledField, 'Address of your films');
    const start = 'Start it with https:// or http://.';

    await tester.enterText(address, 'http');
    await tester.pump();
    expect(find.text(start), findsNothing, reason: 'still being typed');
    await tester.enterText(address, '192.168.1.5:7878');
    await tester.pump();
    expect(find.text(start), findsOneWidget);
    await tester.enterText(address, 'http://localhost:7878');
    await _tap(tester, createSubmit('Create bot'));
    expect(find.textContaining('its own container'), findsOneWidget);
    expect(rig.created, isEmpty);

    await tester.enterText(address, 'http://192.168.1.5:7878');
    await _tap(tester, createSubmit('Create bot'));
    await tester.tap(_button('Copy compose file'));
    await tester.pump();
    final environment = _environment(rig.copied!, 'films');
    expect(environment['FILMS_URL'], 'http://192.168.1.5:7878');
    expect(environment['FILMS_ALLOW_HTTP'], '1');
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('a channel to pick is any a bot can sit in, not a thread', (
    tester,
  ) async {
    await _pump(tester);
    await _pick(tester, 'Bot', 'Watcher');
    await _tap(tester, find.text('Channel to watch'));

    expect(find.text('side talk'), findsNothing);
    expect(find.text('Rooms'), findsNothing);
    await _tap(tester, find.text('lounge').last);
    expect(find.text('lounge'), findsOneWidget);
  });

  testWidgets('a secret is masked where it is typed', (tester) async {
    await _pump(tester);
    await _pick(tester, 'Bot', 'Watcher');
    final field = tester.widget<TextField>(
      find.descendant(
        of: find.bySemanticsLabel('Watch key'),
        matching: find.bySubtype<TextField>(),
      ),
    );
    expect(field.obscureText, isTrue);
  });

  testWidgets('a permission the admin cannot give is named, not sent', (
    tester,
  ) async {
    final rig = await _pump(tester, mine: Perm.viewChannel | Perm.manageServer);
    await _pick(tester, 'Bot', 'Greeter');
    expect(find.text('You cannot give it: Send messages.'), findsOneWidget);
    await _tap(tester, createSubmit('Create bot'));
    expect(rig.created.single['permissions'], Perm.viewChannel);
  });

  testWidgets('changing sides empties what the other side filled in', (
    tester,
  ) async {
    final rig = await _pump(tester);
    await _pick(tester, 'Bot', 'Greeter');
    await _tap(tester, find.text('Your own'));
    expect(find.text('greeter'), findsNothing);
    expect(find.text('None granted'), findsOneWidget);

    await tester.enterText(find.bySemanticsLabel('Bot username'), 'mine');
    await _tap(tester, createSubmit('Create bot'));
    expect(rig.created.single, {'username': 'mine', 'permissions': 0});
    expect(_button('Copy compose file'), findsNothing);
    expect(find.text('Compose file'), findsNothing);
    expect(find.byTooltip('Copy .env lines'), findsOneWidget);
    expect(find.byTooltip('Copy Discord token'), findsOneWidget);
  });

  testWidgets('without https it says so in place of a file that cannot work', (
    tester,
  ) async {
    await _pump(tester, server: 'http://192.168.1.4:8080');
    expect(find.bySemanticsLabel('Bot username'), findsOneWidget);

    await _tap(tester, find.text('Ready-made'));
    expect(
      find.text('These bots need https. Open this Space at its https address.'),
      findsOneWidget,
    );
    expect(find.text('Choose'), findsNothing);
    expect(_canCreate(tester), isFalse);
  });

  testWidgets('a new token asks which bot it is before it offers the file', (
    tester,
  ) async {
    final rig = await _pump(
      tester,
      listed: [_bot('greeter')],
      opensForm: false,
    );
    await openBotMenu(tester);
    await _tap(tester, botMenuItem('Re-issue token'));
    await _tap(tester, _button('Re-issue').last);

    expect(find.text('Which bot is it?'), findsOneWidget);
    expect(_button('Copy compose file'), findsNothing);
    expect(find.byTooltip('Copy .env lines'), findsOneWidget);

    await _pick(tester, 'Compose file', 'Watcher');
    final copy = tester.widget<AppButton>(_button('Copy compose file'));
    expect(copy.disabled, isTrue);

    await tester.enterText(find.bySemanticsLabel('Watch key'), 'k');
    await _pick(tester, 'Channel to watch', 'general');
    await tester.tap(_button('Copy compose file'));
    await tester.pump();
    expect(_environment(rig.copied!, 'watcher'), {
      'SLIMM_URL': 'https://space.example',
      'SLIMM_BOT_TOKEN': 'slimbot_again',
      'WATCH_KEY': 'k',
      'SLIMM_CHANNELS': 'chan-1',
    });
    await tester.pump(const Duration(seconds: 3));
  });
}
