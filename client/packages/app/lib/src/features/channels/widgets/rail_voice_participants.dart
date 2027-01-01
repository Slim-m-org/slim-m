// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The people under a voice channel in the rail. Each row opens that person's
/// member card on a tap or click, and the same menu as their call tile on a
/// right-click or long press (`participantCallMenuItems`), so the two cannot
/// offer different actions for one person.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../members/providers/user_profiles.dart';
import '../../../widgets/context_menu_region.dart';
import '../../voice/providers/bot_in_call.dart';
import '../../voice/providers/voice_roster.dart'
    show voiceSelfElsewhereProvider;
import '../../voice/widgets/call_facts.dart';
import '../../voice/widgets/call_participant_tiles.dart'
    show hearsBadgeKey, kParticipantMenuWidth;
import '../../voice/widgets/participant_call_menu.dart';
import '../../members/widgets/member_profile.dart';
import '../../members/widgets/user_avatar.dart';
import 'rail_participant_drag.dart';

/// Left indent that puts the list under a channel row's *label* rather than
/// its icon: the row's own padding, its icon and the gap after it.
const double _stripIndent = AppSpacing.s8 + AppSizes.icon16 + AppSpacing.s8;

/// A participant row's height with a pointer, so the avatar and caption share one 4dp-grid line.
const double _pointerRowHeight = AppSpacing.s24;

const double _glyphSize = 12;

/// More rows than this and the list stops naming people and states a count
/// instead: an unbounded list would let one crowded voice channel push
/// every category below it off screen, the way `_maxMemberPages` bounds
/// paging for the same reason it exists at all - a defensive ceiling, not a
/// number any real channel is expected to reach.
const int _maxNamedParticipants = 8;

/// Who is in a voice channel: real-time for the one the caller has joined,
/// a periodic snapshot (`voiceRosterProvider`) for every other one.
///
/// Named rows, not a strip of faces: each participant gets their own row
/// (a small avatar and their name), the way a member pane names people
/// rather than just showing a row of pictures. `isSpeaking` already reaches
/// here for the joined channel's own live roster; `_asVoiceParticipant`
/// hardcodes it false for every other channel's periodic snapshot, which is
/// a real gap but not this one's - only the layout was a strip.
class RailParticipantList extends StatelessWidget {
  const RailParticipantList({
    super.key,
    required this.participants,
    required this.channelId,
  });

  final List<VoiceParticipant> participants;
  final String channelId;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final shown = participants.take(_maxNamedParticipants).toList();
    final overflow = participants.length - shown.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        _stripIndent,
        0,
        AppSpacing.s8,
        AppSpacing.s4,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final participant in shown)
            // Keyed, or a row's open menu passes to whoever moves up when its person leaves.
            _ParticipantRow(
              key: ValueKey(participant.identity),
              participant: participant,
              channelId: channelId,
            ),
          if (overflow > 0)
            Row(
              spacing: AppSpacing.s4,
              children: [
                Flexible(
                  child: Text(
                    '+$overflow more',
                    style: AppText.caption.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
                if (participants.skip(shown.length).any((p) => p.handRaised))
                  Icon(
                    AppIcons.raiseHand,
                    size: _glyphSize,
                    color: tokens.textSecondary,
                    semanticLabel: 'a hand is raised among them',
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _ParticipantRow extends ConsumerStatefulWidget {
  const _ParticipantRow({
    super.key,
    required this.participant,
    required this.channelId,
  });

  final VoiceParticipant participant;
  final String channelId;

  @override
  ConsumerState<_ParticipantRow> createState() => _ParticipantRowState();
}

/// Not "muted": the e2e harness takes that word for a tile inside the call.
String _railWord(CallFact fact) =>
    fact == CallFact.muted ? 'microphone off' : fact.word.toLowerCase();

/// What the row says about the person's devices, and the words for each.
List<(IconData, String)> _glyphs(
  VoiceParticipant participant, {
  required bool elsewhere,
}) => [
  if (elsewhere) (AppIcons.deviceLaptop, 'On another device'),
  if (participant.isScreenSharing)
    (AppIcons.screenShare, 'sharing their screen'),
  if (participant.isCameraOn) (AppIcons.camera, 'camera on'),
  for (final fact in participant.callFacts)
    if (fact.icon case final icon?) (icon, _railWord(fact)),
];

class _ParticipantRowState extends ConsumerState<_ParticipantRow> {
  bool _hovered = false;

  void _open(api.UserProfile profile) => unawaited(
    showMemberProfile(context, profile: profile, channelId: widget.channelId),
  );

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final participant = widget.participant;
    final selfId = ref.watch(
      voiceSelfElsewhereProvider(widget.channelId).select((p) => p?.userId),
    );
    final elsewhere = !participant.isLocal && participant.identity == selfId;
    final isBot = watchIsBot(ref, participant);
    final hears = botHears(participant, isBot: isBot);
    final glyphs = _glyphs(participant, elsewhere: elsewhere);
    // On the face, not the tappable wrapper, so a row whose profile is still loading is as tall.
    final face = ConstrainedBox(
      // A floor, not a height: large text makes the row taller instead of being cut.
      constraints: BoxConstraints(
        minHeight: AppTouchTargets.of(context)
            ? AppSizes.rowTouch
            : _pointerRowHeight,
      ),
      child: Row(
        children: [
          Opacity(
            opacity: participant.vouchedFor ? 1 : unvouchedOpacity,
            child: UserAvatar(
              name: participant.name,
              userId: participant.identity,
              size: AppAvatarSize.s20,
              speaking: participant.isSpeaking,
            ),
          ),
          const SizedBox(width: AppSpacing.s8),
          Flexible(
            child: Text(
              participant.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
          if (isBot) ...[
            const SizedBox(width: AppSpacing.s4),
            const AppBadge(variant: AppBadgeVariant.tag, label: 'Bot'),
          ],
          if (hears) ...[
            const SizedBox(width: AppSpacing.s4),
            Tooltip(
              message: kBotHearsLabel,
              // A long press belongs to the row's menu.
              triggerMode: TooltipTriggerMode.manual,
              excludeFromSemantics: true,
              child: Icon(
                AppIcons.headphones,
                key: hearsBadgeKey,
                size: _glyphSize,
                color: tokens.textSecondary,
                semanticLabel: kBotHearsLabel,
              ),
            ),
          ],
          for (final (glyph, label) in glyphs) ...[
            const SizedBox(width: AppSpacing.s4),
            Icon(
              glyph,
              size: _glyphSize,
              color: tokens.textSecondary,
              semanticLabel: label,
            ),
          ],
        ],
      ),
    );
    final profile = ref
        .watch(userProfileProvider(participant.identity))
        .valueOrNull;
    // Until the profile resolves there is no card to open, so the row stays plain.
    if (profile == null) return face;
    return RailParticipantDraggable(
      data: ParticipantDragData(
        userId: participant.identity,
        name: participant.name,
        fromChannelId: widget.channelId,
      ),
      member: profile,
      // The menu's long press and the row's name belong on one screen reader node.
      child: MergeSemantics(
        child: ContextMenuRegion(
          menuWidth: kParticipantMenuWidth,
          itemsBuilder: (menuContext, close) => participantCallMenuItems(
            menuContext,
            ref,
            participant: participant,
            close: close,
            knownProfile: profile,
            channelId: widget.channelId,
          ),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: Semantics(
              container: true,
              button: true,
              // The e2e harness reads "<name>, speaking", so the ring's word comes first.
              label: [
                participant.name,
                if (participant.isSpeaking) 'speaking',
                if (isBot) 'bot',
                if (hears) kBotHearsLabel,
                ?participant.awayWord?.toLowerCase(),
                for (final (_, label) in glyphs) label,
              ].join(', '),
              excludeSemantics: true,
              onTap: () => _open(profile),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _open(profile),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: _hovered ? tokens.surfaceSunken : Colors.transparent,
                    borderRadius: BorderRadius.circular(AppRadii.control),
                  ),
                  child: face,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
