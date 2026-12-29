// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// On a small tile with large text the name keeps clear of the badges above it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/widgets/call_participant_tiles.dart';
import 'package:slimm_app/src/features/voice/widgets/call_tile_badges.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../ui_snapshot_support.dart';

const _name = 'Charlotte Featherstonehaugh';

Future<void> _pump(
  WidgetTester tester, {
  required Size size,
  required double scale,
  required bool sharing,
}) => tester.pumpWidget(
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
                isDeafened: true,
                isLocal: false,
                isScreenSharing: sharing,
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

void main() {
  setUpAll(loadRealFonts);

  for (final size in const [
    // A tile of a call of six on a phone held sideways.
    Size(116, 72),
    Size(144, 72),
    Size(144, 90),
    Size(160, 100),
    Size(200, 90),
    Size(320, 72),
  ]) {
    for (final sharing in const [false, true]) {
      testWidgets(
        'the name is clear of the badges at $size, sharing $sharing',
        (tester) async {
          await _pump(tester, size: size, scale: 2, sharing: sharing);
          final line = tester.getRect(find.text(_name));
          // The top fifth of a line holds no letters.
          final name = Rect.fromLTRB(
            line.left,
            line.top + line.height / 5,
            line.right,
            line.bottom,
          );
          expect(line.width, greaterThan(40), reason: 'some name still shows');
          for (final key in [
            deafenedBadgeKey,
            mutedBadgeKey,
            if (sharing) sharingBadgeKey,
          ]) {
            // The glyph sits in the middle of its 22 px circle.
            final badge = tester.getRect(find.byKey(key)).inflate(5);
            expect(name.overlaps(badge), isFalse, reason: '$key over $name');
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('at the usual text size the name keeps the whole width', (
    tester,
  ) async {
    await _pump(tester, size: const Size(144, 90), scale: 1, sharing: false);
    expect(tester.getRect(find.text(_name)).width, 144 - 2 * AppSpacing.s8);
  });
}
