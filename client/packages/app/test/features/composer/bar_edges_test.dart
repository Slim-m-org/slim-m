// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every bar that stands above the message box, or in its place, has the box's
/// left and right edge: at a phone width, in the docked thread's narrow pane and
/// in a wide window.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/channels/providers/dm_departure.dart';
import 'package:slimm_app/src/features/channels/screens/channel_composer_area.dart';
import 'package:slimm_app/src/features/channels/widgets/dm_departure_notice.dart';
import 'package:slimm_app/src/features/members/widgets/blocked_dm_notice.dart';
import 'package:slimm_app/src/features/messages/providers/message_selection.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/breakpoints.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../messages/message_row_harness.dart' show message;

const _tokens = api.TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

/// The window, and the pane's width inside it.
const _layouts = {
  'a phone': (window: 390.0, pane: 390.0),
  'the thread panel': (window: 1280.0, pane: kThreadPaneWidth),
  'a wide window': (window: 1280.0, pane: 1280.0),
};

final _composer = find.byKey(const Key('composer-action-bar'));

/// The nearest drawn box around [text]: a callout, an error box.
Finder _boxAround(Finder text) => find
    .ancestor(
      of: text,
      matching: find.byWidgetPredicate(
        (w) => w is Container && w.decoration != null,
      ),
    )
    .first;

Finder get _replyBar => find
    .ancestor(
      of: find.textContaining('Replying to'),
      matching: find.byWidgetPredicate(
        (w) => w is DecoratedBox && w.decoration is BoxDecoration,
      ),
    )
    .first;

class _Pane {
  _Pane(this.tester, this.window, this.pane);

  final WidgetTester tester;
  final double window;
  final double pane;
  final deletes = StreamController<api.ServerEvent>.broadcast();
  late ProviderContainer container;

  double get gutter =>
      window < kCompactWidth ? AppSizes.paneGutterCompact : AppSizes.paneGutter;
  double get left => window - pane + gutter;
  double get right => window - gutter;

  Future<void> show(
    Widget Function() child, {
    bool touch = false,
    int? timedOutUntil,
    int permissions = -1,
  }) async {
    tester.view.physicalSize = Size(window, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(deletes.close);
    container = ProviderContainer(
      overrides: [
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        apiProvider.overrideWith(
          (ref) => testApi(
            (_) async => http.Response('{}', 404),
            session: ref.watch(sessionProvider),
          ),
        ),
        liveEventsProvider.overrideWithValue(deletes.stream),
        channelPermissionsProvider.overrideWith((ref, id) async => permissions),
        meProvider.overrideWith(
          (ref) async => api.Me(
            id: 'self',
            username: 'nia',
            displayName: 'Nia',
            createdAt: 0,
            permissions: 0,
            timedOutUntil: timedOutUntil,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: AppTouchTargets(
            enabled: touch,
            child: Scaffold(
              body: Align(
                alignment: Alignment.bottomRight,
                child: SizedBox(width: pane, child: child()),
              ),
            ),
          ),
        ),
      ),
    );
    await _settle();
  }

  Future<void> _settle() async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// A phone on its side, its notch beside this pane.
  void notch(double right) {
    tester.view.padding = FakeViewPadding(right: right);
  }

  Future<void> showArea({
    Message? replyingTo,
    bool touch = false,
    int? timedOutUntil,
    int permissions = -1,
  }) => show(
    () => ChannelComposerArea(
      channelId: 'c1',
      controller: TextEditingController(),
      channelName: 'general',
      onSend: (_) async {},
      onTakeLine: (_) => (_) async {},
      replyingTo: replyingTo == null
          ? null
          : (to: replyingTo, toDiscord: false),
      onCancelReply: () {},
    ),
    touch: touch,
    timedOutUntil: timedOutUntil,
    permissions: permissions,
  );

  void expectEdges(Finder bar, String what) {
    final rect = tester.getRect(bar);
    expect(rect.left, moreOrLessEquals(left), reason: '$what, left edge');
    expect(rect.right, moreOrLessEquals(right), reason: '$what, right edge');
  }
}

Message _target() =>
    message(id: 'p', authorDisplayName: 'Maya', content: 'gamers');

void main() {
  testWidgets('beside a notch every bar keeps the message box\'s edges', (
    tester,
  ) async {
    final pane = _Pane(tester, 844, 500)..notch(47);
    void expectBoxEdges(Finder bar, String what) {
      final box = tester.getRect(_composer);
      final rect = tester.getRect(bar);
      expect(box.right, 844 - 47 - AppSizes.paneGutter);
      expect((rect.left, rect.right), (box.left, box.right), reason: what);
    }

    await pane.showArea(
      replyingTo: _target(),
      timedOutUntil: DateTime.now()
          .add(const Duration(hours: 1))
          .millisecondsSinceEpoch,
    );
    expectBoxEdges(_replyBar, 'reply bar');
    expectBoxEdges(
      _boxAround(find.textContaining('You are timed out')),
      'timeout banner',
    );
    pane.deletes.add(const api.MessageDeleted(channelId: 'c1', messageId: 'p'));
    await pane._settle();
    expectBoxEdges(_boxAround(find.text(replyGoneNotice)), 'notice');
    // The expiry watcher's timer goes with the providers.
    await tester.pumpWidget(const SizedBox());
    pane.container.dispose();
  });

  testWidgets(
    'beside a notch the DM notices have the edges of the message box',
    (tester) async {
      const right = 844 - 47 - AppSizes.paneGutter;
      final pane = _Pane(tester, 844, 500)..notch(47);
      await pane.show(() => const BlockedDmNotice(userId: 'u', name: 'Maya'));
      final blocked = _boxAround(find.textContaining('You have blocked'));
      expect(tester.getRect(blocked).right, right);
      await pane.show(
        () => const DmDepartureNotice(departure: DmDeparture.left),
      );
      final left = _boxAround(find.text(DmDeparture.left.notice));
      expect(tester.getRect(left).right, right);
    },
  );

  for (final MapEntry(key: name, value: layout) in _layouts.entries) {
    _Pane paneFor(WidgetTester tester) =>
        _Pane(tester, layout.window, layout.pane);

    group('in $name', () {
      testWidgets('the reply bar has the edges of the message box', (
        tester,
      ) async {
        final pane = paneFor(tester);
        await pane.showArea(replyingTo: _target());
        pane.expectEdges(_composer, 'message box');
        pane.expectEdges(_replyBar, 'reply bar');
      });

      for (final touch in [false, true]) {
        testWidgets('the reply bar\'s ends stand over the message box\'s '
            'buttons (${touch ? 'touch' : 'pointer'})', (tester) async {
          final pane = paneFor(tester);
          await pane.showArea(replyingTo: _target(), touch: touch);
          double x(Finder finder) => tester.getCenter(finder).dx;
          expect(
            x(find.byIcon(AppIcons.reply)),
            moreOrLessEquals(x(find.byIcon(AppIcons.add))),
          );
          expect(
            x(find.byIcon(AppIcons.dismiss)),
            moreOrLessEquals(x(find.byIcon(AppIcons.mic))),
          );
          await tester.pump(const Duration(seconds: 1));
        });
      }

      testWidgets('the timeout banner has them', (tester) async {
        final pane = paneFor(tester);
        await pane.showArea(
          timedOutUntil: DateTime.now()
              .add(const Duration(hours: 1))
              .millisecondsSinceEpoch,
        );
        pane.expectEdges(_composer, 'message box');
        pane.expectEdges(
          _boxAround(find.textContaining('You are timed out')),
          'timeout banner',
        );
        // The expiry watcher's timer goes with the providers.
        await tester.pumpWidget(const SizedBox());
        pane.container.dispose();
      });

      testWidgets('the notice of a deleted reply target has them', (
        tester,
      ) async {
        final pane = paneFor(tester);
        await pane.showArea(replyingTo: _target());
        pane.deletes.add(
          const api.MessageDeleted(channelId: 'c1', messageId: 'p'),
        );
        await pane._settle();
        pane.expectEdges(_boxAround(find.text(replyGoneNotice)), 'notice');
      });

      testWidgets('the read-only bar has them', (tester) async {
        final pane = paneFor(tester);
        await pane.showArea(permissions: 0);
        pane.expectEdges(
          _boxAround(find.text('You cannot send messages here.')),
          'read-only bar',
        );
      });

      testWidgets('the selection bar\'s words and buttons stand on them', (
        tester,
      ) async {
        final pane = paneFor(tester);
        await pane.showArea();
        pane.container
            .read(messageSelectionProvider('c1').notifier)
            .start('m1');
        await pane._settle();
        expect(
          tester.getRect(find.text('1 selected')).left,
          moreOrLessEquals(pane.left),
        );
        final delete = find.byWidgetPredicate(
          (w) => w is AppButton && w.label == 'Delete',
        );
        expect(tester.getRect(delete).right, moreOrLessEquals(pane.right));
        pane.container
                .read(messageBulkDeleteErrorProvider('c1').notifier)
                .state =
            'No';
        await pane._settle();
        pane.expectEdges(_boxAround(find.text('No')), 'delete failure');
      });

      testWidgets('the blocked DM notice has them', (tester) async {
        final pane = paneFor(tester);
        await pane.show(() => const BlockedDmNotice(userId: 'u', name: 'Maya'));
        pane.expectEdges(
          _boxAround(find.textContaining('You have blocked')),
          'blocked notice',
        );
      });

      testWidgets('the departed DM notice has them', (tester) async {
        final pane = paneFor(tester);
        await pane.show(
          () => const DmDepartureNotice(departure: DmDeparture.left),
        );
        pane.expectEdges(
          _boxAround(find.text(DmDeparture.left.notice)),
          'departure notice',
        );
      });
    });
  }
}
