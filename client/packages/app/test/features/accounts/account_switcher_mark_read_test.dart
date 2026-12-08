// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Mark as read" on a server row clears that server's unread without switching to it.
library;

import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/accounts/widgets/account_switcher.dart';
import 'package:slimm_app/src/features/accounts/widgets/account_unread_badge.dart';

import '../../support/async_wait.dart' show pumpFrames;
import '../../support/fake_api.dart';
import 'account_switcher_support.dart';

const _second = 'https://second.example';

Future<void> _rightClick(WidgetTester tester, Finder target) async {
  final gesture = await tester.startGesture(
    tester.getCenter(target),
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await gesture.up();
  await pumpFrames(tester);
}

void main() {
  testWidgets('clears another server without switching to it', (tester) async {
    final posted = <List<String>>[];
    final h = await twoServers(
      tester,
      extraOverrides: [
        mockApiOverride((request) async {
          if (request.url.path != '/read-states/read') {
            return http.Response('{}', 404);
          }
          final ids = (jsonDecode(request.body)['channel_ids'] as List)
              .cast<String>();
          posted.add(ids);
          return http.Response(
            jsonEncode([
              for (final id in ids)
                {
                  'channel_id': id,
                  'last_read_seq': 99,
                  'unread': 0,
                  'manually_unread': false,
                },
            ]),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      ],
    );
    await tester.pumpWidget(
      HostRoot(
        host: h.host,
        child: const Padding(
          padding: EdgeInsets.all(16),
          child: AccountSwitcherTrigger(child: Text('Home')),
        ),
      ),
    );
    await seedUnread(tester, h, _second);
    await tester.tap(find.byKey(AccountSwitcherTrigger.triggerKey));
    await pumpFrames(tester);
    expect(find.byKey(AccountUnreadBadge.dotKey), findsNWidgets(2));

    await _rightClick(tester, find.text('Second'));
    expect(find.text('Mark as read'), findsOneWidget);
    await tester.tap(find.text('Mark as read'));
    for (var i = 0; i < 50 && posted.isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await pumpFrames(tester, frames: 2);
    }
    for (var i = 0; i < 50; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await pumpFrames(tester, frames: 2);
    }

    expect(posted.single, ['c1']);
    expect(h.host.active!.account!.origin, isNot(_second));
    expect(find.byKey(AccountUnreadBadge.dotKey), findsNothing);
  });
}
