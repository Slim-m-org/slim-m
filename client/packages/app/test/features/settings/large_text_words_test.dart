// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// No word is cut on the settings surfaces at narrow widths and large text.
/// PNGs are written only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/screens/admin/invite_role_grant_picker.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_panes.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_section_header.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/role_ladder.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';
import '../../ui_snapshot_support.dart';
import 'soundboard_harness.dart';

const _role = 'Boat crew with a rather long name';

/// Every paragraph that lost part of its words to its box.
List<String> _cut(WidgetTester tester) => [
  for (final paragraph in tester.allRenderObjects.whereType<RenderParagraph>())
    if (paragraph.didExceedMaxLines ||
        paragraph.getMinIntrinsicHeight(paragraph.size.width) >
            paragraph.size.height + 0.5 ||
        !paragraph.softWrap &&
            paragraph.getMaxIntrinsicWidth(double.infinity) >
                paragraph.size.width + 0.5)
      paragraph.text.toPlainText(),
];

Widget _scaled(double scale, Widget home) => RepaintBoundary(
  key: snapshotBoundary,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: snapshotThemeData('dark'),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: home,
  ),
);

void _view(WidgetTester tester, double width) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 800);
  addTearDown(tester.view.reset);
}

void main() {
  setUpAll(loadRealFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final width in const [320.0, 390.0, 1280.0]) {
    for (final scale in const [1.0, 2.0]) {
      final at = '${width.toInt()}-${(scale * 100).toInt()}';

      testWidgets('soundboard title and clip names at $at', (tester) async {
        final wire = SoundboardWire();
        wire.clips.addAll([
          {'id': 'c2', 'name': 'sad trombone', 'duration_ms': 4800},
          {'id': 'c3', 'name': 'wrong buzzer', 'duration_ms': 2000},
        ]);
        for (final clip in wire.clips) {
          clip['created_at'] ??= 0;
        }
        await pumpSoundboard(
          tester,
          wire,
          width: width,
          textScale: scale,
          theme: snapshotThemeData('dark'),
          boundary: snapshotBoundary,
        );
        await writeSnapshot(tester, 'words-soundboard-$at');
        expect(_cut(tester), isEmpty);
      });

      testWidgets('role granted and its value at $at', (tester) async {
        _view(tester, width);
        final container = ProviderContainer(
          overrides: [
            myPermissionsProvider.overrideWithValue(
              Perm.manageRoles | Perm.manageMessages,
            ),
            roleLadderProvider.overrideWithValue(
              const RoleLadder(permissions: Perm.manageRoles, isOwner: true),
            ),
            mockApiOverride(
              (request) async => http.Response(
                jsonEncode(
                  request.url.path == '/roles'
                      ? [
                          {
                            'id': 'r-boat',
                            'name': _role,
                            'permissions': Perm.manageMessages,
                            'is_everyone': false,
                            'created_at': 0,
                          },
                        ]
                      : const <Object>[],
                ),
                200,
                headers: const {'content-type': 'application/json'},
              ),
            ),
            sessionProvider.overrideWithValue(
              api.SessionStore(
                tokens: const api.TokenPair(
                  userId: 'me',
                  accessToken: 'access',
                  refreshToken: 'refresh',
                  accessExpiresAt: 1 << 50,
                ),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: _scaled(
              scale,
              Scaffold(
                body: SettingsSectionCard(
                  title: 'New invite',
                  children: [
                    InviteRoleGrantPicker(
                      selected: 'r-boat',
                      onChanged: (_) {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await pumpFrames(tester, frames: 10);
        await writeSnapshot(tester, 'words-role-$at');
        expect(find.text(_role), findsOneWidget);
        expect(_cut(tester), isEmpty);
      });

      testWidgets('settings index rows at $at', (tester) async {
        _view(tester, width);
        await tester.pumpWidget(
          ProviderScope(
            child: _scaled(
              scale,
              SettingsPanesScaffold(
                title: 'Space settings',
                backTooltip: 'Back',
                backFallback: '/',
                groups: [
                  SettingsPaneGroup(
                    label: 'Access',
                    panes: [
                      for (final label in const [
                        'Removed members',
                        'Account recovery',
                        'Channel permissions',
                        'Notifications and sounds',
                      ])
                        SettingsPane(
                          id: label,
                          label: label,
                          icon: AppIcons.settings,
                          builder: (_) => const SizedBox.shrink(),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
        await pumpFrames(tester, frames: 10);
        await writeSnapshot(tester, 'words-index-$at');
        expect(_cut(tester), isEmpty);
      });
    }
  }
}
