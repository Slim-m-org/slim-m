// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// `participantCallMenuItems` - the rows a right-click or long-press on a
/// call participant offers, shared by the call view and the canvas bubble.
///
/// This device's own tile gets nothing; a remote one gets mute for me
/// always, volume when the platform supports it, view profile when the
/// member list actually has a profile for them, and moderate only when
/// `memberModerationGates` says the viewer is permitted - the same gating
/// `member_profile_channel_permissions_test.dart` already proves for the
/// full member card, reused rather than re-derived here.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/role_ladder.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/participant_call_menu.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/async_wait.dart';
import '../../support/auto_watch_prefs.dart';
import '../../support/reduced_motion_harness.dart';
import 'voice_controller_harness.dart' show FakeSession, tokens;
import '../../support/fake_sync.dart';
import '../../support/fake_api.dart';

const _maya = api.UserProfile(
  id: 'user-maya',
  username: 'maya',
  displayName: 'maya',
  createdAt: 0,
);

const _remote = VoiceParticipant(
  identity: 'user-maya',
  name: 'maya',
  isSpeaking: false,
  isMuted: false,
  isLocal: false,
  isScreenSharing: false,
);

const _local = VoiceParticipant(
  identity: 'user-me',
  name: 'Me',
  isSpeaking: false,
  isMuted: false,
  isLocal: true,
  isScreenSharing: false,
);

({ProviderContainer container, FakeSession session}) _wire({
  int permissions = 0,
  List<api.UserProfile> members = const [_maya],
  FakeSession? withSession,
  RoleLadder? ladder,
}) {
  final session = withSession ?? FakeSession();
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: tokens)),
      myPermissionsProvider.overrideWithValue(permissions),
      syncControllerProvider.overrideWith(NoopSyncController.new),
      membersProvider.overrideWith((ref) async => members),
      rolesProvider.overrideWith((ref) async => const <api.Role>[]),
      mockApiOverride((request) async {
        return http.Response('', 204);
      }),
      voiceControllerProvider.overrideWith(
        (ref) => VoiceController(ref, session: session),
      ),
      if (ladder != null) roleLadderProvider.overrideWithValue(ladder),
    ],
  );
  addTearDown(container.dispose);
  return (container: container, session: session);
}

/// Renders [participantCallMenuItems]'s own output directly, in an
/// [AppMenu] the same way every caller of it does.
Widget _harness(
  ProviderContainer container,
  VoiceParticipant participant, {
  VoidCallback? onClose,
  String? channelId,
}) => reducedMotionApp(
  container: container,
  child: Consumer(
    builder: (context, ref, _) => AppMenu(
      width: 240,
      children: participantCallMenuItems(
        context,
        ref,
        participant: participant,
        close: onClose ?? () {},
        channelId: channelId,
      ),
    ),
  ),
);

void main() {
  testWidgets('this device\'s own tile gets no rows at all', (tester) async {
    final wired = _wire();
    await tester.pumpWidget(_harness(wired.container, _local));

    expect(find.byType(AppMenuItem), findsNothing);
  });

  testWidgets('a remote participant always gets mute for me', (tester) async {
    final wired = _wire();
    await tester.pumpWidget(_harness(wired.container, _remote));

    expect(find.text('Mute for me'), findsOneWidget);
  });

  testWidgets(
    'mute for me toggles the controller and closes the menu, unmute for me '
    'afterward',
    (tester) async {
      var closed = 0;
      final wired = _wire();
      await tester.pumpWidget(
        _harness(wired.container, _remote, onClose: () => closed++),
      );
      final controller = wired.container.read(voiceControllerProvider.notifier);
      expect(controller.isLocallyMuted(_remote.identity), isFalse);

      await tester.tap(find.text('Mute for me'));
      await tester.pump();

      expect(controller.isLocallyMuted(_remote.identity), isTrue);
      expect(closed, 1);
    },
  );

  testWidgets('volume is the slider itself, first in the menu, not a row', (
    tester,
  ) async {
    final wired = _wire();
    await tester.pumpWidget(_harness(wired.container, _remote));

    expect(find.text('Volume...'), findsNothing);
    expect(find.byType(AppSlider), findsOneWidget);
    final slider = tester.getTopLeft(find.byType(AppSlider)).dy;
    expect(slider, lessThan(tester.getTopLeft(find.text('Mute for me')).dy));
  });

  testWidgets('view profile is absent without a matching member', (
    tester,
  ) async {
    final noProfile = _wire(members: const []);
    // Pre-resolved: participantCallMenuItems reads membersProvider, never watches it, since it runs inside an onTap closure, not a build.
    await noProfile.container.read(membersProvider.future);
    await tester.pumpWidget(_harness(noProfile.container, _remote));
    await tester.pumpAndSettle();

    expect(find.text('View profile'), findsNothing);
  });

  testWidgets(
    'view profile is present once a matching member exists, and opens the '
    'real profile',
    (tester) async {
      final wired = _wire();
      await wired.container.read(membersProvider.future);
      await tester.pumpWidget(_harness(wired.container, _remote));
      await tester.pumpAndSettle();
      expect(find.text('View profile'), findsOneWidget);

      await tester.tap(find.text('View profile'));
      await tester.pumpAndSettle();

      // Her display name is her username, so the card shows it once, with its copy button.
      expect(find.byTooltip('Copy username'), findsOneWidget);
    },
  );

  testWidgets('move is offered only for someone below you on the ladder', (
    tester,
  ) async {
    const ladder = RoleLadder(permissions: Perm.moveMembers, topPosition: 5);
    for (final (top, owner, shown) in [
      (4, false, true),
      (5, false, false),
      (1, true, false),
    ]) {
      final member = api.UserProfile(
        id: _maya.id,
        username: _maya.username,
        displayName: _maya.displayName,
        createdAt: 0,
        topRolePosition: top,
        isOwner: owner,
      );
      final wired = _wire(
        permissions: Perm.moveMembers,
        members: [member],
        ladder: ladder,
      );
      await wired.container.read(membersProvider.future);
      await tester.pumpWidget(
        _harness(wired.container, _remote, channelId: 'call'),
      );
      await tester.pump();
      expect(
        find.text('Move to...'),
        shown ? findsOneWidget : findsNothing,
        reason: 'top $top, owner $owner',
      );
    }
    // Unmounted here, so the eject row's permission watch disposes while the binding can still run it.
    await tester.pumpWidget(const SizedBox());
    await pumpFrames(tester, frames: 50);
  });

  testWidgets('moderate is absent with no moderation right', (tester) async {
    final none = _wire(permissions: 0);
    await none.container.read(membersProvider.future);
    await tester.pumpWidget(_harness(none.container, _remote));
    await tester.pumpAndSettle();

    expect(find.text('Moderate...'), findsNothing);
  });

  testWidgets('moderate is present once a moderation right exists, and reaches '
      'straight into the moderate view rather than the profile it would '
      'otherwise be one tap behind', (tester) async {
    final permitted = _wire(permissions: Perm.kickMembers);
    await permitted.container.read(membersProvider.future);
    await tester.pumpWidget(_harness(permitted.container, _remote));
    await tester.pumpAndSettle();
    expect(find.text('Moderate...'), findsOneWidget);

    await tester.tap(find.text('Moderate...'));
    await tester.pumpAndSettle();

    expect(find.text('Time out for...'), findsOneWidget);
  });

  testWidgets('with both sliders in the menu only the voice one has focus', (
    tester,
  ) async {
    autoWatchPrefs();
    final wired = _wire(withSession: _SoundSession());
    await loadVoiceSettings(tester, wired.container);
    wired.container.read(voiceControllerProvider.notifier);
    wired.session.emitParticipants([_sharing]);
    await tester.pump();
    await tester.pumpWidget(_harness(wired.container, _sharing));
    await tester.pumpAndSettle();
    expect(find.byType(AppSlider), findsNWidgets(2));
    final asking = tester.widgetList<AppSlider>(find.byType(AppSlider));
    expect(asking.where((s) => s.autofocus), hasLength(1));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();

    final pushes = wired.session.volumePushes;
    expect(pushes, isNotEmpty);
    expect(pushes.every((p) => !p.$2), isTrue, reason: 'voice, not stream');
  });
}

class _SoundSession extends FakeSession {
  @override
  bool hasScreenAudio(String identity) => true;
}

const _sharing = VoiceParticipant(
  identity: 'user-maya',
  name: 'maya',
  isSpeaking: false,
  isMuted: false,
  isLocal: false,
  isScreenSharing: true,
);
