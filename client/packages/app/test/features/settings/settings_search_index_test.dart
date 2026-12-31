// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The settings search index and the rendered settings agree, both ways: a
/// new row that is not in the index cannot be searched for, and an index
/// entry whose row was renamed or removed would open a pane with nothing on it.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/settings_index.dart';

import '../../settings_rendered_rows.dart';

/// Rows that are one Space's own things, such as an installed module, and no setting.
const _fixtureRows = {'Code Blocks'};

void _checkPanes(String scope, String route, List<SettingsEntry> index) {
  final panes = {for (final e in index) (e.pane, e.page)};
  for (final (pane, page) in panes) {
    final shown = page == null ? pane : '$pane, $page';
    testWidgets('$scope pane $shown matches the search index', (tester) async {
      final rendered = {
        for (final row in await renderedSettingsRows(
          tester,
          '$route?pane=$pane${page == null ? '' : '&page=$page'}',
        ))
          if (!_fixtureRows.contains(row.label)) row.label,
      };
      final indexed = {
        for (final e in index)
          if (e.pane == pane && e.page == page) e.label,
      };
      final required = {
        for (final e in index)
          if (e.pane == pane && e.page == page && !e.conditional) e.label,
      };
      expect(
        rendered.difference(indexed),
        isEmpty,
        reason: 'rows on $shown missing from settings_index.dart',
      );
      expect(
        required.difference(rendered),
        isEmpty,
        reason:
            'index entries on $shown with no such row; mark conditional if gated',
      );
    });
  }
}

void main() {
  _checkPanes('personal', '/settings', personalSettingsIndex);
  _checkPanes('space', '/settings/space', spaceSettingsIndex);
}
