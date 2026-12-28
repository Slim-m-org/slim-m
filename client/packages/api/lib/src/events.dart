// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The event WebSocket: typed frames and the connection that carries them.
library;

import 'dart:convert';

import 'client.dart';
import 'models.dart';
import 'events_call_keys.dart';
import 'events_tallies.dart';
import 'events_resync_throttle.dart';
import 'logging/app_log.dart';
import 'events_parse.dart';
import 'events_parse_canvas.dart';

export 'events_connection.dart' show EventConnection, EventConnectionRefused;
export 'events_resync_throttle.dart' show ParseResyncThrottle;

// ServerEvent is sealed, so its subclasses must stay in this library.
part 'events_frames.dart';
part 'events_frames_bots.dart';
part 'events_frames_canvas.dart';
part 'events_frames_watch.dart';

/// The envelope version this client speaks. The server refuses a mismatch, so a
/// client that is too old fails at connect rather than misreading frames.
const int protocolVersion = 1;

/// An event pushed by the server.
sealed class ServerEvent {
  const ServerEvent();

  /// Parses a frame, or returns null for anything unrecognized. Unknown frame
  /// types are ignored rather than fatal, so the server can add events without
  /// breaking older clients. A known durable frame whose shape does not parse comes
  /// back as the `resync` error, since its change would otherwise stay unseen.
  ///
  /// A [throttle] caps how often one frame type may ask for that resync, so a shape this client cannot read degrades to a logged drop.
  static ServerEvent? parse(String raw, {ParseResyncThrottle? throttle}) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (error, stack) {
      AppLog.swallowed(LogTag.sync,
          'Dropped a server event that was not valid JSON', error, stack);
      return null;
    }
    if (decoded is! Map<String, dynamic>) return null;
    try {
      return _fromFrame(decoded) ?? _resyncIfDurable(decoded, throttle);
    } on TypeError catch (error, stack) {
      return _unreadable(decoded, error, stack, throttle);
    } on FormatException catch (error, stack) {
      return _unreadable(decoded, error, stack, throttle);
    }
  }

  /// A frame of a durable type that cannot be read is a change this client never saw, so it asks for a resync.
  static ServerEvent? _unreadable(
    Map<String, dynamic> frame,
    Object error,
    StackTrace stack,
    ParseResyncThrottle? throttle,
  ) {
    AppLog.swallowed(
      LogTag.sync,
      'Dropped a ${frame['type']} server event with an unexpected shape',
      error,
      stack,
    );
    return _resyncIfDurable(frame, throttle);
  }

  /// The frame types the server stores durably, so a missed one is a change this client never saw.
  static const _durableTypes = {
    'message.created',
    'message.edited',
    'message.deleted',
    'message.pinned',
    'message.unpinned',
    'message.embeds',
    'message.attachments',
    'message.components',
    'message.link_previews_removed',
    'reactions.changed',
    'poll.voted',
    'thread.updated',
    'channel.created',
    'channel.updated',
    'channel.deleted',
    'dm.changed',
    'role.changed',
    'member.role_changed',
    'overwrite.changed',
    'category.changed',
    'read_state.changed',
  };

  static ServerEvent? _resyncIfDurable(
    Map<String, dynamic> frame,
    ParseResyncThrottle? throttle,
  ) {
    final type = frame['type'];
    if (!_durableTypes.contains(type)) return null;
    if (throttle != null && !throttle.allow('$type')) return null;
    return const ErrorEvent('resync');
  }

  static ServerEvent? _fromFrame(Map<String, dynamic> decoded) =>
      coreFrame(decoded) ??
      messageFrame(decoded) ??
      overlayFrame(decoded) ??
      rosterFrame(decoded) ??
      voiceFrame(decoded) ??
      callFrame(decoded) ??
      callKeysFrame(decoded) ??
      canvasFrame(decoded);
}

/// The server accepted the handshake.
class HelloEvent extends ServerEvent {
  const HelloEvent({required this.protocol});

  final int protocol;
}

/// A message was posted in a channel this session can view.
class MessageCreated extends ServerEvent {
  const MessageCreated(this.message);

  final Message message;
}

/// A message was edited.
class MessageEdited extends ServerEvent {
  const MessageEdited(this.message, {this.opSeq});

  final Message message;

  /// This edit's place in the channel's message-op stream, null against a
  /// server that has none.
  ///
  /// A different number in a different sequence from `message.seq`, which is
  /// the message's own creation order and is unmoved by an edit. The two
  /// sitting adjacent in one frame is the obvious thing to conflate.
  final int? opSeq;
}

/// A message was deleted (soft, but gone from every live view).
class MessageDeleted extends ServerEvent {
  const MessageDeleted({
    required this.channelId,
    required this.messageId,
    this.opSeq,
  });

  final String channelId;
  final String messageId;

  /// This delete's place in the channel's message-op stream, null against a
  /// server that has none.
  final int? opSeq;
}

/// Keepalive reply.
class PongEvent extends ServerEvent {
  const PongEvent();
}

/// A terminal condition. `resync` means the connection fell behind and was
/// closed, so reconnect and catch up over sync.
class ErrorEvent extends ServerEvent {
  const ErrorEvent(this.message);

  final String message;

  bool get needsResync => message == 'resync';
}
