// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A made-up bot with a few commands, and a client whose server only knows them.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/app_commands/widgets/app_command_run_line.dart';
import 'package:slimm_app/src/features/app_commands/widgets/app_command_sheet.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

api.AppCommandOption option(
  String name,
  api.AppCommandOptionType type, {
  bool required = false,
  bool autocomplete = false,
  List<api.AppCommandChoice> choices = const [],
  List<api.AppCommandOption> options = const [],
  List<int> channelTypes = const [],
  num? min,
  num? max,
  int? minLength,
}) => api.AppCommandOption(
  name: name,
  type: type,
  description: 'About $name',
  required: required,
  autocomplete: autocomplete,
  choices: choices,
  options: options,
  channelTypes: channelTypes,
  minValue: min,
  maxValue: max,
  minLength: minLength,
);

api.AppCommand command(
  String name,
  List<api.AppCommandOption> options, {
  String id = 'k1',
  api.AppCommandKind kind = api.AppCommandKind.chat,
  bool offline = false,
}) => api.AppCommand(
  id: id,
  botUserId: 'b1',
  botDisplayName: 'Ledger',
  kind: kind,
  name: name,
  description: 'About $name',
  options: options,
  offline: offline,
);

const people = [
  api.UserProfile(
    id: 'u-ana',
    username: 'ana',
    displayName: 'Ana',
    createdAt: 1,
    roles: ['Helpers'],
    roleIds: ['r-help'],
  ),
  api.UserProfile(
    id: 'u-ben',
    username: 'ben',
    displayName: 'Ben',
    createdAt: 1,
  ),
];

const channels = [
  api.Channel(id: 'c1', name: 'general', kind: 'text', createdAt: 1),
  api.Channel(id: 'c2', name: 'lounge', kind: 'voice', createdAt: 1),
];

class CommandWorld {
  CommandWorld(this.events);

  final StreamController<api.ServerEvent> events;

  /// Each request's path and body, in order.
  final List<(String, Map<String, dynamic>)> requests = [];

  /// What the server answers next; the default takes every run
  /// and suggests nothing.
  http.Response Function(http.Request request) answer = (_) => jsonHttpResponse(
    {'id': 'x', 'created_at': 1, 'choices': const <Object>[]},
  );

  /// An answer that takes its time, by the request's body; null for [answer].
  Future<http.Response>? Function(Map<String, dynamic> body)? delayed;

  Map<String, dynamic> get lastRun =>
      requests.lastWhere((r) => r.$1.endsWith('/run')).$2;

  void answered() => events.add(
    api.InteractionAnswered(
      interactionId: lastRun['id'] as String,
      channelId: 'c1',
      messageId: null,
    ),
  );
}

/// Opens [command]'s form over a page that shows the run line.
Future<CommandWorld> pumpSheet(
  WidgetTester tester,
  api.AppCommand command, {
  Size size = const Size(800, 700),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final world = CommandWorld(StreamController<api.ServerEvent>.broadcast());
  addTearDown(world.events.close);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        liveEventsProvider.overrideWithValue(world.events.stream),
        membersProvider.overrideWith((ref) async => people),
        myVisibleChannelsProvider.overrideWith((ref) async => channels),
        apiProvider.overrideWith((ref) {
          final client = testApi((request) async {
            final body = request.body.isEmpty
                ? <String, dynamic>{}
                : jsonDecode(request.body) as Map<String, dynamic>;
            world.requests.add((request.url.path, body));
            return await world.delayed?.call(body) ?? world.answer(request);
          });
          ref.onDispose(client.close);
          return client;
        }),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                TextButton(
                  onPressed: () => showAppCommandSheet(
                    context,
                    channelId: 'c1',
                    command: command,
                  ),
                  child: const Text('open'),
                ),
                const AppCommandRunLine(channelId: 'c1'),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await settle(tester);
  return world;
}

/// A sheet's entrance and one round trip; a spinner never lets pumpAndSettle end.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

/// The text field of the option called [name].
Finder fieldOf(String name) => find.descendant(
  of: find.byWidgetPredicate((w) => w is AppInput && w.semanticLabel == name),
  matching: find.bySubtype<EditableText>(),
);

bool canRun(WidgetTester tester) =>
    tester
        .widget<AppButton>(
          find.byWidgetPredicate((w) => w is AppButton && w.label == 'Run'),
        )
        .disabled ==
    false;
