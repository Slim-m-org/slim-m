// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The task sheets fit a small phone with the keyboard up and large text, and
/// Escape closes each of them.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/composer/widgets/poll_composer_sheet.dart';
import 'package:slimm_app/src/features/members/widgets/edit_display_name_sheet.dart';
import 'package:slimm_app/src/features/members/widgets/report_dialog.dart';
import 'package:slimm_app/src/features/voice/widgets/call_note_sheet.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';

final _sheets = <String, void Function(BuildContext)>{
  'report': (c) =>
      unawaited(promptReportReason(c, subjectLabel: 'this message')),
  'poll': (c) => unawaited(showPollComposerSheet(c, 'c1')),
  'call note': (c) => unawaited(showCallNoteSheet(c)),
  'display name': (c) => unawaited(showEditDisplayNameSheet(c, 'Ada')),
};

final _sheetTitle = find.byWidgetPredicate(
  (w) => w is AppSheetHeader && w.title.isNotEmpty,
);

void main() {
  for (final MapEntry(key: name, value: open) in _sheets.entries) {
    for (final (size, keyboard, scale) in const [
      (Size(390, 844), 336.0, 2.0),
      (Size(320, 568), 253.0, 1.3),
    ]) {
      testWidgets('$name fits ${size.width} at text scale $scale', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: buildTheme(Brightness.dark, AppTokens.dark),
              home: Scaffold(
                resizeToAvoidBottomInset: false,
                body: Builder(
                  builder: (context) =>
                      AppButton(label: 'Open', onPressed: () => open(context)),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await pumpFrames(tester, frames: 30);
        expect(tester.takeException(), isNull);
        expect(_sheetTitle, findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await pumpFrames(tester, frames: 30);
        expect(_sheetTitle, findsNothing);
      });
    }
  }
}
