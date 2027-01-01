// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A link that comes back gets one window: the one that is open goes on, else
/// one opens. Settings is never pushed to hold it, through the real router.
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/deep_links.dart';
import 'package:slimm_app/src/discord_link_callback.dart';
import 'package:slimm_app/src/features/settings/providers/discord_link_finish.dart';
import 'package:slimm_app/src/features/settings/providers/link_finish.dart';
import 'package:slimm_app/src/features/settings/providers/link_service.dart';
import 'package:slimm_app/src/features/settings/providers/linked_accounts.dart';
import 'package:slimm_app/src/features/settings/widgets/link_modal.dart';
import 'package:slimm_app/src/providers/app_lock_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/widgets/launch_cover.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode;

import '../../support/async_wait.dart';

const _tokens = TokenPair(
  userId: 'user-1',
  accessToken: 'access-1',
  refreshToken: 'refresh-1',
  accessExpiresAt: 1 << 50,
);

const _code = 'ABCDEFGHJKLMNPQRSTUVWXYZ2';
final _delivered = Uri.parse('slimm://discord-link?code=$_code');

class _Lock extends AppLockController {
  _Lock(super.host);

  set locked(bool value) => state = value;
}

class _Rig {
  _Rig(this.container, this.links, this.db);

  final ProviderContainer container;
  final StreamController<Uri> links;
  final SlimmDatabase db;
  final completions = <String>[];
  final covered = ValueNotifier(false);
  late final _Lock lock;
  Completer<void>? held;
  int completeStatus = 200;

  String get location => container.read(routerProvider).state.uri.toString();
  int get pages => container
      .read(routerProvider)
      .routerDelegate
      .currentConfiguration
      .matches
      .length;
}

Future<_Rig> _pump(
  WidgetTester tester,
  Size size, {
  bool linkFirst = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final links = StreamController<Uri>.broadcast(sync: true);
  final db = SlimmDatabase(NativeDatabase.memory());
  late final _Rig rig;
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      databaseProvider.overrideWith((ref) => db),
      deepLinkUrisProvider.overrideWithValue(links.stream),
      appLockControllerProvider.overrideWith(
        (ref) => rig.lock = _Lock(AppLockHost.forRef(ref)),
      ),
      externalUrlLauncherProvider.overrideWithValue(
        (url, {mode = LaunchMode.platformDefault}) async => true,
      ),
      apiProvider.overrideWith((ref) {
        final api = SlimmApi(
          baseUrl: ref.watch(serverUrlProvider),
          session: ref.watch(sessionProvider),
          httpClient: MockClient((request) async {
            Object body = const <String, Object>{};
            if (request.url.path == '/me/links/discord/start') {
              body = {
                'url': 'https://example.test/discord',
                'expires_in_seconds': 600,
              };
            } else if (request.url.path == '/me/links/discord/complete') {
              rig.completions.add(request.body);
              await rig.held?.future;
              body = {
                'provider': 'discord',
                'username': 'mira',
                'linked_at': 1,
              };
            }
            final completes = request.url.path.endsWith('/complete');
            return http.Response(
              jsonEncode(body),
              completes ? rig.completeStatus : 200,
              headers: {'content-type': 'application/json'},
            );
          }),
        );
        ref.onDispose(api.close);
        return api;
      }),
    ],
  );
  rig = _Rig(container, links, db);
  container
      .read(chosenServerProvider.notifier)
      .restore(Uri.parse('https://chat.example'));
  container.read(sessionProvider).set(_tokens);
  addTearDown(DeepLinkListener.start(container).dispose);
  if (linkFirst) {
    links.add(_delivered);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    expect(container.read(LinkService.discord.status), isA<LinkDone>());
  }
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: ValueListenableBuilder(
        valueListenable: rig.covered,
        builder: (context, covered, child) => LaunchCover(
          covered: covered,
          cover: const SizedBox.shrink(),
          child: child!,
        ),
        child: MaterialApp.router(
          theme: buildTheme(Brightness.light, AppTokens.light),
          routerConfig: container.read(routerProvider),
        ),
      ),
    ),
  );
  await _settle(tester);
  return rig;
}

void _walk(List<AppLifecycleState> states) =>
    states.forEach(WidgetsBinding.instance.handleAppLifecycleStateChanged);

Future<void> _settle(WidgetTester tester) async {
  await pumpFrames(tester, frames: 6);
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 20)),
  );
  await pumpFrames(tester, frames: 6);
}

Future<void> _teardown(WidgetTester tester, _Rig rig) async {
  await tester.pumpWidget(const SizedBox());
  rig.container.dispose();
  await rig.links.close();
  await tester.pump(linkVisitLifetime);
  await rig.db.close();
}

final _window = find.byKey(const ValueKey('link-modal-discord'));

/// Opens the window the way its buttons do, over whatever page is up.
Future<void> _ask(WidgetTester tester, _Rig rig) async {
  final navigator = rig.container
      .read(routerProvider)
      .routerDelegate
      .navigatorKey
      .currentContext!;
  unawaited(showLinkModal(navigator, LinkService.discord, start: true));
  await _settle(tester);
}

void main() {
  for (final size in const [Size(390, 844), Size(1280, 800)]) {
    final at = '${size.width.toInt()} px';

    testWidgets('$at: a link with no window open opens one, and no page', (
      tester,
    ) async {
      final rig = await _pump(tester, size);
      rig.held = Completer<void>();
      final pages = rig.pages;

      rig.links.add(_delivered);
      await _settle(tester);

      expect(rig.location, Routes.channels);
      expect(rig.pages, pages);
      expect(_window, findsOneWidget);
      expect(find.text('Finishing...'), findsOneWidget);
      rig.held!.complete();
      await _settle(tester);
      expect(find.text('Discord is linked.'), findsOneWidget);
      await tester.pump(linkDoneShownFor);
      await _settle(tester);
      expect(_window, findsNothing);
      await _teardown(tester, rig);
    });

    testWidgets('$at: the open window goes on and stays in front', (
      tester,
    ) async {
      final rig = await _pump(tester, size);
      await _ask(tester, rig);
      expect(find.text('Open the page again'), findsOneWidget);
      rig.held = Completer<void>();
      final pages = rig.pages;

      rig.links.add(_delivered);
      await _settle(tester);

      expect(rig.pages, pages);
      expect(rig.location, Routes.channels);
      expect(_window, findsOneWidget);
      expect(ModalRoute.of(tester.element(_window))!.isCurrent, isTrue);
      expect(find.text('Finishing...'), findsOneWidget);
      rig.held!.complete();
      await _settle(tester);
      await tester.pump(linkDoneShownFor);
      await _settle(tester);
      expect(_window, findsNothing);
      await _teardown(tester, rig);
    });

    testWidgets('$at: the web redirect shows one window over the channels', (
      tester,
    ) async {
      final rig = await _pump(tester, size);
      rig.held = Completer<void>();

      rig.container.read(routerProvider).go('$discordLinkWebPath?code=$_code');
      await _settle(tester);

      expect(rig.location, Routes.channels);
      expect(rig.completions, hasLength(1));
      expect(_window, findsOneWidget);
      rig.held!.complete();
      await _settle(tester);
      await tester.pump(linkDoneShownFor);
      await _settle(tester);
      await _teardown(tester, rig);
    });
  }

  testWidgets('what went wrong shows in the same window, with a way again', (
    tester,
  ) async {
    final rig = await _pump(tester, const Size(1280, 800));
    await _ask(tester, rig);
    rig.completeStatus = 404;

    rig.links.add(_delivered);
    await _settle(tester);

    expect(_window, findsOneWidget);
    expect(find.text(linkCodeRefused), findsOneWidget);
    await tester.tap(find.text('Start again'));
    await _settle(tester);
    expect(find.text('Open the page again'), findsOneWidget);
    expect(_window, findsOneWidget);
    await _teardown(tester, rig);
  });

  testWidgets('Cancel closes the window and ends the attempt', (tester) async {
    final rig = await _pump(tester, const Size(390, 844));
    await _ask(tester, rig);

    await tester.ensureVisible(find.text('Cancel'));
    await tester.tap(find.text('Cancel'));
    await _settle(tester);

    expect(_window, findsNothing);
    expect(rig.container.read(LinkService.discord.status), isA<LinkIdle>());
    await _teardown(tester, rig);
  });

  testWidgets('a link that finished before the app was drawn still says so', (
    tester,
  ) async {
    final rig = await _pump(tester, const Size(390, 844), linkFirst: true);

    expect(_window, findsOneWidget);
    expect(find.text('Discord is linked.'), findsOneWidget);
    await tester.pump(linkDoneShownFor);
    await _settle(tester);
    expect(_window, findsNothing);
    await _teardown(tester, rig);
  });

  final hidden = <String, (void Function(_Rig), void Function(_Rig))>{
    'the app lock': (
      (rig) => rig.lock.locked = true,
      (rig) => rig.lock.locked = false,
    ),
    'the launch cover': (
      (rig) => rig.covered.value = true,
      (rig) => rig.covered.value = false,
    ),
    'a hidden window': (
      (_) => _walk([AppLifecycleState.inactive, AppLifecycleState.hidden]),
      (_) => _walk([AppLifecycleState.inactive, AppLifecycleState.resumed]),
    ),
  };
  for (final MapEntry(key: what, value: (hide, show)) in hidden.entries) {
    testWidgets('behind $what, linked waits to be seen', (tester) async {
      final rig = await _pump(tester, const Size(390, 844));
      rig.held = Completer<void>();
      rig.links.add(_delivered);
      await _settle(tester);
      hide(rig);
      await _settle(tester);

      rig.held!.complete();
      await _settle(tester);
      await tester.pump(linkDoneShownFor * 3);
      show(rig);
      await _settle(tester);

      expect(find.text('Discord is linked.'), findsOneWidget);
      await tester.pump(linkDoneShownFor);
      await _settle(tester);
      expect(_window, findsNothing);
      await _teardown(tester, rig);
    });
  }

  testWidgets('a refused link pressed again says so again, without asking', (
    tester,
  ) async {
    final rig = await _pump(tester, const Size(1280, 800));
    rig.completeStatus = 404;
    rig.links.add(_delivered);
    await _settle(tester);
    await tester.tapAt(const Offset(8, 8));
    await _settle(tester);
    expect(_window, findsNothing);

    rig.links.add(_delivered);
    await _settle(tester);

    expect(_window, findsOneWidget);
    expect(find.text(linkCodeRefused), findsOneWidget);
    expect(rig.completions, hasLength(1));
    await _teardown(tester, rig);
  });

  testWidgets('a pasted code shows progress, and comes back when refused', (
    tester,
  ) async {
    final rig = await _pump(tester, const Size(390, 844));
    await _ask(tester, rig);
    rig.held = Completer<void>();
    rig.completeStatus = 404;
    final field = find.byKey(const ValueKey('link-code-field-discord'));
    await tester.enterText(field, _code);
    await tester.ensureVisible(find.text('Link'));
    await tester.tap(find.text('Link'));
    await _settle(tester);

    expect(find.text('Finishing...'), findsOneWidget);
    expect(field, findsNothing);
    rig.held!.complete();
    await _settle(tester);
    expect(find.text(linkCodeRefused), findsOneWidget);
    expect(find.text(_code), findsOneWidget);
    await _teardown(tester, rig);
  });
}
