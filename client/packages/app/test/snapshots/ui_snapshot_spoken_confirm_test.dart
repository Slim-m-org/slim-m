// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The spoken kick and timeout card (decision 0113) at the four sizes that
/// take different branches, in both themes, at 100% and 200% text, with one
/// person, five people with long names, and a failed press. PNGs are written
/// only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/spoken_confirm.dart';
import 'package:slimm_app/src/features/voice/widgets/spoken_confirm_prompt.dart';

import '../support/mid_flight_capture.dart';
import '../support/spoken_confirm_rig.dart';
import '../ui_snapshot_support.dart';

const _sizes = {
  '1280x800': Size(1280, 800),
  '640x360': Size(640, 360),
  '390x844': Size(390, 844),
  '360x640': Size(360, 640),
};

const _long = [
  ('u1', 'Bartholomew Maximilian Featherstonehaugh-Cholmondeley', 'bart'),
  ('u2', 'Ada', 'ada_lovelace_the_first_programmer_of_all'),
  ('u3', 'Aida', 'aida'),
  ('u4', 'Ida Wells', 'ida'),
  ('u5', 'A', 'a'),
];

void main() {
  setUpAll(loadRealFonts);

  for (final MapEntry(key: sizeName, value: size) in _sizes.entries) {
    for (final brightness in Brightness.values) {
      for (final scale in [1.0, 2.0]) {
        final suffix = '$sizeName-${brightness.name}-${(scale * 100).round()}';

        spokenTest('spoken-confirm-one-$suffix', (tester) async {
          final name = 'spoken-confirm-one-$suffix';
          final rig = await pumpSpokenCard(
            tester,
            size: size,
            brightness: brightness,
            textScale: scale,
            boundary: snapshotBoundary,
          );
          rig.send(spokenFrame());
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          await expectSettled(tester, name);
          await writeSnapshot(tester, name);
          expect(tester.takeException(), isNull);
        });

        spokenTest('spoken-confirm-five-$suffix', (tester) async {
          final name = 'spoken-confirm-five-$suffix';
          final rig = await pumpSpokenCard(
            tester,
            size: size,
            brightness: brightness,
            textScale: scale,
            boundary: snapshotBoundary,
            profiles: {'u3': spokenProfile('u3', timedOutUntil: 4102444800000)},
          );
          rig.send(
            spokenFrame(
              action: api.VoiceCommandAction.timeOut,
              heard: 'aida',
              people: _long,
              more: true,
              was: 'Aida',
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
          rig.container.read(spokenConfirmProvider.notifier).choose('u1');
          await tester.pump(const Duration(milliseconds: 400));
          await expectSettled(tester, name);
          await writeSnapshot(tester, name);
          expect(tester.takeException(), isNull);
          final action = tester.getRect(
            find.byKey(SpokenConfirmPrompt.actionKey),
          );
          final cancel = tester.getRect(
            find.byKey(SpokenConfirmPrompt.cancelKey),
          );
          final view = Offset.zero & size;
          expect(view.contains(action.bottomRight), isTrue, reason: 'action');
          expect(view.contains(cancel.bottomLeft), isTrue, reason: 'cancel');
        });

        spokenTest('spoken-confirm-error-$suffix', (tester) async {
          final name = 'spoken-confirm-error-$suffix';
          final rig = await pumpSpokenCard(
            tester,
            size: size,
            brightness: brightness,
            textScale: scale,
            boundary: snapshotBoundary,
            fail: true,
          );
          rig.send(spokenFrame());
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
          await tester.tap(find.text('Ada Lovelace'));
          await tester.pump();
          await tester.tap(find.byKey(SpokenConfirmPrompt.actionKey));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.text('Try again'), findsOneWidget);
          await expectSettled(tester, name);
          await writeSnapshot(tester, name);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
