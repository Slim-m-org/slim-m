// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sharer's own share opened full screen shows what viewers draw, and offers no pen on oneself.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/screen_overlay/providers/screen_annotation_feed.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_overlay.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../screen_overlay/overlay_rig.dart';

void main() {
  testWidgets('a viewer note shows on my own share in full screen', (
    tester,
  ) async {
    final rig = OverlayRig(
      source: const ScreenShareSource(id: '7', name: 'Ed', isWindow: true),
    );
    await tester.pump();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: rig.container,
        child: MaterialApp(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: const FullscreenVideoView(
            identity: 'me',
            label: 'Your window',
            kind: FullscreenVideoKind.screenShare,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    // Consent alone would offer the pen: the feed holds this for the sharer too.
    rig.sync.events.add(
      const api.CanvasScreenAnnotation(
        channelId: 'call',
        userId: 'me',
        targetUserId: 'me',
        kind: 'consent',
        points: [],
        ended: false,
        allowed: true,
        aspect: 16 / 9,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(
      rig.container.read(screenAnnotationFeedProvider).consentFor('me'),
      isNotNull,
    );
    expect(find.bySemanticsLabel(RegExp('^Draw on')), findsNothing);
    expect(find.byKey(const Key('fullscreen-marks')), findsOneWidget);
    expect(find.byKey(const Key('fullscreen-annotate')), findsNothing);

    rig.sync.events.add(
      const api.CanvasScreenAnnotation(
        channelId: 'call',
        userId: 'viewer',
        targetUserId: 'me',
        kind: 'note',
        annotationId: 'n1',
        points: [0.4, 0.4],
        text: 'look here',
        color: 'annotation',
        ended: true,
        allowed: false,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('look here'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    rig.container.dispose();
  });
}
