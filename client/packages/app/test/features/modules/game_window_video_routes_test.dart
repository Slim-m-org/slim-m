// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The full screen video routes are opaque pages over the app, so a game window
/// floating above them must step aside, as it does for a sheet.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_video_fullscreen.dart';
import 'package:slimm_app/src/features/video/widgets/desktop_video_fullscreen.dart';
import 'package:slimm_app/src/features/video/widgets/video_fullscreen.dart';

import '../video/fake_video_player.dart';
import 'web_app_harness.dart';

Future<WebAppRig> _small(WidgetTester tester) async {
  final rig = WebAppRig();
  await rig.pump(tester);
  await rig.openPage(tester);
  await tester.tap(find.text('Back to chat'));
  await settle(tester);
  return rig;
}

BuildContext _root(WebAppRig rig) =>
    rig.router.routerDelegate.navigatorKey.currentContext!;

void main() {
  webAppTest(
    'the phone player full screen hides the window and shows it again',
    (tester) async {
      final rig = await _small(tester);
      final route = VideoFullscreenRoute()
        ..show(_root(rig), const SizedBox.expand(), () {});
      await settle(tester);
      expect(rig.host.calls.last, 'visible false');
      route.hide();
      await settle(tester);
      await settle(tester);
      expect(rig.host.calls.last, 'visible true');
    },
  );

  webAppTest('the desktop player full screen hides the window', (tester) async {
    final rig = await _small(tester);
    unawaited(showDesktopVideoFullscreen(_root(rig), FakeVideoPlayer()));
    await settle(tester);
    expect(rig.host.calls.last, 'visible false');
    Navigator.of(_root(rig), rootNavigator: true).pop();
    await settle(tester);
    await settle(tester);
    expect(rig.host.calls.last, 'visible true');
  });

  group('with a real player', () {
    late Player player;

    setUpAll(() {
      MediaKit.ensureInitialized();
      player = Player();
    });

    webAppTest('the attachment full screen hides the window', (tester) async {
      final rig = await _small(tester);
      unawaited(
        showFullscreenAttachmentVideo(
          _root(rig),
          player: player,
          controller: VideoController(player),
          filename: 'clip.mp4',
        ),
      );
      await settle(tester);
      expect(rig.host.calls.last, 'visible false');
      Navigator.of(_root(rig), rootNavigator: true).pop();
      await settle(tester);
      expect(rig.host.calls.last, 'visible true');
    });
  });
}
