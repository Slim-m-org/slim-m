// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The upload pill stacks just below the in-call pill when both show.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_app/src/features/accounts/widgets/account_call_pill.dart';
import 'package:slimm_app/src/features/composer/providers/upload_activity.dart';
import 'package:slimm_app/src/features/composer/widgets/upload_activity_pill.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_platform/platform.dart';

import '../../ui_snapshot_support.dart';
import 'account_host_harness.dart';
import 'account_switcher_support.dart';

const _viewports = {'desktop': Size(1280, 800), 'phone': Size(390, 844)};

void main() {
  for (final MapEntry(key: name, value: size) in _viewports.entries) {
    for (final dark in [false, true]) {
      final theme = dark ? 'dark' : 'light';
      testWidgets('upload pill under the call pill, $name, $theme', (
        tester,
      ) async {
        final h = await twoServers(tester, size: size);
        final router = GoRouter(
          initialLocation: '/channels/c2',
          routes: [
            GoRoute(path: '/channels/:id', builder: (_, _) => const SizedBox()),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          HostRoot(
            host: h.host,
            dark: dark,
            boundary: snapshotBoundary,
            child: ProviderScope(
              overrides: [
                routerProvider.overrideWithValue(router),
                uploadActivityProvider.overrideWith(
                  (ref) => UploadActivity(
                    UploadKeepAlive(isAndroid: false, isIOS: false),
                  )..begin('a', channelId: 'c1', total: 100),
                ),
              ],
              child: const Stack(
                children: [
                  Positioned.fill(child: AccountCallPill()),
                  Positioned.fill(child: UploadActivityPill()),
                ],
              ),
            ),
          ),
        );
        h.host
                .runtimeFor('https://first.example')!
                .container
                .read(testCallProvider.notifier)
                .state =
            connectedCall;
        await tester.pump(const Duration(seconds: 1));
        await h.host.switchTo('https://second.example');
        await tester.pump(const Duration(seconds: 1));

        final call = tester.getRect(find.byKey(AccountCallPill.pillKey));
        final upload = tester.getRect(find.byKey(UploadActivityPill.pillKey));
        expect(upload.top, greaterThanOrEqualTo(call.bottom));
        expect(upload.top - call.bottom, lessThan(16));
        await writeSnapshot(tester, 'upload_pill_stack_${name}_$theme');
      });
    }
  }
}
