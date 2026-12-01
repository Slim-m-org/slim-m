// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'models.dart';
import 'client.dart';
import 'client_transport.dart';

/// Reading a region of a channel's canvas and placing objects on it, the
/// `canvas` tag.
extension SlimmApiCanvas on SlimmApi {
  /// Every live object intersecting [region], in paint order.
  ///
  /// Always a cold fetch: catching up after a pan or a reconnect goes through
  /// the canvas op stream, which also carries removals.
  Future<CanvasViewport> canvasViewport(
    String channelId, {
    required CanvasRect region,
    int? limit,
  }) async {
    final query = <String, String>{
      'min_x': '${region.minX}',
      'min_y': '${region.minY}',
      'max_x': '${region.maxX}',
      'max_y': '${region.maxY}',
      if (limit != null) 'limit': '$limit',
    };
    final json = await send(
      'GET',
      '/channels/$channelId/canvas/objects',
      query: query,
    );
    return decodeShape(json, 'GET /channels/$channelId/canvas/objects',
        CanvasViewport.fromJson);
  }

  /// One page of [region] in seq order, oldest first, from [cursorSeq]
  /// (start at 0): load the visible area with [canvasViewport], then page the
  /// rest of a big board in with this until `nextCursor` is null.
  Future<CanvasViewport> canvasViewportPage(
    String channelId, {
    required CanvasRect region,
    required int cursorSeq,
    int? limit,
  }) async {
    final query = <String, String>{
      'min_x': '${region.minX}',
      'min_y': '${region.minY}',
      'max_x': '${region.maxX}',
      'max_y': '${region.maxY}',
      'cursor_seq': '$cursorSeq',
      if (limit != null) 'limit': '$limit',
    };
    final json = await send(
      'GET',
      '/channels/$channelId/canvas/objects',
      query: query,
    );
    return decodeShape(json, 'GET /channels/$channelId/canvas/objects',
        CanvasViewport.fromJson);
  }

  /// The live objects among [objectIds] (at most 100) in paint order; ids
  /// that are unknown or removed are absent.
  Future<CanvasViewport> canvasObjectsById(
    String channelId, {
    required List<String> objectIds,
  }) async {
    final json = await send(
      'GET',
      '/channels/$channelId/canvas/objects',
      query: {'ids': objectIds.join(',')},
    );
    return decodeShape(json, 'GET /channels/$channelId/canvas/objects',
        CanvasViewport.fromJson);
  }

  /// One live object; a 404 means it is unknown, removed or on another board.
  Future<CanvasObject> canvasObject(String channelId, String objectId) async {
    final json = await send(
      'GET',
      '/channels/$channelId/canvas/objects/$objectId',
    );
    return decodeShape(
      json,
      'GET /channels/$channelId/canvas/objects/$objectId',
      CanvasObject.fromJson,
    );
  }

  /// The board's live object count and the box around them.
  Future<CanvasSummary> canvasBoardSummary(String channelId) async {
    final json = await send('GET', '/channels/$channelId/canvas/summary');
    return decodeShape(
      json,
      'GET /channels/$channelId/canvas/summary',
      CanvasSummary.fromJson,
    );
  }

  /// Shows the caller's cursor at [x], [y] on a board for [ttlSeconds] (1 to
  /// 60, 15 when absent) without a socket; put again to move or keep it.
  Future<CanvasCursor> holdCanvasCursor(
    String channelId, {
    required double x,
    required double y,
    int? ttlSeconds,
  }) async {
    final json = await send(
      'PUT',
      '/channels/$channelId/canvas/cursor',
      body: {'x': x, 'y': y, if (ttlSeconds != null) 'ttl_seconds': ttlSeconds},
    );
    return decodeShape(
      json,
      'PUT /channels/$channelId/canvas/cursor',
      CanvasCursor.fromJson,
    );
  }

  /// Clears the caller's cursor on a board. Idempotent.
  Future<void> clearCanvasCursor(String channelId) async {
    await send('DELETE', '/channels/$channelId/canvas/cursor');
  }

  /// A picture of a board region as a PNG, or an SVG with [svg], for agents that cannot see the board.
  ///
  /// With no [region] it draws the whole board. The server clamps a region to the board and picks a
  /// scale that fits its pixel cap when [scale] is null; the answer's `x-canvas-*` headers say what was drawn.
  Future<FetchedBytes> renderCanvas(
    String channelId, {
    CanvasRect? region,
    double? scale,
    bool svg = false,
  }) =>
      fetchBytes(
        '/channels/$channelId/canvas/render',
        query: {
          if (region != null) ...{
            'min_x': '${region.minX}',
            'min_y': '${region.minY}',
            'max_x': '${region.maxX}',
            'max_y': '${region.maxY}',
          },
          if (scale != null) 'scale': '$scale',
          'format': svg ? 'svg' : 'png',
        },
      );

  /// Places one object, idempotent by [id].
  ///
  /// [id] is a client-generated UUIDv7 and is the idempotency key, exactly as
  /// a message id is: replaying it answers with the stored row, its original
  /// seq intact, and broadcasts nothing, so a retry after a lost response is
  /// safe. [x] and [y] are the top-left corner in world coordinates and [w]
  /// and [h] the extents, neither over 8192.
  ///
  /// [props] is kind-specific and opaque to the server, capped at 4 KiB
  /// serialized. A stroke's `points` are relative to [x] and [y].
  Future<CanvasObject> placeCanvasObject(
    String channelId, {
    required String id,
    required String kind,
    required double x,
    required double y,
    required double w,
    required double h,
    required Map<String, dynamic> props,
  }) async {
    final json = await send(
      'POST',
      '/channels/$channelId/canvas/objects',
      body: {
        'id': id,
        'kind': kind,
        'x': x,
        'y': y,
        'w': w,
        'h': h,
        'props': props,
      },
    );
    return decodeShape(json, 'POST /channels/$channelId/canvas/objects',
        CanvasObject.fromJson);
  }

  /// Places up to 200 objects in one request, all or nothing; see [placeCanvasObject] for each field.
  ///
  /// Each [CanvasPlacement.id] is an idempotency key, so a retried batch answers with the stored rows.
  Future<List<CanvasObject>> placeCanvasObjects(
    String channelId,
    List<CanvasPlacement> objects,
  ) async {
    final json = await send(
      'POST',
      '/channels/$channelId/canvas/objects/batch',
      body: {
        'objects': [for (final o in objects) o.toJson()]
      },
    );
    return decodeShape(
      json,
      'POST /channels/$channelId/canvas/objects/batch',
      (map) => [
        for (final o in map['objects'] as List<dynamic>)
          CanvasObject.fromJson(o as Map<String, dynamic>),
      ],
    );
  }

  /// Submits a canvas mutation, idempotent by [id] like [placeCanvasObject]: a replay answers with the stored op
  /// (`fresh: false`) and publishes nothing. Only the fields that [kind] needs are read; the server 400s the rest.
  Future<CanvasOpResult> submitCanvasOp(
    String channelId, {
    required String id,
    required String kind,
    List<String>? objectIds,
    int? beforeSeq,
    CanvasClearScope? clearScope,
    String? targetOp,
    String? objectId,
    double? x,
    double? y,
    double? w,
    double? h,
    int? zIndex,
    Map<String, Object?>? props,
  }) async {
    final json = await send(
      'POST',
      '/channels/$channelId/canvas/ops',
      body: {
        'id': id,
        'kind': kind,
        if (objectIds != null) 'object_ids': objectIds,
        if (beforeSeq != null) 'before_seq': beforeSeq,
        if (clearScope != null && clearScope.kinds.isNotEmpty)
          'kinds': clearScope.kinds,
        if (clearScope?.authorId != null) 'author_id': clearScope!.authorId,
        if (targetOp != null) 'target_op': targetOp,
        if (objectId != null) 'object_id': objectId,
        if (x != null) 'x': x,
        if (y != null) 'y': y,
        if (w != null) 'w': w,
        if (h != null) 'h': h,
        if (zIndex != null) 'z_index': zIndex,
        if (props != null) 'props': props,
      },
    );
    return decodeShape(
        json, 'POST /channels/$channelId/canvas/ops', CanvasOpResult.fromJson);
  }

  /// Submits up to 200 `move`, `edit`, `remove` and `reorder` ops in one transaction, all or nothing.
  ///
  /// Each [CanvasOpInput.id] is an idempotency key, so a retried batch answers with the stored ops.
  Future<List<CanvasOpResult>> submitCanvasOpBatch(
    String channelId,
    List<CanvasOpInput> ops,
  ) async {
    final json = await send(
      'POST',
      '/channels/$channelId/canvas/ops/batch',
      body: {
        'ops': [for (final op in ops) op.toJson()]
      },
    );
    return decodeShape(
      json,
      'POST /channels/$channelId/canvas/ops/batch',
      (map) => [
        for (final op in map['ops'] as List<dynamic>)
          CanvasOpResult.fromJson(op as Map<String, dynamic>),
      ],
    );
  }

  /// Pages the canvas op stream from [afterSeq] (exclusive): the catch-up
  /// feed a client reconciling after a drop or a reconnect reads, rather
  /// than a full viewport re-read.
  ///
  /// With [wait] seconds the server holds an otherwise empty answer open for
  /// the next op, for clients that cannot keep a socket.
  Future<CanvasOpsPage> canvasOps(
    String channelId, {
    required int afterSeq,
    int? limit,
    int? wait,
  }) async {
    final query = <String, String>{
      'after_seq': '$afterSeq',
      if (limit != null) 'limit': '$limit',
      if (wait != null) 'wait': '$wait',
    };
    final json = await send(
      'GET',
      '/channels/$channelId/canvas/ops',
      query: query,
    );
    return decodeShape(
        json, 'GET /channels/$channelId/canvas/ops', CanvasOpsPage.fromJson);
  }

  /// Every media slot this channel's canvas currently remembers - a cold
  /// fetch to run once on opening the canvas, before live
  /// `canvas.media_slot.changed` frames keep the picture current.
  Future<CanvasMediaSlotPage> canvasMediaSlots(String channelId) async {
    final json = await send('GET', '/channels/$channelId/canvas/media-slots');
    return decodeShape(json, 'GET /channels/$channelId/canvas/media-slots',
        CanvasMediaSlotPage.fromJson);
  }

  /// Moves, resizes, locks or restacks one participant's tile; [userId] is the participant it represents, not the caller.
  /// Any member who can draw may rearrange any tile, and every field is sent each call because the row is replaced, not merged.
  Future<CanvasMediaSlot> putCanvasMediaSlot(
    String channelId, {
    required String kind,
    required String userId,
    required double x,
    required double y,
    required double w,
    required double h,
    required bool locked,
    required bool sentToBack,
  }) async {
    final json = await send(
      'PUT',
      '/channels/$channelId/canvas/media-slots/$kind/$userId',
      body: {
        'x': x,
        'y': y,
        'w': w,
        'h': h,
        'locked': locked,
        'sent_to_back': sentToBack,
      },
    );
    return decodeShape(
        json,
        'PUT /channels/$channelId/canvas/media-slots/$kind/$userId',
        CanvasMediaSlot.fromJson);
  }

  /// The ids of this channel's live objects locked in place, with the state version they were read at.
  Future<CanvasObjectLockPage> canvasObjectLocks(String channelId) async {
    final json = await send('GET', '/channels/$channelId/canvas/object-locks');
    return decodeShape(
      json,
      'GET /channels/$channelId/canvas/object-locks',
      CanvasObjectLockPage.fromJson,
    );
  }

  /// Locks [objectId] in place: nobody moves, restacks or erases it until it
  /// is unlocked. Its author or a canvas moderator may.
  Future<void> lockCanvasObject(String channelId, String objectId) =>
      send('PUT', '/channels/$channelId/canvas/objects/$objectId/lock');

  /// Unlocks [objectId]; the same rule as [lockCanvasObject].
  Future<void> unlockCanvasObject(String channelId, String objectId) =>
      send('DELETE', '/channels/$channelId/canvas/objects/$objectId/lock');

  /// Deletes [objectId] for good: its author or a canvas moderator may.
  /// Answers the row as it was, so the caller can place it again to undo.
  Future<CanvasObject> purgeCanvasObject(
    String channelId,
    String objectId,
  ) async {
    final json = await send(
      'DELETE',
      '/channels/$channelId/canvas/objects/$objectId',
    );
    return decodeShape(
      json,
      'DELETE /channels/$channelId/canvas/objects/$objectId',
      CanvasObject.fromJson,
    );
  }

  /// Copies [channelId]'s board into a new canvas channel [id], clearing it in
  /// the same transaction when [clearSource] is set.
  ///
  /// [id] keys the whole request: send the same one on a retry and the server
  /// answers the first outcome instead of copying twice. [categoryId] is always
  /// sent; null leaves the copy uncategorised.
  Future<CanvasExportResult> exportCanvas(
    String channelId, {
    required String id,
    required String name,
    required String? categoryId,
    bool voiceEnabled = false,
    bool clearSource = false,
  }) async {
    final json = await send(
      'POST',
      '/channels/$channelId/canvas/export',
      body: {
        'id': id,
        'name': name,
        'category_id': categoryId,
        'voice_enabled': voiceEnabled,
        'clear_source': clearSource,
      },
    );
    return decodeShape(
      json,
      'POST /channels/$channelId/canvas/export',
      CanvasExportResult.fromJson,
    );
  }
}
