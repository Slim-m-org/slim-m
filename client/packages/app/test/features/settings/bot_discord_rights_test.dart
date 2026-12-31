// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The two rights that count only for bots written for Discord: off for a new bot, locked for
/// whoever may not give them, absent on a server such bots cannot connect to.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/settings/screens/admin/bots_screen.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';
import '../../support/bot_menu.dart';
import '../../support/space_screens.dart';

const _webhooks = 'Manage webhooks';
const _threads = 'Manage threads';

Map<String, dynamic> _bot(List<String> rights) => {
  'user_id': 'bot-helper',
  'username': 'helper',
  'display_name': 'helper',
  'created_at': 0,
  'token_name': 'Helper',
  'role_id': 'role-helper',
  'permissions': 0,
  'discord_rights': rights,
};

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: const {'content-type': 'application/json'},
);

/// Answers what the app sent when it saved or made the bot.
Future<List<Map<String, dynamic>>> _pump(
  WidgetTester tester,
  Widget home, {
  required int mine,
  bool served = true,
  Size size = const Size(800, 2400),
  double scale = 1,
  List<Map<String, dynamic>> bots = const [],
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final sent = <Map<String, dynamic>>[];
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      myPermissionsProvider.overrideWithValue(mine),
      serverInfoProvider.overrideWith(
        (ref) async => Version(
          name: 'slim-m',
          version: '1.0.0',
          protocol: 1,
          capabilities: [if (served) discordApi],
        ),
      ),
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
          if (request.method == 'GET') {
            return _json(request.url.path == '/bots' ? bots : <Object>[]);
          }
          sent.add(jsonDecode(request.body) as Map<String, dynamic>);
          return request.method == 'PATCH'
              ? _json(_bot(const []))
              : _json({'bot': _bot(const []), 'token': 'slimbot_x'}, 201);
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
        home: home,
      ),
    ),
  );
  await _settle(tester);
  return sent;
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

Widget _opener(List<String> rights) => Scaffold(
  body: Builder(
    builder: (context) => TextButton(
      onPressed: () =>
          showBotPermissionsSheet(context, Bot.fromJson(_bot(rights))),
      child: const Text('open'),
    ),
  ),
);

Finder _switch(String label) => find.bySemanticsLabel(label).hitTestable().last;

AppToggle _toggle(WidgetTester tester, String label) => tester
    .widgetList<AppToggle>(find.bySubtype<AppToggle>())
    .singleWhere((one) => one.semanticLabel == label);

Future<void> _tap(WidgetTester tester, String label) async {
  _toggle(tester, label).onChanged!(!_toggle(tester, label).value);
  await tester.pump();
}

Future<void> _save(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(AppButton, 'Save changes'));
  await _settle(tester);
}

void main() {
  testWidgets('a new bot gets neither unless they are switched on', (
    tester,
  ) async {
    final sent = await _pump(
      tester,
      const BotsScreen(),
      mine: Perm.manageServer | Perm.manageChannels,
    );
    Future<void> open() async {
      await openCreateSheet(tester, 'Create bot');
      await tester.tap(find.text('Permissions'));
      await _settle(tester);
    }

    Future<void> create(String name) async {
      await tester.enterText(find.bySemanticsLabel('Bot username'), name);
      await tester.tap(createSubmit('Create bot'));
      await _settle(tester);
    }

    await open();
    expect(_toggle(tester, _webhooks).value, isFalse);
    expect(_toggle(tester, _threads).value, isFalse);

    await create('plain');
    expect(sent.last.containsKey('discord_rights'), isFalse);
    await tester.tap(find.widgetWithText(AppButton, 'Done'));
    await _settle(tester);
    await open();
    await _tap(tester, _threads);
    expect(find.text('1 granted'), findsOneWidget);
    await create('porter');
    expect(sent.last['discord_rights'], [Bot.manageThreads]);
    await tester.tap(find.widgetWithText(AppButton, 'Done'));
    await _settle(tester);
    await open();
    expect(_toggle(tester, _threads).value, isFalse, reason: 'for the next');
  });

  for (final size in const [Size(390, 3200), Size(1280, 2400)]) {
    testWidgets('at ${size.width} the open list lines up with its sheet', (
      tester,
    ) async {
      await _pump(tester, const BotsScreen(), mine: ~0, size: size);
      await tester.tap(find.bySemanticsLabel('Create bot').first);
      await _settle(tester);
      await tester.tap(find.text('Permissions'));
      await _settle(tester);
      final title = tester.getRect(find.text('Permissions'));
      final button = tester.getRect(createSubmit('Create bot'));
      expect(title.left, button.left);
      for (final label in ['Change nickname', _webhooks, _threads]) {
        expect(tester.getRect(find.text(label)).left, title.left);
      }
    });
  }

  testWidgets('the menu of a bot counts them with its permissions', (
    tester,
  ) async {
    await _pump(
      tester,
      const BotsScreen(),
      mine: ~0,
      bots: [
        {
          ..._bot(const [Bot.manageWebhooks, 'manage_later']),
          'permissions': Perm.manageChannels,
        },
      ],
    );
    await tester.tap(find.bySemanticsLabel('Manage helper'));
    await _settle(tester);
    expect(find.text('2'), findsOneWidget);
  });

  testWidgets('a bot without a name is not made, and the field says so', (
    tester,
  ) async {
    final sent = await _pump(tester, const BotsScreen(), mine: ~0);
    await openCreateSheet(tester, 'Create bot');
    await tester.tap(createSubmit('Create bot'));
    await _settle(tester);
    expect(sent, isEmpty);
    expect(find.text('Give the bot a username first.'), findsOneWidget);
    tester.testTextInput.enterText('helper');
    await _settle(tester);
    expect(find.text('Give the bot a username first.'), findsNothing);
    expect(find.text('helper'), findsOneWidget, reason: 'it had the focus');
  });

  testWidgets('a save sends them only when they were touched', (tester) async {
    final sent = await _pump(
      tester,
      _opener(const [Bot.manageWebhooks, 'manage_later']),
      mine: Perm.manageServer | Perm.manageChannels,
    );
    await tester.tap(find.text('open'));
    await _settle(tester);
    expect(_toggle(tester, _webhooks).value, isTrue);
    await _save(tester);
    expect(sent.single.containsKey('discord_rights'), isFalse);

    await tester.tap(find.text('open'));
    await _settle(tester);
    await _tap(tester, _webhooks);
    await _tap(tester, _threads);
    await _save(tester);
    expect(sent.last['discord_rights'], ['manage_later', Bot.manageThreads]);
  });

  testWidgets('one the viewer may not give is locked, unless the bot has it', (
    tester,
  ) async {
    await _pump(tester, _opener(const []), mine: Perm.manageServer);
    await tester.tap(find.text('open'));
    await _settle(tester);
    expect(_toggle(tester, _webhooks).onChanged, isNotNull);
    expect(_toggle(tester, _threads).onChanged, isNull);
    await tester.pumpWidget(const SizedBox());

    await _pump(
      tester,
      _opener(const [Bot.manageThreads]),
      mine: Perm.manageServer,
    );
    await tester.tap(find.text('open'));
    await _settle(tester);
    await _tap(tester, _threads);
    expect(_toggle(tester, _threads).value, isFalse);
    expect(_toggle(tester, _threads).onChanged, isNotNull, reason: 'and back');
  });

  testWidgets('a server without the Discord-style API shows neither', (
    tester,
  ) async {
    await _pump(
      tester,
      _opener(const []),
      mine: Perm.manageServer | Perm.manageChannels,
      served: false,
    );
    await tester.tap(find.text('open'));
    await _settle(tester);
    expect(find.text('Manage messages'), findsOneWidget);
    expect(find.text(_webhooks), findsNothing);
    expect(find.text(_threads), findsNothing);
  });

  for (final scale in [1.0, 2.0, 3.0]) {
    testWidgets('both fit on a small phone with text at $scale', (
      tester,
    ) async {
      await _pump(
        tester,
        _opener(const []),
        mine: Perm.manageServer,
        size: const Size(320, 700),
        scale: scale,
      );
      await tester.tap(find.text('open'));
      await _settle(tester);
      await tester.ensureVisible(find.text(_threads));
      await _settle(tester);
      expect(tester.takeException(), isNull);
      expect(_switch(_threads), findsOneWidget);
      final name = tester.getRect(find.text(_threads));
      final row = tester.getRect(find.textContaining('delete public threads'));
      expect(row.top, greaterThanOrEqualTo(name.bottom));
      expect(row.right, lessThanOrEqualTo(320 - AppSpacing.s16));
    });
  }
}
