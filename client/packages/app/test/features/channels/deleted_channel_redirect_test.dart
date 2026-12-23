// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A channel deleted while it is on screen (a closed ticket, most often)
/// leaves for the conversation before it with a short notice, instead of
/// sitting on "Could not open this channel.".
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' show Request, Response;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_drafts.dart';
import 'package:slimm_app/src/features/channels/providers/last_text_channel.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/channels/providers/threads.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_read_only_bar.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/providers/toasts.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_data/data.dart';

import '../settings/home_shell_harness.dart';

GoRouter _router(WidgetTester tester) =>
    GoRouter.of(tester.element(find.byType(Navigator).first));

String _location(WidgetTester tester) =>
    _router(tester).routerDelegate.currentConfiguration.last.matchedLocation;

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<({ProviderContainer container, SlimmDatabase db})> _open(
  WidgetTester tester,
  double width, {
  Future<Response?> Function(Request request)? answer,
  String? start,
}) async {
  final quiet = quietClient();
  final s = setup(
    httpClient: MockClient(
      (request) async =>
          await answer?.call(request) ?? await quiet.get(request.url),
    ),
    signedIn: true,
    extraOverrides: [initialSyncCompleteProvider.overrideWith((ref) => true)],
  );
  await MessageStore(s.db).upsertChannels([
    const api.Channel(id: 'c1', name: 'general', kind: 'text', createdAt: 0),
    const api.Channel(
      id: 'c2',
      name: 'ticket-0004',
      kind: 'text',
      createdAt: 0,
    ),
    const api.Channel(id: 'c3', name: 'plans', kind: 'text', createdAt: 0),
  ]);
  await pumpAtWidth(
    tester,
    s.container,
    width,
    location: start ?? '/channels/c1',
  );
  await _settle(tester);
  if (start != null) return s;
  _router(tester).go('/channels/c2');
  await _settle(tester);
  return s;
}

Future<void> _delete(ProviderContainer container, SlimmDatabase db) async {
  final deleted = container.read(deletedChannelsProvider.notifier);
  deleted.state = {...deleted.state, 'c2': 'ticket-0004'};
  await MessageStore(db).removeChannel('c2');
}

/// Types in the open channel, loses it by [lose] and types on: the words and Enter go nowhere.
Future<void> _typesOnAfter(
  WidgetTester tester,
  Future<void> Function(ProviderContainer container, SlimmDatabase db) lose,
) async {
  final sent = <String>[];
  final s = await _open(
    tester,
    1400,
    answer: (request) async {
      if (request.method == 'POST') sent.add(request.url.path);
      return null;
    },
  );
  expect(tester.testTextInput.hasAnyClients, isTrue, reason: 'caret on open');
  tester.testTextInput.enterText('only for the ticket');
  await tester.pump();

  await lose(s.container, s.db);
  // Every frame of the move is one in which somebody may press a key.
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (tester.testTextInput.hasAnyClients && i > 0) {
      tester.testTextInput.enterText(' and more');
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  }

  expect(_location(tester), '/channels/c1');
  expect(tester.testTextInput.hasAnyClients, isFalse);
  expect(sent.where((path) => path.endsWith('/messages')), isEmpty);
  final drafts = s.container.read(channelDraftsProvider);
  expect(drafts.draftFor('c1'), isEmpty);
  expect(drafts.draftFor('c2'), 'only for the ticket');

  _router(tester).go('/channels/c3');
  await _settle(tester);
  expect(tester.testTextInput.hasAnyClients, isTrue, reason: 'asked for');
  _router(tester).go('/channels/c1');
  await _settle(tester);
  expect(tester.testTextInput.hasAnyClients, isTrue, reason: 'asked for');
  await teardown(tester, s.container, s.db);
}

void main() {
  testWidgets(
    'a thread docked beside the channel it lands in takes no caret',
    (tester) => _typesOnAfter(tester, (container, db) async {
      dockThread(container, 'c-thread', besideChannelId: 'c1');
      await _delete(container, db);
    }),
  );

  testWidgets(
    'a caret in the lost channel\'s docked thread is not carried into '
    'the next one\'s',
    (tester) => _typesOnAfter(tester, (container, db) async {
      dockThread(container, 'c-thread', besideChannelId: 'c1');
      dockThread(container, 'lost-thread', besideChannelId: 'c2');
      await _settle(tester);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      await _delete(container, db);
    }),
  );

  testWidgets('losing Send in a docked thread does not hand the caret to its '
      'channel', (tester) async {
    var bits = Perm.sendMessages;
    final s = await _open(
      tester,
      1400,
      answer: (request) async => request.url.path.endsWith('/permissions')
          ? Response('{"permissions":$bits}', 200)
          : null,
    );
    dockThread(s.container, 'c-thread', besideChannelId: 'c2');
    await _settle(tester);
    tester.testTextInput.enterText('for the thread');
    await tester.pump();
    expect(find.text('for the thread'), findsOneWidget);

    bits = 0;
    s.container.invalidate(channelPermissionsProvider('c-thread'));
    await _settle(tester);

    expect(find.text(ComposerReadOnlyBar.message), findsOneWidget);
    expect(find.text('for the thread'), findsNothing);
    expect(tester.testTextInput.hasAnyClients, isFalse);
    await teardown(tester, s.container, s.db);
  });

  testWidgets(
    'typing on after losing access writes nothing elsewhere',
    (tester) => _typesOnAfter(tester, (container, db) async {
      final lost = container.read(lostChannelsProvider.notifier);
      lost.state = {...lost.state, 'c2': 'ticket-0004'};
      await MessageStore(db).removeChannel('c2');
    }),
  );

  testWidgets(
    'typing on after the channel is deleted writes nothing elsewhere',
    (tester) => _typesOnAfter(tester, _delete),
  );

  testWidgets(
    'typing on after a temporary room is gone writes nothing elsewhere',
    (tester) => _typesOnAfter(tester, (container, db) async {
      final removed = container.read(removedRoomsProvider.notifier);
      removed.state = {...removed.state, 'c2'};
      await MessageStore(db).removeChannel('c2');
    }),
  );

  testWidgets('the landing channel, left and opened again by hand, takes the '
      'caret', (tester) async {
    final s = await _open(tester, 1400);
    await _delete(s.container, s.db);
    await _settle(tester);
    expect(_location(tester), '/channels/c1');
    expect(tester.testTextInput.hasAnyClients, isFalse);

    _router(tester).go(Routes.personalSettings);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Message #general'), findsNothing, reason: 'left');
    _router(tester).go('/channels/c1');
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester);

    expect(tester.testTextInput.hasAnyClients, isTrue, reason: 'asked for');
    await teardown(tester, s.container, s.db);
  });

  for (final width in [1400.0, 390.0]) {
    testWidgets('at $width, a deleted open channel goes back with a notice', (
      tester,
    ) async {
      final s = await _open(tester, width);
      expect(_location(tester), '/channels/c2');

      await _delete(s.container, s.db);
      await _settle(tester);

      expect(_location(tester), '/channels/c1');
      expect(find.text('Could not open this channel.'), findsNothing);
      expect(
        s.container.read(toastsProvider).map((t) => t.message),
        contains('#ticket-0004 was deleted'),
      );
      await teardown(tester, s.container, s.db);
    });
  }

  testWidgets('leaving a deleted channel replaces its history entry, so '
      'browser back is not bounced forward again', (tester) async {
    final s = await _open(tester, 1400);
    final reports = <Map<Object?, Object?>>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.navigation,
      (call) async {
        if (call.method == 'routeInformationUpdated') {
          reports.add(call.arguments as Map<Object?, Object?>);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.navigation,
        null,
      ),
    );

    await _delete(s.container, s.db);
    await _settle(tester);

    final leave = reports.lastWhere((r) => r['uri'] == '/channels/c1');
    expect(leave['replace'], isTrue);
    await teardown(tester, s.container, s.db);
  });

  testWidgets('losing access to the open channel goes back saying so', (
    tester,
  ) async {
    final s = await _open(tester, 1400);
    final lost = s.container.read(lostChannelsProvider.notifier);
    lost.state = {...lost.state, 'c2': 'ticket-0004'};
    await MessageStore(s.db).removeChannel('c2');
    await _settle(tester);

    expect(_location(tester), '/channels/c1');
    expect(
      s.container.read(toastsProvider).map((t) => t.message),
      contains('You no longer have access to #ticket-0004'),
    );
    await teardown(tester, s.container, s.db);
  });

  testWidgets('with no channel to go back to, Enter does not open the next one '
      'in the list', (tester) async {
    final s = await _open(tester, 1400, start: '/channels');
    // Opened by keyboard, so the row in the list is what had the focus before.
    Focus.of(tester.element(find.text('ticket-0004'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);
    expect(_location(tester), '/channels/c2');
    await tester.tap(find.text('Message #ticket-0004'));
    await _settle(tester);
    tester.testTextInput.enterText('half a sentence');
    await tester.pump();

    await _delete(s.container, s.db);
    await _settle(tester);
    expect(_location(tester), '/channels');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);

    expect(_location(tester), '/channels');
    expect(tester.testTextInput.hasAnyClients, isFalse);
    await teardown(tester, s.container, s.db);
  });

  testWidgets('when the channel before is deleted too, it lands on the list '
      'instead of bouncing between the two', (tester) async {
    final s = await _open(tester, 1400);
    final deleted = s.container.read(deletedChannelsProvider.notifier);
    deleted.state = {...deleted.state, 'c1': 'general'};
    await MessageStore(s.db).removeChannel('c1');
    await _settle(tester);
    expect(_location(tester), '/channels/c2');

    await _delete(s.container, s.db);
    final seen = <String>{};
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      seen.add(_location(tester));
    }

    expect(_location(tester), '/channels');
    expect(seen, isNot(contains('/channels/c1')));
    await teardown(tester, s.container, s.db);
  });

  testWidgets('a channel that was never seen still reads as not found', (
    tester,
  ) async {
    final s = await _open(tester, 1400);
    _router(tester).go('/channels/nowhere');
    await _settle(tester);

    expect(_location(tester), '/channels/nowhere');
    expect(s.container.read(toastsProvider), isEmpty);
    await teardown(tester, s.container, s.db);
  });

  testWidgets('a malformed channel id reads as not found, with no retry', (
    tester,
  ) async {
    final s = await _open(
      tester,
      1400,
      answer: (request) async => request.url.path.endsWith('/thread-parent')
          ? Response('{"error":"invalid uuid"}', 400)
          : null,
    );
    _router(tester).go('/channels/not-a-channel');
    await _settle(tester);

    expect(find.textContaining('This channel was not found'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    await teardown(tester, s.container, s.db);
  });

  test('the fallback is never the channel that went away', () {
    expect(fallbackChannel(last: 'c2', previous: 'c1', gone: {'c2'}), 'c1');
    expect(fallbackChannel(last: 'c1', previous: 'c0', gone: {'c2'}), 'c1');
    expect(fallbackChannel(last: 'c2', previous: 'c2', gone: {'c2'}), isNull);
    expect(fallbackChannel(last: null, previous: null, gone: {'c2'}), isNull);
  });
}
