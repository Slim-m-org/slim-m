// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One transcript of a call, inside the Transcript box: its marks, its lines
/// and the way to read the next page. A call past the time limit has several,
/// laid one after the other.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../providers/call_transcript.dart';
import '../../providers/visible_transcript.dart';
import '../../widgets/transcript_blocks.dart';
import '../../widgets/transcript_line_row.dart';
import '../../widgets/transcript_mark_chips.dart';
import '../../widgets/your_talk_line.dart';
import 'call_fold_link.dart';
import 'call_marks_list.dart';

class CallTranscriptPart extends ConsumerStatefulWidget {
  const CallTranscriptPart({
    super.key,
    required this.channelId,
    required this.transcriptId,
    required this.label,
    required this.onFocused,
    this.lineLimit,
    this.moreKey,
  });

  final String channelId;
  final String transcriptId;

  /// "Part 2 of 3" for a call with several transcripts; null for one.
  final String? label;

  /// How many lines show before the page's own "Show all"; null shows what is loaded.
  final int? lineLimit;

  /// Names the "Show more" link, for the part a test or a screen reader looks for.
  final Key? moreKey;

  /// A search hit named this transcript: the box opens whatever was folded.
  final VoidCallback onFocused;

  @override
  ConsumerState<CallTranscriptPart> createState() => _CallTranscriptPartState();
}

class _CallTranscriptPartState extends ConsumerState<CallTranscriptPart> {
  int? _highlighted;
  final _lineKeys = <int, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _followFocus());
  }

  GlobalKey _keyFor(int seq) => _lineKeys.putIfAbsent(seq, GlobalKey.new);

  Future<void> _followFocus() async {
    if (!mounted) return;
    final focus = ref.read(transcriptFocusProvider);
    if (focus == null || focus.transcriptId != widget.transcriptId) return;
    widget.onFocused();
    final controller = ref.read(
      callTranscriptProvider(widget.transcriptId).notifier,
    );
    await controller.loadThrough(focus.seq);
    if (!mounted) return;
    ref.read(transcriptFocusProvider.notifier).state = null;
    setState(() => _highlighted = focus.seq);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final blocks = mergeTranscriptLines(
        ref.read(visibleTranscriptLinesProvider(widget.transcriptId)),
      );
      final block = blocks.where((b) => b.contains(focus.seq)).firstOrNull;
      final target = block == null
          ? null
          : _lineKeys[block.seq]?.currentContext;
      if (target == null) return;
      unawaited(
        Scrollable.ensureVisible(
          target,
          alignment: 0.3,
          duration: const Duration(milliseconds: 200),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(transcriptFocusProvider, (_, focus) {
      if (focus?.transcriptId == widget.transcriptId) {
        unawaited(_followFocus());
      }
    });
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final model = ref.watch(callTranscriptProvider(widget.transcriptId));
    final marks = ref.watch(
      visibleTranscriptMarksProvider(widget.transcriptId),
    );
    if (model.deleted) return const SizedBox.shrink();
    final blocks = mergeTranscriptLines(
      ref.watch(visibleTranscriptLinesProvider(widget.transcriptId)),
    );
    final limit = widget.lineLimit;
    final shown = limit == null ? blocks : blocks.take(limit).toList();
    final folded = shown.length < blocks.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.label case final label?)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.s8),
            child: Text(
              label,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
        YourTalkLine(transcriptId: widget.transcriptId),
        CallMarksList(
          channelId: widget.channelId,
          transcriptId: widget.transcriptId,
        ),
        for (final (i, block) in shown.indexed) ...[
          TranscriptLineRow(
            grouped: transcriptLineGroups(i == 0 ? null : shown[i - 1], block),
            key: _keyFor(block.seq),
            block: block,
            highlighted: _highlighted != null && block.contains(_highlighted!),
          ),
          for (final segment in block.segments)
            TranscriptMarkChips(marks: marks.onLine(segment.seq).toList()),
        ],
        if (model.loaded && model.error == null && model.lines.isEmpty)
          Text(
            model.ongoing ? 'Nothing said yet.' : 'Nothing was said.',
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
        if (model.error case final message?)
          AppErrorState(
            message: message,
            onRetry: () => ref
                .read(callTranscriptProvider(widget.transcriptId).notifier)
                .loadMore(),
          ),
        if (!folded && model.hasMore)
          Align(
            alignment: Alignment.centerLeft,
            child: CallFoldLink(
              key: widget.moreKey,
              label: 'Show more',
              onPressed: () => ref
                  .read(callTranscriptProvider(widget.transcriptId).notifier)
                  .loadMore(),
            ),
          ),
      ],
    );
  }
}
