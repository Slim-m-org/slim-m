// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Reduced motion and screen readers hand [TranscriptScrollTracker] a zero
/// duration, which a scroll animation cannot run.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/screens/channel_transcript_scroll.dart';

void main() {
  testWidgets('scrolling to the latest with no motion gets there', (
    tester,
  ) async {
    final tracker = TranscriptScrollTracker(markRead: (_, _, _) {});
    addTearDown(tracker.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ListView(
          reverse: true,
          controller: tracker.controller,
          children: [for (var i = 0; i < 80; i++) Text('row $i')],
        ),
      ),
    );
    tracker.controller.jumpTo(600);
    await tester.pump();

    tracker.scrollToLatest(duration: Duration.zero);
    tester.binding.scheduleFrame();
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(tracker.controller.offset, 0);
  });
}
