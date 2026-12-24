// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which direct messages the rail lists and in what order.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/providers/dm_list.dart';
import 'package:slimm_app/src/features/palette/widgets/command_palette_items.dart';
import 'package:slimm_data/data.dart';

/// Newest first, as the rail is handed them.
List<String> _ids(int n) => [for (var i = 0; i < n; i++) 'd$i'];

List<String> _select(
  int n, {
  Iterable<int> unread = const [],
  Iterable<int> pinned = const [],
}) {
  final chosen = selectRailDms(
    _ids(n),
    unread: {for (final i in unread) 'd$i'},
    pinned: {for (final i in pinned) 'd$i'},
  );
  return [
    for (final id in _ids(n))
      if (chosen.contains(id)) id,
  ];
}

Channel _dm(String id, int createdAt) => Channel(
  id: id,
  name: id,
  kind: 'dm',
  createdAt: createdAt,
  position: 0,
  cursor: 0,
  lastReadSeq: 0,
  mentionedSeq: 0,
  slowModeSeconds: 0,
  joinMuted: false,
  isPersonalSpace: false,
);

void main() {
  test('eight or fewer are all listed', () {
    expect(_select(8), _ids(8));
  });

  test('past eight the newest eight stand in', () {
    expect(_select(30), _ids(8));
  });

  test('an old unread one takes a place from the read ones', () {
    expect(_select(30, unread: [25]), [..._ids(7), 'd25']);
  });

  test('unread ones stop at twelve rows', () {
    final rows = _select(100, unread: [for (var i = 20; i < 60; i++) i]);
    expect(rows, [for (var i = 20; i < 32; i++) 'd$i']);
  });

  test('a pinned one is there whatever its age, on top of the cap', () {
    expect(_select(30, pinned: [29]), [..._ids(7), 'd29']);
    final full = _select(
      100,
      unread: [for (var i = 0; i < 50; i++) i],
      pinned: [99],
    );
    expect(full, [for (var i = 0; i < 11; i++) 'd$i', 'd99']);
  });

  test('order is last activity, else when it was opened', () {
    final sorted = sortDmsByActivity(
      [_dm('old', 1), _dm('quiet', 50), _dm('busy', 2)],
      {'old': 10, 'busy': 90},
    );
    expect([for (final c in sorted) c.id], ['busy', 'quiet', 'old']);
  });

  test('the command palette offers All messages', () {
    expect(
      [for (final item in buildActionItems('all mess', 0)) item.label],
      ['All messages'],
    );
  });

  test('a held order drops what is gone and only adds at the end', () {
    expect(
      heldOrder(
        ['a', 'b', 'c'],
        exists: {'a', 'c', 'n'},
        additions: ['n', 'a'],
      ),
      ['a', 'c', 'n'],
    );
  });
}
