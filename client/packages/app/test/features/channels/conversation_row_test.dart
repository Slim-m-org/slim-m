// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One conversation on the direct messages page: who wrote last and what, the
/// time, what is unread, and what a screen reader hears of it all.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/channels/widgets/conversation_line.dart';
import 'package:slimm_app/src/features/channels/widgets/conversation_row.dart';
import 'package:slimm_app/src/format.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/conversations_fixture.dart';
import '../../ui_snapshot_support.dart';

const _phone = Size(390, 1500);
const _desktop = Size(1280, 900);

final _screen = find.byKey(const ValueKey('all-messages-screen'));
final _search = find.byKey(const ValueKey('all-messages-search'));

Finder _row(String id) =>
    find.descendant(of: _screen, matching: find.byKey(ValueKey(id)));

Finder _inRow(String id, String text) =>
    find.descendant(of: _row(id), matching: find.text(text));

Future<void> _onPage(
  WidgetTester tester,
  Future<void> Function(ProviderContainer container) body, {
  Size size = _phone,
  TextScaler scaler = TextScaler.noScaling,
  Future<void> Function(ProviderContainer container) seed = seedConversations,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final fixture = await fixtureContainer(
    extraOverrides: conversationsOverrides(),
  );
  await seed(fixture.container);
  final router = fixtureRouter('/channels/c-general');
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: fixture.container,
      child: MediaQuery(
        data: MediaQueryData(size: size, textScaler: scaler),
        child: MaterialApp.router(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          routerConfig: router,
          builder: appChromeBuilder,
        ),
      ),
    ),
  );
  await withFixtureTeardown(tester, fixture, () async {
    await tester.pump();
    router.push('/messages').ignore();
    await conversationFrames(tester);
    await body(fixture.container);
  });
}

Future<void> _write(ProviderContainer container, api.Message message) async {
  final store = await container.read(storeProvider.future);
  await store.applyMessage(message);
}

String _at(WidgetTester tester) => GoRouter.of(
  tester.element(find.text('general').first),
).routerDelegate.currentConfiguration.uri.path;

void main() {
  testWidgets('each row says who wrote last and what', (tester) async {
    await _onPage(tester, (_) async {
      for (final (id, text) in const [
        ('dm-ada', 'Shall we meet at the station at two? I can bring the tent'),
        ('dm-walk', 'Greta Oakes: Photo'),
        ('dm-bot', 'Rain until noon, then clear skies'),
        ('dm-celia', 'You: On my way'),
        ('dm-circle', 'Call in progress'),
        ('dm-bram', 'Voice message'),
        ('dm-long', 'Thank you, that is'),
        ('dm-crew', 'Esme Tran: Which day for the seed swap?'),
        ('dm-dmitri', 'Missed call'),
        ('dm-esme', 'The ending is [spoiler] again'),
        ('dm-blocked', 'Blocked message'),
        ('dm-ines', 'No messages yet'),
      ]) {
        expect(_inRow(id, text), findsOneWidget, reason: id);
      }
      expect(_inRow('dm-long', 'Draft: '), findsOneWidget);
      expect(find.textContaining('nobody should see'), findsNothing);
      expect(find.textContaining('a dream'), findsNothing);
    });
  });

  testWidgets('unread is counted and bold, muted stays quiet', (tester) async {
    await _onPage(tester, (_) async {
      expect(_inRow('dm-ada', '3'), findsOneWidget);
      expect(_inRow('dm-walk', '99+'), findsOneWidget);
      FontWeight? weight(String id, String name) =>
          tester.widget<Text>(_inRow(id, name)).style?.fontWeight;
      expect(weight('dm-ada', 'Ada Marsh'), AppWeights.semi);
      expect(weight('dm-celia', 'Celia Voss'), AppWeights.regular);
      expect(weight('dm-farid', 'Farid Lund'), AppWeights.regular);
      expect(_inRow('dm-farid', '1'), findsNothing);
      expect(
        find.descendant(
          of: _row('dm-farid'),
          matching: find.byIcon(AppIcons.notificationsOff),
        ),
        findsOneWidget,
      );
    });
  });

  testWidgets('a bot is marked, a person is not', (tester) async {
    await _onPage(tester, (_) async {
      expect(_inRow('dm-bot', 'BOT'), findsOneWidget);
      expect(_inRow('dm-ada', 'BOT'), findsNothing);
    });
  });

  testWidgets('a screen reader hears one sentence per row', (tester) async {
    final handle = tester.ensureSemantics();
    await _onPage(tester, (_) async {
      String heard(String id) => tester
          .getSemantics(
            find.descendant(
              of: _row(id),
              matching: find.byWidgetPredicate(
                (w) => w is Semantics && w.properties.button == true,
              ),
            ),
          )
          .label
          // The clock keeps its AM on the line with a space that does not break.
          .replaceAll(RegExp(r'\s'), ' ');
      expect(
        heard('dm-ada'),
        'Ada Marsh, online, 3 unread, Shall we meet at the station at two? '
        'I can bring the tent, 10:25 AM',
      );
      expect(
        heard('dm-crew'),
        'Allotment crew, 4 people, Esme Tran: Which day for the seed swap?, '
        'Thu, muted',
      );
      expect(heard('dm-bot'), startsWith('Weather bot, bot, online, Rain'));
    });
    handle.dispose();
  });

  testWidgets('a new message moves its row to the top', (tester) async {
    await _onPage(tester, (container) async {
      await _write(
        container,
        said(
          'dm-hugo',
          'u-hugo',
          conversationsNow.millisecondsSinceEpoch,
          'Are you there?',
          seq: 2,
        ),
      );
      await conversationFrames(tester);
      expect(_inRow('dm-hugo', 'Are you there?'), findsOneWidget);
      expect(
        tester.getTopLeft(_row('dm-hugo')).dy,
        lessThan(tester.getTopLeft(_row('dm-ada')).dy),
      );
    });
  });

  for (final (what, size, scale, height) in const [
    ('a phone', _phone, 1.0, 64.0),
    ('a desktop', _desktop, 1.0, 56.0),
    ('a phone with large text', _phone, 1.3, 68.0),
  ]) {
    testWidgets('a row is $height high on $what', (tester) async {
      await _onPage(
        tester,
        size: size,
        scaler: TextScaler.linear(scale),
        (_) async => expect(tester.getSize(_row('dm-ada')).height, height),
      );
    });
  }

  testWidgets('five hundred conversations build only what is near', (
    tester,
  ) async {
    await _onPage(
      tester,
      size: const Size(390, 844),
      seed: (container) async {
        await clearConversations(container);
        final store = await container.read(storeProvider.future);
        await store.upsertChannels([
          for (var i = 0; i < 500; i++)
            conversation('dm-$i', 'Person $i', peer: 'peer-$i', createdAt: i),
        ]);
      },
      (_) async {
        final built = [
          for (var i = 0; i < 500; i++) i,
        ].where((i) => _row('dm-$i').evaluate().isNotEmpty);
        expect(built, isNotEmpty);
        expect(built.length, lessThan(40));
      },
    );
  });

  testWidgets('on a desktop a name and Enter open the conversation', (
    tester,
  ) async {
    await _onPage(tester, size: _desktop, (_) async {
      // Nothing typed yet, so Enter has nothing to open.
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await conversationFrames(tester);
      expect(_screen, findsOneWidget);
      await tester.enterText(_search, 'celia');
      await conversationFrames(tester);
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await conversationFrames(tester);
      expect(_at(tester), '/channels/dm-celia');
    });
  });

  testWidgets('Tab reaches the rows and Enter opens one', (tester) async {
    await _onPage(tester, size: _desktop, (_) async {
      String? focused() {
        String? id;
        FocusManager.instance.primaryFocus?.context?.visitAncestorElements((a) {
          if (a.widget.key case ValueKey<String>(
            :final value,
          ) when value.startsWith('dm-')) {
            id = value;
          }
          return id == null;
        });
        return id;
      }

      for (var i = 0; i < 6 && focused() == null; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      expect(focused(), 'dm-ada');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await conversationFrames(tester);
      expect(_at(tester), '/channels/dm-ada');
    });
  });

  testWidgets('a long press offers the conversation menu', (tester) async {
    await _onPage(tester, (_) async {
      await tester.longPress(_row('dm-ada'));
      await conversationFrames(tester);
      expect(find.text('Close DM'), findsOneWidget);
    });
  });

  group('at large text', () {
    setUpAll(loadRealFonts);
    for (final scale in [1.85, 2.5]) {
      testWidgets('a narrow row fits its text at $scale', (tester) async {
        tester.view.physicalSize = const Size(360, 1800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final fixture = await fixtureContainer(
          extraOverrides: conversationsOverrides(),
        );
        await seedConversations(fixture.container);
        await _write(
          fixture.container,
          said(
            'dm-bot',
            'u-bot',
            DateTime(2025, 12, 28).millisecondsSinceEpoch,
            'Rain',
            seq: 900,
          ),
        );
        final store = await fixture.container.read(storeProvider.future);
        final bot = (await store.allChannels()).firstWhere(
          (c) => c.id == 'dm-bot',
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: fixture.container,
            child: MaterialApp(
              theme: buildTheme(Brightness.dark, AppTokens.dark),
              builder: (context, child) => MediaQuery.withClampedTextScaling(
                minScaleFactor: scale,
                maxScaleFactor: scale,
                child: child!,
              ),
              home: Scaffold(body: ConversationRow(channel: bot)),
            ),
          ),
        );
        await withFixtureTeardown(tester, fixture, () async {
          await conversationFrames(tester);
          expect(find.textContaining('Dec 28'), findsOneWidget);
          expect(tester.takeException(), isNull);
          expect(
            tester.getSize(find.text('Weather bot')).width,
            greaterThan(60),
          );
        });
      });
    }
  });

  group('the time', () {
    String at(DateTime moment) => formatListTime(
      moment.millisecondsSinceEpoch,
      now: DateTime(2026, 3, 30, 0, 5),
      use24Hour: true,
    );

    test('is as short as it stays clear', () {
      expect(at(DateTime(2026, 3, 30, 0, 1)), '00:01');
      expect(at(DateTime(2026, 3, 29, 23, 59)), 'Yesterday');
      expect(at(DateTime(2026, 3, 24, 12)), 'Tue');
      expect(at(DateTime(2026, 3, 23, 12)), 'Mar 23');
      expect(at(DateTime(2025, 12, 31)), 'Dec 31, 2025');
    });
  });

  group('the line', () {
    const ConversationReader reader = (
      selfId: 'me',
      blocked: {'x'},
      blocksKnown: true,
      hiddenReposts: {},
      mentionNames: {'ada': 'Ada Marsh'},
      channelNames: {},
    );
    Message row(String content, {ForwardedMessage? forwarded}) => Message(
      id: 'm',
      channelId: 'c',
      authorId: 'u',
      seq: 1,
      content: content,
      createdAt: 0,
      forwarded: forwarded,
      pending: false,
      failed: false,
    );
    String line(Message message, [MessageGist? gist, String? author]) =>
        conversationLine(
          message,
          gist,
          reader: reader,
          authorName: author,
        ).text;

    test('hides what a bot carried for a blocked member', () {
      expect(
        line(row('secret'), const MessageGist(repostOfAuthorId: 'x')),
        'Blocked message',
      );
    });

    test('quotes nobody else while the block list is unknown', () {
      String unknown(String? selfId, [MessageGist? gist]) => conversationLine(
        row('secret'),
        gist,
        reader: (
          selfId: selfId,
          blocked: const {},
          blocksKnown: false,
          hiddenReposts: const {},
          mentionNames: const {},
          channelNames: const {},
        ),
      ).text;
      expect(unknown('me'), 'Message');
      expect(unknown('u'), 'You: secret');
    });

    test('names a mention as people know it', () {
      expect(line(row('ask @ada')), 'ask @Ada Marsh');
    });

    test('quotes a forward unless its writer is blocked', () {
      ForwardedMessage from(String author) => ForwardedMessage(
        messageId: 'o',
        channelId: 'c2',
        authorId: author,
        createdAt: 0,
        content: 'the recipe',
      );
      expect(line(row('', forwarded: from('u'))), 'Forwarded: the recipe');
      expect(line(row('', forwarded: from('x'))), 'Forwarded message');
    });

    test('shortens a long writer, not what they wrote', () {
      expect(
        line(row('hello'), null, 'Maximiliana Featherstonehaugh'),
        'Maximiliana Feat…: hello',
      );
    });

    test('says something where a message has no text', () {
      expect(line(row('')), 'Message');
      expect(
        line(row(''), const MessageGist(kind: GistKind.files, count: 4)),
        '4 attachments',
      );
      expect(line(row(''), const MessageGist(kind: GistKind.file)), 'File');
    });
  });
}
