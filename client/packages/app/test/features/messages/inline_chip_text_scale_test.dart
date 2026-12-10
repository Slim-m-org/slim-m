// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An inline chip (mention, code, channel mention, edited marker) is a widget
/// inside a `WidgetSpan`, and the paragraph already scales that placeholder by
/// the text scale. The chip's own text must not scale a second time.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/members/providers/mention_names.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_parts.dart';
import 'package:slimm_app/src/features/messages/widgets/message_text.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/mid_flight_capture.dart';

const _scales = [1.3, 2.0];

Future<Map<String, Rect>> _rects(WidgetTester tester, double scale) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        mentionNamesProvider.overrideWith((ref) => const {'ben2': 'Ben2'}),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        builder: (context, child) => MediaQuery(
          data: MediaQueryData.fromView(
            View.of(context),
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: const Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 3000,
              child: MessageBody(
                content: 'hello @ben2 and `code` and ||secret|| end',
                knownUsernames: {'ben2'},
                trailing: EditedMarker(),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await expectSettled(tester, 'inline chips at $scale');
  Rect rect(String text) => tester.getRect(find.text(text));
  return {
    'mention': rect('@Ben2'),
    'code': rect('code'),
    'edited': rect('edited'),
    'spoiler': rect('secret'),
  };
}

void main() {
  testWidgets('chips grow by the text scale once, not squared', (tester) async {
    final base = await _rects(tester, 1.0);
    for (final scale in _scales) {
      final scaled = await _rects(tester, scale);
      for (final name in base.keys) {
        final ratio = scaled[name]!.height / base[name]!.height;
        expect(ratio, closeTo(scale, 0.02), reason: '$name at $scale');
      }
    }
  });
}
