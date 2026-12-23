// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A mark that flips back and forth faster than its fade must not end up in the tree twice.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_identity.dart';
import 'package:slimm_app/src/features/modules/widgets/module_scene_busy.dart';
import 'package:slimm_app/src/features/voice/screens/voice_join_preview.dart';
import 'package:slimm_app/src/features/voice/widgets/call_notice.dart';
import 'package:slimm_app/src/features/voice/widgets/call_stage_header.dart';
import 'package:slimm_app/src/features/voice/widgets/stream_control_strip.dart';
import 'package:slimm_app/src/sync/providers/sync_status.dart';
import 'package:slimm_app/src/widgets/space_connection_dot.dart';
import 'package:slimm_design_system/design_system.dart';

import '../features/messages/message_row_harness.dart';

void main() {
  Widget busy(bool on) => SceneBusyIndicator(busy: on, tokens: AppTokens.light);
  Widget header(CallNotice? notice) =>
      CallStageHeader(channelId: null, isDm: true, notice: notice);
  final cases = <String, List<Widget>>{
    'the connection dot': const [
      SpaceConnectionDot(status: SyncStatus.live),
      SpaceConnectionDot(status: SyncStatus.connecting),
      SpaceConnectionDot(status: SyncStatus.offline),
    ],
    'the time of a message': [
      MessageTimeMark(message: message(pending: true)),
      MessageTimeMark(message: message(failed: true)),
      MessageTimeMark(message: message()),
    ],
    'the words under a call that connects': const [
      VoiceConnecting(channelId: null),
      VoiceConnecting(channelId: null, negotiating: true),
    ],
    'the notice over a call': [
      header(null),
      header((id: 'a', child: const Text('a'))),
      header((id: 'b', child: const Text('b'))),
    ],
    'the busy sign of an app': [busy(true), busy(false)],
    'the controls over a stream': const [
      StreamControlStrip(shown: true),
      StreamControlStrip(shown: false),
    ],
  };
  for (final MapEntry(key: name, value: states) in cases.entries) {
    testWidgets('$name flips faster than it fades', (tester) async {
      final (a, b, c) = (states[0], states[1], states.last);
      for (final state in [a, b, a, c, b, a, b, a]) {
        await tester.pumpWidget(harness(Center(child: state)));
        await tester.pump(const Duration(milliseconds: 15));
        expect(tester.takeException(), isNull);
      }
    });
  }
}
