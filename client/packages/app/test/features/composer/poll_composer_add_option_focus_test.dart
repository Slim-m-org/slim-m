// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Add option" moves focus to the new field, so the next typing lands there.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/composer/widgets/poll_composer_sheet.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';

Finder _field(String placeholder) => find.descendant(
  of: find.byWidgetPredicate(
    (w) => w is AppInput && w.placeholder == placeholder,
  ),
  matching: find.byWidgetPredicate((w) => w is EditableText),
);

void main() {
  testWidgets('Add option focuses the new option, not the previous one', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showPollComposerSheet(context, 'c-general'),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await pumpFrames(tester, frames: 30);

    await tester.enterText(_field('Option 2'), 'Desktop');
    await tester.pump();
    await tester.tap(find.text('Add option'));
    await pumpFrames(tester, frames: 30);

    expect(
      tester.widget<EditableText>(_field('Option 3')).focusNode.hasFocus,
      isTrue,
    );
    expect(
      tester.widget<EditableText>(_field('Option 2')).focusNode.hasFocus,
      isFalse,
    );

    await tester.enterText(_field('Option 3'), 'fourth');
    await tester.pump();
    expect(
      tester.widget<EditableText>(_field('Option 2')).controller.text,
      'Desktop',
    );
  });

  testWidgets('removing an earlier option keeps each row\'s text and focus', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showPollComposerSheet(context, 'c-general'),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await pumpFrames(tester, frames: 30);
    await tester.tap(find.text('Add option'));
    await pumpFrames(tester, frames: 30);
    await tester.enterText(_field('Option 3'), 'three');
    await tester.tap(find.text('Add option'));
    await pumpFrames(tester, frames: 30);
    await tester.enterText(_field('Option 4'), 'four');
    await tester.tap(find.bySemanticsLabel('Remove option 3'));
    await pumpFrames(tester, frames: 30);

    expect(
      tester.widget<EditableText>(_field('Option 3')).controller.text,
      'four',
    );
    await tester.tap(_field('Option 3'));
    await tester.pump();
    expect(
      tester.widget<EditableText>(_field('Option 3')).focusNode.hasFocus,
      isTrue,
    );
  });
}
