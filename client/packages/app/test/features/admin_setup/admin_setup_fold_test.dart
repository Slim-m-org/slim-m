// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What of the setup window is on screen at the sizes people have.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/admin_setup/screens/admin_setup_flow.dart';
import 'package:slimm_app/src/widgets/more_below.dart';
import 'package:slimm_design_system/design_system.dart';

import 'admin_setup_harness.dart';

const _sizes = [
  Size(1280, 745),
  Size(1280, 900),
  Size(390, 844),
  Size(1024, 600),
];

Finder _named(String label) => find.byWidgetPredicate(
  (w) => w is AppButton && (w.semanticLabel ?? w.label) == label,
);

final _card = find.byWidgetPredicate(
  (w) =>
      w is Material &&
      w.shape is RoundedRectangleBorder &&
      w.clipBehavior == Clip.antiAlias,
);

double _footerTop(WidgetTester tester) =>
    tester.getRect(_named('Continue')).top;

Future<void> _continue(WidgetTester tester) async {
  await tester.tap(_named('Continue'));
  await settleSetup(tester);
}

void main() {
  for (final size in _sizes) {
    final name = '${size.width.toInt()}x${size.height.toInt()}';

    testWidgets('the card takes the free height and keeps it, $name', (
      tester,
    ) async {
      await pumpAdminSetup(
        tester,
        size: size,
        setup: SetupFacts(voice: true, cores: 2, diskFree: 6 * gib),
      );
      final compact = size.width < kCompactWidth;
      final footer = _footerTop(tester);
      while (true) {
        if (!compact) {
          final card = tester.getRect(_card.last);
          expect(card.height, lessThanOrEqualTo(kAdminSetupCardHeight));
          expect(
            card.height,
            kAdminSetupCardHeight < size.height - 2 * AppSpacing.s24
                ? kAdminSetupCardHeight
                : size.height - 2 * AppSpacing.s24,
          );
          expect(card.top, greaterThanOrEqualTo(AppSpacing.s24));
        }
        expect(_footerTop(tester), footer);
        if (_named('Continue').evaluate().isEmpty ||
            find.text('Voice defaults').evaluate().isNotEmpty) {
          break;
        }
        await _continue(tester);
        if (_named('Continue').evaluate().isEmpty) break;
      }
    });

    testWidgets(
      'the profile step shows banner and picture or says more, $name',
      (tester) async {
        final semantics = tester.ensureSemantics();
        await pumpAdminSetup(tester, size: size);
        await _continue(tester);
        expect(find.text('Space profile'), findsNothing);
        final footer = _footerTop(tester);
        final banner = tester.getRect(_named('Choose banner'));
        final picture = tester.getRect(_named('Choose Space picture'));
        expect(banner.top, lessThan(picture.top));
        if (size.height >= 745) {
          expect(picture.bottom, lessThan(footer));
        } else {
          expect(find.bySemanticsLabel(MoreBelow.label), findsOneWidget);
        }
        semantics.dispose();
      },
    );
  }

  testWidgets('who can join does not head the choice twice', (tester) async {
    await pumpAdminSetup(tester);
    await _continue(tester);
    await _continue(tester);
    expect(find.text('Who can join'), findsWidgets);
    expect(find.text('Joining'), findsNothing);
    expect(find.text('Rules'), findsOneWidget);
  });

  testWidgets('the server step does not say server twice', (tester) async {
    await pumpAdminSetup(tester);
    expect(find.text('Your server'), findsOneWidget);
    expect(find.text('This server'), findsNothing);
  });
}
