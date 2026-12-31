// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Re-issuing a bot's token from the Bots pane: asked first, then shown once
/// with the same copy actions a new bot gets.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/settings/screens/admin/bots_screen.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import 'package:slimm_app/src/providers/admin_providers.dart' show botsProvider;

import '../../support/async_wait.dart';
import '../../support/bot_menu.dart';
import '../../support/fake_api.dart';
import '../../support/space_screens.dart';

const _newToken = 'slimbot_fresh0123456789';

Map<String, dynamic> _bot({String? tokenName = 'Helper', String suffix = ''}) =>
    {
      'user_id': 'bot-helper$suffix',
      'username': 'helper$suffix',
      'display_name': 'helper$suffix',
      'created_at': 0,
      'token_name': tokenName,
      'role_id': tokenName == null ? null : 'role-helper',
      'permissions': 0,
      'online': false,
    };

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: const {'content-type': 'application/json'},
);

Future<List<String>> _pump(
  WidgetTester tester, {
  String? tokenName = 'Helper',
  int reissueStatus = 200,
  String? discordToken,
  int botCount = 1,
  Size size = const Size(800, 2400),
  Future<void>? hold,
  ValueNotifier<bool>? botsGone,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final posted = <String>[];
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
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
          if (request.method == 'POST' &&
              request.url.path.startsWith('/bots/bot-helper') &&
              request.url.path.endsWith('/token')) {
            posted.add(request.url.path);
            await hold;
            return reissueStatus == 200
                ? _json({
                    'bot': _bot(),
                    'token': _newToken,
                    'discord_token': discordToken,
                  })
                : _json({'error': 'no such bot'}, reissueStatus);
          }
          if (request.method == 'POST' && request.url.path == '/bots') {
            return _json({'bot': _bot(suffix: '2'), 'token': _newToken}, 201);
          }
          if (request.method == 'GET' && request.url.path == '/bots') {
            if (botsGone?.value ?? false) return _json(<Object>[]);
            return _json([
              for (var i = 0; i < botCount; i++)
                _bot(tokenName: tokenName, suffix: i == 0 ? '' : '$i'),
            ]);
          }
          return http.Response('[]', 200);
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
  await tester.pumpAndSettle();
  return posted;
}

void main() {
  testWidgets('re-issuing asks first and posts nothing until confirmed', (
    tester,
  ) async {
    final posted = await _pump(tester);
    await openBotMenu(tester);
    await tester.tap(botMenuItem('Re-issue token'));
    await tester.pumpAndSettle();

    expect(find.text("Re-issue helper's token?"), findsOneWidget);
    expect(posted, isEmpty);

    await tester.tap(find.widgetWithText(AppButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(posted, isEmpty);
    expect(find.textContaining(_newToken), findsNothing);
  });

  testWidgets('confirming shows the new token once, with the env block', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final posted = await _pump(tester);
    await openBotMenu(tester);
    await tester.tap(botMenuItem('Re-issue token'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(AppButton, 'Re-issue').last);
    await tester.pumpAndSettle();

    expect(posted, ['/bots/bot-helper/token']);
    expect(find.textContaining(_newToken), findsOneWidget);
    await tester.tap(find.byTooltip('Copy .env lines'));
    await tester.pump();
    expect(copied, contains('SLIMM_BOT_TOKEN=$_newToken'));
    expect(find.text('Discord token'), findsNothing, reason: 'one token');

    await tester.tap(find.widgetWithText(AppButton, 'Done'));
    await tester.pumpAndSettle();
    expect(find.textContaining(_newToken), findsNothing);
  });

  for (final width in [800.0, 390.0]) {
    testWidgets('both shapes of the token say which bot takes them at $width', (
      tester,
    ) async {
      const theirs = 'MDE5OTk5.Zm9v.c2xpbWJvdF9mcmVzaDAxMjM0NTY3ODlhYmNkZWY';
      final copied = <Object?>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text']);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await _pump(tester, discordToken: theirs, size: Size(width, 2400));
      await openBotMenu(tester);
      await tester.tap(botMenuItem('Re-issue token'));
      await pumpFrames(tester);
      await tester.tap(find.widgetWithText(AppButton, 'Re-issue').last);
      await pumpFrames(tester, frames: 30);

      final order = [
        'Token',
        _newToken,
        'Discord token',
        theirs,
      ].map((text) => tester.getRect(find.text(text)).center.dy).toList();
      expect(order[1], moreOrLessEquals(order[0], epsilon: 1));
      expect(order[3], moreOrLessEquals(order[2], epsilon: 1));
      expect(order[2], greaterThan(order[1]));
      for (final label in [
        'Copy token',
        'Copy Discord token',
        'Copy address',
      ]) {
        await tester.tap(find.byTooltip(label));
        await tester.pump();
      }
      expect(copied, [_newToken, theirs, 'http://localhost:8080']);
      expect(find.text('http://localhost:8080'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.widgetWithText(AppButton, 'Done'));
      await pumpFrames(tester);
      expect(find.text(theirs), findsNothing);
      expect(find.text(_newToken), findsNothing);
    });
  }

  testWidgets('a token issued after its row left the list is still shown', (
    tester,
  ) async {
    final hold = Completer<void>();
    final botsGone = ValueNotifier(false);
    addTearDown(botsGone.dispose);
    final posted = await _pump(tester, hold: hold.future, botsGone: botsGone);
    await openBotMenu(tester);
    await tester.tap(botMenuItem('Re-issue token'));
    await pumpFrames(tester);
    await tester.tap(find.widgetWithText(AppButton, 'Re-issue').last);
    await pumpFrames(tester);
    expect(posted, ['/bots/bot-helper/token']);

    botsGone.value = true;
    ProviderScope.containerOf(
      tester.element(find.byWidgetPredicate((w) => w is BotsPane)),
      listen: false,
    ).invalidate(botsProvider);
    await pumpFrames(tester);
    expect(
      find.byIcon(AppIcons.moreVertical),
      findsNothing,
      reason: 'row gone',
    );
    hold.complete();
    await pumpFrames(tester, frames: 30);

    expect(tester.takeException(), isNull);
    expect(find.textContaining(_newToken), findsOneWidget);
  });

  testWidgets('a revoked bot can be re-issued a token', (tester) async {
    await _pump(tester, tokenName: null);
    await openBotMenu(tester);
    expect(botMenuItem('Re-issue token'), findsOneWidget);
    expect(botMenuItem('Revoke'), findsNothing);
    expect(botMenuItem('Permissions'), findsNothing);
    expect(botMenuItem('Prefix'), findsNothing);
  });

  testWidgets('a refused re-issue stays inline and shows no token', (
    tester,
  ) async {
    await _pump(tester, reissueStatus: 404);
    await openBotMenu(tester);
    await tester.tap(botMenuItem('Re-issue token'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(AppButton, 'Re-issue').last);
    await tester.pumpAndSettle();

    expect(find.byType(AppErrorState), findsOneWidget);
    expect(find.textContaining(_newToken), findsNothing);
  });

  testWidgets('a re-issue from a low row brings the token into view', (
    tester,
  ) async {
    await _pump(tester, botCount: 8, size: const Size(390, 844));
    final last = find.byIcon(AppIcons.moreVertical).last;
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    await openBotMenu(tester, index: 7);
    await tester.tap(botMenuItem('Re-issue token'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(AppButton, 'Re-issue').last);
    await tester.pumpAndSettle();

    final token = find.textContaining(_newToken);
    expect(token, findsOneWidget);
    final box = tester.getRect(token);
    expect(box.top, greaterThanOrEqualTo(0));
    expect(box.bottom, lessThanOrEqualTo(844));
  });

  testWidgets('a token nobody has copied is not overwritten by another', (
    tester,
  ) async {
    await _pump(tester, botCount: 2);
    await openBotMenu(tester);
    await tester.tap(botMenuItem('Re-issue token'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(AppButton, 'Re-issue').last);
    await tester.pumpAndSettle();

    await openBotMenu(tester, index: 1);
    expect(
      tester.widget<AppMenuItem>(botMenuItem('Re-issue token')).onTap,
      isNull,
    );
  });

  testWidgets('a second bot waits until the first token is dismissed', (
    tester,
  ) async {
    await _pump(tester);
    await openCreateSheet(tester, 'Create bot');
    await tester.enterText(find.byType(TextField).first, 'helper2');
    await tester.tap(createSubmit('Create bot'));
    await tester.pumpAndSettle();
    final create = find.widgetWithText(AppButton, 'Create bot');
    expect(tester.widget<AppButton>(create).onPressed, isNull);
    expect(
      find.text('Press Done before you create another bot.'),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(AppButton, 'Done'));
    await tester.pumpAndSettle();
    expect(tester.widget<AppButton>(create).onPressed, isNotNull);
  });
}
