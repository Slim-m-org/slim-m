// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every state of a move from Slack on a phone and a desktop window, light and
/// dark. The overflow assertion runs everywhere; the PNGs are written only
/// under SLIMM_UI_SNAPSHOTS=1.
library;

import 'dart:ui' show Brightness, Size;

import 'package:flutter_test/flutter_test.dart';

import '../features/move_server/move_server_harness.dart';
import '../ui_snapshot_support.dart';

const _viewports = {'phone': Size(390, 1500), 'desktop': Size(900, 1300)};

const _report = {
  'channels': 12,
  'messages': 48210,
  'people': 34,
  'seconds': 95,
  'differences': [
    {'kind': 'slack_files_gone', 'subject': 's', 'detail': 'd', 'count': 26},
    {'kind': 'slack_direct', 'subject': 's', 'detail': 'd', 'count': 4},
    {'kind': 'slack_system', 'subject': 's', 'detail': 'd', 'count': 310},
  ],
};

typedef _State = ({String? tap, void Function(MoveWorld world) arrange});

final Map<String, _State> _states = {
  'question': (tap: null, arrange: (_) {}),
  'begin': (tap: 'Import from Slack', arrange: (_) {}),
  'sending': (
    tap: null,
    arrange: (world) =>
        world.import = slackJson('waiting', export: exportJson(received: 62)),
  ),
  'reading': (
    tap: null,
    arrange: (world) => world.import = slackJson(
      'waiting',
      export: exportJson(received: 100, read: 0.4),
    ),
  ),
  'preview': (
    tap: null,
    arrange: (world) => world.import = slackJson(
      'ready',
      export: exportJson(
        received: 100,
        read: 1,
        preview: {...previewJson, 'direct': 4},
      ),
    ),
  ),
  'running': (
    tap: null,
    arrange: (world) => world.import = slackJson('running'),
  ),
  'done': (
    tap: null,
    arrange: (world) {
      world.import = slackJson('done', more: {'report': _report});
      world.copied = {...copiedJson(), 'origin': 'slack'};
    },
  ),
};

void main() {
  setUpAll(loadRealFonts);

  for (final MapEntry(key: name, value: state) in _states.entries) {
    for (final MapEntry(key: viewport, value: size) in _viewports.entries) {
      for (final brightness in Brightness.values) {
        testWidgets('$name, $viewport, ${brightness.name}', (tester) async {
          await pumpMoveServer(tester, size: size, brightness: brightness, (
            world,
          ) {
            world
              ..capabilities = const ['slack_import']
              ..channels = slackChannelsJson;
            state.arrange(world);
          });
          if (state.tap case final label?) {
            await tester.tap(find.bySemanticsLabel(label));
            await settle(tester);
          }
          expect(tester.takeException(), isNull);
          await writeSnapshot(
            tester,
            'move_slack_${name}_${viewport}_${brightness.name}',
          );
        });
      }
    }
  }
}
