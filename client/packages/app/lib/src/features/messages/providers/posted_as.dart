// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The name and picture one post through a webhook was made under.
library;

import 'package:slimm_api/api.dart' as api;

/// Labels beside the real author, never the author: a surface shows them only
/// together with the author's badge (`shownAuthor`). [picture] is a token for
/// `linkPreviewImageBytesProvider`.
typedef PostedAs = ({String? name, String? picture});

const PostedAs postedAsNobody = (name: null, picture: null);

/// A blank name is none, so a caller need not test for both.
PostedAs postedAs({String? name, String? picture}) {
  final trimmed = name?.trim() ?? '';
  return (name: trimmed.isEmpty ? null : trimmed, picture: picture);
}

PostedAs postedAsOf(api.Message message) => postedAs(
  name: message.webhookUsername,
  picture: message.webhookAvatarToken,
);

/// A posted [name] where no badge can stand beside it: read aloud, or in a
/// notification. It may be a member's name, so it always says what it is.
String postedNameInWords(String name, {bool isBot = false}) =>
    '$name (${isBot ? 'Bot' : 'Webhook'})';
