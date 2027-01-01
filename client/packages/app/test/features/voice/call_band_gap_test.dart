// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call's info line sits as close under the top bar as over the stage, and
/// a notice too tall for its row hangs over the stage without moving it.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/widgets/call_stage_layout.dart';
import 'package:slimm_app/src/features/voice/widgets/call_tile_badges.dart';
import 'package:slimm_app/src/widgets/status_pill.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/auto_watch_prefs.dart';
import '../../support/call_header_fixture.dart';
import '../../ui_snapshot_support.dart';

final _members = [callProfile('me', 'Me'), callProfile('alice', 'Alice')];
final _facts = find.textContaining('2 in call');
final _stage = find.byKey(callStageKey);
final _pill = find.byKey(StatusPill.surfaceKey);
const _person = ValueKey('person:alice');

/// Muted, so each tile wears its microphone mark.
final _both = [_muted(callMe), _muted(callAlice)];

VoiceParticipant _muted(VoiceParticipant p) => VoiceParticipant(
  identity: p.identity,
  name: p.name,
  isLocal: p.isLocal,
  isSpeaking: false,
  isMuted: true,
  isScreenSharing: false,
);

VoiceParticipant _sharing(VoiceParticipant p) => VoiceParticipant(
  identity: p.identity,
  name: p.name,
  isLocal: p.isLocal,
  isSpeaking: false,
  isMuted: false,
  isScreenSharing: true,
);

Future<CallFixture> _call(
  WidgetTester tester,
  double width, {
  double textScale = 1,
  bool sharing = false,
  AppPointerKind pointer = AppPointerKind.mouse,
  String theme = 'light',
  double height = 844,
}) async {
  final call = await joinCall(
    tester,
    width: width,
    height: height,
    members: _members,
    online: {'alice'},
    pointer: pointer,
    textScale: textScale,
    dark: theme == 'dark',
  );
  await call.emit(sharing ? [callMe, _sharing(callAlice)] : _both);
  return call;
}

Future<void> _micFails(WidgetTester tester, CallFixture call) async {
  call.session.micFailure = MicFailureReason.stalled;
  call.session.micFailureChanges.add(call.session.micFailure);
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

({double above, double below}) _gaps(WidgetTester tester) {
  final facts = tester.getRect(_facts);
  return (above: facts.top, below: tester.getRect(_stage).top - facts.bottom);
}

void main() {
  setUpAll(loadRealFonts);
  setUp(autoWatchPrefs);

  for (final (width, pointer, limit) in const [
    (390.0, AppPointerKind.touch, AppSpacing.s20),
    (530.0, AppPointerKind.mouse, AppSpacing.s16),
    (1280.0, AppPointerKind.mouse, AppSpacing.s16),
  ]) {
    testWidgets('the info line sits close under the bar at $width', (
      tester,
    ) async {
      final call = await _call(tester, width, pointer: pointer);
      final gaps = _gaps(tester);
      debugPrint('gaps at $width: $gaps');
      expect(gaps.above, lessThanOrEqualTo(limit));
      expect(gaps.above, closeTo(gaps.below, 1));
      await call.leave();
    });
  }

  for (final (width, pointer) in const [
    (390.0, AppPointerKind.touch),
    (1280.0, AppPointerKind.mouse),
  ]) {
    testWidgets('a notice at $width leaves the microphone marks whole', (
      tester,
    ) async {
      final call = await _call(tester, width, pointer: pointer, height: 640);
      await _micFails(tester, call);
      final pill = tester.getRect(_pill);
      expect(pill.bottom, greaterThan(tester.getRect(_stage).top));
      final marks = find.descendant(
        of: _stage,
        matching: find.byKey(mutedBadgeKey),
      );
      expect(marks, findsNWidgets(2));
      for (final mark in [marks.first, marks.last]) {
        final badge = tester.getRect(mark).inflate(5);
        expect(badge.overlaps(pill), isFalse, reason: '$badge under $pill');
      }
      await call.leave();
    });
  }

  for (final (width, scale) in const [(360.0, 1.0), (530.0, 2.0)]) {
    testWidgets('a tall notice at $width x$scale moves no tile and closes', (
      tester,
    ) async {
      final call = await _call(tester, width, textScale: scale);
      final stage = tester.getRect(_stage);
      final tile = tester.getRect(find.byKey(_person));
      await _micFails(tester, call);
      expect(tester.getRect(_stage), stage);
      expect(tester.getRect(find.byKey(_person)), tile);

      final pill = tester.getRect(_pill);
      expect(pill.top, greaterThanOrEqualTo(0));
      expect(pill.bottom, greaterThan(stage.top), reason: 'it hangs');
      expect(pill.height, greaterThan(60), reason: 'three lines');
      await writeSnapshot(tester, 'call-band-notice-${width.toInt()}');

      // The close button's lower edge is over the stage, and takes the press there.
      final close = tester.getRect(find.byKey(StatusPill.dismissKey));
      expect(close.bottom, greaterThan(stage.top));
      await tester.tapAt(close.bottomCenter - const Offset(0, 2));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(_pill, findsNothing);
      await call.leave();
    });

    testWidgets('a notice at $width x$scale covers no share control', (
      tester,
    ) async {
      // Short, so the share reaches the top of the stage instead of sitting centred under the notice.
      final call = await _call(
        tester,
        width,
        textScale: scale,
        sharing: true,
        height: 420,
      );
      await _micFails(tester, call);
      await tester.pump(const Duration(milliseconds: 500));
      // The upper share: two of them stack in a narrow pane.
      final tile = tester.getRect(find.byKey(const ValueKey('share:alice')));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tile.bottomCenter);
      await mouse.moveTo(tile.bottomCenter - const Offset(0, 24));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      final pill = tester.getRect(_pill);
      expect(pill.bottom, greaterThan(tile.top), reason: 'it reaches the tile');
      final options = find.byTooltip('Stream options').hitTestable();
      await writeSnapshot(tester, 'call-band-share-${width.toInt()}');
      expect(options, findsOneWidget);
      expect(tester.getRect(options).top, greaterThanOrEqualTo(pill.bottom));
      await mouse.removePointer();
      await call.leave();
    });
  }
}
