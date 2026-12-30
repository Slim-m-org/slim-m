// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Your own member card: the preview of what others see, then one button for
/// everything you edit about yourself.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../../../routing/routes.dart';
import '../../app_commands/widgets/app_command_menu.dart';
import 'member_card_chips.dart';
import 'member_card_parts.dart';
import 'member_profile_activity.dart';
import 'member_profile_identity.dart';
import 'member_profile_roles.dart';
import 'member_profile_sections.dart';
import 'member_rename_sheet.dart';
import 'member_voice_silence_badge.dart';
import 'module_profile_slots.dart';
import 'profile_banner.dart';
import 'profile_card_actions.dart';

class SelfMemberCard extends ConsumerWidget {
  const SelfMemberCard({
    super.key,
    required this.profile,
    required this.host,
    required this.onDone,
    this.canManageRoles = false,
    this.memberPaneScaffold,
  });

  final api.UserProfile profile;
  final BuildContext host;
  final VoidCallback onDone;

  /// Your own roles below your highest are yours to change, as anyone else's are.
  final bool canManageRoles;
  final ScaffoldState? memberPaneScaffold;

  void _openSettings(String route) {
    onDone();
    memberPaneScaffold?.closeEndDrawer();
    unawaited(host.push(route));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final about = profile.about ?? '';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MemberProfileBanner(profile: profile),
        MemberProfileHeader(
          profile: profile,
          isSelf: true,
          inCallTogether: false,
        ),
        if (about.isNotEmpty) MemberProfileAbout(about: about),
        MemberProfileActivity(userId: profile.id),
        MemberCardChips(userId: profile.id, showCall: false),
        MemberProfileRoles(profile: profile, canManageRoles: canManageRoles),
        if (profile.voiceMuted || profile.voiceDeafened)
          MemberVoiceSilenceBadge(
            muted: profile.voiceMuted,
            deafened: profile.voiceDeafened,
          ),
        ModuleProfileSlots(profile.id),
        const MemberCardRule(),
        _EditProfile([
          ProfileAct(
            label: 'Edit about',
            icon: AppIcons.note,
            onTap: () => _openSettings(Routes.personalSettingsAbout()),
          ),
          if (ref
              .watch(myPermissionsProvider)
              .hasPermission(Perm.changeNickname))
            ProfileAct(
              label: 'Change nickname',
              icon: AppIcons.edit,
              onTap: () {
                onDone();
                unawaited(showChangeNicknameSheet(host, profile: profile));
              },
            ),
          ProfileAct(
            label: 'Profile settings',
            icon: AppIcons.settings,
            onTap: () => _openSettings(Routes.personalSettings),
          ),
        ]),
        MemberAppCommands(userId: profile.id, host: host, onDone: onDone),
      ],
    );
  }
}

class _EditProfile extends StatefulWidget {
  const _EditProfile(this.acts);

  final List<ProfileAct> acts;

  @override
  State<_EditProfile> createState() => _EditProfileState();
}

class _EditProfileState extends State<_EditProfile> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: memberCardActionInset(context),
        child: ProfileActMenu(
          acts: widget.acts,
          onExpand: memberCardIsSheet(context)
              ? () => setState(() => _expanded = !_expanded)
              : null,
          builder: (context, open) => ProfileTouchTarget(
            child: AppButton(
              label: 'Edit profile',
              icon: AppIcons.edit,
              trailingIcon: _expanded
                  ? AppIcons.chevronUp
                  : AppIcons.chevronDown,
              full: true,
              onPressed: open,
            ),
          ),
        ),
      ),
      if (_expanded) MemberCardOpenedRows(widget.acts),
    ],
  );
}
