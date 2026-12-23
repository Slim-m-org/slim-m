// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Transcript": what was said in a call (decision 0113), in a box of bounded
/// height that scrolls on its own and reads the next page as its end nears. A
/// call with several transcripts shows them one after the other as one. On a
/// narrow page the box is not nested: the first lines show, "Show all" opens
/// the rest, and the page scrolls. A search hit scrolls to its line.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../../permissions.dart';
import '../../../../widgets/confirm_dialog.dart';
import '../../../channels/providers/channel_permissions.dart';
import '../../providers/call_transcript.dart';
import '../../providers/visible_transcript.dart';
import '../../providers/voice_call_history.dart';
import '../../widgets/transcript_blocks.dart';
import 'call_fold_link.dart';
import 'call_section_box.dart';
import 'call_transcript_part.dart';

/// Lines shown before "Show all".
const transcriptCollapsedLines = 8;

const transcriptBoxKey = Key('transcript-box');
const transcriptDeleteKey = Key('transcript-delete');
const transcriptShowAllKey = Key('transcript-show-all');
const transcriptShowMoreKey = Key('transcript-show-more');

/// Close enough to the end that the next page is read.
const double _nearEnd = 240;

class CallTranscriptSection extends ConsumerStatefulWidget {
  const CallTranscriptSection({
    super.key,
    required this.channelId,
    required this.transcriptIds,
    this.compact = false,
  });

  final String channelId;

  /// Oldest first; more than one for a call past the time limit.
  final List<String> transcriptIds;

  /// A narrow page: no box of its own to scroll, the first lines and "Show all".
  final bool compact;

  @override
  ConsumerState<CallTranscriptSection> createState() =>
      _CallTranscriptSectionState();
}

class _CallTranscriptSectionState extends ConsumerState<CallTranscriptSection> {
  final _scroll = ScrollController();
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_readMoreNearEnd);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Reads the next page of the last transcript while the end is in view; an
  /// earlier part reads its own on "Show more", so lines never appear above the reader.
  void _readMoreNearEnd() {
    if (widget.compact || !_scroll.hasClients) return;
    if (_scroll.position.extentAfter >= _nearEnd) return;
    final id = widget.transcriptIds.last;
    final model = ref.read(callTranscriptProvider(id));
    if (model.busy || model.error != null || !model.hasMore) return;
    unawaited(ref.read(callTranscriptProvider(id).notifier).loadMore());
  }

  Future<void> _delete() async {
    final several = widget.transcriptIds.length > 1;
    final confirmed = await confirmDangerousAction(
      context,
      title: 'Delete this transcript?',
      message: several
          ? 'All ${widget.transcriptIds.length} parts are removed for everyone. This cannot be undone.'
          : 'It is removed for everyone. This cannot be undone.',
      confirmLabel: 'Delete transcript',
    );
    if (!confirmed || !mounted) return;
    final container = ProviderScope.containerOf(context, listen: false);
    var all = true;
    for (final id in widget.transcriptIds) {
      all =
          await container.read(callTranscriptProvider(id).notifier).delete() &&
          all;
    }
    if (all) container.invalidate(voiceCallHistoryProvider(widget.channelId));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(transcriptFocusProvider, (_, focus) {
      if (focus != null && widget.transcriptIds.contains(focus.transcriptId)) {
        setState(() => _expanded = true);
      }
    });
    final ids = widget.transcriptIds;
    final models = [
      for (final id in ids) ref.watch(callTranscriptProvider(id)),
    ];
    final canDelete = ref
        .watch(myChannelPermissionsProvider(widget.channelId))
        .hasPermission(Perm.manageMessages);
    if (models.every((m) => m.deleted)) return const SizedBox.shrink();
    final first = models.first;
    final blocks = mergeTranscriptLines(
      ref.watch(visibleTranscriptLinesProvider(ids.first)),
    );
    final compact = widget.compact;
    final folded =
        compact &&
        !_expanded &&
        (blocks.length > transcriptCollapsedLines ||
            first.hasMore ||
            ids.length > 1);
    final parts = folded ? ids.take(1).toList() : ids;
    final header = CallSectionHeader(
      title: 'Transcript',
      // The server refuses to delete a transcript the call is still writing.
      trailing: canDelete && models.every((m) => m.loaded && !m.ongoing)
          ? AppButton(
              key: transcriptDeleteKey,
              label: 'Delete',
              size: AppButtonSize.sm,
              variant: AppButtonVariant.ghost,
              onPressed: models.any((m) => m.busy) ? null : _delete,
            )
          : null,
    );
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, id) in parts.indexed) ...[
          if (i > 0) const SizedBox(height: AppSpacing.s16),
          CallTranscriptPart(
            key: ValueKey('transcript-part-$id'),
            channelId: widget.channelId,
            transcriptId: id,
            label: ids.length > 1 ? 'Part ${i + 1} of ${ids.length}' : null,
            lineLimit: folded ? transcriptCollapsedLines : null,
            moreKey: i == 0 ? transcriptShowMoreKey : null,
            onFocused: () {
              if (!_expanded) setState(() => _expanded = true);
            },
          ),
        ],
        if (folded)
          Align(
            alignment: Alignment.centerLeft,
            child: CallFoldLink(
              key: transcriptShowAllKey,
              label: 'Show all',
              onPressed: () => setState(() => _expanded = true),
            ),
          ),
      ],
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _readMoreNearEnd();
    });
    return CallSectionBox(
      key: transcriptBoxKey,
      header: header,
      body: CallScrollBody(
        controller: _scroll,
        maxHeight: compact
            ? null
            : callSectionMaxHeight(
                MediaQuery.sizeOf(context).height,
                share: 0.45,
                min: 240,
                max: 480,
              ),
        child: body,
      ),
    );
  }
}
