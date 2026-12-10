// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Appearance preview shows the sample reactions at the chosen Reaction
/// size and stays inside a 360 px phone column.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/display_density.dart';
import 'package:slimm_app/src/features/settings/widgets/display_density_preview.dart';
import 'package:slimm_app/src/features/settings/widgets/display_settings_section.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

Future<ProviderContainer> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(360, 780);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [keyStoreProvider.overrideWithValue(InMemoryKeyStore())],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(
          body: SingleChildScrollView(child: DisplaySettingsSection()),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(seconds: 1));
  return container;
}

void main() {
  testWidgets('the preview reactions follow Reaction size', (tester) async {
    final container = await _pump(tester);
    final chip = find.byKey(const ValueKey('reaction-\u{1F44D}'));
    final reactions = find.byKey(DisplayDensityPreview.reactionsKey);
    expect(reactions, findsOneWidget);
    final before = tester.getSize(chip).height;

    await container
        .read(reactionSizeControllerProvider.notifier)
        .select(ReactionSize.extraLarge);
    await tester.pump(const Duration(seconds: 1));

    expect(tester.getSize(chip).height, greaterThan(before));
    final box = tester.getRect(chip);
    expect(box.left, greaterThanOrEqualTo(0));
    expect(box.right, lessThanOrEqualTo(360));
  });

  testWidgets('the sample reactions cannot be pressed or read as buttons', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pump(tester);
    final chip = find.byKey(const ValueKey('reaction-\u{1F44D}'));
    expect(chip, findsOneWidget);
    expect(chip.hitTestable(), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp('reaction', caseSensitive: false)),
      findsNothing,
    );
    handle.dispose();
  });

  testWidgets('the preview stays above the fold on a 360x780 phone', (
    tester,
  ) async {
    await _pump(tester);
    final preview = tester.getRect(
      find.byKey(DisplayDensityPreview.reactionsKey),
    );
    final density = tester.getRect(find.text('Density'));
    expect(preview.bottom, lessThan(density.top));
    expect(density.bottom, lessThan(780));
  });
}
