// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Another Space this device is signed in to, for the way-in pictures and tests.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/providers/profile_copy_controller.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_platform/testing.dart';

import '../features/members/profile_copy_rig.dart';
import 'fake_sync.dart';

/// [server] as a Space called [name] whose app already holds who is signed in, unless not [known].
Future<ProfileSource> otherSpace(
  WidgetTester tester,
  ProfileServer server,
  String name, {
  bool known = true,
}) async {
  final source = server.source('https://${name.toLowerCase()}.example', [
    keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
    liveEventsProvider.overrideWithValue(const Stream.empty()),
    syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
    serverInfoProvider.overrideWith(
      (ref) async =>
          Version(name: 'slim-m', version: '1', protocol: 1, spaceName: name),
    ),
  ]);
  if (!known) return source;
  source.container
      .read(sessionProvider)
      .set(
        TokenPair(
          userId: server.userId,
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 1 << 50,
        ),
      );
  source.container.listen(effectiveMeProvider, (_, _) {});
  await tester.runAsync(() => source.container.read(meProvider.future));
  return source;
}
