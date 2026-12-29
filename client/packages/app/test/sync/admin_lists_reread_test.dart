// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An admin list that failed while the server was away is asked again once connected, and only then.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/admin_setup/providers/admin_setup_controller.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_settings_retention_row.dart';
import 'package:slimm_app/src/features/settings/providers/dock_call_audio_channels.dart';
import 'package:slimm_app/src/features/settings/providers/dock_host_run_providers.dart';
import 'package:slimm_app/src/features/settings/providers/join_checks_provider.dart';
import 'package:slimm_app/src/features/settings/providers/join_gate_providers.dart';
import 'package:slimm_app/src/features/settings/providers/last_online.dart';
import 'package:slimm_app/src/features/settings/providers/role_candidates.dart';
import 'package:slimm_app/src/features/settings/providers/uplink_test_providers.dart';
import 'package:slimm_app/src/features/voice/providers/soundboard_clips.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/sync/providers/sync_status.dart';

final _lists = <String, ProviderListenable<AsyncValue<Object?>>>{
  'removed members': removedMembersProvider,
  'bot prefix': suggestedBotPrefixProvider,
  'roles': rolesProvider,
  'channel overwrites': channelOverwritesProvider('c1'),
  'category overwrites': categoryOverwritesProvider('k1'),
  'category sync': categoryOverwritesSyncedProvider('k1'),
  'channel sync': channelOverwritesSyncedProvider('c1'),
  'analytics': spaceAnalyticsProvider,
  'message retention': spaceRetentionProvider,
  'canvas cap': spaceCanvasCapProvider,
  'screen share cap': spaceScreenShareCeilingProvider,
  'away timeout': spaceAfkProvider,
  'video limits': spaceVideoLimitsProvider,
  'attachment limit': spaceAttachmentLimitProvider,
  'media compression': spaceMediaCompressionProvider,
  'storage': spaceStorageProvider,
  'server metrics': serverMetricsProvider,
  'dock catalog': dockCatalogProvider,
  'dock manifest': dockManifestProvider('m1'),
  'source manifest': dockSourceManifestProvider((moduleId: 'm1', source: 's')),
  'module permissions': modulePermissionsProvider,
  'all role grants': allRoleModulePermissionsProvider,
  'role grants': roleModulePermissionsProvider('r1'),
  'invites': invitesProvider,
  'space setup': spaceSetupProvider,
  'channel retention': channelRetentionProvider('c1'),
  'call audio channels': dockCallAudioChannelsProvider('m1'),
  'connector runtime': connectorRuntimeProvider,
  'host run': connectorHostRunProvider('m1'),
  'host run log': connectorHostRunLogsProvider('m1'),
  'join checks': joinChecksProvider,
  'join gate': joinGateProvider,
  'join rules': spaceRulesProvider,
  'last online': memberLastOnlineProvider,
  'member activity': memberActivityProvider,
  'uplink tests': uplinkTestsProvider,
  'sound clips': soundClipsProvider,
};

class _Server {
  _Server() {
    container = ProviderContainer(
      overrides: [
        apiProvider.overrideWithValue(
          SlimmApi(
            baseUrl: Uri.parse('http://localhost'),
            session: SessionStore(
              tokens: const TokenPair(
                userId: 'self',
                accessToken: 'access',
                refreshToken: 'refresh',
                accessExpiresAt: 1 << 50,
              ),
            ),
            httpClient: MockClient((request) async {
              asked++;
              await held?.future;
              return isAway
                  ? http.Response('{"error":"away"}', 503)
                  : http.Response('[]', 200);
            }),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
  }

  late final ProviderContainer container;
  var isAway = true;
  var asked = 0;
  Completer<void>? held;

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 20));

  Future<void> connect() async {
    container.read(syncResyncProvider.notifier).state++;
    await settle();
  }
}

void main() {
  for (final MapEntry(key: name, value: list) in _lists.entries) {
    test('$name that failed is asked again on connection', () async {
      final server = _Server();
      server.container.listen(list, (_, _) {});
      await server.settle();
      final before = server.asked;
      expect(server.container.read(list).hasError, isTrue);

      await server.connect();

      expect(server.asked, greaterThan(before));
    });
  }

  test('a list that answered is not asked again', () async {
    final server = _Server()..isAway = false;
    server.container.listen(removedMembersProvider, (_, _) {});
    await server.settle();
    expect(server.container.read(removedMembersProvider).hasValue, isTrue);

    await server.connect();

    expect(server.asked, 1);
  });

  test(
    'a read still under way at connection is asked again if it fails',
    () async {
      final server = _Server()..held = Completer<void>();
      server.container.listen(removedMembersProvider, (_, _) {});
      await server.settle();
      await server.connect();
      expect(server.asked, 1);

      server.held!.complete();
      await server.settle();

      expect(server.asked, 2, reason: 'once more, and not for ever');
    },
  );
}
