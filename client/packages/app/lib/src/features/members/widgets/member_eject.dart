// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Eject from call": the same row, gate and confirmation on every surface that names a person in a call.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart' show VoiceSessionState;

import '../../../action_labels.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/run_guarded.dart';
import '../../channels/providers/channel_by_id_provider.dart';
import '../../voice/providers/call_presence.dart';
import '../../voice/providers/member_voice_channel.dart';
import '../../voice/providers/voice_flags.dart';
import '../../voice/providers/voice_roster.dart';
import '../providers/member_actions.dart';
import '../providers/member_moderation_error.dart';
import 'member_moderation_gates.dart';

/// The call [profile] can be ejected from by this viewer. [channelName] is null when the viewer is in it too.
typedef EjectTarget = ({String channelId, String? channelName, bool streams});

/// Null where there is no call or no right. [seenInCall] is the channel a surface lists the person under.
EjectTarget? watchEjectTarget(
  WidgetRef ref,
  api.UserProfile profile, {
  String? seenInCall,
}) {
  final (state, flagged) = ref.watch(
    voiceFlagsProvider.select((f) => (f.state, f.channelId)),
  );
  final joined = state == VoiceSessionState.connected ? flagged : null;
  final beside = ref
      .watch(voiceParticipantsProvider)
      .where((p) => p.identity == profile.id && !p.isLocal)
      .firstOrNull;
  final channelId =
      seenInCall ??
      (beside != null
          ? joined
          : ref.watch(memberVoiceChannelProvider(profile.id))?.id);
  if (channelId == null || !mayEjectFrom(ref, profile, channelId)) return null;
  if (channelId == joined) {
    final streams =
        beside != null && (beside.isScreenSharing || beside.isCameraOn);
    return (channelId: channelId, channelName: null, streams: streams);
  }
  final listed = ref
      .watch(currentVoiceRosterProvider(channelId))
      .valueOrNull
      ?.where((p) => p.userId == profile.id)
      .firstOrNull;
  return (
    channelId: channelId,
    channelName:
        ref.watch(channelByIdProvider(channelId)).valueOrNull?.name ?? 'voice',
    streams: listed != null && (listed.isSharingScreen || listed.hasVideo),
  );
}

/// Disconnects without asking; the caller has already had the answer.
Future<void> ejectFromCall(
  ProviderContainer container,
  api.UserProfile profile,
  String channelId,
) async {
  final report = container.read(memberModerationErrorProvider.notifier);
  report.state = null;
  final name = profile.displayName;
  var outranked = false;
  final failure = await runGuarded(
    whatFailed: 'eject ${api.notForLog(name)} from the call',
    action: () async {
      try {
        await container
            .read(memberActionsProvider)
            .kickVoiceParticipant(channelId, profile.id);
      } on api.ForbiddenException catch (e) {
        // A coded refusal says its own reason; the bare one is the server's rule about rights above your own.
        if (e.code != null || e.reason != null) rethrow;
        outranked = true;
      }
    },
  );
  if (outranked) {
    report.state =
        'Could not eject $name from the call. '
        '$name has a right here that you do not.';
  } else if (failure != null) {
    report.state = failure;
  }
}

Future<void> _confirmAndEject(
  BuildContext host,
  ProviderContainer container,
  api.UserProfile profile,
  EjectTarget target,
) async {
  final name = profile.displayName;
  final where = target.channelName == null
      ? 'the call'
      : 'the call in #${target.channelName}';
  final still = profile.isBot
      ? '$name is disconnected now and can join again.'
      : 'They are disconnected now and can join again.';
  final streamEnds = profile.isBot
      ? ' Its stream ends.'
      : ' Their stream ends.';
  final ejected = target.streams ? '$still$streamEnds' : still;
  final answer = await confirmDangerousActionOr(
    host,
    title: 'Eject $name from $where?',
    confirmLabel: 'Eject',
    live: (ref) {
      final present = watchInCall(ref, profile.id, target.channelId) ?? true;
      return (
        message: present ? ejected : '$name has left the call.',
        otherLabel: null,
        canConfirm: present,
      );
    },
  );
  if (answer == ConfirmAnswer.confirm) {
    await ejectFromCall(container, profile, target.channelId);
  }
}

/// The row alone, apart from its neighbours by [above] and [below]; nothing at all when it is not on offer.
class EjectFromCallRow extends ConsumerWidget {
  const EjectFromCallRow({
    super.key,
    required this.profile,
    required this.onDone,
    this.host,
    this.seenInCall,
    this.above,
    this.below,
    this.inset = EdgeInsets.zero,
  });

  final api.UserProfile profile;

  /// Closes the surface the row sits in.
  final VoidCallback onDone;

  /// A context that outlives that surface; the root navigator's when null.
  final BuildContext? host;
  final String? seenInCall;
  final Widget? above;
  final Widget? below;
  final EdgeInsets inset;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final target = watchEjectTarget(ref, profile, seenInCall: seenInCall);
    if (target == null) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?above,
        Padding(
          padding: inset,
          child: AppMenuItem(
            label: ActionLabels.ejectFromCall(target.channelName),
            leading: AppIcons.leaveCall,
            tone: AppMenuItemTone.danger,
            onTap: () {
              final container = ProviderScope.containerOf(
                context,
                listen: false,
              );
              final outlives =
                  host ?? Navigator.of(context, rootNavigator: true).context;
              onDone();
              _confirmAndEject(outlives, container, profile, target);
            },
          ),
        ),
        ?below,
      ],
    );
  }
}
