// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The two member card layouts: someone else's (Message and Add note up top,
/// "Moderate..." when opened from a channel you manage) and your own
/// (activity, then Profile settings), at popover
/// and phone width, in both themes.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/features/channels/providers/channel_by_id_provider.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/members/providers/presence_activity.dart';
import 'package:slimm_app/src/features/members/providers/presence_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/toasts.dart';
import 'package:slimm_app/src/features/members/providers/user_notes.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile_status_line.dart';
import 'package:slimm_data/data.dart' as data;
import 'package:slimm_design_system/design_system.dart';

import '../voice/voice_controller_harness.dart' as voice;
import '../../support/call_header_fixture.dart' show FakePresence;
import '../../ui_snapshot_support.dart';
import '../../support/member_card_menu.dart';

const _channelId = 'channel-voice';

const _other = api.UserProfile(
  id: 'user-maya',
  username: 'maya',
  displayName: 'Maya Chen',
  createdAt: 1788000000000,
  roles: ['member'],
  roleIds: ['role-member'],
  about: 'Plays too much synth. Ask me about modular.',
  statusText: 'Out for lunch',
);

const _me = api.Me(
  id: 'user-maya',
  username: 'maya',
  displayName: 'Maya Chen',
  createdAt: 1788000000000,
  permissions: 0,
  statusText: 'Out for lunch',
);

const _spotify = api.PresenceActivity(
  kind: api.ActivityKind.listening,
  title: 'Venom',
  subtitle: r'$uicideboy$, Shakewell',
  source: 'Spotify',
);

data.Channel get _channel => const data.Channel(
  id: _channelId,
  name: 'voice',
  kind: 'voice',
  createdAt: 0,
  cursor: 0,
  lastReadSeq: 0,
  mentionedSeq: 0,
  isPersonalSpace: false,
  joinMuted: false,
  position: 0,
  slowModeSeconds: 0,
);

Widget _harness(
  Widget Function(BuildContext) body, {
  bool self = false,
  bool signedIn = false,
  String? note,
  api.PresenceActivity? activity,
  int channelPermissions = 0,
  Brightness brightness = Brightness.light,
  double width = 320,
  bool sheet = false,
  int permissions = 0,
  List<api.UserProfile> members = const [_other],
}) {
  final tokens = brightness == Brightness.dark
      ? AppTokens.dark
      : AppTokens.light;
  return ProviderScope(
    key: UniqueKey(),
    overrides: [
      presenceControllerProvider.overrideWith(
        (ref) => FakePresence(ref, {
          _other.id: self ? api.PresenceState.online : api.PresenceState.away,
        }),
      ),
      myPermissionsProvider.overrideWithValue(permissions),
      membersProvider.overrideWith((ref) async => members),
      rolesProvider.overrideWith((ref) async => const <api.Role>[]),
      userNoteProvider.overrideWith(
        (ref, id) async => api.UserNote(body: note, updatedAt: null),
      ),
      channelByIdProvider.overrideWith((ref, id) => Stream.value(_channel)),
      channelPermissionsProvider.overrideWith(
        (ref, id) async => channelPermissions,
      ),
      if (self) meProvider.overrideWith((ref) async => _me),
      // Somebody else looking, signed in with their own profile read.
      if (signedIn) ...[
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
      if (activity != null)
        presenceActivityProvider.overrideWith(
          (ref) => PresenceActivityController()..apply(_other.id, [activity]),
        ),
    ],
    child: MaterialApp(
      theme: buildTheme(brightness, tokens),
      home: Scaffold(
        backgroundColor: sheet ? tokens.surfaceRaised : tokens.surfaceBase,
        body: SingleChildScrollView(
          child: Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: EdgeInsets.all(sheet ? 0 : 10),
              child: SizedBox(
                width: sheet ? width : width - 20,
                child: RepaintBoundary(
                  key: snapshotBoundary,
                  child: ColoredBox(
                    color: sheet ? tokens.surfaceRaised : tokens.surfaceBase,
                    child: Builder(builder: body),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Widget _card({String? channelId, bool compact = false}) => MemberProfileBody(
  profile: _other,
  compact: compact,
  channelId: channelId,
  onDone: () {},
);

Future<void> _pump(WidgetTester tester, Widget harness, {Size? size}) async {
  tester.view.physicalSize = size ?? const Size(800, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(harness);
  await tester.pump();
  await tester.pump();
}

Future<void> _snap(WidgetTester tester, String name) async {
  await writeSnapshot(tester, name);
  expect(tester.takeException(), isNull);
}

void main() {
  setUpAll(loadRealFonts);

  group('another member', () {
    testWidgets('Message and Add note lead, moderation rows follow', (
      tester,
    ) async {
      await _pump(tester, _harness((_) => _card()));

      expect(find.text('@maya'), findsOneWidget);
      expect(
        find.text('Away'),
        findsNothing,
        reason: 'presence is the dot on the avatar, not a word line',
      );
      expect(find.text('ABOUT'), findsOneWidget);
      final statusRow = find.ancestor(
        of: find.text('Out for lunch'),
        matching: find.byWidgetPredicate((w) => w is Row),
      );
      expect(statusRow, findsWidgets, reason: 'the typed status is kept');
      expect(
        find.descendant(
          of: statusRow.first,
          matching: find.textContaining('synth'),
        ),
        findsNothing,
        reason: 'the bio is not the status',
      );
      expect(find.text('member'), findsOneWidget);
      expect(find.textContaining('Joined'), findsOneWidget);
      expect(find.text('Message'), findsOneWidget);
      expect(find.byTooltip('Add note'), findsOneWidget);
      expect(find.text('Report user'), findsNothing);
      await openCardMore(tester);
      expect(find.text('Report user'), findsOneWidget);
      expect(find.text('Block'), findsOneWidget);
      expect(find.text('Profile settings'), findsNothing);
      expect(find.bySemanticsLabel('Change your status'), findsNothing);
      expect(find.text('Edit profile'), findsNothing);
      expect(find.textContaining('last seen'), findsNothing);
      expect(find.text('Add a private note'), findsNothing);
    });

    testWidgets('Block comes last, after the other actions', (tester) async {
      for (final phone in [false, true]) {
        await _pump(
          tester,
          _harness((_) => _card(compact: phone)),
          size: phone ? const Size(390, 1200) : null,
        );
        await openCardMore(tester);

        double top(String label) => tester.getTopLeft(find.text(label)).dy;
        expect(top('Block'), greaterThan(top('Report user')));
        expect(top('Report user'), greaterThan(top('Notify me off hours')));
        expect(top('Notify me off hours'), greaterThan(top('Message')));
      }
    });

    testWidgets('Add note reveals the private note field and focuses it', (
      tester,
    ) async {
      await _pump(tester, _harness((_) => _card()));

      await tester.tap(find.byTooltip('Add note'));
      await tester.pump();
      await tester.pump();

      expect(find.text('Add a private note'), findsOneWidget);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.focusNode!.hasFocus, isTrue);
    });

    testWidgets('an existing note is shown without the Add note button', (
      tester,
    ) async {
      await _pump(tester, _harness((_) => _card(), note: 'met at the meetup'));

      expect(find.byTooltip('Add note'), findsNothing);
      expect(find.text('met at the meetup'), findsOneWidget);
      expect(find.text('Message'), findsOneWidget);
    });

    testWidgets(
      'opened from a channel you manage, removing access waits in Moderate',
      (tester) async {
        await _pump(
          tester,
          _harness(
            (_) => _card(channelId: _channelId),
            channelPermissions: Perm.manageRoles,
            signedIn: true,
          ),
        );
        // The own profile is read, then roles are asked once the channel grants MANAGE_ROLES.
        await tester.pump();
        await tester.pump();

        expect(find.textContaining('IN #'), findsNothing);
        await openCardMore(tester);
        expect(find.text('Notify me off hours'), findsOneWidget);
        expect(find.text('Moderate...'), findsOneWidget);
        expect(find.textContaining('Remove access'), findsNothing);
      },
    );

    testWidgets('without a channel context there is no channel section', (
      tester,
    ) async {
      await _pump(tester, _harness((_) => _card()));

      await openCardMore(tester);
      expect(find.textContaining('IN #'), findsNothing);
      expect(find.text('Notify me off hours'), findsOneWidget);
      expect(find.textContaining('Remove access'), findsNothing);
    });

    testWidgets('a channel without manage rights has no channel section', (
      tester,
    ) async {
      await _pump(tester, _harness((_) => _card(channelId: _channelId)));

      await openCardMore(tester);
      expect(find.textContaining('IN #'), findsNothing);
      expect(find.text('Notify me off hours'), findsOneWidget);
      expect(find.textContaining('Remove access'), findsNothing);
    });

    testWidgets('the activity sits in its own box with no invented progress', (
      tester,
    ) async {
      await _pump(tester, _harness((_) => _card(), activity: _spotify));

      expect(find.text('LISTENING ON SPOTIFY'), findsNothing);
      expect(find.byKey(const Key('activity-spotify-mark')), findsOneWidget);
      expect(find.text('Venom'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });
  });

  group('your own card', () {
    testWidgets('is the preview plus settings', (tester) async {
      await _pump(tester, _harness((_) => _card(), self: true));

      expect(find.text('YOU'), findsOneWidget);
      expect(find.text('Online'), findsNothing);
      expect(find.text('Set status'), findsNothing);
      expect(find.text('Copy username'), findsNothing);
      expect(find.byTooltip('Copy username'), findsOneWidget);
      expect(find.text('Profile settings'), findsNothing);
      await openEditProfile(tester);
      for (final own in ['Edit about', 'Profile settings']) {
        expect(find.text(own), findsOneWidget, reason: own);
      }
      for (final other in ['Message', 'Report user', 'Block']) {
        expect(find.text(other), findsNothing, reason: other);
      }
    });

    testWidgets('the copy icon after the handle copies @username and says so', (
      tester,
    ) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await _pump(tester, _harness((_) => _card(), self: true));
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MemberProfileBody)),
      );

      await tester.tap(find.byTooltip('Copy username'));
      await tester.pump();
      await tester.pump();

      expect(copied, '@maya');
      expect(
        container.read(toastsProvider).map((t) => t.message),
        contains('Username copied.'),
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the status line opens the status menu in place', (
      tester,
    ) async {
      await _pump(tester, _harness((_) => _card(), self: true));

      await tester.tap(find.bySemanticsLabel('Change your status'));
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Appear offline'), findsOneWidget);
      expect(find.text('Do not disturb'), findsOneWidget);
    });

    testWidgets('the status edit pencil shows on hover, not before', (
      tester,
    ) async {
      await _pump(tester, _harness((_) => _card(), self: true));
      double pencil() =>
          tester.widget<Opacity>(find.byKey(statusEditPencilKey)).opacity;
      expect(pencil(), 0);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.text('Out for lunch')));
      await tester.pump();

      expect(pencil(), 1);
    });
    testWidgets('keyboard focus shows the pencil and Enter opens the menu', (
      tester,
    ) async {
      await _pump(tester, _harness((_) => _card(), self: true));
      double pencil() =>
          tester.widget<Opacity>(find.byKey(statusEditPencilKey)).opacity;
      expect(pencil(), 0);

      final node = Focus.of(tester.element(find.text('Out for lunch')));
      node.requestFocus();
      await tester.pump();
      await tester.pump();
      expect(pencil(), 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Appear offline'), findsOneWidget);
    });

    testWidgets(
      'the status menu opens inside the real popover and keeps it up',
      (tester) async {
        await _pump(
          tester,
          _harness(
            (_) => Builder(
              builder: (context) => TextButton(
                onPressed: () => showMemberProfile(context, profile: _other),
                child: const Text('open card'),
              ),
            ),
            self: true,
          ),
        );
        await tester.tap(find.text('open card'));
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }

        await tester.tap(find.bySemanticsLabel('Change your status'));
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }

        expect(find.text('Appear offline'), findsOneWidget);
        expect(find.text('Edit profile'), findsOneWidget);
      },
    );

    testWidgets('on a touch width the status pencil is always showing', (
      tester,
    ) async {
      await _pump(
        tester,
        _harness((_) => _card(compact: true), self: true, width: 390),
        size: const Size(390, 900),
      );

      expect(
        tester.widget<Opacity>(find.byKey(statusEditPencilKey)).opacity,
        1,
      );
    });

    testWidgets('shows the activity box', (tester) async {
      await _pump(
        tester,
        _harness((_) => _card(), self: true, activity: _spotify),
      );

      expect(find.text('LISTENING ON SPOTIFY'), findsNothing);
      expect(find.byKey(const Key('activity-spotify-mark')), findsOneWidget);
    });
  });

  group('snapshots', () {
    for (final brightness in Brightness.values) {
      final theme = brightness.name;
      for (final self in [false, true]) {
        final who = self ? 'self' : 'other';
        testWidgets('$who popover $theme', (tester) async {
          await _pump(
            tester,
            _harness(
              (_) => _card(channelId: _channelId),
              self: self,
              activity: self ? _spotify : null,
              channelPermissions: Perm.manageRoles,
              brightness: brightness,
              width: 320,
            ),
          );
          await _snap(tester, 'member-card-$who-popover-$theme');
        });

        testWidgets('$who phone $theme', (tester) async {
          await _pump(
            tester,
            _harness(
              (_) => _card(channelId: _channelId, compact: true),
              self: self,
              activity: self ? _spotify : null,
              channelPermissions: Perm.manageRoles,
              brightness: brightness,
              width: 390,
              sheet: true,
            ),
            size: const Size(390, 900),
          );
          await _snap(tester, 'member-card-$who-phone-$theme');
        });
      }
    }
  });

  group('the invite a member joined with (issue 1774)', () {
    const listed = api.UserProfile(
      id: 'user-maya',
      username: 'maya',
      displayName: 'Maya Chen',
      createdAt: 1788000000000,
      inviteCode: 'K7Q2',
    );

    testWidgets(
      'a moderator who can manage roles sees it from the member list',
      (tester) async {
        await tester.pumpWidget(
          _harness(
            (_) => _card(),
            permissions: Perm.manageRoles,
            members: const [listed],
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byTooltip('Joined with invite K7Q2'), findsOneWidget);
      },
    );

    testWidgets(
      'a member with no code, or a viewer the server sent none, shows '
      'no invite line',
      (tester) async {
        await tester.pumpWidget(_harness((_) => _card()));
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          find.byWidgetPredicate(
            (w) => w is Tooltip && (w.message ?? '').contains('invite'),
          ),
          findsNothing,
        );
      },
    );
  });
}
