// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Renders one settings pane in a window tall enough that every lazily built
/// row exists, and reads back the label of each settings row on it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/host/providers/host.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server_news.dart';
import 'package:slimm_app/src/features/settings/widgets/appearance_theme_card.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_detail_row.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_search.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_section_header.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_segmented_row.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_select_row.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_slider_row.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_toggle_row.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/call_stats.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/role_ladder.dart';
import 'package:slimm_data/data.dart' show SlimmDatabase;
import 'package:slimm_design_system/design_system.dart';

import 'features/voice/voice_snapshot_fixtures.dart'
    show SnapshotVoiceController;
import 'support/made_up_host.dart';
import 'ui_snapshot_support.dart';

/// One settings row as rendered: its label and whatever describes it.
typedef RenderedRow = ({String label, String? description});

/// The real app at [route] in a [size] window; tear down with [teardownFixture].
Future<({ProviderContainer container, SlimmDatabase db})> pumpSettingsAt(
  WidgetTester tester,
  String route, {
  Size size = const Size(1400, 9000),
  Brightness brightness = Brightness.dark,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final fixture = await fixtureContainer(
    extraOverrides: [
      // The pane for an import only exists for an owner who has one.
      hasImportProvider.overrideWithValue(true),
      hostProvider.overrideWith(() => StillHost(exampleHost('nothing'))),
      roleLadderProvider.overrideWithValue(
        RoleLadder(permissions: Perm.all, isOwner: true),
      ),
      discordImportProvider.overrideWith((ref) async => null),
      // The Call stats pane only exists where the Space transcribes.
      callTranscriptionModeProvider.overrideWith(
        (ref) async => api.CallTranscriptionMode.always,
      ),
      myCallStatsProvider.overrideWith(
        (ref, days) async => api.CallStats.fromJson({
          'since': null,
          'calls': 0,
          'talk_ms': 0,
          'words': 0,
          'characters': 0,
          'words_per_minute': null,
          'fillers': null,
          'languages': <Object>[],
          'buckets': {'size': 'day', 'items': <Object>[]},
          'retention_days': null,
        }),
      ),
      voiceControllerProvider.overrideWith(
        (ref) => SnapshotVoiceController(ref, const VoiceState()),
      ),
    ],
  );
  final router = fixtureRouter(route);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: fixture.container,
      child: RepaintBoundary(
        key: snapshotBoundary,
        child: MaterialApp.router(
          theme: brightness == Brightness.dark
              ? buildTheme(Brightness.dark, AppTokens.dark)
              : buildTheme(Brightness.light, AppTokens.light),
          routerConfig: router,
          builder: appChromeBuilder,
        ),
      ),
    ),
  );
  if (isModalFixtureRoute(route)) {
    await tester.pump();
    unawaited(router.push(route));
  }
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 350));
  }
  return fixture;
}

/// Every settings row on [route] (a settings URL with `?pane=`).
Future<List<RenderedRow>> renderedSettingsRows(
  WidgetTester tester,
  String route,
) async {
  final fixture = await pumpSettingsAt(tester, route);
  final rows = <RenderedRow>[];
  void add(String? label, String? description) {
    if (label != null && label.isNotEmpty) {
      rows.add((label: label, description: description));
    }
  }

  for (final e in find.byType(SettingsToggleRow).evaluate()) {
    final w = e.widget as SettingsToggleRow;
    add(w.label, w.description);
  }
  for (final e
      in find.byWidgetPredicate((w) => w is SettingsSelectRow).evaluate()) {
    final w = e.widget as SettingsSelectRow;
    add(w.label, w.description);
  }
  for (final e
      in find.byWidgetPredicate((w) => w is SettingsSegmentedRow).evaluate()) {
    final w = e.widget as SettingsSegmentedRow;
    add(w.label, w.description ?? w.footnote);
  }
  for (final e in find.byType(SettingsSliderRow).evaluate()) {
    final w = e.widget as SettingsSliderRow;
    add(w.label, w.description);
  }
  for (final e in find.byType(SettingsSectionCard).evaluate()) {
    final w = e.widget as SettingsSectionCard;
    add(w.title, w.description);
  }
  for (final e in find.byType(SettingsDetailRow).evaluate()) {
    final w = e.widget as SettingsDetailRow;
    add(w.title, w.detail);
  }
  // The theme card's two are found by search but drawn without a row's title.
  for (final e
      in find
          .descendant(
            of: find.byKey(AppearanceThemeCard.cardKey),
            matching: find.byWidgetPredicate(
              (w) => w is SettingsHighlightTarget && w.label != null,
            ),
          )
          .evaluate()) {
    add((e.widget as SettingsHighlightTarget).label, null);
  }
  await teardownFixture(tester, fixture.container, fixture.db);
  return rows;
}
