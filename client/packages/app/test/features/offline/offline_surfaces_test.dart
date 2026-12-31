// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the surfaces round the stored messages say with a silent server, and
/// that saying it moves and marks nothing.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail_frame.dart';
import 'package:slimm_app/src/providers/kept_names.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/members/widgets/user_avatar.dart';
import 'package:slimm_app/src/features/messages/providers/message_actions.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/sync/providers/sync_failure.dart';

import '../../support/offline_world.dart';

const _desktop = Size(1280, 800);
const _members = 'Members show when the server answers.';
const _settings = 'Space settings open when the server answers.';

Finder _inRail(Finder what) =>
    find.descendant(of: find.byKey(ChannelRail.surfaceKey), matching: what);

Future<void> _pass(WidgetTester tester, Duration time) async {
  await tester.pump(time);
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets('the notice moves no row, and stands over the footer', (
    tester,
  ) async {
    final app = OfflineApp(OfflineServer());
    await app.boot(tester, size: _desktop);
    await _pass(tester, const Duration(seconds: 1));
    Map<String, Rect> places() => {
      for (final name in ['Search', 'general', 'random', 'Ada Lovelace'])
        name: tester.getRect(_inRail(find.text(name)).first),
    };
    final before = places();
    expect(find.text(offlineWithStoredSentence), findsNothing);

    await _pass(tester, const Duration(seconds: 6));
    final notice = tester.getRect(find.text(offlineWithStoredSentence));
    expect(places(), before);
    expect(notice.top, greaterThan(before['random']!.bottom));
    expect(
      notice.bottom,
      lessThan(tester.getRect(find.byKey(railFooterNameKey)).top),
    );
    await app.close(tester);
  });

  testWidgets('your own row says offline, and the pane says why it is empty', (
    tester,
  ) async {
    final app = OfflineApp(
      OfflineServer(),
      prefs: {keptOwnNameKey(selfId): 'Nick'},
    );
    await app.boot(tester, size: _desktop);
    await _pass(tester, const Duration(seconds: 1));
    expect(_inRail(find.text('online')), findsOneWidget);

    await _pass(tester, const Duration(seconds: 5));
    expect(_inRail(find.text('online')), findsNothing);
    expect(_inRail(find.text('offline')), findsOneWidget);
    // The footer's picture keeps its initial, and its spoken name with it.
    expect(
      _inRail(
        find.byWidgetPredicate(
          (w) => w is UserAvatar && w.presence && w.name == 'Nick',
        ),
      ),
      findsOneWidget,
    );
    expect(find.text(_members), findsOneWidget);

    // Past the request's own limit, where a failed read used to take over.
    for (var i = 0; i < 12; i++) {
      await _pass(tester, const Duration(seconds: 10));
      expect(find.text(_members), findsOneWidget);
    }
    await app.close(tester);
  });

  testWidgets('space settings say it too', (tester) async {
    final app = OfflineApp(OfflineServer());
    await app.boot(tester, size: _desktop);
    app.go(Routes.spaceSettings);
    await _pass(tester, const Duration(seconds: 1));
    expect(find.text(_settings), findsNothing);
    await _pass(tester, const Duration(seconds: 5));
    expect(find.text(_settings), findsOneWidget);
    await app.close(tester);
  });

  for (final size in [_desktop, const Size(390, 844)]) {
    for (final pushed in [true, false]) {
      final way = pushed ? 'over the home' : 'on their own';
      testWidgets('${size.width.toInt()}: direct messages $way say it once', (
        tester,
      ) async {
        final app = OfflineApp(OfflineServer());
        await app.boot(tester, size: size);
        final router = app.container.read(routerProvider);
        pushed
            ? unawaited(router.push(Routes.directMessages))
            : router.go(Routes.directMessages);
        await _pass(tester, const Duration(seconds: 8));
        final notice = find.text(offlineWithStoredSentence);
        // A phone's page covers the home and the notice there.
        expect(
          size == _desktop ? notice : notice.hitTestable(),
          findsOneWidget,
        );
        await app.close(tester);
      });
    }
  }

  testWidgets('a message written offline still says who wrote it', (
    tester,
  ) async {
    final app = OfflineApp(
      OfflineServer(),
      prefs: {keptOwnNameKey(selfId): 'Nick'},
    );
    await app.boot(tester, size: _desktop);
    app.go(Routes.channel('c-general'));
    await _pass(tester, const Duration(seconds: 6));

    unawaited(
      sendOptimistically(
        app.container.read,
        id: 'written-offline',
        channelId: 'c-general',
        authorId: selfId,
        content: 'written offline',
      ),
    );
    await _pass(tester, const Duration(seconds: 1));

    final store = await app.container.read(storeProvider.future);
    final stored = await tester.runAsync(
      () => store.watchChannel('c-general').first,
    );
    expect(
      stored!.singleWhere((m) => m.id == 'written-offline').authorDisplayName,
      'Nick',
    );
    // Past the request's own limit, so nothing is left waiting.
    for (var i = 0; i < 6; i++) {
      await _pass(tester, const Duration(seconds: 10));
    }
    await app.close(tester);
  });

  testWidgets('looking at a stored channel marks nothing read', (tester) async {
    final server = OfflineServer();
    final app = OfflineApp(server);
    await app.boot(tester, size: _desktop);
    app.go(Routes.channel('c-general'));
    await _pass(tester, const Duration(seconds: 1));
    expect(find.textContaining('and a second stored line'), findsWidgets);
    await _pass(tester, const Duration(seconds: 60));

    final store = await app.container.read(storeProvider.future);
    expect((await store.channelRow('c-general'))!.lastReadSeq, 0);
    expect(server.paths.where((p) => p.endsWith('/read')), isEmpty);
    await app.close(tester);
  });
}
