// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Space settings' Addons panes (Modules, a module, Bots, Webhooks) with real
/// rows, at phone and desktop in both themes. PNGs are written only under
/// SLIMM_UI_SNAPSHOTS=1; otherwise this asserts each lays out without overflow.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/providers/ready_bots.dart';
import 'package:slimm_app/src/features/settings/providers/secret_reveal.dart';
import 'package:slimm_app/src/providers/providers.dart'
    show apiProvider, serverUrlProvider, sessionProvider;
import 'package:slimm_app/src/widgets/labeled_field.dart';
import 'package:slimm_design_system/design_system.dart';

import '../ui_snapshot_support.dart';

import 'package:slimm_test_support/slimm_test_support.dart';

const _bots = [
  {
    'user_id': 'bot-jelly',
    'username': 'jellyfin',
    'display_name': 'Jellyfin',
    'created_at': 0,
    'token_name': 'Jellyfin',
    'token_last_used_at': 1000,
    'role_id': 'role-1',
    'permissions': 5,
  },
  {
    'user_id': 'bot-new',
    'username': 'greeter',
    'display_name': 'Greeter',
    'created_at': 0,
    'token_name': 'Greeter',
    'token_last_used_at': null,
    'role_id': 'role-2',
    'permissions': 0,
  },
  {
    'user_id': 'bot-old',
    'username': 'old-notifier',
    'display_name': 'Old notifier',
    'created_at': 0,
    'token_name': null,
    'token_last_used_at': 1000,
    'role_id': null,
    'permissions': 0,
  },
];

const _webhooks = [
  {
    'id': 'wh-1',
    'channel_id': 'chan-1',
    'label': 'sonarr',
    'created_at': 0,
    'last_delivery_at': 1,
    'created_by_display_name': 'root',
  },
  {
    'id': 'wh-2',
    'channel_id': 'chan-1',
    'label': 'github releases',
    'created_at': 0,
    'last_delivery_at': null,
    'created_by_display_name': 'root',
  },
];

api.SlimmApi _addons(Ref ref) => testApi((request) async {
  final body = switch (request.url.path) {
    '/bots' => _bots,
    '/webhooks' => _webhooks,
    '/channels' => [
      for (final (name, kind) in [
        ('general', 'text'),
        ('films', 'text'),
        ('main', 'voice'),
      ])
        {'id': name, 'name': name, 'kind': kind, 'created_at': 0},
    ],
    _ => null,
  };
  if (body == null) return fixtureResponse(request);
  return http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json'},
  );
}, session: ref.watch(sessionProvider));

const _newBot = api.NewBot(
  bot: api.Bot(
    userId: 'bot-new',
    username: 'Greeter',
    displayName: 'Greeter',
    createdAt: 0,
    permissions: 0,
  ),
  token: 'slimbot_c2FtcGxlLXRva2VuLWZvci1hLXBpY3R1cmUtb25seQ',
  discordToken:
      'MDE5OTk5OTk5OTk5OTk5OTk5.'
      'c2FtcGx.LXRva2VuLWZvci1hLXBpY3R1cmU',
);

const _routes = {
  'addons-dock': '/settings/dock',
  'addons-module': '/settings/dock/code-exec',
  'addons-bots': '/settings/bots',
  'addons-webhooks': '/settings/webhooks',
};

/// The steps from an empty form to one of slim-m's own bots.
final _readyMade = <String, Future<void> Function(WidgetTester)>{
  'form': (_) async {},
  'filled': (tester) async {
    await _choose(tester, 'Jellyfin');
    await _tap(tester, find.text('Channel for new films and commands'));
    await _tap(tester, find.text('films').last);
    await tester.enterText(
      find.widgetWithText(LabeledField, 'Address of your Jellyfin, with https'),
      'https://jellyfin.example.com',
    );
    await tester.enterText(
      find.widgetWithText(LabeledField, 'Jellyfin API key'),
      'not-a-real-key',
    );
    await tester.ensureVisible(find.text('Ready-made'));
  },
  'missing': (tester) async {
    await _choose(tester, 'GitHub releases');
    await _tap(tester, find.widgetWithText(AppButton, 'Create bot').last);
  },
  'http-at-home': (tester) async {
    await _choose(tester, 'Radarr');
    await tester.enterText(
      find.widgetWithText(LabeledField, 'Address of your Radarr'),
      'http://localhost:7878',
    );
    await tester.pump();
    await tester.ensureVisible(find.text('Permissions'));
    await tester.pump(const Duration(milliseconds: 350));
  },
  'long-label': (tester) => _choose(tester, 'Automod'),
};

final _catalogue = parseReadyBots(File(botCatalogueAsset).readAsStringSync());

ReadyBot _listed(String id) => _catalogue.singleWhere((bot) => bot.id == id);

final _reveals = {
  'file': BotReveal(_newBot, ready: _listed('greeter')),
  'reissued': const BotReveal(_newBot, isReissue: true),
  'reissued-settings': BotReveal(
    _newBot,
    ready: _listed('jellyfin'),
    isReissue: true,
  ),
};

final _readyMadeOverrides = [
  apiProvider.overrideWith(_addons),
  serverUrlProvider.overrideWithValue(Uri.parse('https://space.example')),
  // Read in one go: the bundle itself answers after the last pump.
  readyBotsProvider.overrideWith((ref) => _catalogue),
];

/// The button in the title bar, which is only a plus on a phone.
Future<void> _openForm(WidgetTester tester) => _tap(
  tester,
  find.byWidgetPredicate(
    (w) =>
        (w is AppButton && w.label == 'Create bot') ||
        (w is AppIconButton && w.semanticLabel == 'Create bot'),
  ),
);

Future<void> _choose(WidgetTester tester, String bot) async {
  await _tap(tester, find.text('Bot'));
  await tester.enterText(find.bySemanticsLabel('Search choices'), bot);
  await tester.pump();
  await _tap(tester, find.text(bot).last);
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pump(const Duration(milliseconds: 350));
  await tester.tap(target);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

void main() {
  setUpAll(loadRealFonts);

  for (final theme in const [darkAndLight]) {
    for (final entry in _routes.entries) {
      for (final viewport in phoneAndDesktop) {
        testWidgets('${entry.key} at $viewport ($theme) fits', (tester) async {
          await renderSurface(
            tester,
            entry.value,
            viewport,
            theme,
            '${entry.key}-$viewport-$theme',
            overrides: [apiProvider.overrideWith(_addons)],
            settleNestedResolve: true,
          );
        });
      }
    }
    for (final viewport in phoneAndDesktop) {
      testWidgets('a new bot token at $viewport ($theme) fits', (tester) async {
        await renderSurface(
          tester,
          '/settings/bots',
          viewport,
          theme,
          'addons-bot-token-$viewport-$theme',
          overrides: [
            apiProvider.overrideWith(_addons),
            botSecretRevealProvider.overrideWith(
              (ref) => const BotReveal(_newBot),
            ),
          ],
          settleNestedResolve: true,
        );
      });
    }
    for (final viewport in const [
      'phone-portrait',
      'laptop-1280',
      'phone-320',
    ]) {
      // An open menu keeps the colours it was opened with, so the list is drawn once a theme.
      for (final theme in const ['dark', 'light']) {
        testWidgets('the list of bots at $viewport ($theme) fits', (
          tester,
        ) async {
          await renderSurface(
            tester,
            '/settings/bots',
            viewport,
            theme,
            'addons-ready-bot-list-$viewport-$theme',
            overrides: _readyMadeOverrides,
            settleNestedResolve: true,
            afterSettle: (tester) async {
              await _openForm(tester);
              await _tap(tester, find.text('Bot'));
            },
          );
        });
      }
      for (final MapEntry(key: name, value: steps) in _readyMade.entries) {
        testWidgets('a ready-made bot, $name, at $viewport ($theme) fits', (
          tester,
        ) async {
          await renderSurface(
            tester,
            '/settings/bots',
            viewport,
            theme,
            'addons-ready-bot-$name-$viewport-$theme',
            overrides: _readyMadeOverrides,
            settleNestedResolve: true,
            afterSettle: (tester) async {
              await _openForm(tester);
              await steps(tester);
            },
          );
        });
      }
      for (final MapEntry(key: name, value: reveal) in _reveals.entries) {
        testWidgets('a compose card, $name, at $viewport ($theme) fits', (
          tester,
        ) async {
          await renderSurface(
            tester,
            '/settings/bots',
            viewport,
            theme,
            'addons-compose-$name-$viewport-$theme',
            overrides: [
              ..._readyMadeOverrides,
              botSecretRevealProvider.overrideWith((ref) => reveal),
            ],
            settleNestedResolve: true,
          );
        });
      }
    }
  }
}
