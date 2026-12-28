// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The two layouts of a member card: [OtherMemberCard] for someone else
/// ("Message" and "Add note" up top, channel and moderation rows apart) and
/// [SelfMemberCard] for your own (header, activity, then your own verbs).
///
/// Split out of `member_profile.dart`, which keeps the presentation, the
/// moderation view and the state that outlives a card.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../providers/blocks_controller.dart';
import '../../app_commands/widgets/app_command_menu.dart';
import '../../move_server/widgets/imported_member_section.dart';
import '../providers/member_presence.dart';
import '../providers/profile_card_layout.dart';
import '../providers/user_notes.dart';
import '../../../routing/routes.dart';
import 'member_actions.dart';
import 'member_moderation_gates.dart';
import 'member_notify_off_hours_item.dart';
import 'member_profile_activity.dart';
import 'member_profile_identity.dart';
import 'member_profile_links.dart';
import 'member_profile_note_field.dart';
import 'member_profile_roles.dart';
import 'member_profile_sections.dart';
import 'module_profile_slots.dart';
import 'profile_banner.dart';
import 'profile_card_actions.dart';
import 'member_channel_access_section.dart';
import 'member_eject.dart';
import 'member_rename_sheet.dart';
import '../../voice/widgets/participant_actions.dart';
import '../../../widgets/run_guarded.dart';
import 'member_voice_chip.dart';
import 'member_voice_silence_badge.dart';

/// Runs [action] after closing the card, with a container that outlives it.
typedef CardRun =
    void Function(Future<void> Function(ProviderContainer container) action);

/// A hairline between groups, edge to edge unlike [AppMenuDivider].
class _Rule extends StatelessWidget {
  const _Rule();

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Theme.of(context).extension<AppTokens>()!.borderSubtle,
    child: const SizedBox(height: 1, width: double.infinity),
  );
}

/// A run of menu rows, inset so their hover tint clears the card edge.
class _Section extends StatelessWidget {
  const _Section(this.children);

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: AppSpacing.s4),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    ),
  );
}

/// Your own card: the preview of what others see, then your own verbs.
class SelfMemberCard extends ConsumerWidget {
  const SelfMemberCard({
    super.key,
    required this.profile,
    required this.host,
    required this.onDone,
    required this.run,
    this.canManageRoles = false,
    this.memberPaneScaffold,
  });

  final api.UserProfile profile;
  final BuildContext host;
  final VoidCallback onDone;
  final CardRun run;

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
    final menu = ref.watch(profileCardLayoutProvider) == ProfileCardLayout.menu;
    void editAbout() => _openSettings(Routes.personalSettingsAbout());
    final acts = [
      if (menu)
        ProfileAct(label: 'Edit about', icon: AppIcons.note, onTap: editAbout),
      if (ref.watch(myPermissionsProvider).hasPermission(Perm.changeNickname))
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
    ];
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
        if (!menu || about.isNotEmpty)
          MemberProfileAbout(about: about, onEdit: menu ? null : editAbout),
        MemberProfileActivity(userId: profile.id),
        _LinksAndRoles(profile: profile, canManageRoles: canManageRoles),
        if (profile.voiceMuted || profile.voiceDeafened)
          MemberVoiceSilenceBadge(
            muted: profile.voiceMuted,
            deafened: profile.voiceDeafened,
          ),
        ModuleProfileSlots(profile.id),
        const _Rule(),
        if (menu)
          _EditProfile(acts)
        else
          Padding(padding: _actionInset, child: ProfileActTiles(acts)),
        MemberAppCommands(userId: profile.id, host: host, onDone: onDone),
      ],
    );
  }
}

const _actionInset = EdgeInsets.symmetric(
  horizontal: AppSpacing.s16,
  vertical: AppSpacing.s12,
);

/// Everything you edit about yourself, behind one button.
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
        padding: _actionInset,
        child: ProfileActMenu(
          acts: widget.acts,
          onExpand: _inSheet(context)
              ? () => setState(() => _expanded = !_expanded)
              : null,
          builder: (context, open) => AppButton(
            label: 'Edit profile',
            icon: AppIcons.edit,
            trailingIcon: _expanded ? AppIcons.chevronUp : AppIcons.chevronDown,
            full: true,
            onPressed: open,
          ),
        ),
      ),
      if (_expanded) _Section([ProfileActRows(widget.acts)]),
    ],
  );
}

/// Whether the card is a sheet, where a menu may not float over it.
bool _inSheet(BuildContext context) =>
    MediaQuery.sizeOf(context).width < kCompactWidth;

/// The linked account and the roles, close together. The menu card puts them
/// in one run of pills; touch keeps them apart, since both need a full target.
class _LinksAndRoles extends ConsumerWidget {
  const _LinksAndRoles({required this.profile, required this.canManageRoles});

  final api.UserProfile profile;
  final bool canManageRoles;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final oneRun =
        ref.watch(profileCardLayoutProvider) == ProfileCardLayout.menu;
    if (!oneRun || AppTouchTargets.of(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MemberProfileLinks(userId: profile.id),
          MemberProfileRoles(
            profile: profile,
            canManageRoles: canManageRoles,
            headed: !oneRun,
          ),
        ],
      );
    }
    final discord = watchDiscordLink(ref, profile.id);
    return MemberProfileRoles(
      profile: profile,
      canManageRoles: canManageRoles,
      headed: false,
      leading: discord == null ? null : DiscordPill(discord),
    );
  }
}

/// Someone else's card: who they are, then Message, then the rest.
class OtherMemberCard extends ConsumerStatefulWidget {
  const OtherMemberCard({
    super.key,
    required this.profile,
    required this.gates,
    required this.actions,
    required this.host,
    required this.guard,
    required this.onDone,
    required this.run,
    required this.onModerate,
    required this.onLiftTimeout,
    required this.onLiftVoiceSilence,
    required this.localAudio,
    this.callChannelName,
    this.channelId,
    this.memberPaneScaffold,
    this.profileOnly = false,
  });

  final api.UserProfile profile;

  /// Drops the volume, notify, moderate, report and block actions.
  final bool profileOnly;
  final MemberModerationGates gates;
  final List<ParticipantAction> actions;
  final BuildContext host;
  final Guard guard;
  final VoidCallback onDone;
  final CardRun run;
  final VoidCallback onModerate;
  final Future<void> Function() onLiftTimeout;
  final Future<void> Function() onLiftVoiceSilence;

  /// The call-local mute and volume rows, present only while in a call together.
  final Widget? localAudio;
  final String? callChannelName;

  /// The channel whose roster this card opened from, for its channel access rows.
  final String? channelId;
  final ScaffoldState? memberPaneScaffold;

  @override
  ConsumerState<OtherMemberCard> createState() => _OtherMemberCardState();
}

class _OtherMemberCardState extends ConsumerState<OtherMemberCard> {
  bool _noteRevealed = false;
  bool _moreExpanded = false;

  @override
  Widget build(BuildContext context) {
    final profile = widget.profile;
    final gates = widget.gates;
    final note = ref.watch(userNoteProvider(profile.id)).valueOrNull?.body;
    final hasNote = note?.isNotEmpty ?? false;
    final blocked = ref.watch(blocksProvider).contains(profile.id);
    final menu = ref.watch(profileCardLayoutProvider) == ProfileCardLayout.menu;
    final acts = widget.profileOnly && !profile.isImported
        ? const <ProfileAct>[]
        : _acts(blocked: blocked);
    final tiles = Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s16),
      child: ProfileActTiles(acts),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MemberProfileBanner(profile: profile),
        MemberProfileHeader(
          profile: profile,
          isSelf: false,
          inCallTogether: gates.inCallTogether,
          callChannelName: widget.callChannelName,
          inviteCode: _inviteCode(ref, profile, gates),
        ),
        if (profile.about case final about? when about.isNotEmpty)
          MemberProfileAbout(about: about),
        MemberProfileActivity(userId: profile.id),
        MemberProfileVoice(
          userId: profile.id,
          onOpened: widget.onDone,
          isBot: profile.isBot,
        ),
        _LinksAndRoles(
          profile: profile,
          canManageRoles: gates.canManageRoles && !profile.isImported,
        ),
        ..._badges(),
        ModuleProfileSlots(profile.id),
        const _Rule(),
        if (profile.isImported) ...[
          ImportedMemberSection(
            profile: profile,
            host: widget.host,
            onDone: widget.onDone,
          ),
          const _Rule(),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.s12),
            child: tiles,
          ),
        ] else ...[
          _messageRow(hasNote: hasNote, more: menu ? acts : const []),
          if (hasNote || _noteRevealed)
            MemberProfileNoteField(
              subjectId: profile.id,
              autofocus: _noteRevealed && !hasNote,
            ),
          if (_moreExpanded && menu)
            _Section([ProfileActRows(acts)])
          else if (!menu && acts.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.s12),
              child: tiles,
            ),
          if (!widget.profileOnly) ..._callAndCommands(),
        ],
      ],
    );
  }

  /// What a moderator did to them.
  List<Widget> _badges() {
    final profile = widget.profile;
    final canLift = widget.gates.canTimeOut;
    return [
      if (timeoutActive(profile.timedOutUntil))
        MemberTimeoutBadge(
          until: profile.timedOutUntil!,
          onLift: canLift ? widget.onLiftTimeout : null,
        ),
      if (profile.voiceMuted || profile.voiceDeafened)
        MemberVoiceSilenceBadge(
          muted: profile.voiceMuted,
          deafened: profile.voiceDeafened,
          onLift: canLift ? widget.onLiftVoiceSilence : null,
        ),
    ];
  }

  List<Widget> _callAndCommands() => [
    if (widget.localAudio case final audio?) ...[
      const _Rule(),
      _Section([audio]),
    ],
    EjectFromCallRow(
      profile: widget.profile,
      host: widget.host,
      onDone: widget.onDone,
      inset: const EdgeInsets.symmetric(horizontal: 6, vertical: AppSpacing.s4),
      above: const _Rule(),
    ),
    MemberAppCommands(
      userId: widget.profile.id,
      host: widget.host,
      channelId: widget.channelId,
      onDone: widget.onDone,
    ),
  ];

  Widget _messageRow({required bool hasNote, required List<ProfileAct> more}) {
    final profile = widget.profile;
    final canMessage = widget.actions.contains(ParticipantAction.message);
    final canCall = widget.actions.contains(ParticipantAction.call);
    if (!canMessage && hasNote && more.isEmpty) return const SizedBox.shrink();
    final message = canMessage
        ? AppButton(
            label: 'Message',
            icon: AppIcons.chat,
            variant: AppButtonVariant.primary,
            full: true,
            onPressed: () {
              widget.memberPaneScaffold?.closeEndDrawer();
              widget.run(
                (container) => messageMember(widget.host, container, profile),
              );
            },
          )
        : null;
    final icons = [
      if (canCall)
        ProfileSquareButton(
          icon: AppIcons.startCall,
          semanticLabel: 'Call ${profile.displayName}',
          tooltip: 'Call',
          onTap: () {
            widget.memberPaneScaffold?.closeEndDrawer();
            widget.run(
              (container) => callMember(widget.host, container, profile),
            );
          },
        ),
      if (!hasNote)
        ProfileSquareButton(
          icon: AppIcons.note,
          semanticLabel: 'Add note',
          tooltip: 'Add note',
          onTap: () => setState(() => _noteRevealed = true),
        ),
      if (more.isNotEmpty) _moreButton(more),
    ];
    final large = profileTextIsLarge(context);
    return Padding(
      padding: _actionInset,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: AppSpacing.s8,
        children: [
          if (large) ?message,
          if (!large || icons.isNotEmpty)
            Row(
              spacing: AppSpacing.s8,
              children: [
                if (!large && message != null) Expanded(child: message),
                ...icons,
              ],
            ),
        ],
      ),
    );
  }

  Widget _moreButton(List<ProfileAct> acts) {
    final inSheet = _inSheet(context);
    return ProfileActMenu(
      acts: acts,
      onExpand: inSheet
          ? () => setState(() => _moreExpanded = !_moreExpanded)
          : null,
      builder: (context, open) => ProfileSquareButton(
        icon: AppIcons.moreHorizontal,
        semanticLabel: 'More for ${widget.profile.displayName}',
        tooltip: 'More',
        expanded: inSheet ? _moreExpanded : null,
        onTap: open,
      ),
    );
  }

  /// Reporting and hiding what somebody wrote works without anybody behind the account.
  List<ProfileAct> _acts({required bool blocked}) {
    final host = widget.host;
    final profile = widget.profile;
    final run = widget.run;
    final canModerate =
        widget.actions.contains(ParticipantAction.moderate) ||
        offersChannelAccess(ref, widget.channelId, profile);
    return [
      if (!profile.isImported) ...[
        notifyOffHoursAct(ref, host: host, profile: profile, run: run),
        if (canModerate)
          ProfileAct(
            label: 'Moderate...',
            icon: AppIcons.shield,
            onTap: widget.onModerate,
          ),
      ],
      ProfileAct(
        label: 'Report user',
        icon: AppIcons.report,
        onTap: () => run((container) => reportMember(host, container, profile)),
      ),
      // Offering Block again to a blocked member reads as the block failing.
      if (blocked)
        ProfileAct(
          label: 'Unblock',
          icon: AppIcons.restoreAccess,
          onTap: () =>
              run((container) => unblockMember(host, container, profile)),
        )
      else
        ProfileAct(
          label: 'Block',
          icon: AppIcons.revoke,
          danger: true,
          onTap: () =>
              run((container) => blockMember(host, container, profile)),
        ),
    ];
  }
}

/// A profile resolved from a message author carries no invite code, so a
/// moderator gets it from the member list, the one read the server adds it to.
String? _inviteCode(
  WidgetRef ref,
  api.UserProfile profile,
  MemberModerationGates gates,
) {
  if (profile.inviteCode case final code?) return code;
  if (!gates.canManageRoles) return null;
  final members = ref.watch(membersProvider).valueOrNull ?? const [];
  for (final member in members) {
    if (member.id == profile.id) return member.inviteCode;
  }
  return null;
}
