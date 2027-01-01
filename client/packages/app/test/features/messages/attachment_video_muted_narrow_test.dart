// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A muted video in a narrow frame on a phone says that it is muted and can be
/// unmuted where it is.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/messages/providers/video_volume.dart';
import 'package:slimm_design_system/design_system.dart';

import 'attachment_video_rig.dart';

Finder _button(String label) => find.byWidgetPredicate(
  (w) => w is AppIconButton && w.semanticLabel == label,
);

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

void main() {
  setUpAll(MediaKit.ensureInitialized);

  for (final (name, window, sent) in const [
    ('upright phone, size not sent', Size(390, 844), false),
    ('phone on its side, size sent', Size(844, 390), true),
  ]) {
    testWidgets(name, (tester) async {
      SharedPreferences.setMockInitialValues({videoMutedKey: true});
      tester.view.physicalSize = window;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final rig = VideoRig(controls: true);
      await tester.pumpWidget(
        // A phone on its side is as wide as a small window, and still touch.
        AppTouchTargets(
          enabled: true,
          child: videoTranscript(
            rig,
            controller: controller,
            count: 14,
            videos: {
              'm12': [
                videoOf(
                  'clip',
                  width: sent ? 1080 : null,
                  height: sent ? 1920 : null,
                ),
              ],
            },
          ),
        ),
      );
      await _frames(tester);
      rig.players.single.reportSize(1080, 1920);
      await _frames(tester);

      final frame = tester.getRect(find.byKey(VideoRig.picture));
      expect(frame.width, lessThan(132));
      expect(rig.players.single.state.volume, 0);
      expect(_button('Unmute'), findsOneWidget);
      final speaker = tester.getRect(_button('Unmute'));
      expect(speaker.size, const Size(44, 44));
      expect(frame.expandToInclude(speaker), frame);

      await tester.tap(_button('Unmute'));
      await _frames(tester);

      expect(rig.players.single.state.volume, 100);
      expect(_button('Full screen'), findsOneWidget);
    });
  }
}
