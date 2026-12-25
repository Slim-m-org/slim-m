// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A new owner's first minutes: one question at most, then the home with a
/// short list of what to do next, until they put it away.
library;

import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/admin_setup/providers/admin_setup_controller.dart';
import 'package:slimm_app/src/features/admin_setup/widgets/owner_checklist.dart';
import 'package:slimm_app/src/features/home/widgets/home_pane.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_design_system/design_system.dart' show AppInput;

import 'admin_setup_harness.dart';

const _asks = 'Name your Space';
const _list = 'Next steps';
const _done = '/space/setup/complete';

final _field = find.byWidgetPredicate(
  (w) => w is AppInput && w.semanticLabel == 'Space name',
);

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await settleSetup(tester);
}

Future<AdminSetupRig> _home(
  WidgetTester tester, {
  SetupFacts? setup,
  int? permissions,
  Duration accountAge = const Duration(minutes: 5),
  Map<String, Object> prefs = const {},
}) => pumpAdminSetup(
  tester,
  setup: setup,
  permissions: permissions ?? kAdminPermissions,
  accountAge: accountAge,
  prefs: prefs,
  open: false,
  shell: const HomePane(),
);

void main() {
  group('the name', () {
    testWidgets('a Space that has one is not asked for it again', (
      tester,
    ) async {
      await _home(tester);
      expect(find.text(_asks), findsNothing);
      expect(find.text('Lamplight is ready'), findsOneWidget);
      expect(find.text(_list), findsOneWidget);
    });

    testWidgets('one without a name asks for it, once, and saves it', (
      tester,
    ) async {
      final rig = await _home(
        tester,
        setup: SetupFacts(spaceName: unnamedSpace),
      );
      expect(find.text(_asks), findsOneWidget);
      expect(find.text('Skip'), findsOneWidget);

      await _tap(tester, 'Continue');
      expect(find.text('Give the Space a name.'), findsOneWidget);

      await tester.enterText(_field, ' Lamplight ');
      await _tap(tester, 'Continue');

      expect(rig.lastBody('PATCH', '/space/settings'), {'name': 'Lamplight'});
      expect(find.text(_asks), findsNothing);
      expect(find.text('Lamplight is ready'), findsOneWidget);
    });

    testWidgets('what lies behind it stays out of a screen reader', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await _home(tester, setup: SetupFacts(spaceName: unnamedSpace));
      expect(find.semantics.byLabel(_asks), findsOne);
      expect(find.semantics.byLabel(_list), findsNothing);

      await _tap(tester, 'Skip');
      expect(find.semantics.byLabel(_list), findsOne);
      semantics.dispose();
    });

    testWidgets('a refused name stays on the page and says so', (tester) async {
      await _home(
        tester,
        setup: SetupFacts(spaceName: unnamedSpace, failName: true),
      );
      await tester.enterText(_field, 'Lamplight');
      await _tap(tester, 'Continue');

      expect(find.text(_asks), findsOneWidget);
      expect(find.text('Could not save the name.'), findsOneWidget);
    });

    testWidgets('skipping it is remembered', (tester) async {
      final rig = await _home(
        tester,
        setup: SetupFacts(spaceName: unnamedSpace),
      );
      await _tap(tester, 'Skip');
      expect(find.text(_asks), findsNothing);
      expect(find.text(_list), findsOneWidget);

      rig.container.invalidate(adminSetupControllerProvider);
      await settleSetup(tester);
      expect(find.text(_asks), findsNothing);
      expect(find.text(_list), findsOneWidget);
    });
  });

  group('the list', () {
    testWidgets('a member never sees it and never asks the server', (
      tester,
    ) async {
      final rig = await _home(tester, permissions: 0);
      expect(find.text(_list), findsNothing);
      expect(rig.sent('GET', '/space/setup'), isEmpty);
    });

    for (final (why, facts) in [
      ('another admin claimed the Space', SetupFacts(claimedByMe: false)),
      ('it was put away before', SetupFacts(completed: true)),
      ('the Space is read only', SetupFacts(readOnly: true)),
    ]) {
      testWidgets('is not there when $why', (tester) async {
        await _home(tester, setup: facts);
        expect(find.text(_list), findsNothing);
        expect(find.text(_asks), findsNothing);
      });
    }

    testWidgets('a picture and nobody invited show as they are', (
      tester,
    ) async {
      await _home(tester, setup: SetupFacts(icon: true));
      expect(find.text('Invite friends'), findsOneWidget);
      expect(
        find.bySemanticsLabel('Add a Space picture, done'),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel(RegExp(', done')), findsOneWidget);
    });

    testWidgets('All Space choices opens the whole setup', (tester) async {
      await _home(tester);
      await _tap(tester, 'All Space choices');
      expect(find.text('Your server'), findsOneWidget);
    });

    testWidgets('Hide puts it away on the server too', (tester) async {
      final rig = await _home(tester);
      await _tap(tester, 'Hide');
      expect(rig.sent('POST', _done), hasLength(1));
      expect(find.text(_list), findsNothing);
    });

    testWidgets('a refused Hide keeps it and says so', (tester) async {
      await _home(tester, setup: SetupFacts(failComplete: true));
      await _tap(tester, 'Hide');
      expect(find.text(_list), findsOneWidget);
      expect(find.text('Could not hide the list.'), findsOneWidget);
    });

    testWidgets('a phone opens it from one row, and a step closes the sheet', (
      tester,
    ) async {
      await pumpAdminSetup(
        tester,
        size: const Size(390, 844),
        open: false,
        shell: const OwnerChecklistRow(),
      );
      expect(find.text('Invite friends'), findsNothing);
      await _tap(tester, _list);
      expect(find.text('Invite friends'), findsOneWidget);

      await _tap(tester, 'All Space choices');
      expect(find.text('Invite friends'), findsNothing);
      expect(find.text('Your server'), findsOneWidget);
    });
  });
}
