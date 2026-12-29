// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What was typed into a note, a text box or a comment, and the account's outboxes that send it.
library;

import 'dart:ui' show Offset, Size;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show CanvasObject;
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../../providers/providers.dart';
import 'canvas_object_op_chain.dart';
import 'canvas_text_props.dart';
import 'text_outbox.dart';
import '../../../providers/session_scope.dart';

/// The text of one note or text box, with all it takes to send it or to open an editor on it again.
sealed class CanvasTyped {
  const CanvasTyped({
    required this.channelId,
    required this.objectId,
    required this.at,
    this.isNew = false,
    this.again = false,
  });

  final String channelId;

  /// Chosen before a new object is sent, so sending it again after a lost reply cannot place a second one.
  final String objectId;

  /// Where a new object goes: the centre of a note, the top left of a text box.
  final Offset at;

  /// Not on the server yet, as far as this device knows.
  final bool isNew;

  /// A new object that was sent before and came back, so its id may already be taken by what landed.
  final bool again;

  CanvasObjectKind get kind;

  String get text;

  /// Whether [other] holds the same content for the same object.
  bool says(CanvasTyped other);

  /// The same object with the content of [props], as the server stores them.
  CanvasTyped withProps(Map<String, dynamic> props);

  /// The same content for a new object [id], never sent before.
  CanvasTyped withId(String id);
}

class TypedNote extends CanvasTyped {
  const TypedNote({
    required super.channelId,
    required super.objectId,
    required super.at,
    required this.size,
    required this.text,
    this.style = const CanvasNoteStyle(),
    super.isNew,
    super.again,
  });

  final Size size;
  final CanvasNoteStyle style;

  @override
  CanvasObjectKind get kind => CanvasObjectKind.note;

  @override
  final String text;

  TypedNote copyWith({
    String? channelId,
    String? objectId,
    String? text,
    CanvasNoteStyle? style,
    bool? isNew,
    bool? again,
  }) => TypedNote(
    channelId: channelId ?? this.channelId,
    objectId: objectId ?? this.objectId,
    at: at,
    size: size,
    text: text ?? this.text,
    style: style ?? this.style,
    isNew: isNew ?? this.isNew,
    again: again ?? this.again,
  );

  @override
  bool says(CanvasTyped other) =>
      other is TypedNote && other.objectId == objectId && other.text == text;

  @override
  TypedNote withProps(Map<String, dynamic> props) =>
      copyWith(text: '${props['text'] ?? ''}');

  @override
  TypedNote withId(String id) => copyWith(objectId: id, again: false);
}

class TypedTextBox extends CanvasTyped {
  const TypedTextBox({
    required super.channelId,
    required super.objectId,
    required super.at,
    required this.props,
    super.isNew,
    super.again,
  });

  final CanvasTextProps props;

  @override
  CanvasObjectKind get kind => CanvasObjectKind.text;

  @override
  String get text => props.text;

  TypedTextBox copyWith({
    String? objectId,
    CanvasTextProps? props,
    bool? isNew,
    bool? again,
  }) => TypedTextBox(
    channelId: channelId,
    objectId: objectId ?? this.objectId,
    at: at,
    props: props ?? this.props,
    isNew: isNew ?? this.isNew,
    again: again ?? this.again,
  );

  @override
  bool says(CanvasTyped other) =>
      other is TypedTextBox &&
      other.objectId == objectId &&
      other.props == props;

  @override
  TypedTextBox withProps(Map<String, dynamic> props) =>
      copyWith(props: CanvasTextProps.fromWire(props));

  @override
  TypedTextBox withId(String id) => copyWith(objectId: id, again: false);
}

/// A comment as typed: [id] is chosen before a new one is sent, so a resend cannot post it twice.
typedef TypedComment = ({String threadId, String id, String body, bool isNew});

/// Notes and text boxes on their way, for the account signed in when they were typed.
final canvasTextOutboxProvider = Provider<TextOutbox<CanvasTyped>>(
  (ref) => _outboxFor(ref, same: (a, b) => a.says(b)),
);

/// Canvas objects this person deleted, each with the row an undo holds of it; null when the server had none.
///
/// Deleting frees the id, so a placement still being tried again, even by a pane closed since, can land after it and has to be deleted once more.
/// An id is held until its text is answered for, or until the next delete when it had none; none outlives the account.
final canvasDeletedIdsProvider = Provider<Map<String, CanvasObject?>>((ref) {
  final ids = <String, CanvasObject?>{};
  ref.watch(canvasTextOutboxProvider).addListener((settled) {
    if (!settled.more) ids.remove(settled.key);
  });
  return ids;
});

/// Comments on their way, for the account signed in when they were typed.
final canvasCommentOutboxProvider = Provider<TextOutbox<TypedComment>>(
  _outboxFor,
);

/// Posts the comments of one thread in the order they were written.
final canvasCommentOrderProvider = Provider<ObjectOpChain>((ref) {
  followSession(ref);
  return ObjectOpChain();
});

TextOutbox<T> _outboxFor<T extends Object>(
  Ref ref, {
  bool Function(T a, T b)? same,
}) {
  followSession(ref);
  final session = ref.watch(sessionProvider);
  final account = session.tokens?.userId;
  final outbox = TextOutbox<T>(
    isCurrent: () => session.tokens?.userId == account,
    same: same,
  );
  ref.onDispose(outbox.end);
  return outbox;
}
