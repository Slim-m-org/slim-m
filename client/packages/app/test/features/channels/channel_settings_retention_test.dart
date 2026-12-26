// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A channel's own message retention in its settings: shown to someone who
/// manages the Space, following the Space until changed, and asking with a
/// count before a shorter window deletes anything.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail_sections.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_settings_retention_row.dart';
import 'package:slimm_design_system/design_system.dart';

import 'channel_management_harness.dart';
import '../../support/async_wait.dart' show pumpFrames;
import '../../support/menu_gestures.dart';

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

Future<List<http.Request>> _open(
  WidgetTester tester, {
  required int perms,
}) async {
  final requests = <http.Request>[];
  int? own;
  await tester.pumpWidget(
    harness(
      ChannelCategorySections(
        channels: [channel('c1', 'jellyfin')],
        categories: const [],
        selectedId: null,
        canManage: true,
        onReorder: (_) {},
      ),
      permissions: perms,
      handler: (request) {
        requests.add(request);
        final path = request.url.path;
        if (path == '/channels/c1/retention/preview') {
          return _json({'retention_days': 30, 'messages': 412});
        }
        if (path == '/channels/c1/retention') {
          if (request.method == 'PUT') {
            own = (jsonDecode(request.body) as Map)['retention_days'] as int?;
          }
          return _json({'retention_days': own, 'space_retention_days': 0});
        }
        return http.Response('{}', 200);
      },
    ),
  );
  await clickHoverRevealed(tester, find.bySemanticsLabel('Manage jellyfin'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Channel settings'));
  await tester.pumpAndSettle();
  return requests;
}

/// The row alone, with this channel keeping [own] in a Space keeping [space].
Future<List<http.Request>> _row(
  WidgetTester tester, {
  int? own,
  required int space,
}) async {
  final requests = <http.Request>[];
  await tester.pumpWidget(
    harness(
      const ChannelRetentionRow(channelId: 'c1'),
      handler: (request) {
        requests.add(request);
        if (request.method == 'PUT') {
          own = (jsonDecode(request.body) as Map)['retention_days'] as int?;
        }
        return _json({'retention_days': own, 'space_retention_days': space});
      },
    ),
  );
  await pumpFrames(tester);
  return requests;
}

Future<void> _openChoices(WidgetTester tester) async {
  await tester.tap(find.text('Message retention'));
  await pumpFrames(tester, frames: 20);
}

void main() {
  testWidgets('a Space window outside the list is added in order, marked', (
    tester,
  ) async {
    await _row(tester, space: 45);
    expect(
      find.bySemanticsLabel('Message retention, currently 45 days, default'),
      findsOneWidget,
    );

    await _openChoices(tester);
    expect(find.bySemanticsLabel('45 days, default'), findsOneWidget);
    double top(String label) => tester.getTopLeft(find.text(label).last).dy;
    expect(top('Keep forever'), lessThan(top('30 days')));
    expect(top('30 days'), lessThan(top('45 days')));
    expect(top('45 days'), lessThan(top('90 days')));
    expect(find.textContaining('Space default'), findsNothing);
  });

  testWidgets('an own window equal to the Space\'s is shown, and the marked '
      'choice clears it', (tester) async {
    final requests = await _row(tester, own: 30, space: 30);
    expect(
      find.bySemanticsLabel('Message retention, currently 30 days, default'),
      findsOneWidget,
    );
    expect(requests.where((r) => r.method == 'PUT'), isEmpty);

    await _openChoices(tester);
    await tester.tap(find.bySemanticsLabel('30 days, default').last);
    await pumpFrames(tester, frames: 20);
    final put = requests.singleWhere((r) => r.method == 'PUT');
    expect(jsonDecode(put.body), {'retention_days': null});
  });

  testWidgets('following, the marked choice saves nothing and another does', (
    tester,
  ) async {
    final requests = await _row(tester, space: 30);
    await _openChoices(tester);
    await tester.tap(find.bySemanticsLabel('30 days, default').last);
    await pumpFrames(tester, frames: 20);
    expect(requests.where((r) => r.method == 'PUT'), isEmpty);

    await _openChoices(tester);
    await tester.tap(find.text('90 days').last);
    await pumpFrames(tester, frames: 20);
    final put = requests.singleWhere((r) => r.method == 'PUT');
    expect(jsonDecode(put.body), {'retention_days': 90});
  });

  testWidgets('a failed retention load shows an error with a retry', (
    tester,
  ) async {
    var fail = true;
    await tester.pumpWidget(
      harness(
        const ChannelRetentionRow(channelId: 'c1'),
        handler: (request) => fail
            ? http.Response('{}', 500)
            : _json({'retention_days': null, 'space_retention_days': 0}),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byWidgetPredicate((w) => w is AppErrorState), findsOneWidget);

    fail = false;
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byWidgetPredicate((w) => w is AppErrorState), findsNothing);
    expect(find.text('Message retention'), findsOneWidget);
  });

  testWidgets('a shorter window counts what goes and asks first', (
    tester,
  ) async {
    final requests = await _open(
      tester,
      perms: Perm.manageChannels | Perm.manageServer,
    );
    expect(find.text('Keep forever'), findsOneWidget);
    expect(find.text('Default'), findsOneWidget);

    await tester.ensureVisible(find.text('Message retention'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Message retention'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('30 days'));
    await tester.pumpAndSettle();
    expect(find.text('Delete messages older than 30 days?'), findsOneWidget);
    expect(find.textContaining('412 messages'), findsOneWidget);
    await tester.tap(find.text('Delete old messages'));
    await tester.pumpAndSettle();

    final put = requests.where((r) => r.method == 'PUT').single;
    expect(jsonDecode(put.body), {'retention_days': 30});
    expect(find.text('30 days'), findsOneWidget);
  });

  testWidgets('backing out of the question saves nothing', (tester) async {
    final requests = await _open(
      tester,
      perms: Perm.manageChannels | Perm.manageServer,
    );
    await tester.ensureVisible(find.text('Message retention'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Message retention'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('90 days'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(requests.where((r) => r.method == 'PUT'), isEmpty);
    expect(find.text('Keep forever'), findsOneWidget);
    expect(find.text('Default'), findsOneWidget);
  });

  testWidgets('without Manage Space settings the row is absent', (
    tester,
  ) async {
    await _open(tester, perms: Perm.manageChannels);

    expect(find.text('Message retention'), findsNothing);
  });
}
