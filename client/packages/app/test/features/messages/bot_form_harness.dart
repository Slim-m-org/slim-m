// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot's form over an app that is open, for the tests of the form.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/widgets/bot_form_gate.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

const remindForm = api.BotForm(
  customId: 'remind',
  title: 'Remind me',
  submitLabel: 'Set reminder',
  fields: [
    api.BotFormField(
      customId: 'what',
      label: 'What',
      placeholder: 'Water the plants',
      maxLength: 40,
    ),
    api.BotFormField(
      customId: 'note',
      label: 'Note',
      required: false,
      multiline: true,
      value: 'weekly',
    ),
  ],
);

const fruits = [
  api.SelectChoice(label: 'Apple', value: 'a', description: 'Red'),
  api.SelectChoice(label: 'Banana', value: 'b'),
  api.SelectChoice(label: 'Cherry', value: 'c', isDefault: true),
];

const kindsForm = api.BotForm(
  customId: 'kinds',
  title: 'Kinds',
  submitLabel: 'Set reminder',
  texts: [
    api.BotFormText(at: 0, text: 'Read **me**'),
    api.BotFormText(at: 1, text: 'After the fruit'),
    api.BotFormText(at: 4, text: 'The end'),
  ],
  fields: [
    api.BotFormField(
      customId: 'fruit',
      label: 'Fruit',
      kind: api.BotFieldKind.select,
      description: 'For the salad',
      options: fruits,
      placeholder: 'Update the app to answer this',
      minValues: 2,
      maxValues: 2,
    ),
    api.BotFormField(
      customId: 'one',
      label: 'One',
      kind: api.BotFieldKind.radio,
      options: [
        api.SelectChoice(label: 'Left', value: 'l'),
        api.SelectChoice(label: 'Right', value: 'r'),
      ],
    ),
    api.BotFormField(
      customId: 'rules',
      label: 'I read the rules',
      kind: api.BotFieldKind.checkbox,
      required: false,
    ),
    api.BotFormField(
      customId: 'who',
      label: 'Who',
      kind: api.BotFieldKind.people,
      prompt: 'Who comes?',
      required: false,
    ),
  ],
);

class BotFormHarness {
  BotFormHarness(this.events, this.requests, this.paths);

  final StreamController<api.ServerEvent> events;
  final List<Map<String, dynamic>> requests;
  final List<String> paths;
}

Future<BotFormHarness> pumpBotForm(
  WidgetTester tester, {
  int status = 200,
  String? code,
  FutureOr<http.Response> Function(http.Request)? other,
  double width = 1280,
  Future<void>? hold,
  List<Override> overrides = const [],
}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final events = StreamController<api.ServerEvent>.broadcast();
  addTearDown(events.close);
  final requests = <Map<String, dynamic>>[];
  final paths = <String>[];
  final container = ProviderContainer(
    overrides: [
      ...overrides,
      liveEventsProvider.overrideWithValue(events.stream),
      apiProvider.overrideWith((ref) {
        final client = testApi(
          (request) async {
            if (request.url.path == '/emoji') return http.Response('[]', 200);
            if (other != null && !request.url.path.endsWith('/submit')) {
              return other(request);
            }
            paths.add(request.url.path);
            requests.add(jsonDecode(request.body) as Map<String, dynamic>);
            await hold;
            return http.Response(
              jsonEncode({
                'id': requests.last['id'],
                'created_at': 1,
                if (status >= 400)
                  'error': status == 403
                      ? 'insufficient permissions'
                      : 'refused',
                'code': ?code,
              }),
              status,
              headers: {'content-type': 'application/json'},
            );
          },
          session: api.SessionStore(
            tokens: const api.TokenPair(
              userId: 'u1',
              accessToken: 'a',
              refreshToken: 'r',
              accessExpiresAt: 4102444800000,
            ),
          ),
        );
        ref.onDispose(client.close);
        return client;
      }),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(
          body: BotFormGate(child: Center(child: Text('channel'))),
        ),
      ),
    ),
  );
  return BotFormHarness(events, requests, paths);
}

Future<void> openBotForm(
  WidgetTester tester,
  BotFormHarness h, [
  api.BotForm form = remindForm,
]) async {
  h.events.add(
    api.InteractionForm(
      interactionId: 'i1',
      channelId: 'c1',
      messageId: 'm1',
      form: form,
    ),
  );
  // The frame brings the form's state, the next one its route, the last its end.
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

AppButton submitButton(WidgetTester tester) =>
    tester.widget<AppButton>(find.widgetWithText(AppButton, 'Set reminder'));
