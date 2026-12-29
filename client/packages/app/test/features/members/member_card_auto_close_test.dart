// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The pop-up card closes after 30 s without window focus, unless something
/// in it would be lost; a phone sheet stays.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/desktop/desktop_window_port.dart';
import 'package:slimm_app/src/features/members/widgets/member_card_auto_close.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile_note_field.dart';
import 'package:slimm_app/src/features/voice/providers/popout_window.dart';
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';
import '../../support/member_card_menu.dart';
import '../../support/member_card_rig.dart';
import '../../support/profile_card_people.dart';
import '../../support/reduced_motion_harness.dart';
import '../../support/window_lifecycle.dart';
import '../voice/voice_controller_harness.dart' show tokens;

const _anchor = Key('anchor');
final _card = find.text('Message');

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Opens the card from a focused button, as a row would.
Future<(AppLifecycleNotifier, FocusNode)> _open(
  WidgetTester tester, {
  double width = 900,
}) async {
  tester.view.physicalSize = Size(width, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final window = windowIn(AppLifecycleState.resumed);
  final person = cardPeople['everything']!;
  final container = ProviderContainer(
    overrides: [
      ...person.overrides(await cardArt(tester)),
      windowLifecycle(window),
      mobileLifecycleHostProvider.overrideWithValue(false),
    ],
  );
  addTearDown(container.dispose);
  final node = FocusNode();
  addTearDown(node.dispose);
  await tester.pumpWidget(
    reducedMotionRouterApp(
      container: container,
      size: Size(width, 1600),
      router: GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: TextButton(
                  key: _anchor,
                  focusNode: node,
                  onPressed: () {},
                  child: const Text('row'),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
  node.requestFocus();
  await tester.pump();
  unawaited(
    showMemberProfile(
      tester.element(find.byKey(_anchor)),
      profile: person.profile,
    ),
  );
  await _frames(tester);
  return (window, node);
}

Future<void> _wait(WidgetTester tester, int seconds) async {
  await tester.pump(Duration(seconds: seconds));
  await _frames(tester);
}

/// A note field under the closing wrapper, edited and then left by the window.
Future<List<String>> _leaveNote(
  WidgetTester tester, {
  required void Function() onClose,
  int status = 200,
  Duration delay = Duration.zero,
}) async {
  final window = windowIn(AppLifecycleState.resumed);
  final puts = <String>[];
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: tokens)),
      windowLifecycle(window),
      mobileLifecycleHostProvider.overrideWithValue(false),
      mockApiOverride((request) async {
        if (request.method == 'PUT') {
          puts.add(request.body);
          await Future<void>.delayed(delay);
          if (status != 200) return http.Response('{"error":"x"}', status);
        }
        return http.Response(
          jsonEncode({'body': 'old', 'updated_at': 1}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: MemberCardAutoClose(
            onClose: onClose,
            child: const MemberProfileNoteField(subjectId: 'user-maya'),
          ),
        ),
      ),
    ),
  );
  await _frames(tester);
  await tester.enterText(
    find.byWidgetPredicate((w) => w is TextField && !w.readOnly),
    'new',
  );
  await tester.pump();
  window.setFocused(false);
  // The framework parks the keyboard when the app stops being the active one.
  FocusManager.instance.primaryFocus?.unfocus();
  return puts;
}

void main() {
  testWidgets('30 s without focus closes it and focus goes back', (
    tester,
  ) async {
    final (window, node) = await _open(tester);
    window.setFocused(false);

    await _wait(tester, 29);
    expect(_card, findsOneWidget);
    await _wait(tester, 2);

    expect(_card, findsNothing);
    expect(node.hasPrimaryFocus, isTrue);
  });

  testWidgets('a focused window keeps it, and coming back starts anew', (
    tester,
  ) async {
    final (window, _) = await _open(tester);
    await _wait(tester, 300);
    expect(_card, findsOneWidget);

    window.setFocused(false);
    await _wait(tester, 20);
    window.setFocused(true);
    await _wait(tester, 60);
    window.setFocused(false);
    await _wait(tester, 20);
    expect(_card, findsOneWidget);

    await _wait(tester, 11);
    expect(_card, findsNothing);
  });

  testWidgets('a phone sheet stays', (tester) async {
    final (window, _) = await _open(tester, width: 390);
    window.setFocused(false);
    await _wait(tester, 120);

    expect(_card, findsOneWidget);
  });

  testWidgets('an unsaved private note keeps it open', (tester) async {
    final (window, _) = await _open(tester);
    final note = find.text('Lent them the big atlas in October.');
    await tester.enterText(note, 'half a sentence');
    window.setFocused(false);
    await _wait(tester, 120);

    expect(_card, findsOneWidget);
    await tester.enterText(
      find.text('half a sentence'),
      'Lent them the big atlas in October.',
    );
    await _wait(tester, 31);
    expect(_card, findsNothing);
  });

  testWidgets('an open menu keeps it open', (tester) async {
    final (window, _) = await _open(tester);
    await openCardMore(tester);
    window.setFocused(false);
    await _wait(tester, 120);

    expect(_card, findsOneWidget);
    expect(find.text('Report user'), findsOneWidget);
  });

  testWidgets('a dialog over the card keeps it open', (tester) async {
    final (window, _) = await _open(tester);
    unawaited(
      showDialog<void>(
        context: tester.element(find.byKey(_anchor)),
        builder: (_) => const Text('are you sure'),
      ),
    );
    await _frames(tester);
    window.setFocused(false);
    await _wait(tester, 120);

    expect(_card, findsOneWidget);
    Navigator.of(tester.element(find.text('are you sure'))).pop();
    await _wait(tester, 31);
    expect(_card, findsNothing);
  });

  testWidgets('a held volume slider keeps it open', (tester) async {
    final window = windowIn(AppLifecycleState.resumed);
    var closed = 0;
    final rig = MemberCardRig(
      member: maya,
      permissions: modPerms,
      overrides: [
        windowLifecycle(window),
        mobileLifecycleHostProvider.overrideWithValue(false),
      ],
    );
    await rig.pumpCard(tester, onDone: () => closed++);
    await rig.joinCall(tester);
    final press = await tester.startGesture(
      tester.getCenter(
        find
            .byWidgetPredicate((w) => w is AppSlider && w.semanticLabel != null)
            .first,
      ),
    );
    window.setFocused(false);
    await _wait(tester, 120);
    expect(closed, 0);

    await press.up();
    await _wait(tester, 31);
    expect(closed, 1);
    await rig.leave(tester);
  });

  testWidgets('a focused pop-out of the app holds it open', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final events = StreamController<DesktopWindowEventKind>.broadcast();
    addTearDown(events.close);
    var closed = 0;
    var popOutFocused = true;
    final rig = MemberCardRig(
      member: maya,
      overrides: [
        mobileLifecycleHostProvider.overrideWithValue(false),
        lifecycleWindowEventsProvider.overrideWithValue(events.stream),
      ],
    );
    await rig.pumpCard(tester, onDone: () => closed++);
    rig.container.read(popOutFocusProvider).add(() => popOutFocused);
    // window_manager speaks of the main window only; the app itself stays resumed.
    events.add(DesktopWindowEventKind.blur);
    await _wait(tester, 120);
    expect(closed, 0);

    popOutFocused = false;
    await _wait(tester, 31);
    expect(closed, 1);
  });

  testWidgets('a note saved by leaving the window lets it close', (
    tester,
  ) async {
    var closed = 0;
    final puts = await _leaveNote(tester, onClose: () => closed++);
    await _wait(tester, 29);
    expect(closed, 0);
    await _wait(tester, 2);
    expect((closed, puts.length), (1, 1));
  });

  testWidgets('a note that could not be saved keeps it', (tester) async {
    var closed = 0;
    await _leaveNote(tester, status: 500, onClose: () => closed++);
    await _wait(tester, 95);
    expect(closed, 0);
    // Going away it tries the note once more; that request's own time limit runs out here.
    await tester.pumpWidget(const SizedBox());
    await _wait(tester, 46);
  });

  testWidgets('a slow save keeps it open and goes out once', (tester) async {
    var closed = 0;
    final puts = await _leaveNote(
      tester,
      delay: const Duration(seconds: 35),
      onClose: () => closed++,
    );
    await _wait(tester, 32);
    expect(closed, 0);
    await _wait(tester, 33);
    expect(closed, 1);
    await tester.pumpWidget(const SizedBox());
    await _wait(tester, 90);
    expect(puts, hasLength(1));
  });

  testWidgets('coming back at 29 s starts over, for each card', (tester) async {
    final window = windowIn(AppLifecycleState.resumed);
    final rig = MemberCardRig(
      member: maya,
      overrides: [
        windowLifecycle(window),
        mobileLifecycleHostProvider.overrideWithValue(false),
      ],
    );
    await rig.pumpCard(tester);
    // The rig's own card is the page; the ones that count are opened over it.
    BuildContext host() => tester.element(
      find.byWidgetPredicate((w) => w is Scaffold && w.body != null).first,
    );
    int cards() => find
        .byWidgetPredicate((w) => w is MemberCardAutoClose && w.key == null)
        .evaluate()
        .length;
    unawaited(showMemberProfile(host(), profile: maya));
    await _frames(tester);
    expect(cards(), 2);
    for (var i = 0; i < 4; i++) {
      window.setFocused(false);
      await _wait(tester, 29);
      window.setFocused(true);
      await _wait(tester, 1);
    }
    expect(cards(), 2);
    window.setFocused(false);
    await _wait(tester, 20);
    Navigator.of(host()).pop();
    await _frames(tester);
    unawaited(showMemberProfile(host(), profile: bot));
    await _frames(tester);
    await _wait(tester, 15);
    expect(cards(), 2, reason: 'the first card took the second along');
    // Minimised or in a hidden tab is still out of focus.
    window.didChangeAppLifecycleState(AppLifecycleState.hidden);
    await _wait(tester, 16);
    expect(cards(), 1);
    expect(tester.takeException(), isNull);
  });
}
