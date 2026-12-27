// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one line under a conversation's name: who wrote last and what, in words
/// where the message has no text.
///
/// Reads only what this device holds. A spoiler stays covered, and nothing a
/// blocked member wrote, or a bot re-posted for them, is quoted.
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../file_name.dart';
import '../../../message_preview.dart';
import '../../members/providers/blocks_controller.dart';
import '../../messages/widgets/message_inline.dart' show rewriteMentions;
import '../../voice/widgets/call_record_view.dart' show callRecordLabel;

/// [source] is the text [text] was cut from, for drawing the emoji in it.
typedef ConversationLine = ({
  IconData? icon,
  bool missed,
  String text,
  String source,
});

/// What decides how a message may be quoted to this reader.
typedef ConversationReader = ({
  String? selfId,
  Set<String> blocked,
  bool blocksKnown,
  Set<String> hiddenReposts,
  Map<String, String> mentionNames,
  Map<String, String> channelNames,
});

/// Stands for what this device cannot name or may not quote.
const _unnamed = 'Message';

/// The most characters of a name before what they wrote.
const _authorNameMax = 16;

ConversationLine _plain(String text, {IconData? icon, String source = ''}) =>
    (icon: icon, missed: false, text: text, source: source);

/// [authorName] names the writer in a group, and is null in a pair, where only
/// one's own messages say who wrote them.
ConversationLine conversationLine(
  Message message,
  MessageGist? gist, {
  required ConversationReader reader,
  String? authorName,
}) {
  if (hiddenByBlock(message, reader.blocked, reader.hiddenReposts) ||
      reader.blocked.contains(gist?.repostOfAuthorId)) {
    return _plain('Blocked message');
  }
  if (gist?.kind == GistKind.call) return _call(gist!, reader.selfId);
  final own = message.authorId != null && message.authorId == reader.selfId;
  // Until the block list is known, anybody's words may be a blocked member's.
  if (!own && !reader.blocksKnown) return _plain(_unnamed);
  final who = own
      ? 'You: '
      : authorName == null
      ? ''
      : '${_short(authorName)}: ';
  final said = plainPreview(
    rewriteMentions(message.content, reader.mentionNames),
    channelNames: reader.channelNames,
  );
  final words = said.isNotEmpty
      ? said
      : _forwarded(message, reader) ?? _carried(gist);
  return _plain(
    '$who$words',
    icon: _iconFor(gist?.kind),
    source: message.content,
  );
}

ConversationLine _call(MessageGist gist, String? selfId) {
  final missed = gist.callOutcome?.wasMissed ?? false;
  return (
    icon: missed ? AppIcons.missedCall : AppIcons.startCall,
    missed: missed,
    text: callRecordLabel(
      outcome: gist.callOutcome,
      viewerIsCaller: gist.callerId != null && gist.callerId == selfId,
    ),
    source: '',
  );
}

String _short(String name) {
  final letters = name.characters;
  return letters.length <= _authorNameMax
      ? name
      : '${letters.take(_authorNameMax).toString().trimRight()}…';
}

String? _forwarded(Message message, ConversationReader reader) {
  final original = message.forwarded;
  if (original == null) return null;
  final hidden = original.removed || reader.blocked.contains(original.authorId);
  final said = hidden
      ? ''
      : plainPreview(
          rewriteMentions(original.content, reader.mentionNames),
          channelNames: reader.channelNames,
        );
  return said.isEmpty ? 'Forwarded message' : 'Forwarded: $said';
}

String _carried(MessageGist? gist) {
  final text = gist?.text;
  final named = text == null ? '' : plainPreview(text);
  return switch (gist?.kind) {
    GistKind.photo => 'Photo',
    GistKind.video => 'Video',
    GistKind.voice => 'Voice message',
    GistKind.file =>
      text == null ? 'File' : shortFileName(text, head: 16, tail: 5),
    GistKind.files => '${gist!.count} attachments',
    GistKind.poll => named.isEmpty ? 'Poll' : named,
    GistKind.app => 'App',
    GistKind.embed when named.isNotEmpty => named,
    _ => _unnamed,
  };
}

IconData? _iconFor(GistKind? kind) => switch (kind) {
  GistKind.photo => AppIcons.image,
  GistKind.video => AppIcons.camera,
  GistKind.voice => AppIcons.mic,
  GistKind.file || GistKind.files => AppIcons.attachFile,
  GistKind.poll => AppIcons.poll,
  _ => null,
};
