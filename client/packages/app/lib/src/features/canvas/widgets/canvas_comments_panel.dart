// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One object's comment thread: the comments, a resolve toggle and the box to add one.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../../providers/providers.dart';
import '../../members/providers/user_profiles.dart';
import '../../members/widgets/user_avatar.dart';
import '../providers/canvas_comments.dart';
import 'canvas_comment_field.dart';
import 'canvas_comment_text.dart';

class CanvasCommentsPanel extends ConsumerStatefulWidget {
  const CanvasCommentsPanel({
    super.key,
    required this.channelId,
    required this.objectId,
    required this.canWrite,
    required this.canModerate,
  });

  final String channelId;
  final String objectId;

  /// False for a spectator, who reads the thread but cannot add to it.
  final bool canWrite;

  /// Whether the viewer may delete anyone's comment.
  final bool canModerate;

  @override
  ConsumerState<CanvasCommentsPanel> createState() =>
      _CanvasCommentsPanelState();
}

class _CanvasCommentsPanelState extends ConsumerState<CanvasCommentsPanel> {
  final _draft = TextEditingController();
  bool _busy = false;
  String? _error;

  CanvasThreadKey get _key =>
      (channelId: widget.channelId, objectId: widget.objectId);

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(
      () => ref
          .read(canvasCommentCountsProvider(widget.channelId).notifier)
          .markSeen(widget.objectId),
    );
  }

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  Future<void> _run(
    Future<void> Function() write, {
    VoidCallback? onDone,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await write();
      onDone?.call();
    } on api.ApiException catch (error, stack) {
      api.reportFailure(api.LogTag.ui, 'change a canvas comment', error, stack);
      if (mounted) {
        setState(() => _error = 'That did not go through. Try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _post() async {
    final body = _draft.text.trim();
    if (body.isEmpty) return;
    final thread = ref.read(canvasThreadProvider(_key).notifier);
    await _run(() => thread.post(body), onDone: _draft.clear);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final thread = ref.watch(canvasThreadProvider(_key));
    final controller = ref.read(canvasThreadProvider(_key).notifier);
    final selfId = ref.watch(meProvider).valueOrNull?.id;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                thread.resolved ? 'Comments - resolved' : 'Comments',
                style: AppText.title.copyWith(color: tokens.textPrimary),
              ),
            ),
            if (widget.canWrite && thread.comments.isNotEmpty)
              AppButton(
                label: thread.resolved ? 'Reopen' : 'Resolve',
                icon: thread.resolved ? AppIcons.undo : AppIcons.check,
                size: AppButtonSize.sm,
                busy: _busy,
                onPressed: () =>
                    _run(() => controller.setResolved(!thread.resolved)),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.s12),
        if (thread.failed && !thread.loaded)
          AppErrorState(
            message: 'The comments did not load.',
            onRetry: controller.load,
          )
        else if (!thread.loaded)
          const Center(child: AppSpinner())
        else if (thread.comments.isEmpty)
          Text(
            'No comments yet.',
            style: AppText.ui.copyWith(color: tokens.textSecondary),
          )
        else
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: thread.comments.length,
              separatorBuilder: (_, _) =>
                  const SizedBox(height: AppSpacing.s12),
              itemBuilder: (context, index) {
                final comment = thread.comments[index];
                final mine =
                    comment.authorId != null && comment.authorId == selfId;
                return _CommentRow(
                  key: ValueKey('canvas-comment-${comment.id}'),
                  comment: comment,
                  channelId: widget.channelId,
                  canEdit: widget.canWrite && mine,
                  canDelete: widget.canWrite && (mine || widget.canModerate),
                  onEdit: (body) =>
                      _run(() => controller.edit(comment.id, body)),
                  onDelete: () => _run(() => controller.remove(comment.id)),
                );
              },
            ),
          ),
        if (_error case final message?) ...[
          const SizedBox(height: AppSpacing.s8),
          AppErrorState(
            message: message,
            onDismiss: () => setState(() => _error = null),
          ),
        ],
        const SizedBox(height: AppSpacing.s12),
        if (widget.canWrite)
          CanvasCommentField(
            channelId: widget.channelId,
            controller: _draft,
            busy: _busy,
            onSubmit: _post,
          )
        else
          Text(
            'You can read comments here, not add them.',
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
      ],
    );
  }
}

class _CommentRow extends ConsumerStatefulWidget {
  const _CommentRow({
    super.key,
    required this.comment,
    required this.channelId,
    required this.canEdit,
    required this.canDelete,
    required this.onEdit,
    required this.onDelete,
  });

  final api.CanvasComment comment;
  final String channelId;
  final bool canEdit;
  final bool canDelete;
  final Future<void> Function(String body) onEdit;
  final Future<void> Function() onDelete;

  @override
  ConsumerState<_CommentRow> createState() => _CommentRowState();
}

class _CommentRowState extends ConsumerState<_CommentRow> {
  TextEditingController? _editing;

  @override
  void dispose() {
    _editing?.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final controller = _editing;
    final body = controller?.text.trim() ?? '';
    if (body.isEmpty) return;
    if (body != widget.comment.body) await widget.onEdit(body);
    if (!mounted) return;
    setState(() {
      _editing = null;
      controller?.dispose();
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final comment = widget.comment;
    final authorId = comment.authorId;
    final profile = authorId == null
        ? null
        : ref.watch(userProfileProvider(authorId)).valueOrNull;
    final name = authorId == null
        ? 'Deleted user'
        : profile?.displayName ?? 'Unknown';
    final editing = _editing;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        UserAvatar(name: name, userId: authorId ?? '', size: AppAvatarSize.s28),
        const SizedBox(width: AppSpacing.s8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      name,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.ui.copyWith(
                        color: tokens.textPrimary,
                        fontWeight: AppWeights.semi,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.s8),
                  Text(
                    comment.editedAt == null
                        ? formatRelativeAgeMs(comment.createdAt)
                        : '${formatRelativeAgeMs(comment.createdAt)} (edited)',
                    style: AppText.caption.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                  const Spacer(),
                  if (widget.canEdit && editing == null)
                    AppIconButton(
                      icon: AppIcons.edit,
                      semanticLabel: 'Edit comment',
                      tooltip: 'Edit comment',
                      size: AppIconButtonSize.sm,
                      onPressed: () => setState(
                        () => _editing = TextEditingController(
                          text: comment.body,
                        ),
                      ),
                    ),
                  if (widget.canDelete)
                    AppIconButton(
                      icon: AppIcons.delete,
                      semanticLabel: 'Delete comment',
                      tooltip: 'Delete comment',
                      size: AppIconButtonSize.sm,
                      onPressed: widget.onDelete,
                    ),
                ],
              ),
              if (editing != null)
                CanvasCommentField(
                  channelId: widget.channelId,
                  controller: editing,
                  placeholder: 'Edit comment',
                  onSubmit: _save,
                )
              else
                CanvasCommentText(text: comment.body),
            ],
          ),
        ),
      ],
    );
  }
}
