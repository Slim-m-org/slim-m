// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The review step catches what the server would refuse, before Create.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

import 'emoji_add_harness.dart';

Uint8List _pngOfSide(int side) {
  final bytes = Uint8List.fromList(emojiTestPng);
  ByteData.sublistView(bytes)
    ..setUint32(16, side)
    ..setUint32(20, side);
  return bytes;
}

Finder _field(String fileName) => find.byKey(ValueKey('emoji-name-$fileName'));

bool _createDisabled(WidgetTester tester, String label) =>
    tester.widget<AppButton>(find.widgetWithText(AppButton, label)).disabled;

void main() {
  testWidgets('a text file named .png and an oversized image are flagged on '
      'their rows before any request', (tester) async {
    final h = EmojiHarness(
      picks: [
        emojiPick('fine.png'),
        emojiPick('fake.png', 'just some text'.codeUnits),
        emojiPick('huge.png', _pngOfSide(1200)),
      ],
    );
    await h.pump(tester);
    await h.choose(tester);

    expect(find.text('Not a PNG, JPEG, GIF or WEBP image.'), findsOneWidget);
    expect(find.text('Larger than 1024 pixels on a side.'), findsOneWidget);
    expect(_createDisabled(tester, 'Create 3 emoji'), isTrue);
    expect(h.requests.where((r) => r.method == 'POST'), isEmpty);
  });

  testWidgets('a name with a character the server would drop is flagged', (
    tester,
  ) async {
    final h = EmojiHarness(picks: [emojiPick('fine.png')]);
    await h.pump(tester);
    await h.choose(tester);

    await tester.enterText(_field('fine.png'), 'fine!');
    await tester.pump();

    expect(find.text('Use letters, numbers and underscores.'), findsOneWidget);
    expect(_createDisabled(tester, 'Create 1 emoji'), isTrue);
  });

  testWidgets('Show first puts the caret in the name that needs fixing', (
    tester,
  ) async {
    final h = EmojiHarness(
      picks: [emojiPick('zork.png'), emojiPick('quux.png')],
    );
    await h.pump(tester);
    await h.choose(tester);
    await tester.enterText(_field('quux.png'), 'zork');
    await tester.pump();

    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.tap(find.text('Show first'));
    await tester.pump(const Duration(milliseconds: 100));

    final field = find.descendant(
      of: _field('quux.png'),
      matching: find.byWidgetPredicate((w) => w is EditableText),
    );
    expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
  });
}
