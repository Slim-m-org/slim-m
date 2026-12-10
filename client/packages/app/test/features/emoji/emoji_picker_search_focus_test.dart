// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The picker's search field takes focus on open, even when the button that opened it already holds focus.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' show CustomEmoji;
import 'package:slimm_app/src/features/emoji/widgets/emoji_picker.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('search is focused when the opener already holds focus', (
    tester,
  ) async {
    final opener = FocusNode();
    addTearDown(opener.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          customEmojiProvider.overrideWith((ref) => const <CustomEmoji>[]),
        ],
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: EmojiPickerButton(
              onSelect: (_) {},
              triggerBuilder: (context, toggle) => TextButton(
                focusNode: opener,
                onPressed: toggle,
                child: const Text('Emoji'),
              ),
            ),
          ),
        ),
      ),
    );
    opener.requestFocus();
    await tester.pump();
    expect(opener.hasPrimaryFocus, isTrue);

    await tester.tap(find.text('Emoji'));
    await pumpFrames(tester, frames: 20);

    expect(opener.hasPrimaryFocus, isFalse);
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });
}
