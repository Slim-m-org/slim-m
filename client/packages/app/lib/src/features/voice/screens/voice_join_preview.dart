// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The non-connected states of a voice screen: connecting, needing to
/// confirm a switch between two calls, and needing an explicit rejoin.
///
/// Split out of `voice_screen.dart` to keep that file under the review
/// budget; these widgets share no state with the in-call surface that
/// stayed behind. This file used to hold the join lobby (a mic/camera
/// pre-toggle behind an explicit Join button) that `voice_screen.dart`'s own
/// doc now explains was removed: clicking a voice channel joins directly,
/// and these are what a screen shows when direct joining is not the answer.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart' show GroupDmChannel;
import 'package:slimm_design_system/design_system.dart';

import '../../members/providers/avatar_subject.dart';
import '../providers/call_recap.dart';
import '../../channels/providers/channel_by_id_provider.dart';
import '../providers/dm_call.dart';
import '../providers/dm_call_ring_controller.dart';
import '../../../providers/providers.dart';
import '../providers/voice_rejoin.dart';
import '../providers/voice_roster.dart';
import '../../../routing/routes.dart';
import '../widgets/call_recap_card.dart';
import '../widgets/join_muted_note.dart';
import '../../members/widgets/user_avatar.dart';
import '../widgets/voice_connecting_loader.dart';

export 'voice_switch_prompt.dart';

/// Leaves the ended call for wherever this channel's own conversation
/// already is.
///
/// A DM's call is only ever a mode of that channel's own pane
/// ([dmCallOpenProvider]); closing it is the identical action
/// `_DmCallBar`'s own dismiss button already takes, so a DM's messages are
/// straight back where this same screen sits. A real voice channel has no
/// separate text view to return to - `ConversationPane` shows this same
/// screen for as long as the channel's kind says voice - so there is
/// nowhere "back" to go but away from it, the same fallback
/// `CompactChannelAppBar`'s own back arrow and a deleted channel's own
/// redirect already land on. Either way this only leaves the call's screen;
/// a call already joined keeps running regardless (see `dm_call_pane.dart`'s
/// own doc comment).
void leaveRecapScreen(
  BuildContext context,
  WidgetRef ref, {
  required bool isDm,
}) {
  if (isDm) {
    ref.read(dmCallOpenProvider.notifier).state = null;
    return;
  }
  context.go(Routes.channels);
}

/// The loader between a join and the call: see `voice_connecting_loader.dart`.
/// [negotiating] is the SFU half of the join, after the token arrived.
class VoiceConnecting extends ConsumerWidget {
  const VoiceConnecting({
    super.key,
    required this.channelId,
    this.negotiating = false,
    this.onCancel,
  });

  /// Null before there is a call to look into, such as a lobby still
  /// opening the caller's own room: the lane then runs alone.
  final String? channelId;
  final bool negotiating;

  /// Null hides Cancel.
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final id = channelId;
    final me = id == null ? null : ref.watch(effectiveMeProvider);
    final room =
        (id == null
            ? null
            : ref.watch(currentVoiceRosterProvider(id)).valueOrNull) ??
        const <api.VoiceRosterParticipant>[];
    final status = negotiating ? 'Negotiating audio' : 'Connecting';
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          VoiceConnectingLoader(
            phase: negotiating
                ? VoiceConnectPhase.negotiating
                : VoiceConnectPhase.reaching,
            self: id == null
                ? const SizedBox.shrink()
                : UserAvatar(
                    name: me?.displayName ?? '',
                    userId: me?.id,
                    size: AppAvatarSize.s32,
                  ),
            room: id == null
                ? const SizedBox.shrink()
                : _RoomSeats(room: room, tokens: tokens),
          ),
          const SizedBox(height: AppSpacing.s20),
          AnimatedSwitcher(
            duration: AppMotion.reduced(context, AppMotion.slow),
            switchInCurve: AppMotion.entrance,
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: SlideTransition(
                position: Tween(
                  begin: const Offset(0, 0.25),
                  end: Offset.zero,
                ).animate(animation),
                child: child,
              ),
            ),
            child: Text(
              status,
              key: ValueKey(status),
              style: AppText.ui.copyWith(color: tokens.textSecondary),
            ),
          ),
          if (onCancel != null) ...[
            const SizedBox(height: AppSpacing.s16),
            AppButton(
              label: 'Cancel',
              variant: AppButtonVariant.secondary,
              onPressed: onCancel,
            ),
          ],
        ],
      ),
    );
  }
}

/// Who is already in the call, overlapped, or one empty seat when nobody is:
/// the lane always runs toward the room.
class _RoomSeats extends ConsumerWidget {
  const _RoomSeats({required this.room, required this.tokens});

  final List<api.VoiceRosterParticipant> room;
  final AppTokens tokens;

  static const int _shown = 3;
  static const double _overlap = 8;

  /// The gap cut around each later avatar where it overlaps the one before.
  static const double _ring = 2;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (room.isEmpty) {
      return Container(
        width: AppAvatarSize.s32,
        height: AppAvatarSize.s32,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: tokens.borderStrong),
        ),
      );
    }
    final shown = room.take(_shown).toList(growable: false);
    final shapes = [
      for (final person in shown) watchAvatarShape(ref, person.userId),
    ];
    const step = AppAvatarSize.s32 - _overlap;
    return Semantics(
      label: '${room.length} in the call',
      child: SizedBox(
        width: AppAvatarSize.s32 + step * (shown.length - 1),
        height: AppAvatarSize.s32,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            for (final (i, person) in shown.indexed)
              Positioned(
                left: step * i - (i == 0 ? 0 : _ring),
                top: i == 0 ? 0 : -_ring,
                child: Container(
                  padding: EdgeInsets.all(i == 0 ? 0 : _ring),
                  decoration: appAvatarFrame(
                    shapes[i],
                    inset: _ring,
                    color: tokens.surfaceBase,
                  ),
                  child: UserAvatar(
                    name: person.displayName,
                    userId: person.userId,
                    size: AppAvatarSize.s32,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Shown after a hang-up (no error, just left) or a failed automatic join
/// (an error the caller can read and, if [canRetry], act on). Rejoining is
/// the one manual step that remains once a call ends; leaving the screen
/// entirely is the other, via [leaveRecapScreen]. It is also the join
/// affordance for a member who arrived to read the chat ([wasInCall] false).
class VoiceRejoinScreen extends ConsumerWidget {
  const VoiceRejoinScreen({
    super.key,
    required this.channelId,
    required this.isDm,
    required this.canRetry,
    required this.onRetry,
    this.errorMessage,
    this.recap,
    this.wasInCall = true,
    this.endedElsewhere = false,
  });

  /// The error is no failed join: the call is on another device, and the way back reads Rejoin.
  final bool endedElsewhere;

  final String channelId;
  final bool isDm;
  final bool canRetry;
  final VoidCallback onRetry;
  final String? errorMessage;

  /// False for a member who came to read, not to talk (`VoiceScreen.openChat`)
  /// and has not been in this call: no "you left" notice, and the button
  /// offers a first join rather than a rejoin.
  final bool wasInCall;

  /// The call that just ended here, already checked against this channel by
  /// the caller. Rendered only when [errorMessage] is null and
  /// [CallRecap.isWorthShowing] - a failed rejoin attempt keeps the error
  /// as the one thing on screen, and a bare mis-click gets nothing, not a
  /// summary of noise.
  final CallRecap? recap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final ringEnd = isDm && errorMessage == null
        ? ref.watch(
            dmCallRingControllerProvider.select(
              (s) => s.endedUnansweredIn(channelId),
            ),
          )
        : null;
    final callee = ref.watch(
      channelByIdProvider(channelId).select((c) {
        final channel = c.valueOrNull;
        return channel == null || channel.isGroupDm ? null : channel.name;
      }),
    );
    // Whether the plain "You left this call." fallback, not the error or CallRecapCard, is next.
    final showsPlainLeftNotice =
        wasInCall &&
        errorMessage == null &&
        ringEnd == null &&
        (recap == null || !recap!.isWorthShowing);
    final joinsMuted =
        !isDm &&
        ref.watch(
          channelByIdProvider(
            channelId,
          ).select((c) => c.valueOrNull?.joinMuted ?? false),
        );
    final rosterAsync = ref.watch(currentVoiceRosterProvider(channelId));
    final rosterConfirmedEmpty = rosterAsync.valueOrNull?.isEmpty ?? false;
    final callOver =
        wasInCall &&
        errorMessage == null &&
        ringEnd == null &&
        rosterConfirmedEmpty &&
        (recap?.isWorthShowing ?? false);
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.s24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AppBreathingHalo(
                      child: Icon(
                        isDm ? AppIcons.startCall : AppIcons.voice,
                        size: AppSizes.icon32,
                        color: tokens.textSecondary,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.s16),
                    Text(
                      isDm ? 'Call' : 'Voice channel',
                      textAlign: TextAlign.center,
                      style: AppText.heading.copyWith(
                        color: tokens.textPrimary,
                        fontWeight: AppWeights.semi,
                      ),
                    ),
                    if (joinsMuted) ...[
                      const SizedBox(height: AppSpacing.s8),
                      const JoinMutedNote(),
                    ],
                    const SizedBox(height: AppSpacing.s16),
                    if (ringEnd == null || !rosterConfirmedEmpty) ...[
                      _WhoIsHere(
                        rosterAsync: rosterAsync,
                        mergeLeftNotice: showsPlainLeftNotice,
                        callOver: callOver,
                      ),
                      const SizedBox(height: AppSpacing.s16),
                    ],
                    ..._statusRows(
                      tokens,
                      rosterConfirmedEmpty: rosterConfirmedEmpty,
                      ringEnd: ringEnd == null
                          ? null
                          : _ringEndLine(ringEnd, callee),
                    ),
                    // No button for a failure a retry cannot fix.
                    if (canRetry) ...[
                      _retryButton(tokens, callOver: callOver),
                      const SizedBox(height: AppSpacing.s8),
                    ],
                    AppButton(
                      label: isDm ? 'Back to messages' : 'Back to channel',
                      // Distinct from `_DmCallBar`'s own "Back to messages" dismiss, on screen at once.
                      semanticLabel: isDm
                          ? 'Back to messages from this call'
                          : 'Back to channel',
                      variant: AppButtonVariant.ghost,
                      onPressed: () =>
                          leaveRecapScreen(context, ref, isDm: isDm),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _statusRows(
    AppTokens tokens, {
    required bool rosterConfirmedEmpty,
    String? ringEnd,
  }) {
    final error = errorMessage;
    final Widget? row;
    if (error != null) {
      row = AppErrorState(message: error);
    } else if (ringEnd != null) {
      row = Text(
        ringEnd,
        textAlign: TextAlign.center,
        style: AppText.body.copyWith(color: tokens.textPrimary),
      );
    } else if (recap case final recap? when recap.isWorthShowing) {
      row = CallRecapCard(recap: recap);
    } else if (wasInCall && !rosterConfirmedEmpty) {
      // An empty roster already folded this into _WhoIsHere above.
      row = Text(
        'You left this call.',
        textAlign: TextAlign.center,
        style: AppText.caption.copyWith(color: tokens.textSecondary),
      );
    } else {
      row = null;
    }
    if (row == null) return const [];
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.s12),
        child: row,
      ),
    ];
  }

  String _retryLabel({required bool callOver}) {
    if (errorMessage != null && !endedElsewhere) return 'Try again';
    if (callOver || errorMessage == VoiceRejoin.callEnded) return 'Call again';
    return wasInCall || endedElsewhere ? 'Rejoin call' : 'Join call';
  }

  Widget _retryButton(AppTokens tokens, {required bool callOver}) {
    return FilledButton(
      onPressed: onRetry,
      style: FilledButton.styleFrom(
        backgroundColor: tokens.accentFill,
        foregroundColor: tokens.accentOn,
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.s16),
      ),
      child: Text(_retryLabel(callOver: callOver)),
    );
  }
}

/// What the caller is told when nobody picked up; [callee] is null for a group.
String _ringEndLine(OutgoingRingEndReason reason, String? callee) {
  final who = callee == null || callee.isEmpty ? null : callee;
  return switch (reason) {
    OutgoingRingEndReason.noAnswer => 'No answer',
    OutgoingRingEndReason.declined =>
      who == null ? 'Call declined' : '$who declined the call',
    OutgoingRingEndReason.doNotDisturb =>
      who == null
          ? 'Everyone is on Do not disturb'
          : '$who is on Do not disturb',
  };
}

/// Who is already in the call, above the rejoin button.
///
/// The answers the roster can give are rendered as different things,
/// because collapsing them lies. Not known yet gets its own honest sentence
/// rather than an empty room ("nobody is here" would be a claim this client
/// never checked) and rather than nothing at all, which read as a stalled
/// load or a missing widget and was indistinguishable from either. A poll
/// that has been failing says the same [voiceRosterUnknownLine]: either way
/// this client cannot see who is here, and two wordings read as two problems.
///
/// [mergeLeftNotice] is true when the plain "You left this call." fallback
/// would otherwise render directly below this: an empty roster then folds
/// into one sentence with it, rather than sitting as two independently-true
/// but contradictory-sounding lines (nobody is here / you just were here).
class _WhoIsHere extends StatelessWidget {
  const _WhoIsHere({
    required this.rosterAsync,
    required this.mergeLeftNotice,
    required this.callOver,
  });

  final AsyncValue<List<api.VoiceRosterParticipant>> rosterAsync;
  final bool mergeLeftNotice;

  /// The call you were in has finished and nobody is in the room.
  final bool callOver;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final roster = rosterAsync.valueOrNull;
    if (roster == null) {
      return Text(
        voiceRosterUnknownLine,
        textAlign: TextAlign.center,
        style: AppText.caption.copyWith(color: tokens.textSecondary),
      );
    }

    if (roster.isEmpty) {
      if (mergeLeftNotice) {
        return Text(
          'You left this call. Nobody else is here.',
          textAlign: TextAlign.center,
          style: AppText.caption.copyWith(color: tokens.textSecondary),
        );
      }
      return Text(
        callOver ? 'The call ended.' : 'Nobody is in this call yet.',
        textAlign: TextAlign.center,
        style: AppText.caption.copyWith(color: tokens.textSecondary),
      );
    }

    final names = roster.map((p) => p.displayName).join(', ');
    return Column(
      children: [
        Wrap(
          alignment: WrapAlignment.center,
          spacing: AppSpacing.s4,
          children: [
            for (final participant in roster.take(8))
              UserAvatar(
                name: participant.displayName,
                userId: participant.userId,
                size: AppAvatarSize.s28,
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.s8),
        Text(
          roster.length == 1 ? '$names is here' : '$names are here',
          textAlign: TextAlign.center,
          style: AppText.caption.copyWith(color: tokens.textSecondary),
          semanticsLabel: roster.length == 1
              ? '$names is in this call'
              : '${roster.length} people in this call: $names',
        ),
      ],
    );
  }
}
