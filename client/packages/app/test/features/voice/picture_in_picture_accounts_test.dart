// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Picture-in-picture is one window per process: viewing another account
/// leaves the call owner's eligibility and window state alone.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/accounts/widgets/account_call_pill.dart';
import 'package:slimm_app/src/features/modules/providers/running_game.dart';
import 'package:slimm_app/src/features/modules/providers/web_app_host.dart';
import 'package:slimm_app/src/features/modules/providers/web_apps.dart';
import 'package:slimm_app/src/features/modules/widgets/running_game_page.dart'
    show runningGamePageKey;
import 'package:slimm_app/src/features/settings/providers/linked_accounts.dart'
    show externalUrlLauncherProvider;
import 'package:slimm_app/src/features/voice/providers/call_mini_player.dart';
import 'package:slimm_app/src/features/voice/providers/picture_in_picture.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/widgets/picture_in_picture_gate.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode;

import '../accounts/account_host_harness.dart';

const _channelName = 'top.npcserver.slimm/picture_in_picture';
const _a = 'https://first.example';
const _b = 'https://second.example';

final _eligible = StateProvider<bool>((ref) => false);
final _feed = StateProvider<MiniPlayerFeed?>((ref) => null);

List<Override> _overrides() => [
  pictureInPictureEligibleProvider.overrideWith((ref) => ref.watch(_eligible)),
  floatingFeedProvider.overrideWith((ref) => ref.watch(_feed)),
  pictureInPictureChannelProvider.overrideWith((ref) {
    final channel = PictureInPictureChannel(isAndroid: true);
    ref.onDispose(channel.dispose);
    return channel;
  }),
  // A phone has no view for a web app, so one hands off to the browser.
  webAppHostProvider.overrideWithValue(null),
  externalUrlLauncherProvider.overrideWithValue(
    (_, {mode = LaunchMode.platformDefault}) async => true,
  ),
  webAppsProvider.overrideWith(
    (ref, id) async => const [
      api.WebApp(moduleId: 'arena', title: 'Arena', maxPlayers: 9, playing: 0),
    ],
  ),
  webAppSessionOpenerProvider.overrideWithValue(
    (_, _) async => const api.WebAppSession(
      pagePath: '/web-apps/arena/abc',
      socketPath: '/web-apps/socket',
      ticket: 't',
      expiresAtMs: 1,
    ),
  ),
];

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  late AccountHarness h;
  late List<bool> sent;

  setUp(() {
    sent = [];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel(_channelName),
      (call) async {
        if (call.method == 'setEligible') sent.add(call.arguments as bool);
        return null;
      },
    );
  });

  tearDown(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel(_channelName),
      null,
    );
    await h.dispose();
  });

  Future<void> nativeSetsPip(bool inPip) =>
      binding.defaultBinaryMessenger.handlePlatformMessage(
        _channelName,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('modeChanged', inPip),
        ),
        (_) {},
      );

  Future<void> nativeEntersPip() => nativeSetsPip(true);

  Future<ProviderContainer> twoAccountsWithCallOnFirst() async {
    h = AccountHarness(extraOverrides: _overrides());
    await h.seed(_a, user: 'ann', active: true);
    await h.seed(_b, user: 'bea');
    await h.boot();
    final first = h.host.runtimeFor(_a)!.container;
    first.read(testCallProvider.notifier).state = connectedCall;
    first.read(_eligible.notifier).state = true;
    first.read(pictureInPictureHostProvider);
    await pumpEventQueueTimes();
    return first;
  }

  test('opening another account keeps the call eligible to float', () async {
    final first = await twoAccountsWithCallOnFirst();
    expect(sent, [true]);

    await h.host.switchTo(_b);
    h.host.runtimeFor(_b)!.container.read(pictureInPictureHostProvider);
    await pumpEventQueueTimes();
    await h.host.switchTo(_a);
    await pumpEventQueueTimes();

    expect(sent, isNot(contains(false)));
    expect(first.read(pictureInPictureEligibleProvider), isTrue);
  });

  test('the window entering reaches the account that owns the call', () async {
    final first = await twoAccountsWithCallOnFirst();
    await h.host.switchTo(_b);
    final second = h.host.runtimeFor(_b)!.container;
    second.read(pictureInPictureHostProvider);
    await pumpEventQueueTimes();

    await nativeEntersPip();
    await pumpEventQueueTimes();

    expect(first.read(inPictureInPictureProvider), isTrue);
    expect(second.read(inPictureInPictureProvider), isFalse);
  });

  test('leaving the window clears the flag of a former call owner', () async {
    final first = await twoAccountsWithCallOnFirst();
    await h.host.switchTo(_b);
    final second = h.host.runtimeFor(_b)!.container;
    second.read(pictureInPictureHostProvider);
    await pumpEventQueueTimes();
    await nativeEntersPip();
    await pumpEventQueueTimes();
    expect(first.read(inPictureInPictureProvider), isTrue);

    first.read(testCallProvider.notifier).state = const VoiceFlags();
    second.read(testCallProvider.notifier).state = connectedCall;
    await pumpEventQueueTimes();
    await nativeSetsPip(false);
    await pumpEventQueueTimes();

    expect(first.read(inPictureInPictureProvider), isFalse);
  });

  test('a call that moves hands eligibility to its new owner', () async {
    final first = await twoAccountsWithCallOnFirst();
    await h.host.switchTo(_b);
    final second = h.host.runtimeFor(_b)!.container;
    second.read(pictureInPictureHostProvider);
    await pumpEventQueueTimes();
    expect(sent, [true]);

    first.read(testCallProvider.notifier).state = const VoiceFlags();
    second.read(testCallProvider.notifier).state = connectedCall;
    await pumpEventQueueTimes();

    expect(sent, [true, false]);
  });

  testWidgets(
    'floating from another account draws the call, not that account',
    (tester) async {
      final first =
          await tester.runAsync(twoAccountsWithCallOnFirst)
              as ProviderContainer;
      first.read(_feed.notifier).state = (
        identity: 'u-ada',
        name: 'Ada',
        kind: FeedKind.screenShare,
      );
      await tester.runAsync(() => h.host.switchTo(_b));
      final second = h.host.runtimeFor(_b)!.container;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: second,
          child: const MaterialApp(
            home: PictureInPictureGate(
              child: Text('second account', key: Key('routed')),
            ),
          ),
        ),
      );
      expect(find.byKey(pictureInPictureFeedKey), findsNothing);

      await tester.runAsync(() async {
        await nativeEntersPip();
        await pumpEventQueueTimes();
      });
      await tester.pump();

      expect(find.byKey(pictureInPictureFeedKey), findsOneWidget);
      expect(find.byKey(const Key('routed')), findsNothing);
    },
  );

  testWidgets('the app hides the pill of a call on another account while that '
      'call floats', (tester) async {
    final first =
        await tester.runAsync(twoAccountsWithCallOnFirst) as ProviderContainer;
    first.read(_feed.notifier).state = (
      identity: 'u-ada',
      name: 'Ada',
      kind: FeedKind.screenShare,
    );
    await tester.runAsync(() => h.host.switchTo(_b));
    await tester.pumpWidget(
      Stack(
        textDirection: TextDirection.ltr,
        children: [
          UncontrolledProviderScope(
            container: h.host.runtimeFor(_b)!.container,
            child: MaterialApp(
              theme: buildTheme(Brightness.light, AppTokens.light),
              builder: appChromeBuilder,
              home: const Text('second account'),
            ),
          ),
          // The root keeps a scope for the account out of view, as here.
          UncontrolledProviderScope(
            container: first,
            child: const SizedBox.shrink(),
          ),
        ],
      ),
    );
    await tester.pump();
    expect(find.byKey(AccountCallPill.pillKey), findsOneWidget);

    await tester.runAsync(() async {
      await nativeEntersPip();
      await pumpEventQueueTimes();
    });
    // Another account's change is taken one frame after its own scope's.
    await tester.pump();
    await tester.pump();
    expect(find.byKey(pictureInPictureFeedKey), findsOneWidget);
    expect(find.byKey(AccountCallPill.pillKey), findsNothing);

    await tester.runAsync(() async {
      await nativeSetsPip(false);
      await pumpEventQueueTimes();
    });
    await tester.pump();
    await tester.pump();
    expect(find.byKey(AccountCallPill.pillKey), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  for (final callHere in [true, false]) {
    testWidgets('a web app handed to the browser does not cover the floating '
        'call of ${callHere ? 'its own' : 'another'} account', (tester) async {
      const words = 'This app opened in your browser.';
      final first =
          await tester.runAsync(twoAccountsWithCallOnFirst)
              as ProviderContainer;
      first.read(_feed.notifier).state = (
        identity: 'u-ada',
        name: 'Ada',
        kind: FeedKind.screenShare,
      );
      if (!callHere) await tester.runAsync(() => h.host.switchTo(_b));
      final shown = callHere ? first : h.host.runtimeFor(_b)!.container;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: shown,
          child: MaterialApp(
            theme: buildTheme(Brightness.light, AppTokens.light),
            builder: appChromeBuilder,
            home: const Text('home'),
          ),
        ),
      );
      shown.read(runningGameProvider.notifier).enter('c1', 'arena');
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.text(words), findsOneWidget);
      final page = tester.state(find.byKey(runningGamePageKey('c1', 'arena')));

      await tester.runAsync(() async {
        await nativeEntersPip();
        await pumpEventQueueTimes();
      });
      await tester.pump();
      await tester.pump();
      expect(find.byKey(pictureInPictureFeedKey), findsOneWidget);
      expect(find.text(words), findsNothing);
      expect(find.text('Open again'), findsNothing);

      await tester.runAsync(() async {
        await nativeSetsPip(false);
        await pumpEventQueueTimes();
      });
      await tester.pump();
      await tester.pump();
      expect(find.text(words), findsOneWidget);
      expect(
        tester.state(find.byKey(runningGamePageKey('c1', 'arena'))),
        same(page),
        reason: 'a page mounted anew would open the browser again',
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }
}
