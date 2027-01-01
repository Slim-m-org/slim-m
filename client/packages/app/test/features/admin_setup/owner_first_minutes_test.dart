// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A new owner's first minutes: one question at most, then the home with a
/// short list of what to do next, until they put it away.
library;

import 'dart:async';

import 'package:flutter/widgets.dart' show Size, SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show Version;
import 'package:slimm_app/src/features/admin_setup/providers/admin_setup_controller.dart';
import 'package:slimm_app/src/features/admin_setup/widgets/owner_checklist.dart';
import 'package:slimm_app/src/features/home/widgets/home_pane.dart';
import 'package:slimm_app/src/features/move_server/providers/host_move.dart';
import 'package:slimm_app/src/providers/kept_names.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_design_system/design_system.dart' show AppInput;

import '../move_server/move_server_harness.dart' show hostJson, importJson;
import 'admin_setup_harness.dart';

const _asks = 'Name your Space';
const _list = 'Next steps';
const _first = 'Invite friends';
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
  List<Uri>? opened,
}) => pumpAdminSetup(
  tester,
  setup: setup,
  permissions: permissions ?? kAdminPermissions,
  accountAge: accountAge,
  prefs: prefs,
  open: false,
  overrides: [
    if (opened != null)
      hostPageOpenerProvider.overrideWithValue((page) async {
        opened.add(page);
        return true;
      }),
  ],
  shell: const HomePane(),
);

/// A copy that goes on is asked for again as long as anybody listens.
Future<void> _leave(WidgetTester tester, AdminSetupRig rig) async {
  await tester.pumpWidget(const SizedBox());
  rig.container.dispose();
}

void main() {
  group('the name', () {
    testWidgets('the name last heard stands while the server says nothing', (
      tester,
    ) async {
      await pumpAdminSetup(
        tester,
        open: false,
        prefs: {keptSpaceNameKey('u1'): 'Lamplight'},
        overrides: [
          serverInfoProvider.overrideWith((ref) => Completer<Version>().future),
        ],
        shell: const HomePane(),
      );
      await settleSetup(tester);
      expect(find.textContaining('Lamplight'), findsOneWidget);
    });

    testWidgets('a Space that has one is not asked for it again', (
      tester,
    ) async {
      await _home(tester);
      expect(find.text(_asks), findsNothing);
      expect(find.text('Welcome to Lamplight'), findsOneWidget);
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
      expect(find.text('Welcome to Lamplight'), findsOneWidget);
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

  group('a server that is copied into it', () {
    testWidgets('the home says how it stands, ready only at the end', (
      tester,
    ) async {
      for (final (state, title, words) in [
        ('waiting', 'Welcome to Lamplight', 'say hello in a channel.'),
        ('running', 'Lamplight', 'Your server is being copied.'),
        ('paused', 'Lamplight', 'The copy has paused.'),
        ('done', 'Lamplight is ready', 'old messages are here.'),
      ]) {
        final rig = await _home(
          tester,
          setup: SetupFacts(import: importJson(state)),
        );
        expect(find.text(title), findsOneWidget, reason: state);
        expect(find.textContaining(words), findsOneWidget, reason: state);
        await _leave(tester, rig);
      }
    });

    testWidgets('no question covers it', (tester) async {
      final facts = SetupFacts(
        spaceName: unnamedSpace,
        soundboardEnabled: true,
        import: importJson('running'),
      );
      final rig = await _home(tester, setup: facts);
      expect(find.text(_asks), findsNothing);
      expect(find.text('What is this Space for?'), findsNothing);
      expect(find.text(_list), findsOneWidget);
      await _leave(tester, rig);
    });
  });

  group('a server that the host brings', () {
    testWidgets('comes first, and leads to the page of the host', (
      tester,
    ) async {
      for (final (state, words, step) in [
        ('none', 'Bring your Discord server next', 'Bring your Discord server'),
        ('chosen', 'Harbour is chosen. Start the copy', 'Bring Harbour'),
      ]) {
        final opened = <Uri>[];
        final rig = await _home(
          tester,
          setup: SetupFacts(
            spaceName: unnamedSpace,
            soundboardEnabled: true,
            hostMove: hostJson(state),
          ),
          opened: opened,
        );
        expect(find.text(_asks), findsNothing, reason: state);
        expect(find.text('What is this Space for?'), findsNothing);
        expect(find.textContaining(words), findsOneWidget, reason: state);
        expect(find.text('Import a server'), findsNothing, reason: 'once');
        final row = tester.getTopLeft(find.text(step));
        expect(row.dy, lessThan(tester.getTopLeft(find.text(_first)).dy));
        await _tap(tester, step);
        expect(opened, [Uri.parse('https://host.example/space/1/discord')]);
        await _leave(tester, rig);
      }
    });

    testWidgets('a bot that was thrown out is what the home speaks of', (
      tester,
    ) async {
      final rig = await _home(
        tester,
        setup: SetupFacts(
          import: importJson('running', {'bot_of_host': true}),
          hostMove: hostJson('copying', {'trouble': 'bot_gone'}),
        ),
      );
      expect(
        find.textContaining('The bot is no longer in Harbour.'),
        findsOneWidget,
      );
      expect(find.text('Add the bot to Harbour again'), findsOneWidget);
      await _leave(tester, rig);
    });

    testWidgets('one that has stopped says so', (tester) async {
      const words = 'The copy has stopped. What is here stays.';
      for (final trouble in [null, 'owner_changed']) {
        final rig = await _home(
          tester,
          setup: SetupFacts(
            import: importJson('cancelled', {'bot_of_host': true}),
            hostMove: hostJson('stopped', {'trouble': trouble}),
          ),
        );
        expect(find.textContaining(words), findsOneWidget);
        expect(find.text('Copy your Discord server again'), findsOneWidget);
        await _leave(tester, rig);
      }
    });

    testWidgets('where nobody hosts, nothing of it is there', (tester) async {
      final rig = await _home(
        tester,
        setup: SetupFacts(import: importJson('done')),
      );
      expect(find.textContaining('Bring '), findsNothing);
      await _leave(tester, rig);
    });
  });

  group('what the Space is for', () {
    const question = 'What is this Space for?';
    SetupFacts fresh({int others = 0, bool? soundboard = true}) =>
        SetupFacts(others: others, soundboardEnabled: soundboard);

    testWidgets('Work starts without a soundboard and changes nothing else', (
      tester,
    ) async {
      final rig = await _home(tester, setup: fresh());
      expect(find.text(question), findsOneWidget);
      await _tap(tester, 'Work');
      expect(find.text('No soundboard in calls.'), findsOneWidget);
      await _tap(tester, 'Continue');
      expect(rig.lastBody('PATCH', '/space/settings'), {
        'soundboard_enabled': false,
      });
      expect(find.text(question), findsNothing);
      expect(find.text(_list), findsOneWidget);
    });

    for (final (answer, press) in const [
      ('Friends', ['Friends', 'Continue']),
      ('Skip', ['Skip']),
    ]) {
      testWidgets('$answer changes nothing and is not asked again', (
        tester,
      ) async {
        final rig = await _home(tester, setup: fresh());
        for (final label in press) {
          await _tap(tester, label);
        }
        expect(rig.sent('PATCH', '/space/settings'), isEmpty);
        expect(find.text(question), findsNothing);

        rig.container.invalidate(adminSetupControllerProvider);
        await settleSetup(tester);
        expect(find.text(question), findsNothing);
      });
    }

    testWidgets('nobody is asked in a Space people are in already', (
      tester,
    ) async {
      await _home(tester, setup: fresh(others: 4));
      expect(find.text(question), findsNothing);
    });

    testWidgets('an older server has nothing to set, so nothing is asked', (
      tester,
    ) async {
      await _home(tester, setup: fresh(soundboard: null));
      expect(find.text(question), findsNothing);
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
