// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The member card's main button is read in full, and its status line is named by what is on it.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/members/providers/user_notes.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile_status_line.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_support.dart' show loadRealFonts;
import '../voice/voice_controller_harness.dart' as voice;

const _other = api.UserProfile(
  id: 'user-maya',
  username: 'maya',
  displayName: 'Maya Chen',
  createdAt: 1788000000000,
);

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  double textScale = 1,
}) async {
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  tester.view.physicalSize = const Size(800, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        myPermissionsProvider.overrideWithValue(0),
        membersProvider.overrideWith((ref) async => [_other]),
        rolesProvider.overrideWith((ref) async => const <api.Role>[]),
        userNoteProvider.overrideWith(
          (ref, id) async => const api.UserNote(body: null, updatedAt: null),
        ),
        sessionProvider.overrideWithValue(
          api.SessionStore(tokens: voice.tokens),
        ),
        meProvider.overrideWith(
          (ref) async => api.Me(
            id: voice.tokens.userId,
            username: 'mod',
            displayName: 'mod',
            createdAt: 0,
            permissions: 0,
          ),
        ),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(width: 300, child: child),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

void main() {
  setUpAll(loadRealFonts);

  for (final textScale in [1.0, 1.15, 1.3, 1.5]) {
    testWidgets('Message is read in full on a touch popover at $textScale', (
      tester,
    ) async {
      await _pump(
        tester,
        textScale: textScale,
        AppTouchTargets(
          enabled: true,
          child: MemberProfileBody(
            profile: _other,
            compact: false,
            channelId: null,
            onDone: () {},
          ),
        ),
      );

      expect(find.byTooltip('Call'), findsOneWidget);
      expect(find.byTooltip('Add note'), findsOneWidget);
      expect(
        tester
            .renderObject<RenderParagraph>(find.text('Message'))
            .didExceedMaxLines,
        isFalse,
      );
    });
  }

  testWidgets('your own status line is told by what is on it', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(
      tester,
      const MemberProfileStatusLine(statusText: null, editable: true),
    );
    expect(find.bySemanticsLabel('Set a status'), findsOneWidget);

    await _pump(
      tester,
      const MemberProfileStatusLine(
        statusText: 'Out for lunch',
        editable: true,
      ),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel('Change your status')).value,
      'Out for lunch',
    );
    handle.dispose();
  });
}
