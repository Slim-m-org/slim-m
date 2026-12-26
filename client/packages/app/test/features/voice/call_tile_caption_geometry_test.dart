// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A tile's state caption never paints over its avatar, at any height the stage produces.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/voice/providers/video_pause.dart';
import 'package:slimm_app/src/features/voice/widgets/call_participant_tiles.dart';
import 'package:slimm_app/src/features/voice/widgets/call_tile_badges.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

const _ada = VoiceParticipant(
  identity: 'u-ada',
  name: 'Ada',
  isSpeaking: false,
  isMuted: false,
  isLocal: false,
  isScreenSharing: false,
  isCameraOn: true,
);

Widget _tile(
  double width,
  double height,
  VoiceParticipant p, {
  void Function(BuildContext)? onTap,
}) => ProviderScope(
  overrides: [
    userProfileProvider('u-ada').overrideWith((ref) async => null),
    localPreviewPausedProvider.overrideWithValue(false),
  ],
  child: MaterialApp(
    theme: buildTheme(Brightness.dark, AppTokens.dark),
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: CallParticipantTile(
          participant: p,
          width: width,
          height: height,
          onTap: onTap,
          cameraView: const SizedBox.expand(),
        ),
      ),
    ),
  ),
);

void main() {
  for (final height in [72.0, 80.0, 96.0, 110.0, 130.0, 160.0, 200.0]) {
    testWidgets('the camera caption clears the avatar in a ${height}dp tile', (
      tester,
    ) async {
      await tester.pumpWidget(_tile(170, height, _ada));
      await tester.pump();
      final caption = tester.getRect(find.byKey(cameraStartingKey));
      final avatar = tester.getRect(find.byKey(callTileAvatarKey));
      final tile = Rect.fromLTWH(0, 0, 170, height);
      expect(caption.overlaps(avatar), isFalse, reason: '$caption vs $avatar');
      expect(tile.inflate(0.5).contains(caption.topLeft), isTrue);
      expect(tile.inflate(0.5).contains(caption.bottomRight), isTrue);
      expect(tile.inflate(0.5).contains(avatar.topLeft), isTrue);
      expect(tile.inflate(0.5).contains(avatar.bottomRight), isTrue);
    });
  }

  for (final height in [96.0, 110.0, 130.0, 160.0, 200.0]) {
    testWidgets('at 200 percent nothing overlaps in a ${height}dp tile', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      await tester.pumpWidget(_tile(170, height, _ada));
      await tester.pump();
      final tile = Rect.fromLTWH(0, 0, 170, height).inflate(0.5);
      final avatar = find.byKey(callTileAvatarKey);
      final parts = [
        tester.getRect(find.byKey(cameraStartingKey)),
        tester.getRect(find.text('Ada')),
        if (avatar.evaluate().isNotEmpty) tester.getRect(avatar),
      ];
      for (final (i, a) in parts.indexed) {
        expect(tile.contains(a.topLeft), isTrue, reason: '$a');
        expect(tile.contains(a.bottomRight), isTrue, reason: '$a');
        for (final b in parts.skip(i + 1)) {
          final shared = a.intersect(b);
          expect(
            shared.width > 0.5 && shared.height > 0.5,
            isFalse,
            reason: '$a vs $b',
          );
        }
      }
    });
  }

  testWidgets('a tile too short for large text drops the words whole', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    const muted = VoiceParticipant(
      identity: 'u-ada',
      name: 'Ada',
      isSpeaking: false,
      isMuted: true,
      isLocal: false,
      isScreenSharing: false,
      isCameraOn: true,
    );
    var opened = 0;
    await tester.pumpWidget(_tile(64, 36, muted, onTap: (_) => opened++));
    await tester.pump();
    expect(find.text('Ada'), findsNothing);
    expect(find.byKey(cameraStartingKey), findsNothing);
    final avatar = tester.getRect(find.byKey(callTileAvatarKey));
    final badge = tester.getRect(find.byKey(mutedBadgeKey));
    expect(avatar.top, greaterThanOrEqualTo(0));
    expect(avatar.bottom, lessThanOrEqualTo(36));
    expect(avatar.right, lessThanOrEqualTo(badge.left));
    // The name is off the tile, so a screen reader and the profile a tap opens must still give it.
    expect(find.bySemanticsLabel('Ada, muted'), findsOneWidget);
    await tester.tapAt(avatar.center);
    expect(opened, 1);
  });

  testWidgets('at 100 percent a short tile keeps its face and its caption', (
    tester,
  ) async {
    await tester.pumpWidget(_tile(70, 56, _ada));
    await tester.pump();
    final avatar = tester.getRect(find.byKey(callTileAvatarKey));
    expect(avatar, const Rect.fromLTRB(19, 0, 51, 20));
    expect(tester.getRect(find.byKey(cameraStartingKey)).width, 15);
  });
}
