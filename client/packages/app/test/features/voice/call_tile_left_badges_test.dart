// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An enlarged name also keeps clear of the marks in the left corner.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/widgets/call_participant_tiles.dart';
import 'package:slimm_app/src/features/voice/widgets/call_tile_badges.dart'
    show hearsBadgeKey, mutedBadgeKey;
import 'package:slimm_app/src/features/voice/widgets/raised_hand_pill.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../ui_snapshot_support.dart';

const _name = 'Charlotte Featherstonehaugh';

void main() {
  setUpAll(loadRealFonts);

  for (final scale in const [1.3, 2.0, 2.5]) {
    for (final size in const [
      Size(116, 72),
      Size(144, 72),
      Size(144, 90),
      Size(160, 100),
      Size(200, 90),
      Size(320, 72),
    ]) {
      for (final (what, hand, poor, key) in [
        ('raised hand', true, false, raisedHandPillKey as Key),
        ('poor connection', false, true, poorConnectionBadgeKey as Key),
      ]) {
        testWidgets('$what is clear of the name at $size, text $scale', (
          tester,
        ) async {
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                theme: buildTheme(Brightness.light, AppTokens.light),
                home: MediaQuery(
                  data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                  child: Scaffold(
                    body: Align(
                      alignment: Alignment.topLeft,
                      child: CallParticipantTile(
                        participant: VoiceParticipant(
                          identity: 'user-c',
                          name: _name,
                          isSpeaking: false,
                          isMuted: true,
                          isDeafened: false,
                          isLocal: false,
                          isScreenSharing: false,
                          handRaisedAt: hand ? 1 : null,
                        ),
                        poorConnection: poor,
                        width: size.width,
                        height: size.height,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          if (find.text(_name).evaluate().isEmpty) return;
          final line = tester.getRect(find.text(_name));
          final name = Rect.fromLTRB(
            line.left,
            line.top + line.height / 5,
            line.right,
            line.bottom,
          );
          final mark = tester.getRect(find.byKey(key));
          final badge = poor ? mark.inflate(5) : mark;
          expect(name.overlaps(badge), isFalse, reason: '$badge over $name');
        });
      }
    }
  }

  for (final scale in const [1.0, 2.0]) {
    for (final deafened in const [false, true]) {
      for (final (hand, poor) in const [
        (true, false),
        (false, true),
        (true, true),
      ]) {
        testWidgets('a small bot tile keeps its left marks apart, text $scale, '
            'deafened $deafened, hand $hand, poor $poor', (tester) async {
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                theme: buildTheme(Brightness.light, AppTokens.light),
                home: MediaQuery(
                  data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                  child: Scaffold(
                    body: Align(
                      alignment: Alignment.topLeft,
                      child: CallParticipantTile(
                        participant: VoiceParticipant(
                          identity: 'user-b',
                          name: _name,
                          isSpeaking: false,
                          isMuted: true,
                          isDeafened: deafened,
                          isLocal: false,
                          isScreenSharing: false,
                          handRaisedAt: hand ? 1 : null,
                        ),
                        isBot: true,
                        poorConnection: poor,
                        width: 116,
                        height: 72,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          // A badge is a 22 px circle around a 12 px glyph.
          Rect circle(Key key) => tester.getRect(find.byKey(key)).inflate(5);
          final marks = [
            circle(deafened ? deafenedBadgeKey : hearsBadgeKey),
            if (hand) tester.getRect(find.byKey(raisedHandPillKey)),
            if (poor) circle(poorConnectionBadgeKey),
            circle(mutedBadgeKey),
          ];
          for (var i = 0; i < marks.length; i++) {
            expect(marks[i].left, greaterThanOrEqualTo(0));
            expect(marks[i].right, lessThanOrEqualTo(116));
            for (var j = i + 1; j < marks.length; j++) {
              expect(
                marks[i].overlaps(marks[j]),
                isFalse,
                reason: '${marks[i]} over ${marks[j]}',
              );
            }
          }
          if (find.text(_name).evaluate().isNotEmpty) {
            final line = tester.getRect(find.text(_name));
            final name = Rect.fromLTRB(
              line.left,
              line.top + line.height / 5,
              line.right,
              line.bottom,
            );
            for (final mark in marks) {
              expect(name.overlaps(mark), isFalse, reason: '$mark over $name');
            }
          }
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  for (final size in const [Size(116, 72), Size(144, 90), Size(200, 90)]) {
    testWidgets('a name over a camera keeps some letters at $size', (
      tester,
    ) async {
      final tracker = FirstFrameTracker()..markFirstFrame();
      addTearDown(tracker.dispose);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTheme(Brightness.light, AppTokens.light),
            home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2)),
              child: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: CallParticipantTile(
                    participant: const VoiceParticipant(
                      identity: 'user-c',
                      name: _name,
                      isSpeaking: false,
                      isMuted: true,
                      isDeafened: true,
                      isLocal: false,
                      isScreenSharing: true,
                      isCameraOn: true,
                    ),
                    cameraView: CameraFrameReporter(
                      tracker: tracker,
                      child: const SizedBox.expand(),
                    ),
                    width: size.width,
                    height: size.height,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(tester.getRect(find.text(_name)).width, greaterThan(40));
    });
  }
}
