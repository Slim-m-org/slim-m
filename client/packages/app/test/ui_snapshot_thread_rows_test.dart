// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Unread threads under their channels, in the real shell at desktop and phone width.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/unread_threads.dart';

import 'ui_snapshot_support.dart';

api.UnreadThread _thread(
  String id,
  String channel,
  String title, {
  int mentions = 0,
}) => api.UnreadThread(
  id: id,
  parentChannelId: channel,
  parentMessageId: 'm-$id',
  parentContent: title,
  parentAuthorId: null,
  unreadCount: 2,
  mentionCount: mentions,
  firstUnreadMessageId: 'r-$id',
  latestSeq: 3,
  lastReplyAt: 0,
);

final _cases = <String, List<api.UnreadThread>>{
  'one': [_thread('t1', 'c-general', 'Release notes for the next build')],
  'mention': [
    _thread('t1', 'c-general', 'Release notes for the next build', mentions: 3),
  ],
  'many': [
    for (final (i, title) in [
      'Release notes for the next build',
      'Can somebody test the new screen share on a Mac before Friday',
      'Lunch order',
      'Server move',
      'Icons',
      'Voice quality',
      'Backups',
    ].indexed)
      _thread('t$i', 'c-general', title, mentions: i == 1 ? 12 : 0),
  ],
};

void main() {
  setUpAll(loadRealFonts);

  for (final MapEntry(key: name, value: threads) in _cases.entries) {
    for (final (viewport, route) in [
      ('laptop-1280', '/channels/c-general'),
      ('phone-portrait', '/channels'),
    ]) {
      testWidgets('thread-rows-$name-$viewport', (tester) async {
        await renderSurface(
          tester,
          route,
          viewport,
          darkAndLight,
          'thread-rows-$name-$viewport-$darkAndLight',
          overrides: [
            unreadThreadsProvider.overrideWith((ref) async => threads),
          ],
        );
      });
    }
  }
}
