// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// `role_colors` parses positionally beside `roles`, and an older server
/// that sends none reads as no colours rather than failing the profile. The
/// role ladder's `top_role_position` and `is_owner` read the same way.
library;

import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

Map<String, dynamic> _json([Object? colours]) => {
      'id': 'user-1',
      'username': 'ada',
      'display_name': 'Ada',
      'created_at': 0,
      'roles': ['Admin', 'Regulars', 'Mods'],
      'role_ids': ['r-1', 'r-2', 'r-3'],
      if (colours != null) 'role_colors': colours,
    };

void main() {
  test('colours line up with roles, null where none was chosen', () {
    final profile = UserProfile.fromJson(_json([null, 6, 2]));
    expect(profile.roleColors, [null, 6, 2]);
  });

  test('an older server without the field reads as no colours', () {
    expect(UserProfile.fromJson(_json()).roleColors, isEmpty);
  });

  test('a malformed entry reads as no colour instead of throwing', () {
    final profile = UserProfile.fromJson(_json(['gold', 6, 1.5]));
    expect(profile.roleColors, [null, 6, null]);
  });

  test('exact colours lie beside the nearest ones, and may be absent', () {
    final json = _json([null, 6, 2])
      ..['role_colors_rgb'] = [null, 0xFF0000, 'red'];
    final profile = UserProfile.fromJson(json);
    expect(profile.roleColorsRgb, [null, 0xFF0000, null]);
    final older = UserProfile.fromJson(_json([null, 6, 2]));
    expect(older.roleColorsRgb, isEmpty);
    expect(profile == older, isFalse, reason: 'a name repaints');
  });

  test('a role says its exact colour and whether its server keeps one', () {
    Role role(Map<String, Object?> more) => Role.fromJson({
          'id': 'r-1',
          'name': 'Crew',
          'permissions': 0,
          'is_everyone': false,
          'created_at': 0,
          ...more,
        });
    final exact = role({'color': 6, 'color_rgb': 0xFF0000});
    expect((exact.color, exact.colorRgb), (6, 0xFF0000));
    expect(exact.takesAnyColour, isTrue);
    expect(role({'color': 6, 'color_rgb': null}).takesAnyColour, isTrue);
    expect(role({'color': 6}).takesAnyColour, isFalse);
  });

  test('roles from a copied server stand apart from the ones held', () {
    final json = {
      ..._json()..addAll({'roles': <String>[], 'role_ids': <String>[]}),
      'copied_roles': [
        {'id': 'r-9', 'name': 'Crew', 'color': 10, 'color_rgb': 0xFFFFFF},
        {'id': 'r-8', 'name': 'Regulars', 'color': null},
      ],
    };
    final profile = UserProfile.fromJson(json);
    expect(profile.copiedRoles, const [
      CopiedRole(id: 'r-9', name: 'Crew', color: 10, colorRgb: 0xFFFFFF),
      CopiedRole(id: 'r-8', name: 'Regulars'),
    ]);
    expect(profile.roleIds, isEmpty);
    expect(profile, UserProfile.fromJson(json));
    expect(UserProfile.fromJson(_json()).copiedRoles, isEmpty);
    expect(
        profile == UserProfile.fromJson({...json, 'copied_roles': <Object>[]}),
        isFalse);
  });

  test('the ladder fields read through, and absent on an older server', () {
    final current = UserProfile.fromJson({
      ..._json(),
      'top_role_position': 5,
      'is_owner': true,
    });
    expect(current.topRolePosition, 5);
    expect(current.isOwner, isTrue);
    final older = UserProfile.fromJson(_json());
    expect(older.topRolePosition, isNull);
    expect(older.isOwner, isFalse);
    expect(current == older, isFalse, reason: 'they take part in equality');
  });
}
