// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The member profile sheet and the Settings banner row, asserted from render
/// boxes: the name clears the banner, presence shows once, there is no banner
/// swatch beside the preview, the colour row sits below the banner row, and the
/// Picture title never meets its thumbnail.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/members/providers/presence_view.dart';
import 'package:slimm_app/src/features/members/widgets/avatar_settings_section.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_app/src/features/members/widgets/profile_banner.dart';
import 'package:slimm_app/src/features/members/widgets/user_avatar.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/colour_picking.dart';

const _profile = api.UserProfile(
  id: 'user-claude',
  username: 'Claude',
  displayName: 'Claude',
  createdAt: 1790000000000,
  roles: ['admin'],
  profileColor: 2,
);

api.Me _me({int? banner}) => api.Me(
  id: 'user-nick',
  username: 'nick',
  displayName: 'Nick',
  createdAt: 1790000000000,
  permissions: 0,
  profileColor: 0,
  avatarUpdatedAt: 1,
  bannerUpdatedAt: banner,
);

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  List<Override> overrides = const [],
  double width = 390,
}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  for (final width in [390.0, 320.0]) {
    testWidgets('sheet at $width: name beside the picture, presence once', (
      tester,
    ) async {
      await _pump(
        tester,
        MemberProfileBody(profile: _profile, compact: true, onDone: () {}),
        width: width,
        overrides: [
          membersProvider.overrideWith((ref) async => [_profile]),
          presenceForProvider.overrideWith((ref, id) => AppPresence.away),
        ],
      );
      final banner = tester.getRect(find.byType(MemberProfileBanner));
      final avatar = tester.getRect(find.byType(UserAvatar));
      final name = tester.getRect(find.text('Claude').first);
      expect(avatar.top, lessThan(banner.bottom));
      expect(avatar.bottom, greaterThan(banner.bottom));
      expect(name.left, greaterThanOrEqualTo(avatar.right));
      expect(name.top, greaterThanOrEqualTo(banner.bottom));
      expect(find.byType(AppStatusDot), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('member-profile-avatar-slot')),
          matching: find.byWidgetPredicate((w) => w is AppStatusDot),
        ),
        findsOneWidget,
        reason: 'on the avatar, with no word line beside it',
      );
      expect(find.text('Away'), findsNothing);
    });
  }

  for (final banner in [null, 1]) {
    testWidgets('settings banner row, image ${banner != null}', (tester) async {
      await _pump(
        tester,
        const AvatarSettingsSection(),
        overrides: [
          meProvider.overrideWith((ref) async => _me(banner: banner)),
        ],
      );
      expect(find.byKey(const Key('banner-settings-preview')), findsNothing);
      final bannerRow = tester.getRect(
        find.bySemanticsLabel(
          banner == null
              ? 'Add profile banner image'
              : 'Change profile banner image',
        ),
      );
      final colour = tester.getRect(colourRow('Profile colour'));
      expect(colour.top, greaterThanOrEqualTo(bannerRow.bottom));
      final title = tester.getRect(find.text('Picture'));
      final thumb = tester.getRect(find.byType(UserAvatar).first);
      expect(title.left, greaterThanOrEqualTo(thumb.right));
    });
  }
}
