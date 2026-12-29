// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A sheet that takes typed input: its title is a heading for a screen reader,
/// and as a desktop dialog it shows a way out (desktop-vs-mobile.md, "an
/// explicit cancel"), as every sheet built on AppSheetHeader does.
library;

import 'dart:ui' show SemanticsFlag;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/auth/widgets/change_password_sheet.dart';
import 'package:slimm_app/src/features/auth/widgets/keep_trial_sheet.dart';
import 'package:slimm_app/src/features/auth/widgets/reauth_sheet.dart';
import 'package:slimm_app/src/features/members/widgets/edit_display_name_sheet.dart';
import 'package:slimm_app/src/features/members/widgets/report_dialog.dart';
import 'package:slimm_app/src/features/members/widgets/status_editor_sheet.dart';
import 'package:slimm_app/src/widgets/name_sheet.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/fake_api.dart';

final Map<String, Future<void> Function(BuildContext)> _sheets = {
  'the shared name sheet': (context) => showNameSheet(
    context,
    title: 'Rename',
    fieldLabel: 'Name',
    maxChars: 32,
    whatFailed: 'rename',
    onSave: (_, _) async {},
  ),
  'Edit display name': (context) => showEditDisplayNameSheet(context, 'Ada'),
  'Set status': (context) => showStatusEditorSheet(context, ''),
  'Confirm your password': (context) => showReauthSheet(
    context,
    title: 'Confirm',
    description: 'Type your password.',
    submitLabel: 'Go on',
    onSubmit: (_, _) async => null,
    askForCode: false,
  ),
  'Change password': (context) => showChangePasswordSheet(
    context,
    askForCode: false,
    onSubmit: (_, _, _) async => null,
  ),
  'Keep a trial account': (context) =>
      showKeepTrialSheet(context, onSubmit: (_) async => null),
  'Report a message': (context) =>
      promptReportReason(context, subjectLabel: 'this message'),
};

Future<void> _open(
  WidgetTester tester,
  Future<void> Function(BuildContext) show,
) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [mockApiOverride((_) async => throw StateError('no request'))],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: Builder(
            builder: (context) =>
                AppButton(label: 'Open', onPressed: () => show(context)),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  for (final MapEntry(key: name, value: show) in _sheets.entries) {
    testWidgets('$name has a heading', (tester) async {
      final semantics = tester.ensureSemantics();
      await _open(tester, show);
      expect(find.semantics.byFlag(SemanticsFlag.isHeader), findsOne);
      semantics.dispose();
    });

    testWidgets('$name shows a way out on a desktop', (tester) async {
      await _open(tester, show);
      final outs = [
        for (final words in ['Close', 'Cancel'])
          ...find.bySemanticsLabel(words).evaluate(),
      ];
      expect(outs, isNotEmpty);
    });
  }
}
