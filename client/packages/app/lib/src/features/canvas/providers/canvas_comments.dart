// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Comment threads on canvas objects (decision 0146): the per-object counts a board draws as badges,
/// and the one thread a person has open. Both read once, then follow `canvas.comment.changed` frames.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../ids.dart';
import '../../../providers/live_events.dart';
import '../../../providers/providers.dart';
import '../../../providers/server_info.dart';
import '../../../providers/sync_controller.dart';
import '../../members/providers/blocks_controller.dart';

/// Whether this server keeps comment threads, so a client hides the whole surface when it does not.
final canvasCommentsEnabledProvider = Provider.autoDispose<bool>(
  (ref) =>
      ref.watch(serverInfoProvider).valueOrNull?.supportsCanvasComments ??
      false,
);

/// One commented object: how many live comments, whether resolved, and whether one names this viewer.
class CanvasObjectComments {
  const CanvasObjectComments({
    required this.count,
    required this.resolved,
    this.mentionsMe = false,
  });

  final int count;
  final bool resolved;

  /// A comment arrived naming this viewer since they last opened the thread; never read from the server.
  final bool mentionsMe;

  CanvasObjectComments copyWith({
    int? count,
    bool? resolved,
    bool? mentionsMe,
  }) => CanvasObjectComments(
    count: count ?? this.count,
    resolved: resolved ?? this.resolved,
    mentionsMe: mentionsMe ?? this.mentionsMe,
  );
}

typedef CanvasCommentCountsState = Map<String, CanvasObjectComments>;

/// [counts] with [frame] applied; a thread that drops to no comments leaves the map.
CanvasCommentCountsState applyCommentFrame(
  CanvasCommentCountsState counts,
  api.CanvasCommentChanged frame, {
  String? selfId,
}) {
  final held = counts[frame.objectId];
  final next = {...counts};
  switch (frame.action) {
    case api.CanvasCommentAction.created:
      final mentioned =
          selfId != null &&
          frame.comment?.authorId != selfId &&
          (frame.comment?.mentions.contains(selfId) ?? false);
      next[frame.objectId] =
          (held ?? const CanvasObjectComments(count: 0, resolved: false))
              .copyWith(
                count: (held?.count ?? 0) + 1,
                resolved: frame.reopened ? false : held?.resolved ?? false,
                mentionsMe: (held?.mentionsMe ?? false) || mentioned,
              );
    case api.CanvasCommentAction.deleted:
      if (held == null) return counts;
      if (held.count <= 1) {
        next.remove(frame.objectId);
      } else {
        next[frame.objectId] = held.copyWith(count: held.count - 1);
      }
    case api.CanvasCommentAction.resolved:
    case api.CanvasCommentAction.reopened:
      if (held == null) return counts;
      next[frame.objectId] = held.copyWith(
        resolved: frame.action == api.CanvasCommentAction.resolved,
      );
    case api.CanvasCommentAction.edited:
      return counts;
  }
  return next;
}

/// The board's badges: counts per object, replaced by a read on open and every reconnect.
class CanvasCommentCountsController
    extends AutoDisposeFamilyNotifier<CanvasCommentCountsState, String> {
  bool _disposed = false;
  int _generation = 0;

  /// The state version of the last read: a frame at or below it is already in the counts.
  int _floor = 0;

  /// Frames that arrived while a read was in flight, replayed over what it returns.
  List<api.CanvasCommentChanged>? _inFlight;

  @override
  CanvasCommentCountsState build(String channelId) {
    _disposed = false;
    final events = ref.read(liveEventsProvider).listen(_onEvent);
    ref.onDispose(() {
      _disposed = true;
      unawaited(events.cancel());
    });
    ref.listen<SyncStatus>(syncControllerProvider, (previous, next) {
      if (next == SyncStatus.live && previous != SyncStatus.live) {
        unawaited(load());
      }
    });
    if (ref.watch(canvasCommentsEnabledProvider)) {
      // The server counts per reader, so a block or unblock changes the answer.
      ref.listen(blocksProvider.select((s) => s.ids), (previous, next) {
        if (!setEquals(previous, next)) unawaited(load());
      });
      Future<void>.microtask(load);
    }
    return const {};
  }

  /// Reads the counts again; a server without comments leaves the board bare.
  Future<void> load() async {
    if (!ref.read(canvasCommentsEnabledProvider)) return;
    final generation = ++_generation;
    _inFlight = [];
    try {
      final page = await ref.read(apiProvider).canvasCommentCounts(arg);
      if (_disposed || generation != _generation) return;
      var next = {
        for (final o in page.objects)
          o.objectId: CanvasObjectComments(
            count: o.count,
            resolved: o.resolved,
            mentionsMe: state[o.objectId]?.mentionsMe ?? false,
          ),
      };
      final selfId = ref.read(meProvider).valueOrNull?.id;
      _floor = page.version;
      for (final frame in _inFlight ?? const <api.CanvasCommentChanged>[]) {
        if (_isKnown(frame)) continue;
        next = applyCommentFrame(next, frame, selfId: selfId);
      }
      state = next;
    } on Object catch (error, stack) {
      api.reportFailure(
        api.LogTag.ui,
        'read canvas comment counts',
        error,
        stack,
      );
    } finally {
      if (generation == _generation) _inFlight = null;
    }
  }

  /// Reads again after this viewer's own write, so the badge never waits on a frame that may not come.
  Future<void> refresh() => load();

  /// The viewer opened [objectId]'s thread, so its mention marker has done its job.
  void markSeen(String objectId) {
    final held = state[objectId];
    if (held == null || !held.mentionsMe) return;
    state = {...state, objectId: held.copyWith(mentionsMe: false)};
  }

  bool _isKnown(api.CanvasCommentChanged frame) =>
      frame.version != 0 && frame.version <= _floor;

  /// A blocked person's comment is not counted, and a removal does not say whose it was.
  bool _touchesHidden(api.CanvasCommentChanged frame) {
    if (!ref.read(canvasCommentsEnabledProvider)) return false;
    final blocked = ref.read(blocksProvider).ids;
    if (blocked.isEmpty) return false;
    return frame.action == api.CanvasCommentAction.deleted ||
        (frame.action == api.CanvasCommentAction.created &&
            blocked.contains(frame.comment?.authorId));
  }

  void _onEvent(api.ServerEvent event) {
    if (event is! api.CanvasCommentChanged || event.channelId != arg) return;
    if (_touchesHidden(event)) {
      if (!_isKnown(event)) unawaited(load());
      return;
    }
    _inFlight?.add(event);
    if (_isKnown(event)) return;
    state = applyCommentFrame(
      state,
      event,
      selfId: ref.read(meProvider).valueOrNull?.id,
    );
  }
}

final canvasCommentCountsProvider = NotifierProvider.autoDispose
    .family<CanvasCommentCountsController, CanvasCommentCountsState, String>(
      CanvasCommentCountsController.new,
    );

/// A thread as last read, for the panel that shows it.
class CanvasThreadState {
  const CanvasThreadState({
    this.loaded = false,
    this.failed = false,
    this.comments = const [],
    this.resolved = false,
  });

  final bool loaded;

  /// The read failed; the panel shows an error with a retry rather than an empty thread.
  final bool failed;
  final List<api.CanvasComment> comments;
  final bool resolved;

  CanvasThreadState copyWith({
    bool? loaded,
    bool? failed,
    List<api.CanvasComment>? comments,
    bool? resolved,
  }) => CanvasThreadState(
    loaded: loaded ?? this.loaded,
    failed: failed ?? this.failed,
    comments: comments ?? this.comments,
    resolved: resolved ?? this.resolved,
  );
}

/// [thread] with [frame] applied; a comment already held by id is never added twice.
CanvasThreadState applyThreadFrame(
  CanvasThreadState thread,
  api.CanvasCommentChanged frame,
) {
  final comment = frame.comment;
  switch (frame.action) {
    case api.CanvasCommentAction.created:
      if (comment == null) return thread;
      final held = thread.comments.any((c) => c.id == comment.id);
      return thread.copyWith(
        comments: held ? thread.comments : [...thread.comments, comment],
        resolved: frame.reopened ? false : thread.resolved,
      );
    case api.CanvasCommentAction.edited:
      if (comment == null) return thread;
      return thread.copyWith(
        comments: [
          for (final c in thread.comments) c.id == comment.id ? comment : c,
        ],
      );
    case api.CanvasCommentAction.deleted:
      return thread.copyWith(
        comments: [
          for (final c in thread.comments)
            if (c.id != frame.commentId) c,
        ],
      );
    case api.CanvasCommentAction.resolved:
      return thread.copyWith(resolved: true);
    case api.CanvasCommentAction.reopened:
      return thread.copyWith(resolved: false);
  }
}

/// The thread on one object: `(channelId, objectId)`.
typedef CanvasThreadKey = ({String channelId, String objectId});

class CanvasThreadController
    extends AutoDisposeFamilyNotifier<CanvasThreadState, CanvasThreadKey> {
  bool _disposed = false;
  int _generation = 0;
  int _floor = 0;
  List<api.CanvasCommentChanged>? _inFlight;

  /// Held for a write made as the panel closes, when `ref` can no longer be read.
  late api.SlimmApi _client;

  @override
  CanvasThreadState build(CanvasThreadKey arg) {
    _disposed = false;
    _client = ref.watch(apiProvider);
    final events = ref.read(liveEventsProvider).listen(_onEvent);
    ref.onDispose(() {
      _disposed = true;
      unawaited(events.cancel());
    });
    ref.listen<SyncStatus>(syncControllerProvider, (previous, next) {
      if (next == SyncStatus.live && previous != SyncStatus.live) {
        unawaited(load());
      }
    });
    Future<void>.microtask(load);
    return const CanvasThreadState();
  }

  Future<void> load() async {
    final generation = ++_generation;
    _inFlight = [];
    try {
      final page = await ref
          .read(apiProvider)
          .canvasComments(arg.channelId, arg.objectId);
      if (_disposed || generation != _generation) return;
      var next = CanvasThreadState(
        loaded: true,
        comments: page.comments,
        resolved: page.resolved,
      );
      _floor = page.version;
      for (final frame in _inFlight ?? const <api.CanvasCommentChanged>[]) {
        if (frame.version != 0 && frame.version <= _floor) continue;
        next = applyThreadFrame(next, frame);
      }
      state = next;
    } on Object catch (error, stack) {
      api.reportFailure(
        api.LogTag.ui,
        'read a canvas comment thread',
        error,
        stack,
      );
      if (!_disposed && generation == _generation) {
        state = state.copyWith(failed: true);
      }
    } finally {
      if (generation == _generation) _inFlight = null;
    }
  }

  void _onEvent(api.ServerEvent event) {
    if (event is! api.CanvasCommentChanged ||
        event.channelId != arg.channelId ||
        event.objectId != arg.objectId) {
      return;
    }
    _inFlight?.add(event);
    if (event.version != 0 && event.version <= _floor) return;
    if (state.loaded) state = applyThreadFrame(state, event);
  }

  /// Adds a comment; the answer lands in the thread at once, and a frame for the same id adds nothing.
  Future<void> post(String body, {String? id}) async {
    final created = await _client.createCanvasComment(
      arg.channelId,
      arg.objectId,
      id: id ?? newCanvasCommentId(),
      body: body,
    );
    _applyOwn(api.CanvasCommentAction.created, comment: created);
  }

  Future<void> edit(String commentId, String body) async {
    final edited = await _client.editCanvasComment(
      arg.channelId,
      arg.objectId,
      commentId,
      body: body,
    );
    _applyOwn(api.CanvasCommentAction.edited, comment: edited);
  }

  Future<void> remove(String commentId) async {
    await ref
        .read(apiProvider)
        .deleteCanvasComment(arg.channelId, arg.objectId, commentId);
    _applyOwn(api.CanvasCommentAction.deleted, commentId: commentId);
  }

  Future<void> setResolved(bool resolved) async {
    final client = ref.read(apiProvider);
    await (resolved
        ? client.resolveCanvasComments(arg.channelId, arg.objectId)
        : client.reopenCanvasComments(arg.channelId, arg.objectId));
    _applyOwn(
      resolved
          ? api.CanvasCommentAction.resolved
          : api.CanvasCommentAction.reopened,
    );
  }

  void _applyOwn(
    api.CanvasCommentAction action, {
    api.CanvasComment? comment,
    String? commentId,
  }) {
    if (_disposed) return;
    final reopened =
        action == api.CanvasCommentAction.created && state.resolved;
    state = applyThreadFrame(
      state,
      api.CanvasCommentChanged(
        channelId: arg.channelId,
        objectId: arg.objectId,
        action: action,
        comment: comment,
        commentId: commentId,
        reopened: reopened,
      ),
    );
    unawaited(
      ref.read(canvasCommentCountsProvider(arg.channelId).notifier).refresh(),
    );
  }
}

final canvasThreadProvider = NotifierProvider.autoDispose
    .family<CanvasThreadController, CanvasThreadState, CanvasThreadKey>(
      CanvasThreadController.new,
    );
