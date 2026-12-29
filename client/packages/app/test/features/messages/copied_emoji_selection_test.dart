// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Selecting and copying over custom emoji, as with a mouse.
library;

import 'dart:convert';
import 'dart:ui' show PointerDeviceKind;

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

String? _clip;

Future<void> _pump(
  WidgetTester tester,
  List<String> messages, {
  double width = 600,
}) async {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        _clip = (call.arguments as Map)['text'] as String?;
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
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
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: TranscriptSelection(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final said in messages)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: MessageBody(
                          content: said,
                          knownUsernames: const {'alice'},
                          customEmoji: const {
                            'party': 'e-party',
                            'wave': 'e-wave',
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
}

SelectableRegionState _region(WidgetTester tester) => tester
    .state<SelectionAreaState>(find.bySubtype<SelectionArea>())
    .selectableRegion;

Future<String?> _copy(WidgetTester tester) async {
  _clip = null;
  // ignore: deprecated_member_use
  _region(tester).copySelection(SelectionChangedCause.keyboard);
  await tester.pump();
  return _clip;
}

Future<String?> _all(WidgetTester tester) async {
  _region(tester).selectAll();
  await tester.pump();
  return _copy(tester);
}

Future<String?> _drag(WidgetTester tester, Offset from, Offset to) async {
  final mouse = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
  await tester.pump();
  await mouse.moveTo(Offset.lerp(from, to, 0.5)!);
  await tester.pump();
  await mouse.moveTo(to);
  await tester.pump();
  await mouse.up();
  await tester.pump(const Duration(milliseconds: 400));
  return _copy(tester);
}

final _picture = find.bySubtype<CustomEmojiImage>();

void main() {
  for (final said in [
    'well :party: done',
    ':party:',
    ':party: :wave:',
    ':party::wave:',
    'end :party:',
    ':party: start',
    'a **bold :party: word** and *it :wave:*',
    'see [the :party: page](https://example.com) now',
    'plain words, 1:2:3 and \u{1F389} only',
    'line one :party:\nline two :wave: end',
    '> quoted :party: words\nafter',
    '- a :party:\n- b',
    '`:party:` in code',
  ]) {
    testWidgets('all of "${said.replaceAll('\n', r'\n')}"', (tester) async {
      await _pump(tester, [said]);
      final got = await _all(tester);
      for (final name in [':party:', ':wave:']) {
        expect(
          name.allMatches(got ?? ''),
          hasLength(name.allMatches(said).length),
        );
      }
    });
  }

  testWidgets('across three messages', (tester) async {
    await _pump(tester, ['first :party: one', ':wave:', 'third']);
    final got = await _all(tester);
    expect(got, 'first :party: one:wave:third');
  });

  testWidgets('a narrow column, where the emoji stands at the turn of a line', (
    tester,
  ) async {
    for (var width = 60.0; width < 200; width += 7) {
      await _pump(tester, [
        'some words :party: and more :wave: words',
      ], width: width);
      expect(
        await _all(tester),
        'some words :party: and more :wave: words',
        reason: '$width',
      );
    }
  });

  testWidgets('a drag that ends inside an emoji copies all of it or none', (
    tester,
  ) async {
    await _pump(tester, ['well :party: done']);
    final box = tester.getRect(_picture);
    final start = Offset(box.left - 30, box.center.dy);
    final got = <String?>{};
    for (final at in [0.2, 0.4, 0.6, 0.8]) {
      got.add(
        await _drag(
          tester,
          start,
          Offset(box.left + box.width * at, box.center.dy),
        ),
      );
      await tester.tapAt(const Offset(500, 500));
      await tester.pump(const Duration(milliseconds: 500));
    }
    for (final text in got) {
      final rest = (text ?? '').replaceAll(':party:', '');
      expect(rest.contains(':'), isFalse, reason: '$got');
    }
  });

  testWidgets('a double click on an emoji selects its whole name', (
    tester,
  ) async {
    await _pump(tester, ['well :party: done']);
    final at = tester.getCenter(_picture);
    for (var i = 0; i < 2; i++) {
      await tester.tapAt(at, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 60));
    }
    await tester.pump(const Duration(milliseconds: 400));
    final got = await _copy(tester);
    expect(got, anyOf(isNull, ':party:'));
  });
}
