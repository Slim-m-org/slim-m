// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The member drawer paints to the edges of the screen, behind the clock and
/// the home indicator, while its content stays clear of both.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/widgets/member_pane_drawer.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';

const _tokens = TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const _paneKey = ValueKey('drawer');

Future<void> _open(WidgetTester tester, Size window, EdgeInsets insets) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = window;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      mockApiOverride((request) async {
        if (request.url.path == '/me') {
          return http.Response(
            jsonEncode({
              'id': 'self',
              'username': 'self',
              'display_name': 'Self',
              'created_at': 0,
              'permissions': 0,
            }),
            200,
          );
        }
        if (request.url.path.endsWith('/members')) {
          return http.Response(
            jsonEncode([
              for (var i = 0; i < 40; i++)
                {
                  'id': 'u$i',
                  'username': 'user$i',
                  'display_name': 'User ${i.toString().padLeft(2, '0')}',
                  'created_at': 0,
                },
            ]),
            200,
          );
        }
        return http.Response('[]', 200);
      }),
    ],
  );
  addTearDown(container.dispose);
  final scaffold = GlobalKey<ScaffoldState>();
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.halloween),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(padding: insets),
          child: child!,
        ),
        home: Scaffold(
          key: scaffold,
          endDrawer: const MemberPaneDrawer(key: _paneKey, channelId: 'c1'),
        ),
      ),
    ),
  );
  scaffold.currentState!.openEndDrawer();
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(const Duration(seconds: 1));
}

/// Every filled box in the drawer that is as large as the drawer itself.
Iterable<Color?> _fullSizeFills(WidgetTester tester) {
  final drawer = tester.getRect(find.byKey(_paneKey));
  return find
      .descendant(
        of: find.byKey(_paneKey),
        matching: find.byWidgetPredicate(
          (w) => w is DecoratedBox && w.decoration is BoxDecoration,
        ),
      )
      .evaluate()
      .where((e) {
        final box = e.renderObject! as RenderBox;
        return box.localToGlobal(Offset.zero) & box.size == drawer;
      })
      .map(
        (e) => ((e.widget as DecoratedBox).decoration as BoxDecoration).color,
      );
}

void main() {
  testWidgets('its surface reaches both ends of the screen', (tester) async {
    const window = Size(390, 844);
    await _open(tester, window, const EdgeInsets.only(top: 59, bottom: 34));

    final drawer = tester.getRect(find.byKey(_paneKey));
    expect(drawer.top, 0);
    expect(drawer.bottom, window.height);
    expect(_fullSizeFills(tester), contains(AppTokens.halloween.surfaceSunken));
    expect(
      tester.getTopLeft(find.textContaining('MEMBERS')).dy,
      greaterThan(59),
      reason: 'the heading stays clear of the clock',
    );
  });

  testWidgets('its list runs under the home indicator and ends above it', (
    tester,
  ) async {
    await _open(
      tester,
      const Size(390, 844),
      const EdgeInsets.only(top: 59, bottom: 34),
    );
    final scrollable = find.descendant(
      of: find.byKey(_paneKey),
      matching: find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      ),
    );
    expect(tester.getRect(scrollable).bottom, 844);

    tester.state<ScrollableState>(scrollable).position.jumpTo(100000);
    await tester.pump();
    final position = tester.state<ScrollableState>(scrollable).position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    expect(
      tester.getRect(find.text('User 39')).bottom,
      lessThan(844 - 34),
      reason: 'the last member can be scrolled clear of the indicator',
    );
  });

  testWidgets('a turned phone keeps the full width for names', (tester) async {
    await _open(
      tester,
      const Size(844, 390),
      const EdgeInsets.only(left: 59, right: 59, bottom: 21),
    );
    final drawer = tester.getRect(find.byKey(_paneKey));
    expect(drawer.right, 844);
    expect(drawer.width, 236 + 59);
    final header = tester.getRect(find.textContaining('MEMBERS'));
    expect(header.left, lessThan(drawer.left + 30));
  });
}
