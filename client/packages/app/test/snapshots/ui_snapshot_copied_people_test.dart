// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// People and webhooks copied from another server: posts of one webhook under
/// their own names and pictures, and somebody's old roles on their name and
/// card. The checks run everywhere; PNGs need SLIMM_UI_SNAPSHOTS=1.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/avatar_bytes.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_app/src/features/messages/providers/link_preview.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../features/messages/message_row_harness.dart';
import '../support/mid_flight_capture.dart';
import '../ui_snapshot_support.dart';

const _crew = api.CopiedRole(id: 'r-crew', name: 'Trail crew', color: 7);
const _white = api.CopiedRole(id: 'r-white', name: 'Keepers', color: 10);
const _plain = api.CopiedRole(id: 'r-plain', name: 'Regulars');

const _juniper = api.UserProfile(
  id: 'juniper',
  username: 'juniper@discord',
  displayName: 'Juniper',
  createdAt: 0,
  avatarUpdatedAt: 1,
  isImported: true,
  copiedRoles: [_crew, _plain],
);
const _osk = api.UserProfile(
  id: 'osk',
  username: 'osk@discord',
  displayName: 'Osk',
  createdAt: 0,
  isImported: true,
  copiedRoles: [_white, _crew],
);

/// A member of this Space whose highest role was white on the other server.
const _mira = api.UserProfile(
  id: 'mira',
  username: 'mira',
  displayName: 'Mira',
  createdAt: 0,
  roles: ['Keepers'],
  roleIds: ['r-white'],
  roleColors: [10],
);
const _hook = api.UserProfile(
  id: 'hook',
  username: 'bridge@discord',
  displayName: 'Bridge',
  createdAt: 0,
  isImported: true,
  isWebhook: true,
);

const _everybody = [_juniper, _osk, _mira, _hook];

/// Who wrote what; a post through the webhook has a name and maybe a picture.
const _said = [
  (_juniper, 'The ridge path is open again.', null, null),
  (_osk, 'Good, then we go on Saturday.', null, null),
  (_mira, 'I bring the maps.', null, null),
  (_hook, 'Build 214 is out.', 'Deploy bell', 'bell'),
  (_hook, 'Rain from four o\'clock.', 'Weather', 'cloud'),
  (_hook, 'Nobody gave this one a picture.', 'Quiet note', null),
];

const _colours = {
  'bell': (Color(0xFFE0803A), Color(0xFF7A2E12)),
  'cloud': (Color(0xFF5AA9E6), Color(0xFF1D3F66)),
  'juniper': (Color(0xFF6FBF73), Color(0xFF20462A)),
};

Future<Uint8List> _picture(Color from, Color to) async {
  const side = Rect.fromLTWH(0, 0, 128, 128);
  final recorder = ui.PictureRecorder();
  Canvas(recorder)
    ..drawRect(
      side,
      Paint()..shader = LinearGradient(colors: [from, to]).createShader(side),
    )
    ..drawCircle(
      const Offset(64, 64),
      26,
      Paint()..color = const Color(0xFFFFFFFF),
    );
  final image = await recorder.endRecording().toImage(128, 128);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

Widget _row(int at) {
  final (who, words, name, picture) = _said[at];
  return MessageRow(
    message: message(
      id: 'm$at',
      authorId: who.id,
      authorDisplayName: who.displayName,
      content: words,
    ),
    grouped: false,
    showNewDivider: false,
    knownUsernames: const {},
    actions: noActions,
    editing: false,
    callbacks: MessageRowCallbacks(
      onRetry: noop,
      onDiscard: noop,
      onPickReaction: (_) {},
      onReactionTap: (_) {},
      onVote: (_) {},
      onSubmitEdit: (_) {},
      onCancelEdit: noop,
    ),
    extras: MessageExtras(webhookUsername: name, webhookAvatarToken: picture),
  );
}

Widget _page(BuildContext context, {required bool wide}) {
  final rows = Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [for (var at = 0; at < _said.length; at++) _row(at)],
  );
  Widget cardOf(api.UserProfile who) => SizedBox(
    width: 320,
    child: AppCard(
      padding: EdgeInsets.zero,
      child: MemberProfileBody(
        profile: who,
        compact: false,
        host: context,
        onDone: noop,
      ),
    ),
  );
  return SingleChildScrollView(
    padding: const EdgeInsets.all(AppSpacing.s16),
    child: wide
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: rows),
              cardOf(_juniper),
              cardOf(_hook),
            ],
          )
        : Column(
            spacing: AppSpacing.s16,
            children: [rows, cardOf(_juniper), cardOf(_hook)],
          ),
  );
}

void main() {
  setUpAll(loadRealFonts);

  for (final (width, size) in [
    ('390', const Size(390, 1200)),
    ('1280', const Size(1280, 560)),
  ]) {
    for (final theme in ['dark', 'light']) {
      testWidgets('copied people, $width wide, $theme', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final pictures = await tester.runAsync(
          () async => {
            for (final MapEntry(:key, value: (from, to)) in _colours.entries)
              key: await _picture(from, to),
          },
        );
        late BatchProfilesController profiles;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              liveEventsProvider.overrideWithValue(const Stream.empty()),
              myPermissionsProvider.overrideWithValue(Perm.sendMessages),
              membersProvider.overrideWith((ref) async => const []),
              rolesProvider.overrideWith((ref) async => const []),
              avatarBytesProvider.overrideWith(
                (ref, key) async => pictures![key.userId],
              ),
              linkPreviewImageBytesProvider.overrideWith(
                (ref, token) async => pictures![token],
              ),
              for (final who in _everybody)
                userProfileProvider(who.id).overrideWith((ref) async => who),
              batchProfilesControllerProvider.overrideWith(
                (ref) => profiles = BatchProfilesController(ref),
              ),
              apiProvider.overrideWith((ref) {
                final client = testApi(
                  (_) async => jsonHttpResponse(const <Object>[]),
                );
                ref.onDispose(client.close);
                return client;
              }),
            ],
            child: RepaintBoundary(
              key: snapshotBoundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: snapshotThemeData(theme),
                home: Scaffold(
                  body: Builder(
                    builder: (context) =>
                        _page(context, wide: size.width > 600),
                  ),
                ),
              ),
            ),
          ),
        );
        profiles.state = {for (final who in _everybody) who.id: who};
        for (var round = 0; round < 4; round++) {
          await tester.pump(const Duration(milliseconds: 100));
          // The engine decodes the pictures outside of the test's own clock.
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
        }
        await tester.pump(const Duration(milliseconds: 350));
        await expectSettled(tester, 'copied-people-$width-$theme');
        await writeSnapshot(tester, 'copied-people-$width-$theme');

        for (final (_, _, name, _) in _said.skip(3)) {
          expect(find.text(name!), findsOneWidget);
        }
        expect(find.text('WEBHOOK'), findsAtLeast(3));
        expect(find.text('Trail crew'), findsOneWidget);
        final surface = snapshotThemes[theme]!.tokens;
        Color? colourOf(String name) =>
            tester.widget<Text>(find.text(name).first).style?.color;
        expect(colourOf('Juniper'), isNot(surface.textPrimary));
        expect(colourOf('Osk'), surface.textPrimary);
        expect(colourOf('Mira'), surface.textPrimary);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
