// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Client-generated identifiers.
library;

import 'package:slimm_api/api.dart' show newUuidV7;

export 'package:slimm_api/api.dart' show uuidV7At;

/// Generates the UUIDv7 that identifies a message and makes its send
/// idempotent. Time-ordered, which is what the server's storage assumes.
///
/// Shared by the ordinary send path and the poll composer, both of which
/// need a client-generated id before the server has ever seen the message.
String newMessageId() => _uuidV7();

/// The same generator for a report, which is idempotent by id the same way
/// a message is: the id is minted once per filing so a retry after an
/// uncertain failure replays the report rather than being refused as a
/// duplicate.
String newReportId() => _uuidV7();

/// The same generator for a canvas object, which is idempotent by id the same
/// way a message send is. Named separately so a call site says which stream it
/// belongs to.
String newCanvasObjectId() => _uuidV7();

/// The same generator for a canvas comment, idempotent by id the same way a message send is.
String newCanvasCommentId() => _uuidV7();

/// The same generator for a canvas op (`remove`, `clear`, `restore`, `move`),
/// which is idempotent by id the same way a placement is.
String newCanvasOpId() => _uuidV7();

/// The same generator for an in-flight stroke preview session. Never a real
/// canvas object id: it only keys an ephemeral relay frame, and the object(s)
/// a finished stroke commits are minted separately by [newCanvasObjectId]
/// once the gesture ends.
String newCanvasDraftId() => _uuidV7();

/// The same generator for one viewer's mark over a shared screen; keys its
/// ephemeral frames and is never stored.
String newScreenAnnotationId() => _uuidV7();

/// The same generator for a channel create, minted once per sheet so a retry
/// after a lost response replays the first create.
String newChannelId() => _uuidV7();

/// The same generator for a category create, minted once per sheet.
String newCategoryId() => _uuidV7();

/// The same generator for a role create, minted once per sheet.
String newRoleId() => _uuidV7();

/// The same generator for a theme kept in "Mine", which only names it on this device.
String newThemeId() => _uuidV7();

/// The same generator for the local database file a newly added account is cached in.
String newAccountDatabaseId() => _uuidV7();

String _uuidV7() => newUuidV7();

/// The same generator for a favorite, idempotent by id like a message send.
String newFavoriteId() => _uuidV7();

/// The same generator for a call transcript mark, so a retried mark is the same mark.
String newCallMarkId() => _uuidV7();

/// One id per distinct request: the same while the request is unchanged, so a
/// retry after a lost reply replays on the server, and fresh once any part of
/// it changes, because a replay returns the first result whatever the new body
/// says.
class RetryId {
  RetryId(this._mint);

  final String Function() _mint;
  Object? _key;
  String? _id;

  /// [key] stands for the request's content and must compare by value, so a
  /// record or a string, never a list.
  String forRequest(Object key) {
    final id = _id;
    if (id != null && _key == key) return id;
    _key = key;
    return _id = _mint();
  }

  /// Forgets the id once the request succeeded, so repeating it is a new one.
  void settle() {
    _key = null;
    _id = null;
  }
}
