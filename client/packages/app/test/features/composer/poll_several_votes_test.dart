// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A poll with ten options and several votes: boxes that say whether they are
/// ticked, room for all ten on a phone with large text, and a dialog that
/// offers only what the server takes.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/composer/widgets/poll_composer_sheet.dart';
import 'package:slimm_app/src/features/composer/widgets/poll_view.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_design_system/design_system.dart';

api.Poll _ten({required List<int> picks, bool closed = false}) => api.Poll(
  question: 'Which evenings suit you?',
  options: [
    for (var i = 0; i < 10; i++)
      api.PollOption(
        position: i,
        label: 'Evening number ${i + 1} after work',
        votes: i == 9 ? 100 : 0,
      ),
  ],
  totalVotes: 100,
  votedOption: null,
  closeAt: null,
  closed: closed,
  multiple: true,
  votedOptions: picks,
);

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  int? most,
  double textScale = 1,
}) async {
  tester.view
    ..physicalSize = const Size(360, 640)
    ..devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        serverInfoProvider.overrideWith(
          (ref) async => api.Version(
            name: 'slim-m',
            version: '1',
            protocol: 1,
            pollMaxOptions: most,
          ),
        ),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(body: child),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _openSheet(WidgetTester tester, {required int? most}) async {
  await _pump(
    tester,
    Builder(
      builder: (context) => TextButton(
        onPressed: () => showPollComposerSheet(context, 'c1'),
        child: const Text('open'),
      ),
    ),
    most: most,
  );
  await tester.tap(find.text('open'));
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

/// Adds options until there is nothing to add with, and answers how many there are.
Future<int> _addAll(WidgetTester tester) async {
  for (var i = 0; i < 40 && tester.any(find.text('Add option')); i++) {
    await tester.ensureVisible(find.text('Add option'));
    await tester.pump(const Duration(milliseconds: 300));
    // A press may miss while the sheet still scrolls to the new field.
    await tester.tap(find.text('Add option'), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 300));
  }
  var count = 0;
  while (tester.any(find.text('Option ${count + 1}'))) {
    count++;
  }
  return count;
}

void main() {
  testWidgets('a screen reader hears which boxes are ticked', (tester) async {
    final tapped = <int>[];
    await _pump(
      tester,
      SingleChildScrollView(
        child: PollView(
          poll: _ten(picks: [0, 9]),
          onVote: tapped.add,
        ),
      ),
    );
    final first = find.bySemanticsLabel(RegExp('^Evening number 1 after'));
    final second = find.bySemanticsLabel(RegExp('^Evening number 2 after'));
    expect(
      tester.getSemantics(first),
      isSemantics(hasCheckedState: true, isChecked: true, isButton: true),
    );
    expect(
      tester.getSemantics(second),
      isSemantics(hasCheckedState: true, isChecked: false, isButton: true),
    );
    await tester.tap(second);
    expect(tapped, [1]);
  });

  testWidgets('ten options fit a phone at twice the text size', (tester) async {
    await _pump(
      tester,
      SingleChildScrollView(
        child: PollView(
          poll: _ten(picks: [9]),
          onVote: (_) {},
        ),
      ),
      textScale: 2,
    );
    expect(tester.takeException(), isNull);
    final last = find.text('100%');
    await tester.ensureVisible(last);
    await tester.pump();
    expect(tester.getRect(last).right, lessThanOrEqualTo(360));
    expect(tester.getSize(last).height, lessThan(60), reason: 'on one line');
    final label = find.textContaining('number 2', findRichText: true).first;
    final share = find.text('0%').at(1);
    final unused = tester.getRect(share).left - tester.getRect(label).right;
    expect(unused, lessThan(40), reason: 'the label gets the room');
  });

  testWidgets('the dialog offers ten options and several votes', (
    tester,
  ) async {
    await _openSheet(tester, most: 10);
    expect(await _addAll(tester), 10);
    expect(find.text('Maximum of 10 options.'), findsOneWidget);

    AppToggle toggle(String label) => tester.widget<AppToggle>(
      find.byWidgetPredicate((w) => w is AppToggle && w.semanticLabel == label),
    );
    toggle('Several answers').onChanged!(true);
    await tester.pump();
    expect(toggle('Several answers').value, isTrue);
    toggle('Ranked choice').onChanged!(true);
    await tester.pump();
    expect(toggle('Ranked choice').value, isTrue);
    expect(toggle('Several answers').value, isFalse, reason: 'one of the two');
  });

  testWidgets('on an older server it offers four options and one vote', (
    tester,
  ) async {
    await _openSheet(tester, most: null);
    expect(await _addAll(tester), 4);
    expect(find.text('Several answers'), findsNothing);
  });
}
