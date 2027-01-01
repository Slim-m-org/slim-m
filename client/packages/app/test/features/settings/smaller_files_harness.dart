// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The storage page against a made-up server that can make its files smaller.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/space_screens.dart';
import '../../ui_snapshot_support.dart' show snapshotBoundary;

const gib = 1024 * 1024 * 1024;

const _storage = {
  'database_bytes': 512 * 1024 * 1024,
  'database_reclaimable_bytes': 4096,
  'attachment_bytes': 174 * gib,
  'top_channels': [
    {'channel_id': 'c1', 'name': 'photos', 'attachment_bytes': 90 * gib},
  ],
  'sweeps': <Object>[],
  'backup': {'state': 'never', 'stale': false},
};

Map<String, Object> amount(int files, int bytes) => {
  'files': files,
  'bytes': bytes,
};

/// What a check of a Space with a lot of pictures finds; [more] replaces parts.
Map<String, Object?> foundJson([Map<String, Object?> more = const {}]) => {
  'pictures': amount(18000, 12 * gib),
  'videos': amount(900, 160 * gib),
  'sounds': amount(0, 0),
  'others': amount(40, 2 * gib),
  'originals': amount(0, 0),
  'tried': 200,
  'saves_from': 3 * gib,
  'saves_to': 4 * gib,
  'takes_seconds': 2 * 3600,
  'is_worth_it': true,
  'video_estimate': null,
  ...more,
};

/// What the video transcoder says of the videos; [more] replaces parts.
Map<String, Object?> videoEstimateJson([
  Map<String, Object?> more = const {},
]) => {
  'tried': 40,
  'saves_from': 60 * gib,
  'saves_to': 80 * gib,
  'takes_seconds': 14 * 3600,
  'is_worth_it': true,
  ...more,
};

Map<String, Object?> smallerJson(
  String? state, [
  Map<String, Object?> more = const {},
]) => {
  'state': state,
  'turn': 7,
  'scope': 'all',
  'has_copied_files': false,
  'has_video_transcoder': false,
  'pictures': true,
  'videos': false,
  'found': null,
  'total': 0,
  'looked': 0,
  'made': 0,
  'saved_bytes': 0,
  'waiting_for': null,
  ...more,
};

class StorageWorld {
  /// Null on a server that does not have the routes.
  Map<String, Object?>? smaller = smallerJson(null);

  /// Refuses the next write.
  int? refusal;
  final writes = <(String, String)>[];

  /// How often the numbers above were read.
  int storageReads = 0;

  /// What a write leaves behind.
  Map<String, Object?> Function(String path)? onWrite;

  http.Response answer(http.Request request) {
    final path = request.url.path;
    if (path == '/space/storage') {
      storageReads++;
      return jsonHttpResponse(_storage);
    }
    if (!path.startsWith('/space/storage/smaller')) {
      return jsonHttpResponse({'error': 'not found'}, 404);
    }
    if (smaller == null) return jsonHttpResponse({'error': 'not found'}, 404);
    if (request.method == 'GET') return jsonHttpResponse(smaller);
    writes.add((path.split('/').last, request.body));
    if (refusal case final status?) {
      return jsonHttpResponse({'error': 'no'}, status);
    }
    smaller = onWrite?.call(path.split('/').last) ?? smaller;
    return jsonHttpResponse(smaller);
  }
}

Future<StorageWorld> pumpStorage(
  WidgetTester tester,
  void Function(StorageWorld world) arrange, {
  bool admin = true,
  Size size = const Size(900, 1600),
  Brightness brightness = Brightness.light,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final world = StorageWorld();
  arrange(world);
  final dark = brightness == Brightness.dark;
  await tester.pumpWidget(
    RepaintBoundary(
      key: snapshotBoundary,
      child: ProviderScope(
        overrides: [
          myPermissionsProvider.overrideWithValue(
            admin ? Perm.administrator | Perm.manageServer : Perm.manageServer,
          ),
          apiProvider.overrideWith((ref) {
            final client = testApi((request) async => world.answer(request));
            ref.onDispose(client.close);
            return client;
          }),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(
            brightness,
            dark ? AppTokens.dark : AppTokens.light,
          ),
          home: const StorageScreen(),
        ),
      ),
    ),
  );
  await turn(tester);
  return world;
}

/// A round trip and a sheet's entrance; polling never lets a tester settle.
Future<void> turn(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}
