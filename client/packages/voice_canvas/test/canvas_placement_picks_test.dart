// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A reply takes the selection only from nothing, from what was there when it was asked for, or from another reply.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_voice_canvas/src/canvas_placement_picks.dart';

void main() {
  late ValueNotifier<String?> selected;
  late ValueNotifier<Set<String>> group;
  late PlacementPicks picks;
  setUp(() {
    selected = ValueNotifier<String?>('before');
    group = ValueNotifier(const {});
    picks = PlacementPicks(selected, group);
  });

  test('a reply replaces what was selected when it was asked for', () {
    picks.requested('new');
    expect(picks.take('new'), isTrue);
    expect(selected.value, 'new');
  });

  test('a reply leaves a pick made since', () {
    picks.requested('new');
    selected.value = 'picked';
    picks.requested('new');
    expect(picks.take('new'), isFalse);
    expect(selected.value, 'picked');
  });

  test('a reply leaves a group picked since', () {
    picks.requested('new');
    selected.value = null;
    group.value = {'a', 'b'};
    expect(picks.take('new'), isFalse);
    expect(selected.value, isNull);
    expect(group.value, {'a', 'b'});
  });

  test('a reply replaces the group there was when it was asked for', () {
    selected.value = null;
    group.value = {'a', 'b'};
    picks.requested('new');
    expect(picks.take('new'), isTrue);
    expect(selected.value, 'new');
  });

  test('of two quick placements the second still takes over', () {
    picks
      ..requested('one')
      ..requested('two');
    expect(picks.take('one'), isTrue);
    expect(picks.take('two'), isTrue);
    expect(selected.value, 'two');
  });
}
