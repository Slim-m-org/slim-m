// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot's message drawn as it laid it out: every part in its place, its
/// controls at work, nothing said twice, and a bound on how much is drawn.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/message_extras.dart'
    show MessageExtras;
import 'package:slimm_app/src/features/messages/providers/link_preview.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'message_row_harness.dart' show message, noActions;

const _join = api.MessageButton(
  label: 'Join',
  style: api.ComponentButtonStyle.success,
  customId: 'join',
);

const _notes = api.Attachment(
  id: 'f1',
  filename: 'notes.pdf',
  contentType: 'application/pdf',
  size: 1800,
);

const _other = api.Attachment(
  id: 'f2',
  filename: 'other.pdf',
  contentType: 'application/pdf',
  size: 1800,
);

/// The requests a press made.
Future<List<Map<String, dynamic>>> _pump(
  WidgetTester tester,
  List<api.LayoutPiece> layout, {
  Size size = const Size(700, 2400),
  double textScale = 1,
  int status = 200,
  List<api.Attachment> attachments = const [],
  List<api.ComponentRow> components = const [],
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final events = StreamController<api.ServerEvent>.broadcast();
  addTearDown(events.close);
  final requests = <Map<String, dynamic>>[];
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        liveEventsProvider.overrideWithValue(events.stream),
        linkPreviewImageBytesProvider.overrideWith((ref, token) async => null),
        apiProvider.overrideWith((ref) {
          final client = testApi((request) async {
            if (request.method == 'GET') {
              return jsonHttpResponse(const <Object>[]);
            }
            requests.add(jsonDecode(request.body) as Map<String, dynamic>);
            return jsonHttpResponse({'id': 'x', 'created_at': 1}, status);
          });
          ref.onDispose(client.close);
          return client;
        }),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: MessageRow(
              message: message(content: 'flat text'),
              grouped: false,
              showNewDivider: false,
              knownUsernames: const {'ana'},
              actions: noActions,
              editing: false,
              callbacks: MessageRowCallbacks(
                onRetry: () {},
                onDiscard: () {},
                onPickReaction: (_) {},
                onReactionTap: (_) {},
                onVote: (_) {},
                onSubmitEdit: (_) {},
                onCancelEdit: () {},
              ),
              extras: MessageExtras(
                layout: layout,
                attachments: attachments,
                components: components,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await _settle(tester);
  return requests;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Rect _of(WidgetTester tester, String text) =>
    tester.getRect(find.textContaining(text, findRichText: true).first);

void main() {
  testWidgets('the parts stand in their order and the flat text is not said', (
    tester,
  ) async {
    await _pump(
      tester,
      const [
        api.LayoutText('Standings'),
        api.LayoutContainer(
          accent: api.EmbedAccent.orange,
          pieces: [
            api.LayoutSection(texts: ['First', 'Second'], button: _join),
            api.LayoutDivider(),
            api.LayoutText('Inside'),
          ],
        ),
        api.LayoutText('Below'),
      ],
      components: const [
        api.ComponentRow(buttons: [_join]),
      ],
    );
    expect(find.textContaining('flat text'), findsNothing);
    expect(find.text('Join'), findsOneWidget, reason: 'not once more below');
    final order = [
      'Standings',
      'First',
      'Second',
      'Inside',
      'Below',
    ].map((text) => _of(tester, text).top).toList();
    expect(order, [...order]..sort());
    expect(
      _of(tester, 'Join').left,
      greaterThan(_of(tester, 'First').right),
      reason: 'the button stands beside its texts',
    );
    expect(find.byKey(const Key('embed-accent-stripe')), findsOneWidget);
  });

  testWidgets('a message without a layout is drawn from its text', (
    tester,
  ) async {
    await _pump(tester, const []);
    expect(find.textContaining('flat text'), findsOneWidget);
  });

  testWidgets('on a narrow column the button stands below its text', (
    tester,
  ) async {
    await _pump(tester, const [
      api.LayoutSection(texts: ['A line of text'], button: _join),
    ], size: const Size(320, 900));
    expect(
      _of(tester, 'Join').top,
      greaterThanOrEqualTo(_of(tester, 'A line').bottom),
    );
  });

  testWidgets('a control inside the layout presses, and one failure is told '
      'once, beside it', (tester) async {
    final requests = await _pump(tester, const [
      api.LayoutSection(texts: ['Play'], button: _join),
      api.LayoutText('Between'),
      api.LayoutRow(
        api.ComponentRow(
          buttons: [
            api.MessageButton(
              label: 'Leave',
              style: api.ComponentButtonStyle.danger,
              customId: 'leave',
            ),
          ],
        ),
      ),
    ], status: 500);
    await tester.tap(find.text('Leave'));
    await _settle(tester);
    expect(requests.single['custom_id'], 'leave');
    expect(requests.single['rich_forms'], isTrue);
    final failure = find.bySemanticsLabel('Dismiss');
    expect(failure, findsOneWidget);
    expect(
      tester.getRect(failure).top,
      greaterThan(_of(tester, 'Between').top),
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a link says where it leads, in a text and on a button', (
    tester,
  ) async {
    await _pump(tester, const [
      api.LayoutText('[slim-m.space](https://elsewhere.example/x)'),
      api.LayoutSection(
        texts: ['Read'],
        button: api.MessageButton(
          label: 'slim-m.space',
          style: api.ComponentButtonStyle.link,
          url: 'https://other.example/y',
        ),
      ),
    ]);
    expect(
      find.textContaining('elsewhere.example', findRichText: true),
      findsWidgets,
    );
    expect(find.textContaining('other.example'), findsOneWidget);
  });

  testWidgets('a file is shown where the layout has it and not again', (
    tester,
  ) async {
    await _pump(
      tester,
      const [
        api.LayoutFile(attachmentId: 'f1', spoiler: true),
        api.LayoutText('After'),
      ],
      attachments: const [_notes, _other],
    );
    expect(find.textContaining('notes'), findsOneWidget);
    expect(_of(tester, 'notes').top, lessThan(_of(tester, 'After').top));
    expect(_of(tester, 'other').top, greaterThan(_of(tester, 'After').top));
    final cover = find.bySemanticsLabel(RegExp('^Spoiler, notes.pdf'));
    expect(cover, findsOneWidget);
    await tester.tap(cover);
    await _settle(tester);
    expect(cover, findsNothing);
  });

  testWidgets('a hidden frame offers nothing to press until it is shown', (
    tester,
  ) async {
    final requests = await _pump(tester, const [
      api.LayoutContainer(
        spoiler: true,
        pieces: [
          api.LayoutText('The butler'),
          api.LayoutRow(api.ComponentRow(buttons: [_join])),
        ],
      ),
    ]);
    await tester.tap(find.text('Join'), warnIfMissed: false);
    await _settle(tester);
    expect(requests, isEmpty, reason: 'the tap only uncovered it');
    await tester.tap(find.text('Join'));
    await _settle(tester);
    expect(requests.single['custom_id'], 'join');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a picture the server does not load is described', (
    tester,
  ) async {
    const lost = api.LayoutPicture(description: 'A red cup');
    await _pump(tester, const [
      api.LayoutGallery([lost]),
      api.LayoutGallery([api.LayoutPicture(description: 'One'), lost]),
    ]);
    expect(find.text('A red cup'), findsOneWidget);
    expect(find.bySemanticsLabel('One'), findsOneWidget);
  });

  testWidgets('no more is drawn than one message may hold', (tester) async {
    await _pump(tester, [
      for (var i = 0; i < 60; i++) api.LayoutText('piece $i.'),
    ]);
    expect(find.textContaining('piece 39.'), findsOneWidget);
    expect(find.textContaining('piece 40.'), findsNothing);
  });

  testWidgets('everything fits a small phone with large text', (tester) async {
    const long = 'Averyveryverylongwordwithoutanyspaceinitatall';
    await _pump(
      tester,
      const [
        api.LayoutContainer(
          accent: api.EmbedAccent.blue,
          pieces: [
            api.LayoutText('# $long'),
            api.LayoutSection(
              texts: [long, long, long],
              thumbnail: api.LayoutPicture(imageToken: 't'),
            ),
            api.LayoutSection(texts: [long], button: _join),
            api.LayoutGallery([
              api.LayoutPicture(imageToken: 'a'),
              api.LayoutPicture(imageToken: 'b', spoiler: true),
              api.LayoutPicture(imageToken: 'c'),
            ]),
            api.LayoutFile(attachmentId: 'f1'),
            api.LayoutRow(
              api.ComponentRow(
                buttons: [
                  _join,
                  api.MessageButton(
                    label: long,
                    style: api.ComponentButtonStyle.primary,
                    customId: 'x',
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
      size: const Size(320, 4000),
      textScale: 2,
      attachments: const [_notes],
    );
    expect(tester.takeException(), isNull);
  });
}
