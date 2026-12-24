// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Bot commands in the menu of a message and on a person's card.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/app_commands/providers/app_commands.dart';
import 'package:slimm_app/src/features/app_commands/widgets/app_command_menu.dart';
import 'package:slimm_app/src/features/members/widgets/bot_menu_sections.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'app_command_harness.dart';

api.AppCommand _on(String name, api.AppCommandKind kind, {String? id}) =>
    command(name, const [], id: id ?? name, kind: kind);

void main() {
  test('only the asked kind is listed, under the bot, and never too many', () {
    final used = <String>[];
    final sections = appCommandSections(
      [
        _on('ping', api.AppCommandKind.chat),
        _on('Give a star', api.AppCommandKind.user),
        for (var i = 0; i < kMaxBotMenuEntries + 3; i++)
          _on('Quote $i', api.AppCommandKind.message),
      ],
      api.AppCommandKind.message,
      onUse: (c) => used.add(c.name),
    );
    expect(sections.single.botName, 'Ledger');
    expect(sections.single.entries, hasLength(kMaxBotMenuEntries));
    sections.single.entries[1].onTap();
    expect(used, ['Quote 1']);
  });

  testWidgets('a command on a card is run on that person', (tester) async {
    Map<String, dynamic>? sent;
    String? path;
    var closed = false;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          liveEventsProvider.overrideWithValue(const Stream.empty()),
          channelAppCommandsProvider('c1').overrideWith(
            (ref) async => [
              _on('Give a star', api.AppCommandKind.user, id: 'star'),
              _on('Quote it', api.AppCommandKind.message),
            ],
          ),
          apiProvider.overrideWith((ref) {
            final client = testApi((request) async {
              path = request.url.path;
              sent = jsonDecode(request.body) as Map<String, dynamic>;
              return jsonHttpResponse({'error': 'song is missing.'}, 400);
            });
            ref.onDispose(client.close);
            return client;
          }),
        ],
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => MemberAppCommands(
                userId: 'u-ana',
                host: context,
                channelId: 'c1',
                onDone: () => closed = true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Quote it'), findsNothing);
    await tester.tap(find.text('Give a star'));
    await settle(tester);
    expect(path, '/channels/c1/app-commands/star/run');
    expect(sent?['target_id'], 'u-ana');
    expect(closed, isTrue);
  });

  testWidgets('a card outside any channel offers nothing', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Builder(
            builder: (context) => MemberAppCommands(
              userId: 'u-ana',
              host: context,
              onDone: () {},
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });
}
