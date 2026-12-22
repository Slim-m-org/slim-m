// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Transcript search for the command palette (decision 0113).
library;

import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import '../../members/providers/blocks_controller.dart';
import '../../messages/providers/message_search.dart' show ProviderReader;

/// Lines matching [query], newest first. A refusal or a failure reads as no
/// hits: the group is secondary to the messages beside it, and a server that
/// does not keep transcripts has nothing to say.
Future<List<api.TranscriptHit>> searchTranscriptHits(
  ProviderReader read,
  String query, {
  int? limit,
}) async {
  // Read before the await: a caller closed meanwhile (the palette) no longer owns its ref.
  final blocks = read(blocksProvider);
  final client = read(apiProvider);
  try {
    final hits = await client.searchTranscripts(q: query, limit: limit);
    return [
      for (final hit in hits)
        if (!blocks.contains(hit.speakerId)) hit,
    ];
  } on api.ApiException catch (error, stack) {
    api.AppLog.swallowed(
      api.LogTag.ui,
      'Transcript search is not available',
      error,
      stack,
    );
    return const [];
  }
}
