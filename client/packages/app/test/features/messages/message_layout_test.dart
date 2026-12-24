// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot's message drawn as it laid it out: every part in its place, its
/// controls at work, nothing said twice, and a bound on how much is drawn.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  Uint8List? picture,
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
        linkPreviewImageBytesProvider.overrideWith(
          (ref, token) async => picture,
        ),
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
          body: SelectionArea(
            child: SingleChildScrollView(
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

  testWidgets('what a covered picture shows is not told where none is loaded', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    const hidden = api.LayoutPicture(description: 'A red cup', spoiler: true);
    await _pump(tester, const [
      api.LayoutGallery([hidden]),
      api.LayoutGallery([api.LayoutPicture(imageToken: 'a'), hidden]),
    ]);
    final cover = find.bySemanticsLabel(RegExp('Spoiler, a picture'));
    expect(cover, findsNWidgets(2));
    expect(find.bySemanticsLabel(RegExp('A red cup')), findsNothing);
    await tester.tap(cover.first);
    await _settle(tester);
    expect(find.bySemanticsLabel(RegExp('A red cup')), findsOneWidget);
    semantics.dispose();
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

  testWidgets('the keyboard does not reach into a hidden frame', (
    tester,
  ) async {
    final requests = await _pump(tester, const [
      api.LayoutRow(
        api.ComponentRow(
          buttons: [
            api.MessageButton(
              label: 'Rules',
              customId: 'rules',
              style: api.ComponentButtonStyle.secondary,
            ),
          ],
        ),
      ),
      api.LayoutContainer(
        spoiler: true,
        pieces: [
          api.LayoutRow(api.ComponentRow(buttons: [_join])),
        ],
      ),
    ]);
    const ring = Key('spoiler-focus-ring');
    Future<bool> ringAfter(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await _settle(tester);
      return find.byKey(ring).evaluate().isNotEmpty;
    }

    var stops = 0;
    while (!await ringAfter(LogicalKeyboardKey.tab)) {
      expect(++stops, lessThan(20), reason: 'the cover shows its focus');
    }
    await ringAfter(LogicalKeyboardKey.enter);
    expect(find.bySemanticsLabel(RegExp('^Spoiler, ')), findsNothing);
    expect(requests, isEmpty, reason: 'that press only uncovered it');
    await ringAfter(LogicalKeyboardKey.enter);
    expect(requests, isEmpty, reason: 'nor does one press too many');
    await ringAfter(LogicalKeyboardKey.tab);
    await ringAfter(LogicalKeyboardKey.enter);
    expect(requests.single['custom_id'], 'join', reason: 'it is next in line');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('no stop of the keyboard presses what is hidden', (tester) async {
    final requests = await _pump(tester, const [
      api.LayoutContainer(
        spoiler: true,
        pieces: [
          api.LayoutRow(api.ComponentRow(buttons: [_join])),
        ],
      ),
    ]);
    final hidden = tester.element(find.text('Join'));
    for (var i = 0; i < 20; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final focused = FocusManager.instance.primaryFocus!.context!;
      var inside = false;
      hidden.visitAncestorElements((one) {
        inside |= one == focused && one.widget is Focus;
        return one.widget is! ExcludeFocus;
      });
      expect(inside, isFalse, reason: 'stop $i');
    }
    expect(requests, isEmpty);
  });

  testWidgets('a copy leaves out what is hidden', (tester) async {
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
    await _pump(tester, const [
      api.LayoutText('Who did it?'),
      api.LayoutContainer(
        spoiler: true,
        pieces: [api.LayoutText('The butler')],
      ),
      api.LayoutText('The end'),
    ]);
    final area = tester.state<SelectionAreaState>(
      find.bySubtype<SelectionArea>(),
    );
    area.selectableRegion.selectAll();
    // ignore: deprecated_member_use
    area.selectableRegion.copySelection(SelectionChangedCause.keyboard);
    await _settle(tester);
    expect(copied, contains('Who did it?'));
    expect(copied, contains('The end'));
    expect(copied, isNot(contains('butler')));
  });

  testWidgets('what is put in the place of a shown spoiler is covered', (
    tester,
  ) async {
    final cover = find.bySemanticsLabel(RegExp('^Spoiler, '));
    for (final (first, second) in const [
      (
        api.LayoutContainer(spoiler: true, pieces: [api.LayoutText('one')]),
        api.LayoutContainer(spoiler: true, pieces: [api.LayoutText('two')]),
      ),
      (
        api.LayoutFile(attachmentId: 'f1', spoiler: true),
        api.LayoutFile(attachmentId: 'f2', spoiler: true),
      ),
      (
        api.LayoutGallery([api.LayoutPicture(imageToken: 'a', spoiler: true)]),
        api.LayoutGallery([api.LayoutPicture(imageToken: 'b', spoiler: true)]),
      ),
    ]) {
      const files = [_notes, _other];
      await _pump(tester, [first], attachments: files);
      expect(cover, findsOneWidget);
      await tester.tap(cover);
      await _settle(tester);
      expect(cover, findsNothing);
      await _pump(tester, [first], attachments: files);
      expect(cover, findsNothing, reason: 'the same one stays open');
      await _pump(tester, [second], attachments: files);
      expect(cover, findsOneWidget, reason: '$second');
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a picture that does not load keeps its description', (
    tester,
  ) async {
    for (final broken in [
      null,
      Uint8List.fromList(utf8.encode('no picture')),
    ]) {
      await _pump(tester, const [
        api.LayoutGallery([
          api.LayoutPicture(imageToken: 't', description: 'A red cup'),
        ]),
        api.LayoutGallery([
          api.LayoutPicture(imageToken: 'u', description: 'One'),
          api.LayoutPicture(imageToken: 'v', description: 'Two'),
        ]),
      ], picture: broken);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await _settle(tester);
      expect(find.text('A red cup'), findsOneWidget, reason: '$broken');
      expect(find.bySemanticsLabel('One'), findsOneWidget);
      expect(find.bySemanticsLabel('Two'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }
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

  for (final (width, scale) in const [
    (320.0, 2.0),
    (320.0, 3.0),
    (390.0, 3.0),
    (700.0, 3.0),
  ]) {
    testWidgets('everything fits $width wide with text at $scale', (
      tester,
    ) async {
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
                api.LayoutPicture(imageToken: 'c', description: long),
              ]),
              api.LayoutGallery([api.LayoutPicture(description: long)]),
              api.LayoutText('-# $long $long'),
              api.LayoutRow(
                api.ComponentRow(
                  select: api.MessageSelect(
                    customId: 's',
                    placeholder: long,
                    options: [],
                    picks: api.BotFieldKind.people,
                  ),
                ),
              ),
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
        size: Size(width, 9000),
        textScale: scale,
        attachments: const [_notes],
      );
      expect(tester.takeException(), isNull);
    });
  }
}
