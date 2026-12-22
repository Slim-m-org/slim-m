// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// System Back on the phone channel list must reach the popup on top.
///
/// go_router's `popRoute` dereferences every shell route's navigator, and
/// the phone list drops the shell's routed child, so nothing mounted that
/// navigator: the lookup threw, `didPopRoute` answered false, and Android
/// sent the task home with the popup still open.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/dm_call.dart';
import 'package:slimm_app/src/features/voice/screens/voice_text_pane.dart'
    show voiceChatPaneVisibleProvider;
import 'package:slimm_app/src/screens/home_shell.dart';
import 'package:slimm_data/data.dart';

import '../settings/home_shell_harness.dart';

void main() {
  testWidgets('system back closes a dialog over the phone channel list', (
    tester,
  ) async {
    final s = setup();
    await pumpAtWidth(tester, s.container, 400);
    final context = tester.element(
      find.byWidgetPredicate((w) => w is HomeShell),
    );
    unawaited(
      showDialog<void>(
        context: context,
        useRootNavigator: true,
        builder: (_) => const AlertDialog(title: Text('popup')),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('popup'), findsOneWidget);

    final handled = await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(handled, isTrue);
    expect(find.text('popup'), findsNothing);
    await teardown(tester, s.container, s.db);
  });

  testWidgets('system back with nothing open is left to the platform', (
    tester,
  ) async {
    final s = setup();
    await pumpAtWidth(tester, s.container, 400);

    expect(await tester.binding.handlePopRoute(), isFalse);
    await teardown(tester, s.container, s.db);
  });

  group('on a channel page', () {
    Future<void> openChannel(
      WidgetTester tester,
      ProviderContainer container,
      SlimmDatabase db,
      String kind, {
      double width = 400,
    }) async {
      await MessageStore(db).upsertChannels([
        api.Channel(id: 'c1', name: 'room', kind: kind, createdAt: 0),
      ]);
      await pumpAtWidth(tester, container, width, location: '/channels/c1');
      await tester.pump(const Duration(milliseconds: 100));
    }

    Future<bool> back(WidgetTester tester) async {
      final handled = await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      return handled;
    }

    String where(WidgetTester tester) => GoRouter.of(
      tester.element(find.byTooltip('Back to channels')),
    ).routerDelegate.currentConfiguration.uri.toString();

    testWidgets('back closes the member drawer and stays in the channel', (
      tester,
    ) async {
      final s = setup(httpClient: quietClient(), signedIn: true);
      await openChannel(tester, s.container, s.db, 'text');
      await tester.tap(find.bySemanticsLabel('Show members'));
      await tester.pump(const Duration(milliseconds: 400));

      expect(await back(tester), isTrue);

      expect(where(tester), '/channels/c1');
      expect(find.bySemanticsLabel('Show members'), findsOneWidget);
      await teardown(tester, s.container, s.db);
    });

    testWidgets('back at the medium width closes the member drawer too', (
      tester,
    ) async {
      final s = setup(httpClient: quietClient(), signedIn: true);
      await openChannel(tester, s.container, s.db, 'text', width: 700);
      final scaffold = Scaffold.of(
        tester.element(find.bySemanticsLabel('Show members')),
      );
      scaffold.openEndDrawer();
      await tester.pump(const Duration(milliseconds: 400));
      expect(scaffold.isEndDrawerOpen, isTrue);

      await back(tester);

      expect(scaffold.isEndDrawerOpen, isFalse);
      await teardown(tester, s.container, s.db);
    });

    testWidgets('back closes a voice channel chat, then leaves', (
      tester,
    ) async {
      final s = setup(httpClient: quietClient(), signedIn: true);
      await openChannel(tester, s.container, s.db, 'voice');
      s.container.read(voiceChatPaneVisibleProvider.notifier).state = true;
      await tester.pump(const Duration(milliseconds: 100));

      await back(tester);
      expect(where(tester), '/channels/c1');
      expect(s.container.read(voiceChatPaneVisibleProvider), isFalse);

      await back(tester);
      expect(find.byTooltip('Back to channels'), findsNothing);
      await teardown(tester, s.container, s.db);
    });

    testWidgets('back from a DM call shows the conversation, then leaves', (
      tester,
    ) async {
      final s = setup(httpClient: quietClient(), signedIn: true);
      await openChannel(tester, s.container, s.db, 'dm');
      s.container.read(dmCallOpenProvider.notifier).state = 'c1';
      await tester.pump(const Duration(milliseconds: 100));

      await back(tester);
      expect(s.container.read(dmCallOpenProvider), isNull);
      expect(find.byTooltip('Back to channels'), findsOneWidget);
      expect(where(tester), '/channels/c1');

      await back(tester);
      expect(find.byTooltip('Back to channels'), findsNothing);
      await teardown(tester, s.container, s.db);
    });
  });
}
