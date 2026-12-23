// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A call transcript and its marks as this reader may see them: what blocked
/// members said or noted is left out, while the held models stay whole.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../members/providers/blocks_controller.dart';
import 'call_transcript.dart';
import 'call_transcript_marks.dart';

/// Transcript [id]'s lines without those spoken by a blocked member.
final visibleTranscriptLinesProvider = Provider.autoDispose
    .family<List<api.TranscriptLine>, String>((ref, id) {
      final blocked = ref.watch(blocksProvider.select((s) => s.ids));
      final lines = ref.watch(
        callTranscriptProvider(id).select((m) => m.lines),
      );
      if (blocked.isEmpty) return lines;
      return [
        for (final line in lines)
          if (!blocked.contains(line.speakerId)) line,
      ];
    });

/// Transcript [id]'s marks without those made by a blocked member.
///
/// A mark on a line a blocked member said moves to the nearest earlier visible line, or the first one.
final visibleTranscriptMarksProvider = Provider.autoDispose
    .family<TranscriptMarksModel, String>((ref, id) {
      final blocked = ref.watch(blocksProvider.select((s) => s.ids));
      final model = ref.watch(transcriptMarksProvider(id));
      if (blocked.isEmpty) return model;
      final lines = ref.watch(
        callTranscriptProvider(id).select((m) => m.lines),
      );
      final hidden = {
        for (final line in lines)
          if (blocked.contains(line.speakerId)) line.seq,
      };
      final shown = [
        for (final line in lines)
          if (!blocked.contains(line.speakerId)) line.seq,
      ];
      return TranscriptMarksModel(
        marks: [
          for (final mark in model.marks)
            if (!blocked.contains(mark.authorId))
              _moveOffHiddenLine(mark, hidden, shown),
        ],
        loaded: model.loaded,
        error: model.error,
      );
    });

api.TranscriptMark _moveOffHiddenLine(
  api.TranscriptMark mark,
  Set<int> hidden,
  List<int> shown,
) {
  final seq = mark.lineSeq;
  if (seq == null || !hidden.contains(seq) || shown.isEmpty) return mark;
  final earlier = shown.where((s) => s < seq);
  return api.TranscriptMark(
    id: mark.id,
    transcriptId: mark.transcriptId,
    authorId: mark.authorId,
    at: mark.at,
    kind: mark.kind,
    lineSeq: earlier.isEmpty ? shown.first : earlier.last,
    text: mark.text,
    spoken: mark.spoken,
  );
}
