// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Private threads stay out of the rail like any other thread, except the open
/// one and one that is waiting for this account.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/widgets/channel_grouping.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_move.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail_reorder.dart'
    show kRailRowInset;
import 'package:slimm_app/src/features/channels/widgets/channel_rail_sections.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'u-me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 4102444800000,
);

Channel _text(
  String id, {
  String? under,
  int position = 0,
  int mentioned = 0,
}) => Channel(
  id: id,
  name: id,
  kind: 'text',
  createdAt: 0,
  position: position,
  cursor: 5,
  lastReadSeq: 0,
  mentionedSeq: mentioned,
  slowModeSeconds: 0,
  joinMuted: false,
  isPersonalSpace: false,
  privateUnder: under,
);

final _channels = [
  _text('help'),
  _text('quiet ticket', under: 'help'),
  _text('waiting ticket', under: 'help', mentioned: 5),
  _text('random', position: 1),
];

Future<void> _pumpRail(
  WidgetTester tester, {
  required bool canManage,
  List<Channel>? channels,
  String? selectedId,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        mockApiOverride((_) async => http.Response('', 404)),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: ChannelCategorySections(
                  channels: channels ?? _channels,
                  categories: const [],
                  selectedId: selectedId,
                  canManage: canManage,
                  onReorder: (_) {},
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  for (final canManage in [false, true]) {
    testWidgets('only a private thread that waits is a row, its reader '
        '${canManage ? 'managing' : 'not managing'} channels', (tester) async {
      await _pumpRail(tester, canManage: canManage);

      expect(find.text('help'), findsOneWidget);
      expect(find.text('random'), findsOneWidget);
      expect(find.text('quiet ticket'), findsNothing);
      final (row, parent) = (
        tester.getTopLeft(find.text('waiting ticket')),
        tester.getTopLeft(find.text('help')),
      );
      expect(row.dx - parent.dx, kRailRowInset);
      expect(row.dy, greaterThan(parent.dy));
      expect(row.dy, lessThan(tester.getTopLeft(find.text('random')).dy));
    });
  }

  testWidgets('the open one is a row', (tester) async {
    await _pumpRail(tester, canManage: true, selectedId: 'quiet ticket');
    expect(find.text('quiet ticket'), findsOneWidget);
  });

  testWidgets('one whose channel is not listed keeps its row', (tester) async {
    await _pumpRail(
      tester,
      canManage: false,
      channels: [_text('stray', under: 'unknown')],
    );
    expect(find.text('stray'), findsOneWidget);
  });

  test('next and previous channel stop at those the rail shows', () {
    List<String> ids({bool Function(Channel)? shows}) => [
      for (final c in orderedChannels(_channels, const [], showsThread: shows))
        c.id,
    ];
    expect(ids(), ['help', 'random']);
    expect(ids(shows: (thread) => thread.id == 'waiting ticket'), [
      'help',
      'waiting ticket',
      'random',
    ]);
  });

  test('a step up or down goes past the threads of a neighbour', () {
    final sections = [(null, channelsByCategory(_channels)[null]!)];
    List<String>? order(String id, int delta) => groupsAfterStep(
      sections,
      id,
      delta,
    )?.single.channelIds.where((id) => !id.endsWith('ticket')).toList();
    expect(order('help', 1), ['random', 'help']);
    expect(order('random', -1), ['random', 'help']);
    expect(order('help', -1), isNull);
    expect(order('random', 1), isNull);
  });
}
