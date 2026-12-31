// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Exact role colours (decision 0176): a role's Colour section with its picker,
/// and twelve similar and extreme colours in the member list and on messages,
/// in dark, light and a coloured theme.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/widgets/role_color.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/providers/recent_colours.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/providers/providers.dart'
    show apiProvider, sessionProvider, storeProvider;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../support/canvas_call_dock_fixtures.dart';
import '../support/colour_picking.dart';
import '../ui_snapshot_support.dart';

const _themes = ['dark', 'light', 'forest'];

const _colours = [
  ('Black', 0x000000),
  ('White', 0xFFFFFF),
  ('Navy', 0x000080),
  ('Yellow', 0xFFFF00),
  ('Pure red', 0xFF0000),
  ('Red beside it', 0xE8112D),
  ('Pure blue', 0x0000FF),
  ('Blue beside it', 0x3355FF),
  ('Grey', 0x808080),
  ('Near black', 0x23272A),
  ('Pale pink', 0xFFD1DC),
  ('Deep purple', 0x4B0082),
];

int _nearest(int rgb) {
  int apart(int at, int shift) =>
      ((rolePalette[at].color.toARGB32() >> shift) & 0xFF) -
      ((rgb >> shift) & 0xFF);
  int far(int at) =>
      [16, 8, 0].fold(0, (sum, shift) => sum + apart(at, shift).abs());
  return [
    for (var at = 0; at < neutralRoleIndex; at++) at,
  ].reduce((a, b) => far(b) < far(a) ? b : a);
}

final _roles = [
  for (final (at, (name, rgb)) in _colours.indexed)
    {
      'id': 'r-$at',
      'name': '$name crew',
      'permissions': 6,
      'is_everyone': false,
      'position': 20 - at,
      'member_count': 1,
      'color': _nearest(rgb),
      'color_rgb': rgb,
      'created_at': 0,
    },
  {
    'id': 'r-everyone',
    'name': '@everyone',
    'permissions': 6,
    'is_everyone': true,
    'created_at': 0,
    'color': null,
    'color_rgb': null,
  },
];

final _members = [
  for (final (at, (name, rgb)) in _colours.indexed)
    {
      'id': 'u-$at',
      'username': 'u-$at',
      'display_name': name,
      'created_at': 0,
      'role_ids': ['r-$at'],
      'roles': ['$name crew'],
      'role_colors': [_nearest(rgb)],
      'role_colors_rgb': [rgb],
    },
];

api.SlimmApi _api(Ref ref) {
  final client = testApi((request) async {
    final path = request.url.path;
    final Object? body = switch (path) {
      '/roles' => _roles,
      '/users' => _members,
      _ when path.endsWith('/members') => _members,
      '/presence' when request.method == 'GET' => [
        for (final one in _members) {'user_id': one['id'], 'status': 'online'},
      ],
      _ => null,
    };
    return body == null ? fixtureResponse(request) : jsonHttpResponse(body);
  }, session: ref.watch(sessionProvider));
  ref.onDispose(client.close);
  return client;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 350));
  }
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target.first);
  await tester.pump();
  await tester.tap(target.first);
  await _settle(tester);
}

Future<void> _capture(
  WidgetTester tester,
  String route,
  String viewport,
  String name,
  Future<void> Function(WidgetTester tester) afterSettle,
) => renderSurfaceThemes(
  tester,
  route,
  viewport,
  _themes,
  (theme) => 'role-colours-$name-$viewport-$theme',
  settleNestedResolve: true,
  overrides: [apiProvider.overrideWith(_api)],
  afterSettle: afterSettle,
);

Future<void> _remember(WidgetTester tester) async {
  final container = ProviderScope.containerOf(
    tester.element(find.byKey(snapshotBoundary)),
    listen: false,
  );
  for (final hex in ['#2bb3a3', '#c0392b', '#e8a33d']) {
    await container.read(recentColoursProvider.notifier).remember(hex);
  }
}

Future<void> _captureCanvas(
  WidgetTester tester,
  String viewport,
  String kind,
  bool recents,
) async {
  final size = viewports[viewport]!;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  for (final brightness in [Brightness.dark, Brightness.light]) {
    SharedPreferences.setMockInitialValues({
      if (recents) recentColoursKey: ['#e8a33d', '#c0392b', '#2bb3a3'],
    });
    await tester.pumpWidget(const SizedBox());
    final dock = await pumpCanvasCallDock(
      tester,
      canvas: buildCanvasDockData(),
      width: size.width,
      brightness: brightness,
      boundaryKey: snapshotBoundary,
    );
    await dock.container.read(recentColoursProvider.notifier).restore();
    await tester.pump();
    await _tap(tester, find.byIcon(AppIcons.chevronDown));
    await writeSnapshot(
      tester,
      'colour-canvas-row-$kind-$viewport-${brightness.name}',
    );
    await _tap(tester, find.bySemanticsLabel('Custom colour'));
    await writeSnapshot(
      tester,
      'colour-canvas-picker-$kind-$viewport-${brightness.name}',
    );
    expect(tester.takeException(), isNull);
  }
}

Future<void> _openDisplay(WidgetTester tester, String role) async {
  await _tap(tester, find.text(role));
  await _tap(tester, find.text('Display'));
}

void main() {
  setUpAll(loadRealFonts);

  for (final viewport in ['phone-portrait', 'laptop-1280']) {
    testWidgets('a role page with an exact colour at $viewport', (
      tester,
    ) async {
      await _capture(tester, '/settings/roles', viewport, 'page', (
        tester,
      ) async {
        await _openDisplay(tester, 'Navy crew');
        await tester.ensureVisible(colourRow('Role colour'));
        await _settle(tester);
      });
    });

    testWidgets('its picker at $viewport', (tester) async {
      await _capture(tester, '/settings/roles', viewport, 'picker', (
        tester,
      ) async {
        await _openDisplay(tester, 'Navy crew');
        await _tap(tester, colourRow('Role colour'));
        await tester.enterText(hexField, '#FFFF00');
        await _settle(tester);
      });
    });

    for (final recents in [false, true]) {
      final kind = recents ? 'recents' : 'none';

      testWidgets('the role picker with $kind at $viewport', (tester) async {
        await _capture(
          tester,
          '/settings/roles',
          viewport,
          'role-picker-$kind',
          (tester) async {
            if (recents) await _remember(tester);
            await _openDisplay(tester, 'Navy crew');
            await _tap(tester, colourRow('Role colour'));
          },
        );
      });

      testWidgets('the profile picker with $kind at $viewport', (tester) async {
        await _capture(tester, '/settings', viewport, 'profile-picker-$kind', (
          tester,
        ) async {
          if (recents) await _remember(tester);
          await _tap(tester, find.text('Profile'));
          await _tap(tester, colourRow('Profile colour'));
        });
      });

      testWidgets('the canvas picker with $kind at $viewport', (tester) async {
        await _captureCanvas(tester, viewport, kind, recents);
      });
    }

    testWidgets('the profile page at $viewport', (tester) async {
      await _capture(tester, '/settings', viewport, 'profile', (tester) async {
        await _tap(tester, find.text('Profile'));
        await tester.ensureVisible(colourRow('Profile colour'));
        await _settle(tester);
      });
    });

    testWidgets('names in twelve colours at $viewport', (tester) async {
      await _capture(tester, '/channels/c-general', viewport, 'names', (
        tester,
      ) async {
        final container = ProviderScope.containerOf(
          tester.element(find.byKey(snapshotBoundary)),
          listen: false,
        );
        final store = await container.read(storeProvider.future);
        final messages = [
          for (final (at, (name, rgb)) in _colours.indexed)
            api.Message(
              id: 'm-colour-$at',
              channelId: 'c-general',
              authorId: 'u-$at',
              authorDisplayName: name,
              seq: 500 + at,
              content: hexOfColour(Color(0xFF000000 | rgb)),
              createdAt: 1753700000000 + at * 600000,
              editedAt: null,
              // Every third one, so that names show on the mention band too.
              mentionsMe: at % 3 == 1,
            ),
        ];
        await store.applyMessages(messages);
        container.read(messageExtrasProvider.notifier).applyMessages(messages);
        await _settle(tester);
      });
    });
  }

  testWidgets('the role picker on the narrowest phone', (tester) async {
    await _capture(tester, '/settings/roles', 'phone-320', 'role-picker', (
      tester,
    ) async {
      await _remember(tester);
      await _openDisplay(tester, 'Navy crew');
      await _tap(tester, colourRow('Role colour'));
    });
  });

  testWidgets('the member list in twelve colours on a phone', (tester) async {
    await _capture(
      tester,
      '/channels/c-general',
      'phone-portrait',
      'members',
      (tester) => _tap(tester, find.bySemanticsLabel('Show members')),
    );
  });

  test('every colour of the pictures has a nearest one of the ten', () {
    expect(jsonEncode(_roles), contains('"color_rgb":128'));
    expect(_nearest(0xFF0000), 6);
  });
}
