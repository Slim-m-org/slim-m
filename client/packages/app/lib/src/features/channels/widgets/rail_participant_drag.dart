// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Dragging a person from one voice channel onto another in the rail, for
/// anyone who may move members and outranks the person on the role ladder,
/// the same two checks the server makes. Pointer only: a finger scrolls the
/// rail, and the participant menu's "Move to..." row is the touch route.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../permissions.dart';
import '../../../providers/admin_providers.dart'
    show myPermissionsProvider, roleLadderProvider;
import '../../../providers/providers.dart' show meProvider;
import '../../../widgets/run_guarded.dart';
import '../../voice/providers/voice_actions.dart';
import '../../../providers/session_scope.dart';

/// Who is being carried, and from where.
class ParticipantDragData {
  const ParticipantDragData({
    required this.userId,
    required this.name,
    required this.fromChannelId,
  });

  final String userId;
  final String name;
  final String fromChannelId;
}

/// The last drop that the server refused, shown over the rail until dismissed.
final railMoveFailureProvider = StateProvider<String?>((ref) {
  followSession(ref);
  return null;
});

/// Moves [data]'s person to [toChannelId], recording a refusal for the rail.
///
/// Takes a container because the rail row can unmount before the server answers.
Future<void> moveByDrag(
  ProviderContainer container,
  ParticipantDragData data,
  String toChannelId,
) async {
  container.read(railMoveFailureProvider.notifier).state = null;
  final failure = await runGuarded(
    whatFailed: 'move ${api.notForLog(data.name)}',
    action: () => container
        .read(voiceActionsProvider)
        .moveVoiceParticipant(data.fromChannelId, data.userId, toChannelId),
  );
  if (failure != null) {
    container.read(railMoveFailureProvider.notifier).state = failure;
  }
}

/// Makes [child] draggable with a mouse when the viewer may move [member].
class RailParticipantDraggable extends ConsumerStatefulWidget {
  const RailParticipantDraggable({
    super.key,
    required this.data,
    required this.member,
    required this.child,
  });

  final ParticipantDragData data;

  /// Whom [data] carries; moving anyone but yourself needs a rank above them.
  final api.UserProfile member;
  final Widget child;

  @override
  ConsumerState<RailParticipantDraggable> createState() =>
      _RailParticipantDraggableState();
}

class _RailParticipantDraggableState
    extends ConsumerState<RailParticipantDraggable> {
  bool _mouse = false;

  @override
  Widget build(BuildContext context) {
    final mayMove = ref.watch(
      myPermissionsProvider.select((p) => p.hasPermission(Perm.moveMembers)),
    );
    final isSelf =
        ref.watch(meProvider.select((me) => me.valueOrNull?.id)) ==
        widget.member.id;
    final reaches =
        isSelf || ref.watch(roleLadderProvider).outranks(widget.member);
    if (!mayMove || !reaches || widget.member.isBot) return widget.child;
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // Hover precedes the press, which is the only time a pointer's kind is known before the drag recognizer is built.
    return MouseRegion(
      onEnter: (_) => setState(() => _mouse = true),
      onExit: (_) => setState(() => _mouse = false),
      child: Draggable<ParticipantDragData>(
        data: widget.data,
        maxSimultaneousDrags: _mouse ? 1 : 0,
        feedback: Material(
          color: Colors.transparent,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 240),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.s12,
              vertical: AppSpacing.s4,
            ),
            decoration: BoxDecoration(
              color: tokens.surfaceRaised,
              border: Border.all(color: tokens.borderStrong),
              borderRadius: BorderRadius.circular(AppRadii.control),
            ),
            child: Text(
              widget.data.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.caption.copyWith(color: tokens.textPrimary),
            ),
          ),
        ),
        childWhenDragging: Opacity(opacity: 0.4, child: widget.child),
        child: widget.child,
      ),
    );
  }
}

/// Accepts a dragged participant onto a voice channel row.
class RailMoveDropTarget extends StatelessWidget {
  const RailMoveDropTarget({
    super.key,
    required this.channelId,
    required this.child,
  });

  final String channelId;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return DragTarget<ParticipantDragData>(
      onWillAcceptWithDetails: (d) => d.data.fromChannelId != channelId,
      onAcceptWithDetails: (d) => unawaited(
        moveByDrag(
          ProviderScope.containerOf(context, listen: false),
          d.data,
          channelId,
        ),
      ),
      builder: (context, candidates, _) => DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: candidates.isEmpty ? null : Border.all(color: tokens.accent),
          borderRadius: BorderRadius.circular(AppRadii.control),
        ),
        child: child,
      ),
    );
  }
}
