// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A mention suggestion row is one screen-reader node that says the name once.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_autocomplete.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_autocomplete_items.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/semantics_audit.dart';

void main() {
  testWidgets('a member row is one node labelled name, then username', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: ComposerAutocomplete(
              suggestions: const [
                AutocompleteSuggestion(
                  insert: '@tester-ben ',
                  label: 'Ben2',
                  detail: '@tester-ben',
                  userId: 'u1',
                ),
                AutocompleteSuggestion(
                  insert: '!play ',
                  label: '!play',
                  detail: 'Plays a song',
                  offline: true,
                ),
              ],
              selected: 0,
              onPick: (_) {},
              onHover: (_) {},
            ),
          ),
        ),
      ),
    );
    final member = tester.getSemantics(find.text('Ben2'));
    expect(member.label, 'Ben2, @tester-ben');
    expect(doubledName(member.label, member.tooltip), isNull);
    final bot = tester.getSemantics(find.text('!play'));
    expect(bot.label, '!play, Plays a song, bot offline');
    handle.dispose();
  });
}
