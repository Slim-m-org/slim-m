// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which direct messages the rail lists and in what order.
library;

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/desktop/desktop_window_port.dart';
import 'package:slimm_app/src/features/channels/providers/dm_list.dart';
import 'package:slimm_app/src/features/palette/widgets/command_palette_items.dart';
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_data/data.dart';

/// Newest first, as the rail is handed them.
List<String> _ids(int n) => [for (var i = 0; i < n; i++) 'd$i'];

List<String> _select(
  int n, {
  Iterable<int> unread = const [],
  Iterable<int> pinned = const [],
  int rows = railDmRows,
}) {
  final chosen = selectRailDms(
    _ids(n),
    rows: rows,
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
  test('five or fewer are all listed', () {
    expect(_select(5), _ids(5));
  });

  test('past five the newest five stand in', () {
    expect(_select(30), _ids(5));
  });

  test('a chosen number is what stands in', () {
    expect(_select(30, rows: 10), _ids(10));
    expect(_select(30, rows: 1), _ids(1));
  });

  test('All lists every one', () {
    expect(_select(120, rows: railDmRowsAll), _ids(120));
  });

  test('an old unread one comes on top of the newest five', () {
    expect(_select(30, unread: [25]), [..._ids(5), 'd25']);
    expect(_select(30, unread: [25], rows: 1), ['d0', 'd25']);
  });

  test('unread ones stop at twelve rows', () {
    final rows = _select(100, unread: [for (var i = 20; i < 60; i++) i]);
    expect(rows, [..._ids(5), for (var i = 20; i < 27; i++) 'd$i']);
  });

  test('a number past twelve is the cap on unread ones too', () {
    final rows = _select(
      100,
      unread: [for (var i = 30; i < 90; i++) i],
      rows: 20,
    );
    expect(rows, _ids(20));
  });

  test('a pinned one is there whatever its age, on top of the cap', () {
    expect(_select(30, pinned: [29]), [..._ids(5), 'd29']);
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

  test('the command palette offers the direct messages screen', () {
    expect(
      [for (final item in buildActionItems('direct mess', false)) item.label],
      ['Open direct messages'],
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

  test('coming back to the app on a later day reads the date again', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    var now = DateTime(2026, 3, 29, 23);
    withClock(Clock(() => now), () {
      final events = StreamController<DesktopWindowEventKind>(sync: true);
      addTearDown(events.close);
      final container = ProviderContainer(
        overrides: [
          appLifecycleProvider.overrideWith(
            (ref) => AppLifecycleNotifier(
              mobile: false,
              windowEvents: events.stream,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(dmListTodayProvider, (_, _) {});
      expect(container.read(dmListTodayProvider), DateTime(2026, 3, 29));

      events.add(DesktopWindowEventKind.minimize);
      now = DateTime(2026, 3, 31, 8);
      events.add(DesktopWindowEventKind.focus);
      expect(container.read(dmListTodayProvider), DateTime(2026, 3, 31));
    });
  });
}
