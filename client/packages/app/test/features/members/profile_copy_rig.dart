// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A Space as far as one's own profile goes, for the tests of copying it.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/providers/profile_copy_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/fake_api.dart';

/// Smallest picture a decoder takes.
final onePixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

/// Two frames as one GIF, so a copy that draws it anew would change its bytes.
final animatedBanner = base64Decode(
  'R0lGODlhAQABAIAAAP8AAAAA/yH/C05FVFNDQVBFMi4wAwEAAAAh+QQACgAAACwAAAAAAQABAAACAkQBACH5BAAKAAAALAAAAAABAAEAAAICTAEAOw==',
);

final longAbout = 'I draw maps of places that are not there. ' * 9;

class ProfileServer {
  ProfileServer(this.userId, [Map<String, Object?> fields = const {}])
    : me = {
        'id': userId,
        'username': userId,
        'display_name': userId,
        'created_at': 0,
        'permissions': 0,
        ...fields,
      };

  /// Somebody with every part filled in, and things that must stay where they are.
  factory ProfileServer.full() => ProfileServer('ann', {
    'display_name': 'Ann of Maps',
    'pronouns': 'she/they',
    'about': longAbout,
    'profile_color': 3,
    'profile_color_rgb': 0x3377AA,
    'profile_ring': false,
    'status_text': 'at lunch',
    'nickname': 'Boss',
    'avatar_updated_at': 5,
    'banner_updated_at': 6,
  })..pictures.addAll({'avatar': onePixel, 'banner': animatedBanner});

  final String userId;
  final Map<String, Object?> me;
  final pictures = <String, Uint8List>{};

  /// `METHOD path` of every request, and the bodies of the writes.
  final asked = <String>[];
  final patches = <Map<String, dynamic>>[];

  /// Paths, or keys of a profile change, that are turned down.
  final refuses = <String>{};
  int refusal = 403;

  Iterable<String> get writes => asked.where((a) => !a.startsWith('GET'));

  /// A tile that stands on a picture of its own.
  void tilePicture() {
    me.addAll({'call_tile': 'picture', 'call_tile_picture_updated_at': 8});
    pictures['call-tile-picture'] = onePixel;
  }

  Future<http.Response> answer(http.Request request) async {
    final path = request.url.path;
    asked.add('${request.method} $path');
    if (refuses.contains(path)) return _refused();
    if (path == '/me' && request.method == 'PATCH') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (body.keys.any(refuses.contains)) return _refused();
      // As the server: the word alone puts no picture there.
      if (body['call_tile'] == 'picture' &&
          me['call_tile_picture_updated_at'] == null) {
        return jsonHttpResponse({'error': 'upload a picture first'}, 400);
      }
      patches.add(body);
      me.addAll(body);
      return jsonHttpResponse(me);
    }
    if (path == '/me') return jsonHttpResponse(me);
    final kind = path.split('/').last;
    if (!const {'avatar', 'banner', 'call-tile-picture'}.contains(kind)) {
      return jsonHttpResponse({'error': 'not found'}, 404);
    }
    if (request.method == 'POST') {
      pictures[kind] = request.bodyBytes;
      if (kind == 'call-tile-picture') {
        me.addAll({'call_tile': 'picture', 'call_tile_picture_updated_at': 9});
      } else {
        me['${kind}_updated_at'] = 9;
      }
      return jsonHttpResponse(me);
    }
    final bytes = pictures[kind];
    return bytes == null
        ? jsonHttpResponse({'error': 'not found'}, 404)
        : http.Response.bytes(
            bytes,
            200,
            headers: {'content-type': 'image/gif'},
          );
  }

  http.Response _refused() => jsonHttpResponse({'error': 'not yet'}, refusal);

  late final SlimmApi api = testApi(answer);

  /// This Space as one somebody is signed in to on the device.
  ProfileSource source(String origin, [List<Override> overrides = const []]) {
    final container = ProviderContainer(
      overrides: [
        apiProvider.overrideWith((ref) => api),
        serverUrlProvider.overrideWith((ref) => Uri.parse(origin)),
        ...overrides,
      ],
    );
    addTearDown(container.dispose);
    // Every signed-in account keeps this one going.
    if (overrides.isNotEmpty) container.listen(serverInfoProvider, (_, _) {});
    return ProfileSource(origin, container);
  }
}

/// The account that is copied into, signed in to [space].
Future<ProviderContainer> signedInTo(
  ProfileServer space, {
  List<Override> overrides = const [],
}) async {
  SharedPreferences.setMockInitialValues({});
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      mockApiOverride(space.answer),
      ...overrides,
    ],
  );
  addTearDown(container.dispose);
  container
      .read(sessionProvider)
      .set(
        TokenPair(
          userId: space.userId,
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 1 << 50,
        ),
      );
  return container;
}
