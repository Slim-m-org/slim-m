// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Someone else's member card; your own is `self_member_card.dart`.
///
/// `member_profile.dart` keeps the presentation, the moderation view and the
/// state that outlives a card.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../providers/blocks_controller.dart';
import '../../app_commands/widgets/app_command_menu.dart';
import '../../move_server/widgets/imported_member_section.dart';
import '../providers/member_presence.dart';
import '../providers/user_notes.dart';
import 'member_actions.dart';
import 'member_card_chips.dart';
import 'member_card_parts.dart';
import 'member_moderation_gates.dart';
import 'member_notify_off_hours_item.dart';
import 'member_profile_activity.dart';
import 'member_profile_identity.dart';
import 'member_profile_note_field.dart';
import 'member_profile_roles.dart';
import 'member_profile_sections.dart';
import 'module_profile_slots.dart';
import 'profile_banner.dart';
import 'profile_card_actions.dart';
import 'member_channel_access_section.dart';
import 'member_eject.dart';
import '../../voice/widgets/participant_actions.dart';
import '../../../widgets/run_guarded.dart';
import '../../../widgets/close_hold.dart';
import 'member_voice_silence_badge.dart';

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
    final acts = widget.profileOnly && !profile.isImported
        ? const <ProfileAct>[]
        : _acts(blocked: blocked);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MemberProfileBanner(profile: profile),
        MemberProfileHeader(
          profile: profile,
          isSelf: false,
          inCallTogether: gates.inCallTogether,
          inviteCode: _inviteCode(ref, profile, gates),
        ),
        if (profile.about case final about? when about.isNotEmpty)
          MemberProfileAbout(about: about),
        MemberProfileActivity(userId: profile.id),
        MemberCardChips(
          userId: profile.id,
          inCallTogether: gates.inCallTogether,
          callChannelName: widget.callChannelName,
          onOpened: widget.onDone,
          isBot: profile.isBot,
        ),
        MemberProfileRoles(
          profile: profile,
          canManageRoles: gates.canManageRoles && !profile.isImported,
        ),
        ..._badges(),
        ModuleProfileSlots(profile.id),
        const MemberCardRule(),
        if (profile.isImported) ...[
          ImportedMemberSection(
            profile: profile,
            host: widget.host,
            onDone: widget.onDone,
          ),
          const MemberCardRule(),
          MemberCardSection([ProfileActRows(acts)]),
        ] else ...[
          _messageRow(hasNote: hasNote, more: acts),
          if (_moreExpanded) MemberCardOpenedRows(acts),
          if (hasNote || _noteRevealed)
            MemberProfileNoteField(
              subjectId: profile.id,
              autofocus: _noteRevealed && !hasNote,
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
      const MemberCardRule(),
      CloseHoldWhilePressed(child: MemberCardSection([audio])),
    ],
    EjectFromCallRow(
      profile: widget.profile,
      host: widget.host,
      onDone: widget.onDone,
      inset: const EdgeInsets.symmetric(horizontal: 6, vertical: AppSpacing.s4),
      above: const MemberCardRule(),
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
    return Padding(
      padding: memberCardActionInset(context),
      child: LayoutBuilder(
        builder: (context, box) {
          final beside =
              box.maxWidth -
              icons.length *
                  (ProfileSquareButton.extentOf(context) + AppSpacing.s8);
          double needed({required bool icon}) => AppButton.widthOf(
            context,
            _messageLabel,
            variant: AppButtonVariant.primary,
            leading: icon,
          );
          // The word is never cut: the picture gives way first, then the button takes a row of its own.
          final alone =
              profileTextIsLarge(context) || beside < needed(icon: false);
          final message = canMessage
              ? _messageButton(
                  profile,
                  icon: alone || beside >= needed(icon: true),
                )
              : null;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: AppSpacing.s8,
            children: [
              if (alone) ?message,
              if (!alone || icons.isNotEmpty)
                Row(
                  spacing: AppSpacing.s8,
                  children: [
                    if (!alone && message != null) Expanded(child: message),
                    ...icons,
                  ],
                ),
            ],
          );
        },
      ),
    );
  }

  static const _messageLabel = 'Message';

  Widget _messageButton(api.UserProfile profile, {required bool icon}) =>
      ProfileTouchTarget(
        child: AppButton(
          label: _messageLabel,
          icon: icon ? AppIcons.chat : null,
          variant: AppButtonVariant.primary,
          full: true,
          onPressed: () {
            widget.memberPaneScaffold?.closeEndDrawer();
            widget.run(
              (container) => messageMember(widget.host, container, profile),
            );
          },
        ),
      );

  Widget _moreButton(List<ProfileAct> acts) {
    final inSheet = memberCardIsSheet(context);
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
