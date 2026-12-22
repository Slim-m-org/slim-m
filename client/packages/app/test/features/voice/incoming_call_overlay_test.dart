// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// `IncomingCallOverlay`: rendered above the routed tree regardless of
/// window width or which route is current, both actions reachable at every
/// width, Escape declines, accept both opens the DM's call pane and
/// navigates there, and a new ring raises and focuses the desktop window.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/desktop/desktop_window_shell.dart';
import 'package:slimm_app/src/features/voice/providers/dm_call_ring_controller.dart';
import 'package:slimm_app/src/features/voice/providers/ring_cover.dart';
import 'package:slimm_app/src/providers/app_lock_controller.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/features/voice/screens/dm_call_pane.dart';
import 'package:slimm_app/src/features/voice/widgets/incoming_call_back_guard.dart';
import 'package:slimm_app/src/features/voice/widgets/incoming_call_overlay.dart';
import 'package:slimm_app/src/widgets/app_lock_gate.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../desktop/support/fake_desktop_window_port.dart';
import '../../desktop/support/desktop_shell_fixture.dart';

const _tokens = api.TokenPair(
  userId: 'me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

/// Real ring/timeout logic, network calls swapped out: [decline] would
/// otherwise reach a server that does not exist here.
class _TestDmCallRingController extends DmCallRingController {
  _TestDmCallRingController(super.ref);

  int declineCalls = 0;

  @override
  Future<void> ensureChannelLoaded(String channelId) async {}

  @override
  Future<void> decline(IncomingDmCallRing ring) async {
    declineCalls++;
    dismissIncoming();
  }
}

/// The lock, set by hand; only [state] matters to what sits under the lock screen.
class _Lock extends StateNotifier<bool> implements AppLockController {
  _Lock() : super(false);

  void set(bool locked) => state = locked;

  @override
  Future<UnlockOutcome> tryUnlock({String reason = ''}) async =>
      UnlockOutcome.cancelled;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// The app sets this too, so a pushed page shows in the location.
void _reflectPushes() {
  final before = GoRouter.optionURLReflectsImperativeAPIs;
  GoRouter.optionURLReflectsImperativeAPIs = true;
  addTearDown(() => GoRouter.optionURLReflectsImperativeAPIs = before);
}

GoRouter _router(Widget home) => GoRouter(
  initialLocation: '/channels',
  routes: [
    GoRoute(path: '/channels', builder: (_, __) => home),
    GoRoute(
      path: Routes.channelPattern,
      builder: (_, __) => const Placeholder(),
    ),
  ],
);

String _where(GoRouter router) =>
    router.routeInformationProvider.value.uri.toString();

class _Setup {
  _Setup(this.container, this.events, this.ring, this.router, this.lock);

  final ProviderContainer container;
  final StreamController<api.ServerEvent> events;
  final _TestDmCallRingController ring;
  final GoRouter router;
  final _Lock lock;
}

Future<_Setup> _pump(
  WidgetTester tester, {
  double width = 1200,
  DesktopWindowShell? shell,
  Widget home = const Placeholder(),
}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final router = _router(home);
  final events = StreamController<api.ServerEvent>.broadcast();
  addTearDown(events.close);
  late _TestDmCallRingController ringController;
  final lock = _Lock();

  final container = ProviderContainer(
    overrides: [
      appLockControllerProvider.overrideWith((ref) => lock),
      if (shell != null) desktopWindowShellProvider.overrideWithValue(shell),
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      liveEventsProvider.overrideWithValue(events.stream),
      routerProvider.overrideWithValue(router),
      dmCallRingControllerProvider.overrideWith((ref) {
        ringController = _TestDmCallRingController(ref);
        return ringController;
      }),
      userProfileProvider('caller-2').overrideWith(
        (ref) async => const api.UserProfile(
          id: 'caller-2',
          username: 'bob',
          displayName: 'Bob',
          createdAt: 0,
        ),
      ),
      userProfileProvider('caller-1').overrideWith(
        (ref) async => const api.UserProfile(
          id: 'caller-1',
          username: 'alice',
          displayName: 'Alice',
          createdAt: 0,
        ),
      ),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: router,
        // The gate and the guard above the router, as appChromeBuilder mounts them.
        builder: (context, child) => AppLockGate(
          child: IncomingCallBackGuard(
            child: Stack(children: [child!, const IncomingCallOverlay()]),
          ),
        ),
      ),
    ),
  );
  await tester.pump();

  return _Setup(container, events, ringController, router, lock);
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _emitRing(_Setup s) => s.events.add(
  const api.CallRinging(
    channelId: 'dm-1',
    ringId: 'ring-1',
    callerId: 'caller-1',
  ),
);

List<String> _readOut(WidgetTester tester) {
  final labels = <String>[];
  void visit(SemanticsNode node) {
    if (node.label.isNotEmpty) labels.add(node.label);
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(
    tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!,
  );
  return labels;
}

void main() {
  testWidgets('nothing renders while no ring is incoming', (tester) async {
    await _pump(tester);
    expect(find.text('Incoming call'), findsNothing);
  });

  testWidgets('a wide window shows the caller and both actions', (
    tester,
  ) async {
    final s = await _pump(tester, width: 1200);
    _emitRing(s);
    await tester.pumpAndSettle();

    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Incoming call'), findsOneWidget);
    expect(find.bySemanticsLabel('Decline'), findsOneWidget);
    expect(find.bySemanticsLabel('Accept'), findsOneWidget);
  });

  testWidgets('a compact window still shows both actions', (tester) async {
    final s = await _pump(tester, width: 400);
    _emitRing(s);
    await tester.pumpAndSettle();

    expect(find.text('Alice'), findsOneWidget);
    expect(find.bySemanticsLabel('Decline'), findsOneWidget);
    expect(find.bySemanticsLabel('Accept'), findsOneWidget);
  });

  testWidgets('accepting opens the DM call pane and navigates there', (
    tester,
  ) async {
    final s = await _pump(tester);
    _emitRing(s);
    await tester.pumpAndSettle();

    await tester.tap(find.bySemanticsLabel('Accept'));
    await tester.pumpAndSettle();

    expect(s.container.read(dmCallOpenProvider), 'dm-1');
    expect(_where(s.router), Routes.channel('dm-1'));
    expect(
      find.text('Incoming call'),
      findsNothing,
      reason: 'accepting dismisses the ring the same way the old banner did',
    );
  });

  testWidgets('declining reaches the ring controller and clears the overlay', (
    tester,
  ) async {
    final s = await _pump(tester);
    _emitRing(s);
    await tester.pumpAndSettle();

    await tester.tap(find.bySemanticsLabel('Decline'));
    await tester.pumpAndSettle();

    expect(s.ring.declineCalls, 1);
    expect(find.text('Incoming call'), findsNothing);
  });

  testWidgets('Escape declines with no tab stop needed first', (tester) async {
    final s = await _pump(tester);
    _emitRing(s);
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(s.ring.declineCalls, 1);
    expect(find.text('Incoming call'), findsNothing);
  });

  for (final lockedFirst in [true, false]) {
    final when = lockedFirst ? 'before' : 'after';
    testWidgets('Escape on the lock screen leaves a ring alone, locked $when', (
      tester,
    ) async {
      final s = await _pump(tester);
      if (lockedFirst) s.lock.set(true);
      _emitRing(s);
      await _frames(tester);
      s.lock.set(true);
      await _frames(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(tester);
      expect(s.ring.declineCalls, 0);

      s.lock.set(false);
      await _frames(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(s.ring.declineCalls, 1);
    });
  }

  testWidgets('a ring leaves the keyboard with an open dialog or palette', (
    tester,
  ) async {
    final s = await _pump(tester);
    final field = FocusNode(debugLabel: 'palette search');
    addTearDown(field.dispose);
    unawaited(
      showGeneralDialog<void>(
        context: s.router.routerDelegate.navigatorKey.currentContext!,
        pageBuilder: (_, __, ___) => Material(
          child: TextField(
            key: const Key('palette-search'),
            focusNode: field,
            autofocus: true,
          ),
        ),
      ),
    );
    await _frames(tester);
    expect(field.hasPrimaryFocus, isTrue, reason: 'sanity: the field has it');

    _emitRing(s);
    await _frames(tester);

    expect(find.text('Incoming call'), findsOneWidget);
    expect(field.hasPrimaryFocus, isTrue);
    await tester.enterText(find.byKey(const Key('palette-search')), 'squad');
    expect(find.text('squad'), findsOneWidget);
  });

  testWidgets('a ring leaves the keyboard with someone typing a message', (
    tester,
  ) async {
    final composer = FocusNode(debugLabel: 'composer');
    addTearDown(composer.dispose);
    final s = await _pump(
      tester,
      home: Material(
        child: TextField(
          key: const Key('composer'),
          focusNode: composer,
          autofocus: true,
        ),
      ),
    );
    await _frames(tester);
    expect(composer.hasPrimaryFocus, isTrue, reason: 'sanity: typing there');

    _emitRing(s);
    await _frames(tester);
    expect(find.text('Incoming call'), findsOneWidget);
    expect(composer.hasPrimaryFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _frames(tester);
    expect(s.ring.declineCalls, 0, reason: 'Escape was meant for the field');
    expect(find.text('Incoming call'), findsOneWidget);
  });

  testWidgets('a second ring replaces the card and is the one accepted', (
    tester,
  ) async {
    final s = await _pump(tester);
    _emitRing(s);
    await _frames(tester);
    expect(find.text('Alice'), findsOneWidget);

    s.events.add(
      const api.CallRinging(
        channelId: 'dm-2',
        ringId: 'ring-2',
        callerId: 'caller-2',
      ),
    );
    await _frames(tester);
    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('Alice'), findsNothing);

    await tester.tap(find.bySemanticsLabel('Accept'));
    await _frames(tester);
    expect(s.container.read(dmCallOpenProvider), 'dm-2');
    expect(_where(s.router), Routes.channel('dm-2'));
  });

  testWidgets('the card follows the window across the compact width', (
    tester,
  ) async {
    final s = await _pump(tester, width: 1200);
    _emitRing(s);
    await _frames(tester);
    final label = find.text('Incoming call');
    expect(tester.getTopLeft(label).dy, lessThan(100));

    tester.view.physicalSize = const Size(400, 900);
    await _frames(tester);
    expect(tester.getTopLeft(label).dy, greaterThan(300));
    expect(s.ring.declineCalls, 0);
  });

  testWidgets('a new ring raises and focuses an active desktop window', (
    tester,
  ) async {
    final port = FakeDesktopWindowPort();
    final s = await _pump(tester, shell: shellFor(port, active: true));
    expect(port.showCalls, 0);
    expect(port.focusCalls, 0);

    _emitRing(s);
    await tester.pumpAndSettle();

    expect(port.showCalls, 1);
    expect(port.focusCalls, 1);
  });

  testWidgets('an inactive desktop shell is never asked to focus anything', (
    tester,
  ) async {
    final port = FakeDesktopWindowPort();
    final s = await _pump(tester, shell: shellFor(port));
    _emitRing(s);
    await tester.pumpAndSettle();

    expect(port.showCalls, 0);
    expect(port.focusCalls, 0);
  });

  testWidgets('system back during a full-screen ring changes nothing', (
    tester,
  ) async {
    _reflectPushes();
    final s = await _pump(tester, width: 400);
    unawaited(s.router.push(Routes.channel('dm-9')));
    await tester.pump(const Duration(milliseconds: 400));
    _emitRing(s);
    await tester.pump();
    await _frames(tester);

    expect(await tester.binding.handlePopRoute(), isTrue);
    await _frames(tester);

    expect(_where(s.router), Routes.channel('dm-9'));
    expect(find.text('Alice'), findsOneWidget);
    expect(s.ring.declineCalls, 0);

    s.container.read(dmCallRingControllerProvider.notifier).dismissIncoming();
    await _frames(tester);
    expect(await tester.binding.handlePopRoute(), isTrue);
    await _frames(tester);
    expect(_where(s.router), '/channels');
  });

  testWidgets(
    'a full-screen ring on the channel list keeps back with Flutter',
    (tester) async {
      final handles = <bool>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'SystemNavigator.setFrameworkHandlesBack') {
            handles.add(call.arguments as bool);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final s = await _pump(tester, width: 400);
      await tester.pump();
      expect(handles.isEmpty || handles.last == false, isTrue);

      _emitRing(s);
      await tester.pump();
      await _frames(tester);
      expect(handles.last, isTrue);
      expect(s.container.read(ringCoverProvider).covering, isTrue);

      s.container.read(dmCallRingControllerProvider.notifier).dismissIncoming();
      await _frames(tester);
      expect(handles.last, isFalse);
    },
  );

  testWidgets('system back is left to the app under a wide ring card', (
    tester,
  ) async {
    _reflectPushes();
    final s = await _pump(tester, width: 1200);
    unawaited(s.router.push(Routes.channel('dm-9')));
    await tester.pump(const Duration(milliseconds: 400));
    _emitRing(s);
    await tester.pump();
    await _frames(tester);

    await tester.binding.handlePopRoute();
    await _frames(tester);

    expect(_where(s.router), '/channels');
  });

  testWidgets('a full-screen ring reads as one caller and two buttons', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final s = await _pump(
      tester,
      width: 400,
      home: const Text('page behind the ring'),
    );
    _emitRing(s);
    await tester.pump();
    await _frames(tester);

    expect(_readOut(tester), ['Incoming call from Alice', 'Decline', 'Accept']);
    semantics.dispose();
  });
}
