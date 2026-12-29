// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Custom emoji inside text selected with the mouse and copied.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/emoji/providers/emoji_catalog_provider.dart';
import 'package:slimm_app/src/features/emoji/widgets/custom_emoji_image.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/messages/widgets/message_text.dart';
import 'package:slimm_app/src/features/messages/widgets/transcript_selection.dart';
import 'package:slimm_design_system/design_system.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
  'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

/// What Ctrl+A and Ctrl+C put on the clipboard.
Future<String?> _selectAllAndCopy(WidgetTester tester) async {
  final state = tester.state<SelectionAreaState>(
    find.byWidgetPredicate((w) => w is SelectionArea && w.child is MessageBody),
  );
  state.selectableRegion.selectAll();
  await tester.pump();
  // ignore: deprecated_member_use
  state.selectableRegion.copySelection(SelectionChangedCause.keyboard);
  final data = await Clipboard.getData(Clipboard.kTextPlain);
  return data?.text;
}

String? _clipboardText;

void _installFakeClipboard() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        switch (call.method) {
          case 'Clipboard.setData':
            _clipboardText = (call.arguments as Map)['text'] as String?;
            return null;
          case 'Clipboard.getData':
            return _clipboardText == null ? null : {'text': _clipboardText};
          case 'Clipboard.hasStrings':
            return {'value': _clipboardText != null};
          default:
            return null;
        }
      });
}

void main() {
  setUp(() {
    _clipboardText = null;
    _installFakeClipboard();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<void> pump(WidgetTester tester, String content) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          membersProvider.overrideWith((ref) async => const []),
          customEmojiImageProvider.overrideWith((ref, id) => _png),
        ],
        child: MaterialApp(
          theme: buildTheme(
            Brightness.dark,
            AppTokens.dark,
          ).copyWith(platform: TargetPlatform.linux),
          home: Scaffold(
            body: TranscriptSelection(
              child: MessageBody(
                content: content,
                knownUsernames: const {'alice'},
                customEmoji: const {'party': 'e-party'},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('control: a mention is copied with its name', (tester) async {
    await pump(tester, 'thanks @alice for it');
    expect(await _selectAllAndCopy(tester), 'thanks @alice for it');
  });

  testWidgets('control: a standard emoji is copied', (tester) async {
    await pump(tester, 'well \u{1F389} done');
    expect(await _selectAllAndCopy(tester), 'well \u{1F389} done');
  });

  testWidgets('a custom emoji is copied with its name', (tester) async {
    await pump(tester, 'well :party: done');
    expect(
      find.byWidgetPredicate(
        (w) => w is CustomEmojiImage && w.emojiId == 'e-party',
      ),
      findsOneWidget,
    );
    expect(await _selectAllAndCopy(tester), 'well :party: done');
  });
}
