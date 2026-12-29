// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A status typed into the rail's own menu survives the window turning
/// phone-narrow, which rebuilds the channel list the menu hangs on.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/members/providers/status_draft.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_support.dart';

const _typed = 'back at three';

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _settle(tester);
}

Finder _field() => find.descendant(
  of: find.byWidgetPredicate(
    (w) => w is AppInput && w.semanticLabel == 'Status text',
  ),
  matching: find.byWidgetPredicate((w) => w is EditableText && !w.readOnly),
);

String _fieldText(WidgetTester tester) =>
    tester.widget<EditableText>(_field()).controller.text;

void main() {
  setUpAll(loadRealFonts);

  test('a draft is not laid over a status that has since changed', () {
    const draft = (over: 'lunch', text: 'lunch, then');
    expect(statusFieldSeed(draft, 'lunch'), 'lunch, then');
    expect(statusFieldSeed(draft, 'in a meeting'), 'in a meeting');
    expect(statusFieldSeed(null, 'lunch'), 'lunch');
  });

  testWidgets('a typed status is still there after the window goes narrow', (
    tester,
  ) async {
    await renderSurface(
      tester,
      '/channels',
      'desktop',
      'dark',
      'presence-status-resize',
      afterSettle: (tester) async {
        await _tap(tester, find.bySemanticsLabel('Change your status'));
        await tester.enterText(_field(), _typed);
        await _settle(tester);

        tester.view.physicalSize = viewports['phone-portrait']!;
        await _settle(tester);

        await _tap(tester, find.bySemanticsLabel('Change your status'));
        await _tap(tester, find.text('Set a status'));
        expect(_fieldText(tester), _typed);
      },
    );
  });

  testWidgets('closing the menu drops what was typed', (tester) async {
    await renderSurface(
      tester,
      '/channels',
      'desktop',
      'dark',
      'presence-status-closed',
      afterSettle: (tester) async {
        await _tap(tester, find.bySemanticsLabel('Change your status'));
        final saved = _fieldText(tester);
        await tester.enterText(_field(), _typed);
        await _settle(tester);

        await tester.tapAt(const Offset(700, 20));
        await _settle(tester);
        await _tap(tester, find.bySemanticsLabel('Change your status'));

        expect(_fieldText(tester), saved);
      },
    );
  });

  testWidgets('closing the narrow status sheet drops what was typed', (
    tester,
  ) async {
    await renderSurface(
      tester,
      '/channels',
      'phone-portrait',
      'dark',
      'presence-status-sheet-closed',
      afterSettle: (tester) async {
        Future<void> openEditor() async {
          await _tap(tester, find.bySemanticsLabel('Change your status'));
          await _tap(tester, find.text('Set a status'));
        }

        await openEditor();
        final saved = _fieldText(tester);
        await tester.enterText(_field(), _typed);
        await _settle(tester);

        await tester.tapAt(const Offset(20, 20));
        await _settle(tester);
        await openEditor();

        expect(_fieldText(tester), saved);
      },
    );
  });

  testWidgets('closing the narrow menu drops a draft the resize left', (
    tester,
  ) async {
    await renderSurface(
      tester,
      '/channels',
      'desktop',
      'dark',
      'presence-status-menu-sheet-closed',
      afterSettle: (tester) async {
        await _tap(tester, find.bySemanticsLabel('Change your status'));
        final saved = _fieldText(tester);
        await tester.enterText(_field(), _typed);
        await _settle(tester);
        tester.view.physicalSize = viewports['phone-portrait']!;
        await _settle(tester);

        await _tap(tester, find.bySemanticsLabel('Change your status'));
        await tester.tapAt(const Offset(20, 20));
        await _settle(tester);
        await _tap(tester, find.bySemanticsLabel('Change your status'));
        await _tap(tester, find.text('Set a status'));

        expect(_fieldText(tester), saved);
      },
    );
  });
}
