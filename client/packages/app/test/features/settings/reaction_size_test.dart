// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The per-device reaction size: each step scales the chips and their emoji,
/// a phone's default is a notch larger, and the choice survives a restart.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/widgets/reactions_row.dart';
import 'package:slimm_app/src/features/settings/providers/display_density.dart';
import 'package:slimm_app/src/features/settings/widgets/display_settings_section.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

const _reactions = [
  api.ReactionSummary(emoji: '\u{1F44D}', count: 12, reacted: true),
  api.ReactionSummary(emoji: '\u{1F389}', count: 7, reacted: false),
];

ProviderContainer _container() {
  final container = ProviderContainer(
    overrides: [keyStoreProvider.overrideWithValue(InMemoryKeyStore())],
  );
  addTearDown(container.dispose);
  return container;
}

Future<void> _pump(
  WidgetTester tester, {
  required double scale,
  double width = 390,
}) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.light, AppTokens.light),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: ReactionsRow(
            reactions: _reactions,
            onReactionTap: (_) {},
            scale: scale,
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(seconds: 1));
}

Size _chip(WidgetTester tester) => tester.getSize(
  find
      .descendant(
        of: find.byKey(const ValueKey('reaction-\u{1F44D}')),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration! as BoxDecoration).border != null,
        ),
      )
      .last,
);

double _emojiFont(WidgetTester tester) =>
    tester.widget<Text>(find.text('\u{1F44D}')).style!.fontSize!;

void main() {
  testWidgets('every step grows the chip and its emoji, in order', (
    tester,
  ) async {
    final heights = <double>[];
    final fonts = <double>[];
    for (final size in ReactionSize.values) {
      await _pump(tester, scale: size.factor);
      heights.add(_chip(tester).height);
      fonts.add(_emojiFont(tester));
    }
    expect(fonts, [13 * 0.85, 13, 13 * 1.3, 13 * 1.6]);
    for (var i = 1; i < heights.length; i++) {
      expect(heights[i], greaterThan(heights[i - 1]), reason: '$i');
    }
  });

  testWidgets('the largest step wraps inside a phone column without clipping', (
    tester,
  ) async {
    await _pump(tester, scale: ReactionSize.extraLarge.factor);
    for (final r in _reactions) {
      final box = tester.getRect(find.byKey(ValueKey('reaction-${r.emoji}')));
      expect(box.left, greaterThanOrEqualTo(0));
      expect(box.right, lessThanOrEqualTo(390));
    }
    expect(tester.takeException(), isNull);
  });

  test('a phone default is a notch larger; explicit steps do not change', () {
    expect(ReactionSize.normal.scaleFor(390), ReactionSize.phoneDefaultFactor);
    expect(ReactionSize.normal.scaleFor(1280), 1);
    for (final size in ReactionSize.values.where((s) => s.index != 1)) {
      expect(size.scaleFor(390), size.scaleFor(1280));
    }
  });

  testWidgets('the choice persists and the settings control drives it', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({reactionSizeKey: 'large'});
    final restored = _container();
    await restored.read(reactionSizeControllerProvider.notifier).restore();
    expect(restored.read(reactionSizeControllerProvider), ReactionSize.large);

    SharedPreferences.setMockInitialValues({});
    final container = _container();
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
    final label = find.text('Extra large');
    await tester.ensureVisible(label);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(label);
    await tester.pump(const Duration(seconds: 1));
    expect(
      container.read(reactionSizeControllerProvider),
      ReactionSize.extraLarge,
    );
  });
}
