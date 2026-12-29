// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One object's comment thread: the comments, a resolve toggle and the box to add one.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../members/providers/person_name.dart';
import '../../../format.dart';
import '../../../providers/providers.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../members/providers/blocks_controller.dart';
import '../../members/widgets/user_avatar.dart';
import '../providers/canvas_comments.dart';
import '../providers/canvas_typed_text.dart';
import 'canvas_comment_drafts.dart';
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
  late final CanvasCommentDrafts _drafts;
  bool _busy = false;
  String? _deleting;

  CanvasThreadKey get _key =>
      (channelId: widget.channelId, objectId: widget.objectId);

  @override
  void initState() {
    super.initState();
    _drafts = CanvasCommentDrafts(
      outbox: ref.read(canvasCommentOutboxProvider),
      order: ref.read(canvasCommentOrderProvider),
      thread: ref.read(canvasThreadProvider(_key).notifier),
      key: _key,
    );
    ref.listenManual(canvasThreadProvider(_key), (_, thread) {
      if (thread.loaded) {
        _drafts.onThread(thread.comments, deleting: _deleting);
      }
    }, fireImmediately: true);
    _drafts.addListener(() => setState(() {}));
    Future<void>.microtask(
      () => ref
          .read(canvasCommentCountsProvider(widget.channelId).notifier)
          .markSeen(widget.objectId),
    );
  }

  @override
  void dispose() {
    _drafts.dispose();
    super.dispose();
  }

  /// Runs a change that holds no text; one at a time.
  Future<void> _run(Future<void> Function() write) async {
    if (_busy) return;
    setState(() => _busy = true);
    _drafts.error = null;
    try {
      await write();
    } on api.ApiException catch (error, stack) {
      api.reportFailure(api.LogTag.ui, 'change a canvas comment', error, stack);
      if (mounted) _drafts.error = 'That did not go through. Try again.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Asks first: a comment goes for everyone, and unlike a canvas object it has no undo.
  Future<void> _delete(String commentId) async {
    final confirmed = await confirmDangerousAction(
      context,
      title: 'Delete comment?',
      message: 'This removes it for everyone. This cannot be undone.',
      confirmLabel: 'Delete',
    );
    if (!confirmed || !mounted) return;
    await _run(() async {
      _deleting = commentId;
      try {
        await ref.read(canvasThreadProvider(_key).notifier).remove(commentId);
      } finally {
        _deleting = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final thread = ref.watch(canvasThreadProvider(_key));
    final controller = ref.read(canvasThreadProvider(_key).notifier);
    final selfId = ref.watch(meProvider).valueOrNull?.id;
    final blocked = ref.watch(blocksProvider.select((s) => s.ids));
    final comments = [
      for (final comment in thread.comments)
        if (!blocked.contains(comment.authorId)) comment,
    ];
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
        else if (comments.isEmpty)
          Text(
            thread.comments.isEmpty
                ? 'No comments yet.'
                : 'Comments from people you blocked are hidden.',
            style: AppText.ui.copyWith(color: tokens.textSecondary),
          )
        else
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: comments.length,
              findItemIndexCallback: (key) {
                final at = comments.indexWhere((c) => _rowKey(c) == key);
                return at < 0 ? null : at;
              },
              separatorBuilder: (_, _) =>
                  const SizedBox(height: AppSpacing.s12),
              itemBuilder: (context, index) {
                final comment = comments[index];
                final mine =
                    comment.authorId != null && comment.authorId == selfId;
                return _CommentRow(
                  key: _rowKey(comment),
                  comment: comment,
                  channelId: widget.channelId,
                  canEdit: widget.canWrite && mine,
                  canDelete: widget.canWrite && (mine || widget.canModerate),
                  editing: _drafts.editing(comment.id),
                  busy: _drafts.saving(comment.id),
                  onEdit: () => _drafts.openEdit(comment),
                  onCancelEdit: () => _drafts.cancelEdit(comment.id),
                  onSave: () => _drafts.saveEdit(comment),
                  onDelete: () => _delete(comment.id),
                );
              },
            ),
          ),
        if (_drafts.error case final message?) ...[
          const SizedBox(height: AppSpacing.s8),
          AppErrorState(
            message: message,
            onDismiss: () => _drafts.error = null,
          ),
        ],
        const SizedBox(height: AppSpacing.s12),
        if (widget.canWrite)
          CanvasCommentField(
            channelId: widget.channelId,
            controller: _drafts.box,
            busy: _drafts.posting,
            onSubmit: _drafts.post,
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

ValueKey<String> _rowKey(api.CanvasComment comment) =>
    ValueKey('canvas-comment-${comment.id}');

class _CommentRow extends ConsumerWidget {
  const _CommentRow({
    super.key,
    required this.comment,
    required this.channelId,
    required this.canEdit,
    required this.canDelete,
    required this.editing,
    required this.busy,
    required this.onEdit,
    required this.onCancelEdit,
    required this.onSave,
    required this.onDelete,
  });

  final api.CanvasComment comment;
  final String channelId;
  final bool canEdit;
  final bool canDelete;

  /// The field's text while this comment is open for editing.
  final TextEditingController? editing;
  final bool busy;
  final VoidCallback onEdit;
  final VoidCallback onCancelEdit;
  final VoidCallback onSave;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final authorId = comment.authorId;
    final name = watchPersonName(ref, authorId);
    final editing = canEdit ? this.editing : null;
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
                  if (canEdit && editing == null)
                    AppIconButton(
                      icon: AppIcons.edit,
                      semanticLabel: 'Edit comment',
                      tooltip: 'Edit comment',
                      size: AppIconButtonSize.sm,
                      onPressed: onEdit,
                    ),
                  if (editing != null)
                    AppIconButton(
                      icon: AppIcons.dismiss,
                      semanticLabel: 'Cancel edit',
                      tooltip: 'Cancel edit',
                      size: AppIconButtonSize.sm,
                      onPressed: onCancelEdit,
                    ),
                  if (canDelete)
                    AppIconButton(
                      icon: AppIcons.delete,
                      semanticLabel: 'Delete comment',
                      tooltip: 'Delete comment',
                      size: AppIconButtonSize.sm,
                      onPressed: onDelete,
                    ),
                ],
              ),
              if (editing != null)
                CanvasCommentField(
                  channelId: channelId,
                  controller: editing,
                  placeholder: 'Edit comment',
                  busy: busy,
                  onSubmit: onSave,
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
