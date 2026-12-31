// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a right-click or long-press on one call participant offers, shared
/// by the two places that gesture can land - a tile in the non-canvas call
/// view (`call_participant_tiles.dart`) and a bubble on the canvas
/// (`canvas_presence_tile.dart`) - so the two never drift into offering a
/// different set for the same person.
///
/// Deliberately thin. Volume is the slider itself, first in the list, so one
/// right click is enough to change it, with the stream's right below the voice's. Moderation is one row, not
/// a wall of rows, matching `member_profile.dart`'s own precedent: tapping
/// it opens that same full profile popover, pre-seeded onto
/// [MemberModerateView] via `initiallyModerating`, so the permission checks
/// and the actions themselves are never a second copy - only whether the
/// row appears at all is decided here, from the same
/// [memberModerationGates] the full card itself uses.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../members/providers/member_presence.dart' show membersProvider;
import '../providers/voice_controller.dart';
import '../../members/widgets/member_actions.dart'
    show callMember, messageMember;
import '../../members/widgets/member_eject.dart';
import '../../members/widgets/member_moderation_gates.dart';
import '../../members/widgets/member_profile.dart';
import 'close_when_gone.dart';
import 'participant_actions.dart';
import 'participant_stream_menu.dart';
import 'menu_volume_row.dart';
import 'participant_audio_controls.dart'
    show ParticipantMuteForMeMenuItem, voiceVolumeLabel;
import '../providers/voice_flags.dart';
import 'move_participant_popover.dart';
import '../../channels/providers/channel_permissions.dart'
    show myChannelPermissionsProvider;
import '../../../permissions.dart';
import '../../../widgets/menu_host.dart';
import '../../../providers/admin_providers.dart'
    show myPermissionsProvider, roleLadderProvider;

/// The rows one call participant's quick-actions menu offers. This device's
/// own tile gets only its stream rows: no muting or viewing your own profile
/// from a call tile; the member pane's "Profile settings" row covers that.
/// The call lounge tile, the canvas bubble and the rail row all use this.
List<Widget> participantCallMenuItems(
  BuildContext context,
  WidgetRef ref, {
  required VoiceParticipant participant,
  required VoidCallback close,
  api.UserProfile? knownProfile,
  String? channelId,
  bool withFullscreen = true,
  bool withStreams = true,
}) {
  final host = menuHostContext(context);
  // The card hangs off the opener while it lives; a widened phone list takes it away.
  BuildContext live() => context.mounted ? context : host;
  List<Widget> streamRows({
    required bool autofocusVolume,
    bool volumeShownAbove = false,
  }) => participantStreamMenuItems(
    context,
    ref,
    identity: participant.identity,
    close: close,
    withFullscreen: withFullscreen,
    autofocusStreamVolume: autofocusVolume,
    volumeShownAbove: volumeShownAbove,
  );
  if (participant.isLocal) return streamRows(autofocusVolume: true);

  final controller = ref.read(voiceControllerProvider.notifier);
  final profile =
      knownProfile ??
      ref
          .read(membersProvider)
          .valueOrNull
          ?.where((m) => m.id == participant.identity)
          .firstOrNull;

  // watch: false - see memberModerationGates's own doc for why.
  final gates = profile == null
      ? null
      : memberModerationGates(ref, profile: profile, watch: false);
  final (callState, callChannel) = ref.read(
    voiceFlagsProvider.select((f) => (f.state, f.channelId)),
  );
  final sourceChannel = channelId ?? callChannel;
  // A rail row under another channel names somebody this device is not hearing.
  final inCallTogether =
      channelId == null ||
      (channelId == callChannel && callState != VoiceSessionState.idle);
  final actions = participantActions(
    ParticipantActionContext(
      surface: ParticipantSurface.menu,
      isSelf: false,
      inCallTogether: inCallTogether,
      supportsVolume: controller.volumes.supportsParticipantVolume,
      hasProfile: profile != null,
      showModeration: gates?.showModeration ?? false,
      canMove:
          sourceChannel != null &&
          _canMove(ref, sourceChannel) &&
          (profile == null ||
              (!profile.isBot &&
                  ref.read(roleLadderProvider).outranks(profile))),
    ),
  );

  // Beside each other, or nobody can tell which of the two they are turning down.
  final streamVolume = withStreams && actions.contains(ParticipantAction.volume)
      ? participantStreamVolume(ref, participant.identity, autofocus: false)
      : null;

  return [
    if (sourceChannel != null)
      CloseWhenGone(
        key: ValueKey('gone:${participant.identity}'),
        memberId: participant.identity,
        channelId: sourceChannel,
        close: close,
      ),
    for (final action in actions) ...[
      switch (action) {
        ParticipantAction.volume => MenuVolumeRow(
          label: voiceVolumeLabel,
          identity: participant.identity,
          controller: controller,
        ),
        ParticipantAction.muteForMe => ParticipantMuteForMeMenuItem(
          identity: participant.identity,
          controller: controller,
          onDone: close,
        ),
        ParticipantAction.eject => EjectFromCallRow(
          profile: profile!,
          seenInCall: channelId,
          onDone: close,
          above: action == actions.first ? null : const AppMenuDivider(),
          below: const AppMenuDivider(),
        ),
        ParticipantAction.message => AppMenuItem(
          label: 'Message',
          leading: AppIcons.send,
          onTap: () {
            final container = ProviderScope.containerOf(host, listen: false);
            close();
            unawaited(messageMember(host, container, profile!));
          },
        ),
        ParticipantAction.call => AppMenuItem(
          label: 'Call',
          leading: AppIcons.startCall,
          onTap: () {
            final container = ProviderScope.containerOf(host, listen: false);
            close();
            unawaited(callMember(host, container, profile!));
          },
        ),
        ParticipantAction.viewProfile => AppMenuItem(
          label: 'View profile',
          leading: AppIcons.account,
          onTap: () {
            close();
            showMemberProfile(
              live(),
              profile: profile!,
              channelId: sourceChannel,
            );
          },
        ),
        ParticipantAction.moveTo => AppSubmenuItem(
          label: 'Move to...',
          leading: AppIcons.moveToCall,
          panelWidth: 260,
          itemsBuilder: (_) => [
            MoveDestinations(
              userId: participant.identity,
              name: participant.name,
              fromChannelId: sourceChannel!,
              onDone: close,
            ),
          ],
        ),
        ParticipantAction.moderate => AppMenuItem(
          label: 'Moderate...',
          leading: AppIcons.shield,
          submenu: true,
          onTap: () {
            close();
            showMemberProfile(
              live(),
              profile: profile!,
              channelId: sourceChannel,
              initiallyModerating: true,
            );
          },
        ),
      },
      if (action == ParticipantAction.volume) ?streamVolume,
    ],
    if (withStreams)
      ...streamRows(
        autofocusVolume: !actions.contains(ParticipantAction.volume),
        volumeShownAbove: streamVolume != null,
      ),
  ];
}

/// The deployment-wide grant, or one an overwrite gives in this call's channel.
bool _canMove(WidgetRef ref, String channelId) =>
    ref.read(myPermissionsProvider).hasPermission(Perm.moveMembers) ||
    ref
        .read(myChannelPermissionsProvider(channelId))
        .hasPermission(Perm.moveMembers);
