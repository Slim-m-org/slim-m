// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A phone menu held open while the window widens past the compact breakpoint:
/// the row or button that opened it is gone, and every item must still work.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/canvas/providers/canvas_open.dart';
import 'package:slimm_design_system/design_system.dart';

import '../ui_snapshot_fixture.dart';

typedef _App = ({GoRouter router, ProviderContainer container});

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 350));
  }
}

/// Opens a menu on a phone, widens the window under it, presses [item].
void _widenThenPress(
  String item, {
  required Finder Function() opener,
  required void Function(_App app) expectDone,
  bool tapOpens = false,
}) {
  testWidgets('"$item" still works after the window widens', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fixture = await fixtureContainer();
    final router = fixtureRouter('/channels');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: fixture.container,
        child: AppPointerInput(
          initial: AppPointerKind.touch,
          child: MaterialApp.router(
            theme: buildTheme(Brightness.dark, AppTokens.dark),
            routerConfig: router,
            builder: appChromeBuilder,
          ),
        ),
      ),
    );
    await _frames(tester);
    tapOpens ? await tester.tap(opener()) : await tester.longPress(opener());
    await _frames(tester);
    tester.view.physicalSize = const Size(900, 844);
    await _frames(tester);

    await tester.tap(find.text(item));
    await _frames(tester);

    expect(tester.takeException(), isNull);
    expectDone((router: router, container: fixture.container));
    fixture.container.dispose();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await fixture.db.close();
  });
}

String _location(_App app) => app.router.state.uri.toString();

void main() {
  Finder voiceRow() => find.text('main');
  _widenThenPress(
    'Open canvas',
    opener: voiceRow,
    expectDone: (app) {
      expect(app.container.read(canvasOpenProvider), 'c-main');
      expect(_location(app), startsWith('/channels/c-main'));
    },
  );
  _widenThenPress(
    'View details',
    opener: voiceRow,
    expectDone: (app) => expect(_location(app), startsWith('/channels/c-main')),
  );
  _widenThenPress(
    'Open chat',
    opener: voiceRow,
    expectDone: (app) => expect(_location(app), startsWith('/channels/c-main')),
  );
  _widenThenPress(
    'Delete channel...',
    opener: voiceRow,
    expectDone: (_) => expect(find.text('Delete "main"?'), findsOneWidget),
  );
  _widenThenPress(
    'Move to category...',
    opener: voiceRow,
    expectDone: (_) => expect(find.text('Text'), findsNWidgets(2)),
  );

  Finder spaceMenu() => find.bySemanticsLabel('Space menu');
  _widenThenPress(
    'Saved messages',
    opener: spaceMenu,
    tapOpens: true,
    expectDone: (_) => expect(
      find.text('The rail rows line up again at every width.'),
      findsOneWidget,
    ),
  );
  _widenThenPress(
    'Unreads',
    opener: spaceMenu,
    tapOpens: true,
    expectDone: (app) => expect(_location(app), '/unreads'),
  );
  _widenThenPress(
    'Collapse category',
    opener: () => find.text('Voice'),
    expectDone: (_) => expect(voiceRow(), findsNothing),
  );
}
