// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which searches the palette sends for what is typed: messages, call
/// transcripts, both or neither.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../messages/providers/message_search.dart';
import '../../messages/providers/message_search_query.dart';
import '../providers/palette_message_search.dart';
import '../providers/palette_transcript_search.dart';
import 'command_palette_items.dart';

/// How many message hits a filtered search fetches at a time.
const int paletteMessagePage = 25;

/// How long a filtered search waits for typing to pause, well inside the read limit.
const paletteSearchDebounce = Duration(milliseconds: 250);

class PaletteSearches {
  PaletteSearches(ProviderReader read, VoidCallback onChanged)
    : messages = PaletteMessageSearch(read)..addListener(onChanged),
      transcripts = PaletteTranscriptSearch(
        read,
        limit: paletteResultLimit,
        pause: paletteSearchDebounce,
      )..addListener(onChanged);

  final PaletteMessageSearch messages;
  final PaletteTranscriptSearch transcripts;

  /// Searches for [query] under [filters]. Nothing is sent while a filter's
  /// value is being typed; [messagesOnly] when only message hits are listed.
  void search(
    String query,
    List<SearchFilter> filters, {
    required bool typingValue,
    required bool messagesOnly,
  }) {
    transcripts.clear();
    if (typingValue) {
      messages.clear();
    } else if (messagesOnly) {
      final parsed = parseSearchQuery(query, filters: filters);
      final scopeOnly =
          parsed.text.isEmpty &&
          parsed.filters.every((f) => f.key == SearchKey.inChannel);
      if (scopeOnly) {
        messages.clear();
      } else {
        unawaited(
          messages.run(
            parsed,
            limit: paletteMessagePage,
            debounce: paletteSearchDebounce,
          ),
        );
      }
    } else {
      final text = parsePaletteQuery(query);
      if (text.text.trim().isEmpty || text.scope != PaletteScope.all) {
        messages.clear();
      } else {
        unawaited(
          messages.run(
            parseSearchQuery(text.text),
            limit: paletteResultLimit,
            debounce: paletteSearchDebounce,
          ),
        );
        transcripts.schedule(text.text);
      }
    }
  }

  /// Sends what still waits out its pause; completes when the message hits have landed.
  Future<void> flush(String query) {
    transcripts.flush(parsePaletteQuery(query).text);
    return messages.flush();
  }

  void dispose() {
    transcripts.dispose();
    messages.dispose();
  }
}
