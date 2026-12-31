// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every page and tab of Space settings at two-pane width, so the heading and
/// the tabs are looked at on each rather than only on the first page.
library;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_pane_body.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_section_header.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_tab_strip.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/routing/space_panes.dart';

import '../ui_snapshot_support.dart';

const _panes = <String>[
  SpacePane.look,
  SpacePane.emoji,
  SpacePane.sounds,
  SpacePane.files,
  SpacePane.calls,
  SpacePane.modules,
  SpacePane.bots,
  SpacePane.webhooks,
  SpacePane.joining,
  SpacePane.invites,
  SpacePane.welcome,
  SpacePane.members,
  SpacePane.removed,
  SpacePane.signingIn,
  SpacePane.roles,
  SpacePane.channels,
  SpacePane.reports,
  SpacePane.reportHistory,
  SpacePane.storage,
  SpacePane.health,
  SpacePane.importExport,
  SpacePane.auditLog,
  SpacePane.analytics,
];

/// Text, or a box with an edge; a plain fill may be a wrapper around the gap itself.
bool _isSeen(RenderBox box) =>
    box.hasSize &&
    !box.size.isEmpty &&
    switch (box) {
      RenderParagraph() => true,
      RenderDecoratedBox(:final BoxDecoration decoration) =>
        decoration.border != null,
      _ => false,
    };

/// How far below the tabs the first text or card of the open tab begins.
double _gapUnderTabs(WidgetTester tester) {
  final rule = find.byKey(settingsTabRuleKey).first;
  final line = tester.getRect(rule);
  late Element body;
  tester.element(rule).visitAncestorElements((ancestor) {
    body = ancestor;
    return ancestor.widget is! SettingsPaneBody;
  });
  var top = double.infinity;
  void visit(Element element) {
    final box = element.renderObject;
    if (box is RenderBox && _isSeen(box)) {
      final at = box.localToGlobal(Offset.zero).dy;
      if (at >= line.bottom && at < top) top = at;
    }
    element.visitChildren(visit);
  }

  body.visitChildren(visit);
  return top - line.bottom;
}

/// Where the lowest scroll view of the open page ends, and where the page does.
(double, double) _ends(WidgetTester tester) {
  final body = find.byWidgetPredicate(
    (w) => w is SettingsPaneBody && w.showHeading,
  );
  var lowest = 0.0;
  void visit(RenderObject object) {
    if (object case final RenderBox box when box is RenderAbstractViewport) {
      final end = box.localToGlobal(Offset(0, box.size.height)).dy;
      if (end > lowest) lowest = end;
      return;
    }
    object.visitChildren(visit);
  }

  visit(tester.renderObject(body));
  return (lowest, tester.getRect(body).bottom);
}

void main() {
  setUpAll(loadRealFonts);

  for (final theme in const [darkAndLight]) {
    for (final pane in _panes) {
      testWidgets('space settings pane $pane at desktop ($theme)', (
        tester,
      ) async {
        await renderSurface(
          tester,
          Routes.spaceSettingsPane(pane),
          'desktop',
          theme,
          'space-pane-$pane-$theme',
          settleNestedResolve: true,
          afterSettle: (t) async {
            final (scroll, page) = _ends(t);
            expect(
              scroll,
              closeTo(page, 1),
              reason: 'the content runs to the edge, not into an empty band',
            );
            if (find.byKey(settingsTabRuleKey).evaluate().isEmpty) return;
            expect(
              _gapUnderTabs(t),
              anyOf(
                closeTo(kSettingsFirstCardGap, 1),
                closeTo(kSettingsSectionTopGap, 1),
              ),
              reason: 'a card starts 16 under the tabs and a title 28',
            );
          },
        );
      });
    }
  }
}
