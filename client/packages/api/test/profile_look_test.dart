// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The ring and the call tile on the wire, from servers old and new.
library;

import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

Map<String, dynamic> _json([Map<String, dynamic> look = const {}]) => {
      'id': 'a',
      'username': 'ada',
      'display_name': 'Ada',
      'created_at': 0,
      'permissions': 0,
      'profile_color': 1,
      ...look,
    };

void main() {
  test('a server without the fields reads as ring on and colour as before', () {
    final profile = UserProfile.fromJson(_json());
    expect(profile.profileRing, isTrue);
    expect(profile.callTile, isNull);
    expect(Me.fromJson(_json()).callTile, isNull);
  });

  test('the fields are read on both shapes', () {
    final json = _json({
      'profile_ring': false,
      'call_tile': 'color',
      'call_tile_rgb': 0x3366FF,
    });
    final profile = UserProfile.fromJson(json);
    final me = Me.fromJson(json);
    expect(
      [profile.profileRing, profile.callTile, profile.callTileRgb],
      [false, CallTileGround.color, 0x3366FF],
    );
    expect(
      [me.profileRing, me.callTile, me.callTileRgb],
      [false, CallTileGround.color, 0x3366FF],
    );
    expect(profile, isNot(UserProfile.fromJson(_json())));
  });

  test('the tile\'s own picture is read, and its field tells an older server',
      () {
    final json = _json({
      'call_tile': 'picture',
      'call_tile_picture_updated_at': 7,
    });
    final profile = UserProfile.fromJson(json);
    expect(profile.callTile, CallTileGround.picture);
    expect(profile.callTilePictureUpdatedAt, 7);
    expect(
        profile, isNot(UserProfile.fromJson(_json({'call_tile': 'picture'}))));
    expect(Me.fromJson(json).callTilePictureUpdatedAt, 7);

    final none = {'call_tile_picture_updated_at': null};
    expect(Me.fromJson(_json(none)).keepsCallTilePicture, isTrue);
    expect(Me.fromJson(_json()).keepsCallTilePicture, isFalse);
  });

  test('a choice from a newer server reads as the default', () {
    final profile = UserProfile.fromJson(_json({'call_tile': 'sparkles'}));
    expect(profile.callTile, CallTileGround.banner);
  });
}
