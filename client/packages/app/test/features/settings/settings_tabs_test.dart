// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A settings page with tabs: each tab has a link of its own, one tab is no
/// tab, the keyboard and a screen reader reach them, and a phone has them too.
library;

import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_panes.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';

const _wide = Size(1280, 800);
const _phone = Size(390, 844);

final _open = StateProvider<String?>((ref) => null);

SettingsPane _tab(String id, String label, {int rows = 1}) => SettingsPane(
  id: id,
  label: label,
  builder: (_) => Column(
    children: [
      for (var i = 0; i < rows; i++)
        SizedBox(height: 60, child: Text('$id row $i')),
    ],
  ),
);

List<SettingsPaneGroup> _groups({int tabs = 3}) => [
  SettingsPaneGroup(
    label: 'People',
    panes: [
      SettingsPane.tabbed(
        id: 'one',
        label: 'Members',
        actions: const [Text('page button')],
        tabs: [
          _tab('one', 'First', rows: 40),
          _tab('two', 'Second', rows: 40),
          _tab('three', 'Third'),
        ].take(tabs).toList(),
      ),
      SettingsPane(
        id: 'other',
        label: 'Other',
        builder: (_) => const Text('other content'),
        innerPage: (ref) => ref.watch(_open) == null
            ? null
            : SettingsInnerPage(
                parent: 'Other',
                title: ref.watch(_open)!,
                backLabel: 'Back to other',
                onBack: () => ref.read(_open.notifier).state = null,
              ),
      ),
    ],
  ),
];

/// What the route would hold: the last pane id the frame told it.
class _Rig {
  final told = <String?>[];
  String? pane;
}

Future<_Rig> _pump(
  WidgetTester tester, {
  Size size = _wide,
  String? pane,
  int tabs = 3,
  bool pushed = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final rig = _Rig()..pane = pane;
  final screen = StatefulBuilder(
    builder: (context, setState) => SettingsPanesScaffold(
      title: 'Space settings',
      backTooltip: 'Leave',
      backFallback: '/',
      returnsFromLink: true,
      initialPaneId: rig.pane,
      onPaneChanged: (id) => setState(() {
        rig.told.add(id);
        rig.pane = id;
      }),
      groups: _groups(tabs: tabs),
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: pushed
            ? Builder(
                builder: (context) => TextButton(
                  onPressed: () => Navigator.of(
                    context,
                  ).push(MaterialPageRoute<void>(builder: (_) => screen)),
                  child: const Text('the alert'),
                ),
              )
            : screen,
      ),
    ),
  );
  if (pushed) await _tap(tester, find.text('the alert'));
  await pumpFrames(tester, frames: 30);
  return rig;
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await pumpFrames(tester, frames: 30);
}

SemanticsNode _tabNode(WidgetTester tester, String label) =>
    tester.getSemantics(find.bySemanticsLabel(label).first);

void main() {
  for (final (where, size) in [('beside a nav', _wide), ('phone', _phone)]) {
    testWidgets('$where: a link opens its tab under the name of the page', (
      tester,
    ) async {
      final rig = await _pump(tester, size: size, pane: 'two');

      expect(find.text('two row 0'), findsOneWidget);
      expect(find.text('one row 0'), findsNothing);
      expect(find.text('Members'), findsWidgets);
      expect(find.text('page button'), findsOneWidget);
      expect(rig.told, isEmpty, reason: 'the route said it, not the person');

      await _tap(tester, find.text('Third'));
      expect(find.text('three row 0'), findsOneWidget);
      expect(rig.told, ['three']);
    });

    testWidgets('$where: a page with one tab shows none', (tester) async {
      await _pump(tester, size: size, pane: 'one', tabs: 1);

      expect(find.text('one row 0'), findsOneWidget);
      expect(find.text('First'), findsNothing);
    });

    testWidgets('$where: the tabs stay put while the content scrolls, and '
        'another tab starts at its top', (tester) async {
      await _pump(tester, size: size, pane: 'one');
      final before = tester.getTopLeft(find.text('Second')).dy;

      await tester.drag(find.text('one row 4'), const Offset(0, -900));
      await pumpFrames(tester, frames: 30);
      expect(tester.getTopLeft(find.text('one row 0')).dy, lessThan(before));
      expect(tester.getTopLeft(find.text('Second')).dy, before);

      await _tap(tester, find.text('Second'));
      expect(tester.getTopLeft(find.text('two row 0')).dy, greaterThan(before));
    });
  }

  testWidgets('the labels stand under the heading, the line with the cards', (
    tester,
  ) async {
    await _pump(tester, pane: 'one');
    final heading = tester.getTopLeft(find.text('Members').last);
    final label = tester.getTopLeft(find.text('First'));
    expect(label.dx, closeTo(heading.dx, 0.5));
    expect(label.dy, greaterThan(heading.dy));
  });

  testWidgets('the nav keeps the page lit on every tab', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, pane: 'two');
    final row = find.byWidgetPredicate(
      (w) => w is AppListRow && w.label == 'Members' && w.selected,
    );
    expect(row, findsOneWidget);
    handle.dispose();
  });

  testWidgets('arrows, Home and End walk the tabs and Enter opens one', (
    tester,
  ) async {
    await _pump(tester, pane: 'one');
    Focus.of(tester.element(find.text('First'))).requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await pumpFrames(tester);
    expect(find.text('one row 0'), findsOneWidget, reason: 'only focused');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpFrames(tester, frames: 30);
    expect(find.text('two row 0'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await pumpFrames(tester, frames: 30);
    expect(find.text('three row 0'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpFrames(tester, frames: 30);
    expect(find.text('one row 0'), findsOneWidget);
  });

  testWidgets('a screen reader hears tabs, and which one is open', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, pane: 'two');

    expect(_tabNode(tester, 'First').role, SemanticsRole.tab);
    expect(
      _tabNode(tester, 'First').flagsCollection.isSelected,
      Tristate.isFalse,
    );
    expect(
      _tabNode(tester, 'Second').flagsCollection.isSelected,
      Tristate.isTrue,
    );
    handle.dispose();
  });

  testWidgets('phone: back from the list leads to the list, from any tab', (
    tester,
  ) async {
    await _pump(tester, size: _phone, pushed: true);
    await _tap(tester, find.text('Members'));
    await _tap(tester, find.text('Second'));

    await tester.binding.handlePopRoute();
    await pumpFrames(tester, frames: 30);
    expect(find.text('Other'), findsOneWidget);
    expect(find.text('two row 0'), findsNothing);
  });

  testWidgets('phone: back from a linked page returns to where the link was', (
    tester,
  ) async {
    await _pump(tester, size: _phone, pane: 'two', pushed: true);
    await _tap(tester, find.text('First'));

    await _tap(tester, find.byTooltip('Back'));
    expect(find.text('the alert'), findsOneWidget);
  });

  testWidgets('phone: a linked page with nothing behind it goes to the list', (
    tester,
  ) async {
    await _pump(tester, size: _phone, pane: 'two');
    await _tap(tester, find.byTooltip('Back to space settings'));
    expect(find.text('Other'), findsOneWidget);
  });

  for (final (where, size) in [('beside a nav', _wide), ('phone', _phone)]) {
    testWidgets('$where: content that swapped itself is named and led back '
        'from', (tester) async {
      await _pump(tester, size: size, pane: 'other');
      expect(find.byTooltip('Back to other'), findsNothing);

      ProviderScope.containerOf(
        tester.element(find.text('other content')),
      ).read(_open.notifier).state = 'general';
      await pumpFrames(tester);
      expect(find.text('general'), findsOneWidget);

      await _tap(tester, find.byTooltip('Back to other').first);
      expect(find.text('general'), findsNothing);
      expect(find.text('other content'), findsOneWidget);
    });
  }

  testWidgets('the keyboard walks the whole list before the page', (
    tester,
  ) async {
    tester.view.physicalSize = _wide;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Widget button(String label) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: AppButton(label: label, onPressed: () {}),
    );
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: SettingsPanesScaffold(
            title: 'Space settings',
            backTooltip: 'Leave',
            backFallback: '/',
            groups: [
              SettingsPaneGroup(
                label: 'People',
                panes: [
                  for (final id in [
                    'nav 1',
                    'nav 2',
                    'nav 3',
                    'nav 4',
                    'nav 5',
                  ])
                    SettingsPane(
                      id: id,
                      label: id,
                      builder: (_) => Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [button('page 1'), button('page 2')],
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    await pumpFrames(tester, frames: 30);
    final order = <String>[];
    for (var i = 0; i < 14; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final focused = FocusManager.instance.primaryFocus!.context!;
      void visit(Element element) {
        if (element.widget case Text(:final data?)) order.add(data);
        element.visitChildren(visit);
      }

      (focused as Element).visitChildren(visit);
    }
    final rows = [
      for (final label in order)
        if (label.startsWith(RegExp('nav|page'))) label,
    ];
    expect(rows.take(7), [
      for (var i = 1; i <= 5; i++) 'nav $i',
      'page 1',
      'page 2',
    ]);
  });
}
