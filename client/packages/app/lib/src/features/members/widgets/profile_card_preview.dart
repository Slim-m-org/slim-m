// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "How others see you" for any [api.UserProfile]: the profile card's own
/// banner, header, about and roles, as settings draws them.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../settings/widgets/settings_section_header.dart';
import 'member_profile_identity.dart';
import 'member_profile_roles.dart';
import 'member_profile_sections.dart';
import 'profile_banner.dart';
import '../providers/profile_colour.dart';

class ProfileCardPreview extends StatelessWidget {
  const ProfileCardPreview({
    super.key,
    required this.profile,
    this.title = 'How others see you',
    this.description,
  });

  final api.UserProfile profile;
  final String title;
  final String? description;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final about = profile.about ?? '';
    return SettingsSectionCard(
      title: title,
      topGap: kDenseSectionTopGap,
      description: description,
      children: [
        ColoredBox(
          color: tokens.surfaceRaised,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Not MemberProfileBanner: its roster override goes stale after an upload.
              ProfileBanner(
                userId: profile.id,
                bannerUpdatedAt: profile.bannerUpdatedAt,
                colour:
                    profileColourOfUser(profile) ??
                    defaultProfileColour(profile.id),
              ),
              MemberProfileHeader(
                profile: profile,
                isSelf: false,
                inCallTogether: false,
              ),
              if (about.isNotEmpty) MemberProfileAbout(about: about),
              MemberProfileRoles(profile: profile),
            ],
          ),
        ),
      ],
    );
  }
}
