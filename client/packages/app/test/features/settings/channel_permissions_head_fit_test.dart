// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The permissions grid's headings on the real screen: column names and counts
/// kept whole where the word fits, and the section heading and filter readable.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/widgets/admin/channel_permissions_header.dart';
import 'package:slimm_app/src/permissions.dart';

import '../../support/permissions_grid_fixture.dart';
import '../../ui_snapshot_support.dart';

const _widths = [320.0, 390.0, 430.0, 955.0, 1280.0];
const _scales = [1.0, 1.5, 2.0];

Future<void> _resize(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 900);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 350));
}

/// Each of [words] painted on one line of the text reading [text].
void _expectWhole(
  WidgetTester tester,
  String text,
  Iterable<String> words,
  String at,
) {
  final title = find.text(text);
  final inHead = find.descendant(
    of: find.byWidgetPredicate((w) => w is HeaderCell && w.width > 0),
    matching: title,
  );
  final finder = inHead.evaluate().isEmpty ? title.first : inHead.first;
  final paragraph = tester.renderObject<RenderParagraph>(finder);
  expect(
    paragraph.getMaxIntrinsicHeight(paragraph.size.width),
    lessThanOrEqualTo(paragraph.size.height + 0.5),
    reason: '"$text" at $at is sliced',
  );
  for (final word in words) {
    final start = text.indexOf(word);
    final tops = {
      for (final box in paragraph.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: start + word.length),
      ))
        box.top,
    };
    expect(tops, hasLength(1), reason: '"$word" at $at is broken or cut');
  }
}

void main() {
  setUpAll(loadRealFonts);

  for (final scale in _scales) {
    for (final viewport in const ['phone-portrait', 'desktop']) {
      final phone = viewport.startsWith('phone');
      final widths = _widths.where((w) => phone == w < 600);
      testWidgets('headings are whole, $viewport letters x$scale', (
        tester,
      ) async {
        await renderSurface(
          tester,
          '/settings/channel',
          viewport,
          'dark',
          'permission-heads-$viewport-x$scale',
          textScaler: TextScaler.linear(scale),
          overrides: [permissionsGridOverride],
          // The chat behind the panel is still loading after a resize.
          knownTransient: true,
          afterSettle: (tester) async {
            for (final width in widths) {
              await _resize(tester, width);
              final at = '$width';
              // At 320 with double letters the permission names leave no room for the whole name.
              if (width > 320 || scale < 2) {
                _expectWhole(tester, '@everyone', ['@everyone'], at);
              }
              // A long word is shortened at normal letters, as any name is past its column.
              if (scale > 1 && (width > 430 || scale < 2)) {
                const long = 'Christoph Bartholomew Fitzgerald-Huang III';
                _expectWhole(tester, long, ['Christoph', 'Bartholomew'], at);
              }
              _expectWhole(tester, '2 allow', ['allow'], at);
              _expectWhole(tester, '1 deny', ['deny'], at);
              final title = offeredPermGroups(0)
                  .firstWhere((g) => g.title.startsWith('Channels'))
                  .title
                  .toUpperCase();
              _expectWhole(tester, title, title.split(' '), at);
              final hint = find.byWidgetPredicate(
                (w) => w is Text && (w.data ?? '').startsWith('Filter'),
              );
              expect(hint, findsOneWidget, reason: at);
              expect(
                tester.renderObject<RenderParagraph>(hint).didExceedMaxLines,
                isFalse,
                reason: 'the filter placeholder at $at ends in dots',
              );
              expect(
                tester
                    .getRect(
                      find
                          .byWidgetPredicate(
                            (w) => w is HeaderCell && w.width > 0,
                          )
                          .first,
                    )
                    .right,
                lessThanOrEqualTo(width),
                reason: 'first column off screen at $at',
              );
            }
          },
        );
      });
    }
  }

  const longOne = 'bartholomewfitzgeraldhuangiii';
  for (final (viewport, width) in [
    ('phone-portrait', 390.0),
    ('desktop', 955.0),
  ]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('one long name widens no column past its ceiling, '
          '$viewport letters x$scale', (tester) async {
        expect(longOne, hasLength(29));
        await renderSurface(
          tester,
          '/settings/channel',
          viewport,
          'dark',
          'permission-long-name-$viewport-x$scale',
          textScaler: TextScaler.linear(scale),
          overrides: [permissionsGridNaming(longOne)],
          knownTransient: true,
          afterSettle: (tester) async {
            await _resize(tester, width);
            final cells = find.byWidgetPredicate(
              (w) => w is HeaderCell && w.width > 0,
            );
            final cell = tester.widget<HeaderCell>(cells.first);
            expect(
              cell.width,
              lessThanOrEqualTo(scale == 1 ? 72 : 90 * scale),
              reason: 'widened to the long name',
            );
            if (scale == 1) {
              expect(tester.getRect(cells.at(1)).right, lessThan(width));
            }
            final name = tester.renderObject<RenderParagraph>(
              find.descendant(of: cells, matching: find.text(longOne)),
            );
            final tops = {
              for (final box in name.getBoxesForSelection(
                const TextSelection(baseOffset: 0, extentOffset: 29),
              ))
                box.top,
            };
            expect(tops, hasLength(1), reason: 'broken over two lines');
            expect(find.byTooltip(longOne), findsOneWidget);
          },
        );
      });
    }
  }
}
