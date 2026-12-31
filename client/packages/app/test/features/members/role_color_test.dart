// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The role Display tab's colour picker, its No colour swatch, and how a
/// role's colour is resolved.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/settings/screens/admin/role_display_tab.dart';
import 'package:slimm_app/src/features/members/widgets/role_color.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import '../../support/fake_api.dart';
import '../../support/async_wait.dart';
import '../../ui_snapshot_support.dart' show snapshotThemes;

import '../../support/colour_picking.dart';

const _tokens = api.TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

Future<List<Map<String, dynamic>>> _pump(
  WidgetTester tester,
  api.Role role,
) async {
  final patches = <Map<String, dynamic>>[];
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      mockApiOverride((request) async {
        if (request.method == 'PATCH') {
          patches.add(jsonDecode(request.body) as Map<String, dynamic>);
          return http.Response(
            jsonEncode({
              'id': role.id,
              'name': role.name,
              'permissions': 0,
              'is_everyone': false,
              'mentionable': false,
              'hoist': true,
              'created_at': 0,
            }),
            200,
          );
        }
        return http.Response('[]', 200);
      }),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(body: RoleDisplayTab(role: role)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return patches;
}

RoleColour _index(int index) => (index: index, rgb: null);

/// Colours that are hard to read somewhere, and three that share an index.
const _hard = {
  'black': 0x000000,
  'white': 0xFFFFFF,
  'navy': 0x000080,
  'yellow': 0xFFFF00,
  'red': 0xFF0000,
  'a red beside it': 0xF00010,
  'grey': 0x808080,
};

final _themes = {
  for (final MapEntry(:key, value: theme) in snapshotThemes.entries)
    key: theme.tokens,
};

void main() {
  const role = api.Role(
    id: 'r1',
    name: 'Mod',
    permissions: 0,
    isEveryone: false,
    createdAt: 0,
    takesAnyColour: true,
  );

  testWidgets('picking a colour waits for Save, then sends it', (tester) async {
    final patches = await _pump(tester, role);
    await pickHex(tester, 'Role colour', '#123456');
    expect(patches, isEmpty);
    await tester.tap(find.widgetWithText(AppButton, 'Save changes'));
    await pumpFrames(tester);
    expect(patches, [
      {'color_rgb': 0x123456},
    ]);
  });

  testWidgets('an unchosen role says None', (tester) async {
    await _pump(tester, role);
    expect(colourRow('Role colour'), findsOneWidget);
    expect(find.text('None'), findsOneWidget);
  });

  testWidgets('None clears a chosen colour with an explicit null', (
    tester,
  ) async {
    final patches = await _pump(
      tester,
      const api.Role(
        id: 'r1',
        name: 'Mod',
        permissions: 0,
        isEveryone: false,
        createdAt: 0,
        color: 6,
        takesAnyColour: true,
      ),
    );
    await openColourRow(tester, 'Role colour');
    await tapAndPump(tester, find.bySemanticsLabel('No colour'));
    await tester.tap(find.widgetWithText(AppButton, 'Save changes'));
    await tester.pumpAndSettle();
    expect(patches, [
      {'color': null},
    ]);
  });

  test(
    'only a chosen colour in range colours a role, else the neutral dot',
    () {
      expect(chosenRoleColor(_index(6)), rolePalette[6].color);
      expect(chosenRoleColor(_index(42)), isNull);
      expect(chosenRoleColor(_index(-1)), isNull);
      for (final tokens in [AppTokens.dark, AppTokens.light]) {
        expect(
          roleDotColor(noRoleColour, tokens, [tokens.surfaceBase]),
          tokens.borderStrong,
        );
        for (final (at, entry) in rolePalette.indexed) {
          expect(
            roleDotColor(_index(at), tokens, [tokens.surfaceRaised]),
            entry.color,
          );
        }
      }
      expect(rolePalette, hasLength(api.InputLimits.roleColors));
    },
  );

  test('a white role on top keeps the name in the colour of text', () {
    api.UserProfile wearing(List<int?> colours) => api.UserProfile(
      id: 'u1',
      username: 'u1',
      displayName: 'U1',
      createdAt: 0,
      roleColors: colours,
    );
    for (final surface in [
      AppTokens.dark.surfaceBase,
      AppTokens.light.surfaceBase,
    ]) {
      expect(
        memberNameColor(wearing([null, neutralRoleIndex, 6]), [surface]),
        isNull,
      );
      expect(
        memberNameColor(wearing([6, neutralRoleIndex]), [surface]),
        isNotNull,
      );
    }
    expect(rolePalette[neutralRoleIndex].name, 'Neutral');
  });

  test('somebody copied wears the colour of the role they had', () {
    const copied = api.UserProfile(
      id: 'u1',
      username: 'u1',
      displayName: 'U1',
      createdAt: 0,
      isImported: true,
      copiedRoles: [
        api.CopiedRole(id: 'r-1', name: 'Regulars'),
        api.CopiedRole(id: 'r-2', name: 'Crew', color: 6),
      ],
    );
    final colour = memberNameColor(copied, [AppTokens.dark.surfaceBase])!;
    expect(
      HSLColor.fromColor(colour).hue,
      closeTo(HSLColor.fromColor(rolePalette[6].color).hue, 1),
    );
  });

  test('an exact colour wins over the index beside it', () {
    const wearing = api.UserProfile(
      id: 'u1',
      username: 'u1',
      displayName: 'U1',
      createdAt: 0,
      roleColors: [null, 6, 10],
      roleColorsRgb: [null, 0xF00010, 0xFFFFFF],
    );
    expect(wearing.roleColourAt(0), noRoleColour);
    expect(chosenRoleColor(wearing.roleColourAt(1)), const Color(0xFFF00010));
    expect(
      chosenRoleColor(wearing.roleColourAt(2)),
      const Color(0xFFFFFFFF),
      reason: 'white, and not the neutral index beside it',
    );
    expect(chosenRoleIndex(wearing.roleColourAt(1)), isNull);
    expect(
      memberNameColor(wearing, const [Color(0xFF000000)]),
      const Color(0xFFF00010),
    );
  });

  test('a name reads in any colour on any theme, moved only if needed', () {
    for (final MapEntry(key: theme, value: tokens) in _themes.entries) {
      for (final surface in [
        tokens.surfaceBase,
        tokens.surfaceRaised,
        tokens.surfaceSunken,
      ]) {
        for (final MapEntry(key: name, value: rgb) in _hard.entries) {
          final chosen = Color(0xFF000000 | rgb);
          final shown = roleNameColor((index: 6, rgb: rgb), [surface])!;
          final reason = '$name on $theme';
          if (contrastRatio(chosen, surface) >= 4.5) {
            expect(shown, chosen, reason: reason);
          } else {
            expect(
              contrastRatio(shown, surface),
              inInclusiveRange(4.5, 4.62),
              reason: reason,
            );
          }
        }
      }
    }
  });

  test('a black dot can be found on dark, and a red one is the very red', () {
    const black = (index: 10, rgb: 0);
    final raised = AppTokens.dark.surfaceRaised;
    final dot = roleDotColor(black, AppTokens.dark, [raised]);
    expect(contrastRatio(dot, raised), closeTo(2, 0.05));
    expect(
      roleDotColor(black, AppTokens.light, [AppTokens.light.surfaceBase]),
      const Color(0xFF000000),
    );
    expect(
      roleDotColor((index: 6, rgb: 0xFF0000), AppTokens.dark, [raised]),
      const Color(0xFFFF0000),
    );
  });
}
