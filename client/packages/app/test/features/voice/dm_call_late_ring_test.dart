// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A direct call started while the server is away rings the friend when the join is made later.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_app/src/features/voice/providers/dm_call_start.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/fake_sync.dart';
import 'voice_controller_harness.dart';

class _Server {
  bool away = true;
  bool noticeAway = true;
  bool friendIn = false;
  var rings = 0;

  http.Client client() {
    final base = voiceApi();
    return MockClient((request) async {
      final path = request.url.path;
      if (path.endsWith('/voice/ring')) {
        if (away) throw http.ClientException('Connection refused');
        rings++;
        return http.Response(
          '{"ring_id":"r$rings","timeout_ms":30000}',
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (path == '/voice/transcription-notice') {
        if (away || noticeAway) {
          throw http.ClientException('Connection refused');
        }
        return http.Response(
          '{"mode":"on_request","acknowledged":true,"voice_commands":false,'
          '"phrase":"hey"}',
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (path.endsWith('/voice/roster') && friendIn) {
        return http.Response(
          '{"participants":[{"user_id":"friend","display_name":"F",'
          '"this_device":false}],"call_age_ms":5}',
          200,
        );
      }
      return base.send(request).then(http.Response.fromStream);
    });
  }
}

void main() {
  final harness = VoiceHarness();
  tearDown(harness.dispose);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<VoiceController> call(WidgetTester tester, _Server server) async {
    final controller = harness.controllerWith(
      FakeSession(),
      server.client(),
      extraOverrides: [
        syncControllerProvider.overrideWith(
          (ref) => StubSyncController(ref, SyncStatus.offline),
        ),
      ],
    );
    harness.container.read(syncControllerProvider);
    startDmCall(harness.container.read, 'channel-1');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(
            body: VoiceScreen(channelId: 'channel-1', isDm: true),
          ),
        ),
      ),
    );
    await settle(tester);
    expect(controller.state.channelId, isNull);
    return controller;
  }

  Future<void> back(WidgetTester tester, _Server server) async {
    server
      ..away = false
      ..noticeAway = false;
    await tester.pump(const Duration(seconds: 17));
    await settle(tester);
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    harness.container.dispose();
  }

  testWidgets('the late join rings the friend once', (tester) async {
    final server = _Server();
    final controller = await call(tester, server);
    await back(tester, server);
    expect(controller.state.channelId, 'channel-1');
    expect(server.rings, 1);
    await unmount(tester);
  });

  testWidgets('a ring that went through is not sent again', (tester) async {
    final server = _Server()..away = false;
    final controller = await call(tester, server);
    expect(server.rings, 1);
    await back(tester, server);
    expect(controller.state.channelId, 'channel-1');
    expect(server.rings, 1);
    await unmount(tester);
  });

  testWidgets('a friend already in the call is not rung', (tester) async {
    final server = _Server()..friendIn = true;
    final controller = await call(tester, server);
    await back(tester, server);
    expect(controller.state.channelId, 'channel-1');
    expect(server.rings, 0);
    await unmount(tester);
  });
}
