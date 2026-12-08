// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Running uploads are summed for the pill and mirrored into the platform
/// keep-alive, so minimizing the app does not cut them off.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/composer/providers/upload_activity.dart';
import 'package:slimm_app/src/features/composer/widgets/composer.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_attachments.dart';
import 'package:slimm_app/src/features/composer/widgets/upload_activity_pill.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart';

import 'composer_harness.dart';

const _channel = MethodChannel('test/upload_activity_keep_alive');

typedef _Calls = List<MethodCall>;

_Calls _recordCalls() {
  final calls = <MethodCall>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, (call) async {
        calls.add(call);
        return null;
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null),
  );
  return calls;
}

UploadKeepAlive _keepAlive() =>
    UploadKeepAlive(channel: _channel, isAndroid: true, isIOS: false);

UploadActivity _activity({DateTime Function()? clock}) {
  final container = ProviderContainer(
    overrides: [
      uploadKeepAliveProvider.overrideWithValue(_keepAlive()),
      uploadActivityProvider.overrideWith(() => UploadActivity(clock: clock)),
    ],
  );
  addTearDown(container.dispose);
  container.listen(uploadActivityProvider, (_, _) {});
  return container.read(uploadActivityProvider.notifier);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('UploadActivity', () {
    test('sums files and bytes into one line', () {
      final calls = _recordCalls();
      final activity = _activity();

      activity.begin('a', channelId: 'c1', total: 100);
      expect(activity.state.label, 'Uploading 1 file, 0%');
      activity.begin('b', channelId: 'c2', total: 300);
      activity.progress('a', 100);
      activity.progress('b', 100);

      expect(activity.state.files, 2);
      expect(activity.state.percent, 50);
      expect(activity.state.label, 'Uploading 2 files, 50%');
      expect(activity.state.channelIds, {'c1', 'c2'});
      expect(calls.first.arguments, {
        'text': 'Uploading 1 file, 0%',
        'percent': 0,
      });
    });

    test('the notification refreshes at most once per interval', () {
      final calls = _recordCalls();
      var now = DateTime(2026);
      final activity = _activity(clock: () => now);
      activity.begin('a', channelId: 'c1', total: 100);
      calls.clear();

      activity.progress('a', 10);
      activity.progress('a', 20);
      expect(calls, isEmpty);

      now = now.add(const Duration(seconds: 2));
      activity.progress('a', 30);
      expect(calls.single.arguments, {
        'text': 'Uploading 1 file, 30%',
        'percent': 30,
      });
    });

    test('the hold ends when the last upload does, even by failing', () async {
      final calls = _recordCalls();
      final activity = _activity();

      await expectLater(
        activity.track<void>(
          'a',
          channelId: 'c1',
          total: 10,
          upload: (_) async => throw StateError('refused'),
        ),
        throwsStateError,
      );

      expect(activity.state.isActive, isFalse);
      expect(calls.map((c) => c.method), ['show', 'hide']);
    });

    test(
      'a hold keeps the process past the last upload until released',
      () async {
        final calls = _recordCalls();
        final activity = _activity();
        final release = activity.hold();

        await activity.track<void>(
          'a',
          channelId: 'c1',
          total: 10,
          upload: (_) async {},
        );
        expect(calls.map((c) => c.method), ['show']);

        release();
        release();
        expect(calls.map((c) => c.method), ['show', 'hide']);
      },
    );
  });

  testWidgets('a staged file holds the process until it is uploaded', (
    tester,
  ) async {
    final calls = _recordCalls();
    tester.view.physicalSize = const Size(1000, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      composerHarness(
        controller: TextEditingController(),
        sends: Sends(),
        platform: TargetPlatform.linux,
        extraOverrides: [
          uploadKeepAliveProvider.overrideWithValue(_keepAlive()),
        ],
      ),
    );
    await tester.pump();
    final container = ProviderScope.containerOf(
      tester.element(find.byWidgetPredicate((w) => w is Composer)),
    );

    await container
        .read(attachmentStagingProvider('c1'))
        .stage(Uint8List(4), 'a.png');
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    expect(calls.map((c) => c.method), ['show', 'hide']);
    expect(container.read(uploadActivityProvider).isActive, isFalse);
  });

  group('UploadActivityPill', () {
    Future<(ProviderContainer, GoRouter)> pump(WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final router = GoRouter(
        initialLocation: '/channels/c1',
        routes: [
          GoRoute(
            path: '/channels/:id',
            builder: (_, state) =>
                Text('channel ${state.pathParameters['id']}'),
          ),
        ],
      );
      addTearDown(router.dispose);
      final container = ProviderContainer(
        overrides: [
          routerProvider.overrideWithValue(router),
          uploadKeepAliveProvider.overrideWithValue(_keepAlive()),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            theme: buildTheme(Brightness.light, AppTokens.light),
            builder: (context, child) => Stack(
              children: [
                child!,
                const Positioned.fill(child: UploadActivityPill()),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      return (container, router);
    }

    testWidgets(
      'stays away in the channel that is uploading, shows elsewhere',
      (tester) async {
        _recordCalls();
        final (container, router) = await pump(tester);
        container
            .read(uploadActivityProvider.notifier)
            .begin('a', channelId: 'c1', total: 100);
        await tester.pump();
        expect(find.byKey(UploadActivityPill.pillKey), findsNothing);

        router.go('/channels/c2');
        await tester.pump();
        await tester.pump();
        expect(find.byKey(UploadActivityPill.pillKey), findsOneWidget);
        expect(find.text('Uploading 1 file, 0%'), findsOneWidget);

        await tester.tap(find.byKey(UploadActivityPill.pillKey));
        await tester.pump();
        await tester.pump();
        expect(find.text('channel c1'), findsOneWidget);
        expect(find.byKey(UploadActivityPill.pillKey), findsNothing);
      },
    );
  });
}
