// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A search highlight that no row consumed does not linger and light a row
/// later: not when a draft refuses the pane switch, not when no target mounts.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/settings_index.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_panes.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_search.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';

class _Refusing implements SettingsLeaveGuard {
  bool answer = false;

  @override
  bool get blocking => true;

  @override
  Future<bool> confirmLeave() async => answer;
}

class _DraftPane extends StatefulWidget {
  const _DraftPane(this.guard);

  final _Refusing guard;

  @override
  State<_DraftPane> createState() => _DraftPaneState();
}

class _DraftPaneState extends State<_DraftPane> {
  @override
  void initState() {
    super.initState();
    SettingsSubPages.of(context).addPaneGuard(widget.guard);
  }

  @override
  Widget build(BuildContext context) => const Text('pane-a');
}

bool _lit(WidgetTester tester) {
  final box = tester.widget<AnimatedContainer>(
    find
        .descendant(
          of: find.byWidgetPredicate((w) => w is SettingsHighlightTarget),
          matching: find.byWidgetPredicate((w) => w is AnimatedContainer),
        )
        .first,
  );
  return (box.decoration! as BoxDecoration).color!.a > 0;
}

/// Rows above the one that was sought arrive a moment after it does.
class _LatePane extends StatefulWidget {
  const _LatePane();

  @override
  State<_LatePane> createState() => _LatePaneState();
}

class _LatePaneState extends State<_LatePane> {
  double _above = 0;

  @override
  void initState() {
    super.initState();
    Future<void>.delayed(const Duration(milliseconds: 400), () {
      if (mounted) setState(() => _above = 2000);
    });
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      SizedBox(height: _above),
      const SettingsHighlightTarget(label: 'Probe row', child: Text('sought')),
      const SizedBox(height: 2000),
    ],
  );
}

void main() {
  testWidgets('a found row stays in sight when rows load above it', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: SettingsPanesScaffold(
          title: 'Settings',
          backTooltip: 'Back',
          backFallback: '/',
          searchEntries: const [SettingsEntry('b', 'Probe row')],
          groups: [
            SettingsPaneGroup(
              label: 'You',
              panes: [
                SettingsPane(
                  id: 'b',
                  label: 'Second',
                  builder: (_) => const _LatePane(),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    await pumpFrames(tester);
    await tester.enterText(find.byKey(const Key('settings-search')), 'probe');
    await tester.pump();
    await tester.tap(find.text('Probe row'));
    await pumpFrames(tester, frames: 60);
    expect(
      tester.getTopLeft(find.text('sought')).dy,
      inInclusiveRange(56, 700),
    );
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('a refused pane switch leaves no highlight behind', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final guard = _Refusing();
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData.fromView(tester.view),
        child: MaterialApp(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: SettingsPanesScaffold(
            title: 'Settings',
            backTooltip: 'Back',
            backFallback: '/',
            initialPaneId: 'a',
            searchEntries: const [SettingsEntry('b', 'Probe row')],
            groups: [
              SettingsPaneGroup(
                label: 'You',
                panes: [
                  SettingsPane(
                    id: 'a',
                    label: 'First',
                    builder: (_) => _DraftPane(guard),
                  ),
                  SettingsPane(
                    id: 'b',
                    label: 'Second',
                    builder: (_) => const SettingsHighlightTarget(
                      label: 'Probe row',
                      child: Text('pane-b'),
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

    await tester.enterText(find.byKey(const Key('settings-search')), 'probe');
    await tester.pump();
    await tester.tap(find.text('Probe row'));
    await pumpFrames(tester, frames: 30);
    expect(
      find.text('pane-a'),
      findsOneWidget,
      reason: 'the switch was refused',
    );

    guard.answer = true;
    await tester.tap(find.text('Second'));
    await pumpFrames(tester, frames: 30);
    expect(find.text('pane-b'), findsOneWidget);
    expect(_lit(tester), isFalse);
  });
}
