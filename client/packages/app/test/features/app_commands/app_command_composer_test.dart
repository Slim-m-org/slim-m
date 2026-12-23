// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// From typing a slash to a run or a form, in the real composer.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/app_commands/providers/app_command_runs.dart';
import 'package:slimm_app/src/features/app_commands/providers/app_commands.dart';
import 'package:slimm_app/src/features/members/providers/bot_commands.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../composer/composer_harness.dart';
import 'app_command_harness.dart';

api.ChannelBotCommand _hint(String name) => api.ChannelBotCommand(
  botUserId: 'b1',
  botUsername: 'ledger',
  botDisplayName: 'Ledger',
  prefix: '/',
  name: name,
  description: 'About $name',
);

final _offered = [
  command('ping', const [], id: 'k-ping'),
  command('say', [
    option('words', api.AppCommandOptionType.text, required: true),
  ], id: 'k-say'),
];

void main() {
  late TextEditingController controller;
  late Sends sends;
  late List<String> ran;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    controller = TextEditingController();
    sends = Sends();
    ran = [];
  });

  tearDown(() => controller.dispose());

  Future<void> type(WidgetTester tester, String text) async {
    await tester.pumpWidget(
      composerHarness(
        controller: controller,
        sends: sends,
        platform: TargetPlatform.linux,
        apiBuilder: (ref) {
          final client = testApi((request) async {
            if (!request.url.path.endsWith('/run')) {
              return jsonHttpResponse({'error': 'not here'}, 404);
            }
            ran.add(request.url.path);
            return jsonHttpResponse({'id': 'x', 'created_at': 1});
          });
          ref.onDispose(client.close);
          return client;
        },
        extraOverrides: [
          liveEventsProvider.overrideWithValue(const Stream.empty()),
          channelBotCommandsProvider(
            'c1',
          ).overrideWith((ref) => [_hint('ping'), _hint('say')]),
          channelAppCommandsProvider('c1').overrideWith((ref) => _offered),
        ],
      ),
    );
    await tester.pump();
    await tester.tap(find.bySubtype<EditableText>());
    await tester.enterText(find.bySubtype<EditableText>(), text);
    await settle(tester);
  }

  testWidgets('picking a command with options opens its form', (tester) async {
    await type(tester, '/sa');
    await tester.tap(find.text('/say'));
    await settle(tester);
    expect(find.text('Run'), findsOneWidget);
    expect(find.text('words'), findsOneWidget);
    expect(controller.text, isEmpty);
    expect(ran, isEmpty);
    expect(sends.count, 0);
  });

  testWidgets('a command without options runs as typed, not as text', (
    tester,
  ) async {
    await type(tester, '/ping ');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(ran, ['/channels/c1/app-commands/k-ping/run']);
    expect(sends.count, 0, reason: 'nobody else sees a message');
    expect(controller.text, isEmpty);
    await tester.pump(appCommandTimeout);
    await settle(tester);
  });

  testWidgets('a command typed with its answers still goes the old way', (
    tester,
  ) async {
    await type(tester, '/say hello');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(ran, isEmpty);
    expect(find.text('Run'), findsNothing);
    expect(sends.count, 1);
  });
}
