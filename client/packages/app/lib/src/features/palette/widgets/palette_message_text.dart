// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A message hit's text in a palette row: on at most [maxLines] lines, with its
/// emoji and mentions resolved the way the transcript does and the searched
/// words in bold.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../members/providers/user_profiles.dart' show isGoneProvider;
import '../../messages/widgets/copied_mentions.dart';
import '../../messages/widgets/message_text_spans.dart' show inlineTextSpans;
import 'palette_highlight.dart';

class PaletteMessageText extends ConsumerStatefulWidget {
  const PaletteMessageText({
    super.key,
    required this.text,
    required this.terms,
    required this.maxLines,
    this.knownUsernames = const {},
    this.knownRoleNames = const {},
    this.customEmoji = const {},
    this.copiedMentions = const [],
  });

  final String text;

  /// Whom [text] means where it names people, for one copied from elsewhere.
  final List<api.CopiedMention> copiedMentions;

  /// What was searched for; every word of it is marked wherever it sits.
  final String terms;
  final int maxLines;

  /// See `MessageBody`: what a hit's mentions and emoji are resolved against.
  final Set<String> knownUsernames;
  final Set<String> knownRoleNames;
  final Map<String, String> customEmoji;

  @override
  ConsumerState<PaletteMessageText> createState() => _PaletteMessageTextState();
}

class _PaletteMessageTextState extends ConsumerState<PaletteMessageText> {
  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  @override
  Widget build(BuildContext context) {
    _disposeRecognizers();
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final style = AppText.ui.copyWith(color: tokens.textPrimary);
    // A result row is one tap target, so a channel chip or link inside it must not take the tap.
    return AbsorbPointer(
      child: Text.rich(
        TextSpan(
          style: style,
          children: paletteHighlightInline(
            inlineTextSpans(
              paletteSnippet(
                withPeople(widget.text, widget.copiedMentions),
                widget.terms,
              ),
              customEmoji: widget.customEmoji,
              ambientStyle: style,
              linkColor: tokens.accent,
              recognizers: _recognizers,
              knownUsernames: widget.knownUsernames,
              knownRoleNames: widget.knownRoleNames,
              isGone: (userId) => ref.watch(isGoneProvider(userId)),
            ),
            widget.terms,
          ),
        ),
        maxLines: widget.maxLines,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}
