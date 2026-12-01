// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
part of 'events.dart';

// The canvas half of the sealed `ServerEvent` frames, split from `events_frames.dart` for the line budget.

/// An object was placed on a channel's canvas.
///
/// Carries the whole row, so a live stroke needs no viewport read to render.
/// It reports arrivals only: nothing here can report a removal, because a soft
/// delete does not advance an object's seq (see [SlimmApiCanvas.canvasViewport]).
class CanvasObjectPlaced extends ServerEvent {
  const CanvasObjectPlaced({required this.channelId, required this.object});

  final String channelId;
  final CanvasObject object;

  /// The op stream's own seq for this placement: a `place` op and its object
  /// are written in the same transaction and asserted equal by the writer,
  /// so the object's own [CanvasObject.seq] already carries it.
  int get seq => object.seq;
}

/// Objects were removed from a channel's canvas.
///
/// Ids only, the shape [MessageDeleted] already uses: a removal publishes an
/// id rather than content, and the actor is deliberately absent so a
/// moderation act does not name its moderator to the whole channel.
class CanvasObjectsRemoved extends ServerEvent {
  const CanvasObjectsRemoved({
    required this.channelId,
    required this.seq,
    required this.opId,
    required this.objectIds,
  });

  final String channelId;
  final int seq;
  final String opId;
  final List<String> objectIds;
}

/// Every object placed at or below [beforeSeq] was cleared at once.
///
/// Carries no ids: a clear can cover a channel's whole live ceiling, and a
/// frame naming every one of them is exactly what the props ceiling exists
/// to stop one object doing.
class CanvasCleared extends ServerEvent {
  const CanvasCleared({
    required this.channelId,
    required this.seq,
    required this.opId,
    required this.beforeSeq,
    this.scope = CanvasClearScope.everything,
    this.sparedIds = const [],
    this.sparedCount = 0,
  });

  final String channelId;
  final int seq;
  final String opId;
  final int beforeSeq;
  final CanvasClearScope scope;

  /// The locked objects the clear left standing, up to a bound.
  final List<String> sparedIds;

  /// How many it spared in all; more than [sparedIds] holds means refetch.
  final int sparedCount;
}

/// A removal or a clear was undone.
///
/// Ids only; a receiver cannot resurrect them locally since the payload was
/// freed on removal, so it drops the tombstone and refetches instead.
class CanvasObjectsRestored extends ServerEvent {
  const CanvasObjectsRestored({
    required this.channelId,
    required this.seq,
    required this.opId,
    required this.objectIds,
  });

  final String channelId;
  final int seq;
  final String opId;
  final List<String> objectIds;
}

/// A live pointer position on a channel's canvas.
///
/// Never a fact about `canvas_objects` or `canvas_ops` and carries no `seq`:
/// it is a this-instant hint, not a change to reconcile, so a client that
/// missed one is not stale and needs no catch-up path for it. There is no
/// matching "stopped" event; a receiver ages a cursor out on its own after a
/// short silence, the deliberate difference from [TypingStarted]/
/// [TypingStopped].
class CanvasCursorMoved extends ServerEvent {
  const CanvasCursorMoved({
    required this.channelId,
    required this.userId,
    required this.x,
    required this.y,
    this.left = false,
  });

  final String channelId;
  final String userId;
  final double x;
  final double y;

  /// The pointer left the canvas, so the cursor should be hidden at once
  /// ([x] and [y] mean nothing then).
  final bool left;
}

/// A live in-flight stroke preview on a channel's canvas: ephemeral, never
/// persisted, carries no `seq`. `points` is a delta - only what was added
/// since the sender's last frame for this [objectId] - so a receiver
/// accumulates them locally rather than replacing what it has. [objectId]
/// never names a row the server stores: it only keys this preview session,
/// since the object(s) a finished stroke commits are decided later and one
/// stroke can split into several. [ended] marks the gesture's last frame,
/// whether or not it went on to commit a real object.
class CanvasStrokePreview extends ServerEvent {
  const CanvasStrokePreview({
    required this.channelId,
    required this.userId,
    required this.objectId,
    required this.points,
    required this.ended,
    this.cancelled = false,
    this.color,
    this.width,
  });

  final String channelId;
  final String userId;
  final String objectId;
  final List<double> points;
  final bool ended;
  final bool cancelled;

  /// The drawer's pen colour key and world width, when they sent them.
  final String? color;
  final double? width;
}

/// An object mid-drag or mid-resize: the box its mover currently holds.
///
/// Ephemeral and `seq`-less like [CanvasCursorMoved]; the committed
/// [CanvasObjectMoved] always settles the final box. [ended] marks the last
/// frame of the gesture.
class CanvasObjectPreview extends ServerEvent {
  const CanvasObjectPreview({
    required this.channelId,
    required this.userId,
    required this.objectId,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.ended,
  });

  final String channelId;
  final String userId;
  final String objectId;
  final double x;
  final double y;
  final double w;
  final double h;
  final bool ended;
}

/// A camera or screen-share tile mid-drag: the box its mover currently holds.
///
/// Ephemeral and `seq`-less like [CanvasObjectPreview]; the committed
/// [CanvasMediaSlotChanged] always settles the final box.
class CanvasMediaSlotPreview extends ServerEvent {
  const CanvasMediaSlotPreview({
    required this.channelId,
    required this.userId,
    required this.kind,
    required this.slotUserId,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.ended,
  });

  final String channelId;

  /// Who is moving the tile.
  final String userId;
  final String kind;

  /// Whose tile it is.
  final String slotUserId;
  final double x;
  final double y;
  final double w;
  final double h;
  final bool ended;
}

/// A viewer's mark over a shared screen, or that sharer's consent for marks.
///
/// Ephemeral and `seq`-less. Every coordinate in [points] is normalised to the
/// shared screen, 0 to 1 on both axes: a stroke carries a delta of x/y pairs,
/// a shape `[x0, y0, x1, y1]` for its ellipse, a note `[x, y]` plus [text].
/// A `consent` frame has no [annotationId] or points; [allowed] and [aspect]
/// (the screen's width over its height) describe the sharer's screen.
class CanvasScreenAnnotation extends ServerEvent {
  const CanvasScreenAnnotation({
    required this.channelId,
    required this.userId,
    required this.targetUserId,
    required this.kind,
    required this.points,
    required this.ended,
    required this.allowed,
    this.annotationId,
    this.color,
    this.text,
    this.aspect,
    this.size,
    this.emoji,
    this.attachment,
    this.animated = false,
    this.stamps = false,
  });

  final String channelId;

  /// Who drew, or for consent the sharer.
  final String userId;

  /// Whose shared screen it is over.
  final String targetUserId;

  /// `consent`, `stroke`, `shape`, `note` or `stamp`; any other is ignored.
  final String kind;
  final String? annotationId;
  final List<double> points;
  final String? color;
  final String? text;
  final bool ended;
  final bool allowed;
  final double? aspect;

  /// Stamp only: the longest side as a fraction of the shared screen's height.
  final double? size;

  /// Stamp only: a reaction key, when the stamp is an emoji.
  final String? emoji;

  /// Stamp only: an attachment id, when the stamp is a picture.
  final String? attachment;

  /// Stamp only: a GIF small enough for a tile to animate, as the server decided.
  final bool animated;

  /// Consent only: the sharer's client can show stamps.
  final bool stamps;
}

/// The part of the shared board a member is looking at, in world units.
///
/// Ephemeral and `seq`-less like [CanvasCursorMoved]. [summon] asks every
/// receiver to jump to this view once ("bring everyone to me"); [tile] is the
/// call tile the sender has full screen, so a follower can open it too.
class CanvasView extends ServerEvent {
  const CanvasView({
    required this.channelId,
    required this.userId,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.summon,
    this.tile,
  });

  final String channelId;
  final String userId;
  final double x;
  final double y;
  final double w;
  final double h;
  final bool summon;
  final String? tile;
}

/// A placed object was repositioned.
///
/// Carries the whole new box, so a receiver needs no refetch to draw it in
/// its new place. The actor is deliberately absent, the same shape
/// [CanvasObjectsRemoved] uses: moving another member's object needs
/// `MANAGE_CANVAS` and so can be a moderation act the same way a removal is.
class CanvasObjectMoved extends ServerEvent {
  const CanvasObjectMoved({
    required this.channelId,
    required this.seq,
    required this.opId,
    required this.objectId,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
  });

  final String channelId;
  final int seq;
  final String opId;
  final String objectId;
  final double x;
  final double y;
  final double w;
  final double h;
}

/// A note's props were replaced.
///
/// Carries the whole new props, so a receiver repaints without a refetch. The
/// actor is absent for the reason [CanvasObjectMoved]'s is.
class CanvasObjectEdited extends ServerEvent {
  const CanvasObjectEdited({
    required this.channelId,
    required this.seq,
    required this.opId,
    required this.objectId,
    required this.props,
  });

  final String channelId;
  final int seq;
  final String opId;
  final String objectId;
  final Map<String, dynamic> props;
}

/// A participant's camera or screen-share tile was moved, resized, locked
/// or sent to the back or front - shared and persistent since decision
/// 0010's reversal, so this reaches every viewer, not only the one who
/// touched it. Carries the whole current row, so a receiver needs no
/// refetch. [userId] names the participant the tile represents, never who
/// moved it: anyone who can draw on this canvas may rearrange anyone's
/// tile. Carries no seq: a slot mutates in place rather than joining the
/// canvas op stream.
class CanvasMediaSlotChanged extends ServerEvent {
  const CanvasMediaSlotChanged({
    required this.channelId,
    required this.kind,
    required this.userId,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.locked,
    required this.sentToBack,
    this.version = 0,
  });

  final String channelId;
  final String kind;
  final String userId;
  final double x;
  final double y;
  final double w;
  final double h;
  final bool locked;
  final bool sentToBack;

  /// Orders this against every lock and slot change in the channel; 0 from a server that sends none.
  final int version;
}

/// A canvas object was locked in place or unlocked. Carries no seq: a lock is
/// current state beside the op stream.
class CanvasObjectLockChanged extends ServerEvent {
  const CanvasObjectLockChanged({
    required this.channelId,
    required this.objectId,
    required this.locked,
    this.version = 0,
  });

  final String channelId;
  final String objectId;
  final bool locked;

  /// Orders this against every lock and slot change in the channel; 0 from a server that sends none.
  final int version;
}

/// How a comment thread changed in a [CanvasCommentChanged] frame.
enum CanvasCommentAction { created, edited, deleted, resolved, reopened }

/// A comment thread on a canvas object changed. Carries no seq: a thread is
/// current state beside the op stream, ordered by [version].
class CanvasCommentChanged extends ServerEvent {
  const CanvasCommentChanged({
    required this.channelId,
    required this.objectId,
    required this.action,
    this.comment,
    this.commentId,
    this.reopened = false,
    this.version = 0,
  });

  final String channelId;
  final String objectId;
  final CanvasCommentAction action;

  /// Set on [CanvasCommentAction.created] and [CanvasCommentAction.edited].
  final CanvasComment? comment;

  /// Set on [CanvasCommentAction.deleted].
  final String? commentId;

  /// A created comment that reopened a resolved thread.
  final bool reopened;

  /// Orders this against every lock, slot and comment change in the channel; 0 from a server that sends none.
  final int version;
}

/// A module tile's shared frame changed; [output] is the whole scene every viewer draws.
/// Carries no seq: a frame is current state beside the op stream.
class CanvasTileSceneChanged extends ServerEvent {
  const CanvasTileSceneChanged({
    required this.channelId,
    required this.objectId,
    required this.output,
    required this.ranAt,
    this.ranBy,
  });

  final String channelId;
  final String objectId;
  final String output;
  final int ranAt;

  /// Whose press produced it; null once that account is gone.
  final String? ranBy;
}

/// A placed object's paint order changed.
///
/// Carries the new [zIndex] outright, so a receiver needs no refetch to
/// repaint it in its new stacking position. The actor is deliberately
/// absent, matching [CanvasObjectMoved]: restacking another member's object
/// needs `MANAGE_CANVAS` and so can be a moderation act the same way a move
/// is.
class CanvasObjectReordered extends ServerEvent {
  const CanvasObjectReordered({
    required this.channelId,
    required this.seq,
    required this.opId,
    required this.objectId,
    required this.zIndex,
  });

  final String channelId;
  final int seq;
  final String opId;
  final String objectId;
  final int zIndex;
}

/// A user started or stopped being shown as viewing a board.
///
/// Published after the server's own Hidden rule, so a frame names only people
/// who chose to be seen. Carries no seq: the roster is current state.
class CanvasViewerChanged extends ServerEvent {
  const CanvasViewerChanged({
    required this.channelId,
    required this.userId,
    required this.viewing,
  });

  final String channelId;
  final String userId;
  final bool viewing;
}
