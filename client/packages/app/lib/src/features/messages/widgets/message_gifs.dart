// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a message's text and link previews leave out because its gifs show it.
library;

import 'package:slimm_api/api.dart' as api;

/// The links in the text whose gifs are among [attachments].
Set<String> gifLinks(List<api.Attachment> attachments) => {
  for (final one in attachments)
    if (one.gif case final gif?) gif.link,
};

final _space = RegExp(r'\s+');

/// Whether [content] is nothing but links whose gifs are shown below it.
bool isOnlyGifLinks(String content, List<api.Attachment> attachments) {
  final links = gifLinks(attachments);
  if (links.isEmpty) return false;
  final words = content.trim().split(_space);
  return words.every(links.contains);
}
