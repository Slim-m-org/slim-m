// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The full release history under Settings, About: every shipped entry shows
/// its version, the latest is open and older ones fold.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/whats_new/providers/older_whats_new_provider.dart';
import 'package:slimm_app/src/whats_new/whats_new_content.dart';
import 'package:slimm_app/src/widgets/release_notes_entry.dart';
import 'package:slimm_app/src/widgets/whats_new_sheet.dart';
import 'package:slimm_design_system/design_system.dart';

import '../support/older_whats_new.dart';

/// Fails every load until [broken] is cleared.
class _BrokenBundle extends CachingAssetBundle {
  bool broken = true;

  @override
  Future<ByteData> load(String key) =>
      broken ? Future.error(StateError('no asset')) : rootBundle.load(key);
}

Future<void> _open(
  WidgetTester tester,
  Future<void> Function(BuildContext) opener, {
  AssetBundle? bundle,
}) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (bundle != null)
          whatsNewAssetBundleProvider.overrideWithValue(bundle),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => opener(context),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('release notes lists every entry with its version', (
    tester,
  ) async {
    await _open(tester, showReleaseNotesSheet);

    final shown = tester
        .widgetList<ReleaseNotesHeading>(find.byType(ReleaseNotesHeading))
        .map((h) => h.entry.version)
        .toList();
    final all = allWhatsNewEntries();
    expect(shown, all.reversed.map((e) => e.version).toList());
    for (final entry in all) {
      expect(find.text(entry.version, skipOffstage: false), findsOneWidget);
    }
  });

  testWidgets('only the latest entry starts open and a tap folds it', (
    tester,
  ) async {
    await _open(tester, showReleaseNotesSheet);

    expect(find.byType(ReleaseNotesPoints), findsOneWidget);
    await tester.tap(find.text(recentWhatsNewEntries.last.headline));
    await tester.pumpAndSettle();
    expect(find.byType(ReleaseNotesPoints), findsNothing);
  });

  testWidgets('the what\'s new sheet shows each unseen version', (
    tester,
  ) async {
    await _open(
      tester,
      (context) => showWhatsNewSheet(
        context,
        recentWhatsNewEntries.sublist(recentWhatsNewEntries.length - 2),
      ),
    );

    for (final entry in recentWhatsNewEntries.sublist(
      recentWhatsNewEntries.length - 2,
    )) {
      expect(find.text(entry.version, skipOffstage: false), findsOneWidget);
    }
    expect(
      find.byType(ReleaseNotesPoints, skipOffstage: false),
      findsNWidgets(2),
    );
  });

  testWidgets('older notes that fail to load leave the new ones and a retry', (
    tester,
  ) async {
    final bundle = _BrokenBundle();
    await _open(tester, showReleaseNotesSheet, bundle: bundle);

    const message = 'Could not load the older release notes.';
    final newest = recentWhatsNewEntries.last.version;
    final oldest = olderWhatsNewFromDisk().first.version;
    expect(find.text(newest), findsOneWidget);
    expect(find.text(oldest, skipOffstage: false), findsNothing);
    expect(find.text(message, skipOffstage: false), findsOneWidget);

    bundle.broken = false;
    await tester.ensureVisible(find.text('Retry', skipOffstage: false));
    await tester.pump();
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump();

    expect(find.text(oldest, skipOffstage: false), findsOneWidget);
    expect(find.text(message, skipOffstage: false), findsNothing);
  });
}
