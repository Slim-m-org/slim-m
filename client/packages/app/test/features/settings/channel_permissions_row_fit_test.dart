// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The permissions grid's rows on the real screen: every name whole at every
/// width and letter size, cells level with their names, one named button per
/// heading.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/widgets/admin/channel_permissions_grid_rows.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_design_system/design_system.dart';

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

/// The first line's top of every box [word] paints into.
Set<double> _lineTops(RenderParagraph paragraph, int start, int end) => {
  for (final box in paragraph.getBoxesForSelection(
    TextSelection(baseOffset: start, extentOffset: end),
  ))
    box.top,
};

void _expectRowFits(
  WidgetTester tester,
  PermSpec spec,
  double width,
  double minHeight,
) {
  final at = '${spec.label} at $width';
  final name = find.text(spec.label);
  expect(name, findsOneWidget, reason: at);
  final paragraph = tester.renderObject<RenderParagraph>(name);
  expect(paragraph.didExceedMaxLines, isFalse, reason: '$at is cut with dots');
  expect(
    paragraph.getMaxIntrinsicHeight(paragraph.size.width),
    lessThanOrEqualTo(paragraph.size.height + 0.5),
    reason: '$at is sliced',
  );
  for (final word in RegExp(r'\S+').allMatches(spec.label)) {
    expect(
      _lineTops(paragraph, word.start, word.end),
      hasLength(1),
      reason: '$at breaks inside "${word[0]}"',
    );
  }
  final cell = tester.getRect(
    find.byKey(ValueKey('cell:role:role-everyone:${spec.bit}')),
  );
  final label = tester.getRect(name);
  expect(cell.height, greaterThanOrEqualTo(minHeight), reason: at);
  expect(label.top, greaterThanOrEqualTo(cell.top - 0.5), reason: at);
  expect(label.bottom, lessThanOrEqualTo(cell.bottom + 0.5), reason: at);
  expect(label.center.dy, closeTo(cell.center.dy, 1), reason: at);
  expect(cell.left, greaterThanOrEqualTo(label.right - 0.5), reason: at);
  expect(
    cell.right,
    lessThanOrEqualTo(width),
    reason: '$at, control off screen',
  );
}

void main() {
  setUpAll(loadRealFonts);

  for (final scale in _scales) {
    for (final viewport in const ['phone-portrait', 'desktop']) {
      final touch = viewport.startsWith('phone');
      final widths = _widths.where((w) => touch == w < kCompactWidth);
      testWidgets('every name is whole and level with its cells, $viewport '
          'letters x$scale', (tester) async {
        await renderSurface(
          tester,
          '/settings/channel',
          viewport,
          'dark',
          'permission-rows-$viewport-x$scale',
          textScaler: TextScaler.linear(scale),
          overrides: [permissionsGridOverride],
          // The chat behind the panel is still loading after a resize; the rows are asserted here.
          knownTransient: true,
          afterSettle: (tester) async {
            for (final width in widths) {
              await _resize(tester, width);
              for (final group in offeredPermGroups(0)) {
                for (final spec in group.permissions) {
                  _expectRowFits(
                    tester,
                    spec,
                    width,
                    touch ? AppSizes.rowTouch : GridMetrics.wideRowHeight,
                  );
                }
              }
            }
          },
        );
      });
    }
  }

  testWidgets('each heading is one named button and the whole row taps', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await renderSurface(
      tester,
      '/settings/channel',
      'phone-portrait',
      'dark',
      'permission-headings',
      knownTransient: true,
      overrides: [permissionsGridOverride],
      afterSettle: (tester) async {
        final group = offeredPermGroups(0).first;
        final first = group.permissions.first.label;
        await Scrollable.ensureVisible(
          tester.element(find.text(group.title.toUpperCase())),
          alignment: 0.5,
        );
        await tester.pump(const Duration(milliseconds: 350));
        final heading = tester.getRect(
          find.byWidgetPredicate(
            (w) => w is GroupHeaderRow && w.title == group.title,
          ),
        );
        final band = Rect.fromLTRB(
          heading.left,
          heading.top + 2,
          heading.right,
          heading.bottom - 2,
        );
        final buttons = _tapNodes(tester, band);
        expect(buttons, hasLength(1), reason: '$buttons');
        expect(buttons.single, startsWith('${group.title}, '));

        await tester.tapAt(Offset(heading.right - 20, heading.center.dy));
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text(first), findsNothing);
        await tester.tapAt(Offset(heading.left + 20, heading.center.dy));
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text(first), findsOneWidget);
      },
    );
    semantics.dispose();
  });
}

/// The labels of every tappable semantics node reaching into [area].
List<String> _tapNodes(WidgetTester tester, Rect area) {
  final ratio = tester.view.devicePixelRatio;
  final found = <String>[];
  void walk(SemanticsNode node, Matrix4 parent) {
    // Already counted in the node it merged into.
    if (node.isMergedIntoParent) return;
    final here = node.transform == null
        ? parent
        : parent.multiplied(node.transform!);
    final rect = MatrixUtils.transformRect(here, node.rect);
    final scaled = Rect.fromLTRB(
      rect.left / ratio,
      rect.top / ratio,
      rect.right / ratio,
      rect.bottom / ratio,
    );
    final data = node.getSemanticsData();
    if (data.hasAction(SemanticsAction.tap) && scaled.overlaps(area)) {
      found.add(data.label);
    }
    node.visitChildren((child) {
      walk(child, here);
      return true;
    });
  }

  walk(
    tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!,
    Matrix4.identity(),
  );
  return found;
}
