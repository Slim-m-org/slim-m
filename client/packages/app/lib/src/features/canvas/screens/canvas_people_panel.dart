// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one list of people on the canvas: who is here, who is talking, a follow toggle each, and the one place to bring everyone to your view.
/// A person in the call also opens the menu their call tile has.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../members/providers/avatar_subject.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../members/providers/blocks_controller.dart';
import '../../members/widgets/user_avatar.dart';
import '../../voice/providers/bot_in_call.dart';
import '../../voice/providers/voice_flags.dart';
import '../../voice/providers/voice_health.dart';
import '../../voice/widgets/call_facts.dart';
import '../../voice/widgets/call_tile_badges.dart' show poorConnectionLabel;
import '../widgets/canvas_participant_menu.dart';
import '../widgets/canvas_roster_avatar.dart';
import 'canvas_follow_targets.dart';
import 'canvas_people_session.dart';

/// One entry of the list: a call participant, or someone who is only on the board.
class CanvasPerson {
  const CanvasPerson({required this.id, required this.name, this.participant});

  final String id;
  final String name;
  final VoiceParticipant? participant;

  bool get isSelf => participant?.isLocal ?? false;
}

/// This device first, then the call with speakers ahead, then everyone with the board open by arrival, each once.
List<CanvasPerson> canvasPeople({
  required List<VoiceParticipant> call,
  required List<CanvasFollowTarget> onCanvas,
}) {
  final inCall = [
    ...call.where((p) => p.isLocal),
    ...call.where((p) => !p.isLocal && p.isSpeaking),
    ...call.where((p) => !p.isLocal && !p.isSpeaking),
  ];
  final ids = {for (final p in inCall) p.identity};
  return [
    for (final p in inCall)
      CanvasPerson(id: p.identity, name: p.name, participant: p),
    for (final t in onCanvas)
      if (!ids.contains(t.id)) CanvasPerson(id: t.id, name: t.name),
  ];
}

/// The people in the call that this device's block list leaves visible, for the canvas of [channelId]; null reads whichever call this device is in.
final canvasCallPeopleProvider =
    Provider.family<List<VoiceParticipant>, String?>((ref, channelId) {
      if (channelId != null &&
          ref.watch(voiceFlagsProvider.select((f) => f.channelId)) !=
              channelId) {
        return const [];
      }
      final blocks = ref.watch(blocksProvider);
      return [
        for (final p in ref.watch(voiceParticipantsProvider))
          if (!blocks.contains(p.identity)) p,
      ];
    });

Future<bool> _confirmBringEveryone(BuildContext context) =>
    confirmDangerousAction(
      context,
      title: 'Bring everyone to you?',
      message:
          'Every viewer jumps to the part of the board you are looking at.',
      confirmLabel: 'Bring everyone',
    );

class CanvasPeopleRows extends ConsumerWidget {
  const CanvasPeopleRows({
    super.key,
    required this.onDone,
    this.rootOverlay = false,
  });

  /// Closes the list that holds these rows, once an action has been taken.
  final VoidCallback onDone;

  /// True when the rows sit in a root-overlay popover, so their menus paint above it.
  final bool rootOverlay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final session = CanvasPeopleScope.maybeOf(context);
    final people = canvasPeople(
      call: ref.watch(
        canvasCallPeopleProvider(CanvasPeopleScope.channelIdOf(context)),
      ),
      onCanvas: session?.onCanvas ?? const [],
    );
    final others = people.any((p) => !p.isSelf);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (people.isEmpty)
          Padding(
            padding: const EdgeInsets.all(AppSpacing.s8),
            child: Text(
              'Nobody else is here.',
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
        for (final person in people)
          CanvasPersonRow(
            key: ValueKey(person.id),
            person: person,
            session: session,
            rootOverlay: rootOverlay,
          ),
        if (session != null && session.canBringEveryone && others) ...[
          const AppMenuDivider(),
          AppListRow(
            label: 'Bring everyone to me',
            leading: const Icon(AppIcons.members, size: AppSizes.icon16),
            onTap: () => unawaited(_bringEveryone(context, session)),
          ),
        ],
      ],
    );
  }

  Future<void> _bringEveryone(
    BuildContext context,
    CanvasPeopleSession session,
  ) async {
    if (!await _confirmBringEveryone(context)) return;
    onDone();
    session.onBringEveryone();
  }
}

/// One person: avatar with the marks a list owes them, state in words, a follow toggle, and the call menu where there is one.
class CanvasPersonRow extends ConsumerWidget {
  const CanvasPersonRow({
    super.key,
    required this.person,
    this.session,
    this.rootOverlay = false,
  });

  final CanvasPerson person;
  final CanvasPeopleSession? session;
  final bool rootOverlay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final participant = person.participant;
    final shape = watchAvatarShape(ref, person.id);
    if (participant == null) {
      return _row(context, null, isBot: false, shape: shape);
    }
    final isBot = watchIsBot(ref, participant);
    final poor = ref.watch(
      poorConnectionsProvider.select((s) => s.contains(participant.identity)),
    );
    final unclear = ref.watch(connectionUnclearProvider);
    return CanvasParticipantMenu(
      participant: participant,
      rootOverlay: rootOverlay,
      builder: (context, open) => _row(
        context,
        open,
        isBot: isBot,
        shape: shape,
        connection: poor ? poorConnectionLabel(unclear: unclear) : null,
      ),
    );
  }

  Widget _row(
    BuildContext context,
    VoidCallback? open, {
    required bool isBot,
    required AppAvatarShape shape,
    String? connection,
  }) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final participant = person.participant;
    final session = this.session;
    final followed = session?.followed == person.id;
    final state = _state(followed: followed, isBot: isBot);
    final spoken = [
      if (isBot) 'bot',
      ...state.map((s) => s.toLowerCase()),
      ?connection,
    ];
    // A person in the call keeps the toggle; one who is only on the board needs a cursor to follow.
    final canFollow =
        session != null &&
        !person.isSelf &&
        (participant != null || session.isFollowable(person.id));
    return AppListRow(
      label: person.name,
      subtitle: state.isEmpty ? null : state.join(', '),
      stateDescription: spoken.isEmpty ? null : spoken.join(', '),
      leading: FollowRing(
        shape: shape,
        color: followed ? session?.followedColor ?? tokens.accentFill : null,
        child: participant == null
            ? UserAvatar(
                name: person.name,
                userId: person.id,
                size: AppAvatarSize.s28,
              )
            : CanvasRosterAvatar(participant: participant),
      ),
      trailing: _trailing(tokens, isBot: isBot, hasMenu: open != null),
      trailingExtra: canFollow
          ? CanvasFollowButton(
              name: person.name,
              following: followed,
              onPressed: () => session.toggleFollow(person.id),
            )
          : null,
      onTap: open ?? (canFollow ? () => session.toggleFollow(person.id) : null),
    );
  }

  /// Said in words as well as icons, so a screen reader hears who is muted or talking.
  List<String> _state({required bool followed, required bool isBot}) {
    final participant = person.participant;
    return [
      if (person.isSelf) 'You',
      if (participant != null) ...[
        if (participant.isSpeaking) 'Speaking',
        for (final fact in participant.callFacts) fact.word,
        if (botHears(participant, isBot: isBot)) kBotHearsLabel,
      ],
      if (followed) 'Following',
    ];
  }

  Widget? _trailing(
    AppTokens tokens, {
    required bool isBot,
    required bool hasMenu,
  }) {
    if (!isBot && !hasMenu) return null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.s8,
      children: [
        if (isBot)
          const ExcludeSemantics(
            child: AppBadge(variant: AppBadgeVariant.tag, label: 'Bot'),
          ),
        if (hasMenu)
          Icon(
            AppIcons.moreVertical,
            size: AppSizes.icon16,
            color: tokens.textSecondary,
          ),
      ],
    );
  }
}

class CanvasFollowButton extends StatelessWidget {
  const CanvasFollowButton({
    super.key,
    required this.name,
    required this.following,
    required this.onPressed,
  });

  final String name;
  final bool following;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => AppIconButton(
    icon: AppIcons.watch,
    active: following,
    semanticLabel: following ? 'Following $name, tap to stop' : 'Follow $name',
    tooltip: following ? 'Stop following $name' : 'Follow $name',
    size: AppIconButtonSize.sm,
    iconSize: AppSizes.icon16,
    onPressed: onPressed,
  );
}

/// An outline in the followed person's colour around their avatar; the space is kept when it is off so a row never shifts.
class FollowRing extends StatelessWidget {
  const FollowRing({
    super.key,
    required this.color,
    required this.child,
    this.shape = AppAvatarShape.circle,
  });

  final Color? color;
  final Widget child;
  final AppAvatarShape shape;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    key: color == null ? null : followRingKey,
    decoration: appAvatarFrame(
      shape,
      inset: 4,
      border: Border.all(color: color ?? Colors.transparent, width: 2),
    ),
    child: Padding(padding: const EdgeInsets.all(2), child: child),
  );
}

const followRingKey = ValueKey('canvas-follow-ring');
