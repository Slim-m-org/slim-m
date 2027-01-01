// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One socket's frames, applied one at a time and in arrival order.
library;

import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:slimm_api/api.dart' as api;

/// Thrown when the socket closes before the connect that opened it finished.
///
/// While a connect is in flight the controller is `connecting`, which its
/// ordinary drop handling ignores, so this is how the loss reaches `start()`.
class SocketClosedDuringConnect implements Exception {
  const SocketClosedDuringConnect();

  @override
  String toString() => 'the socket closed before the connect finished';
}

/// Thrown when more frames arrived during catch-up than the queue will hold.
///
/// The held frames were dropped, so the connect restarts at once and resyncs
/// everything over REST rather than trusting a gap in the live stream.
class FrameBacklogOverflow implements Exception {
  const FrameBacklogOverflow();

  @override
  String toString() => 'too many live frames arrived while catching up';
}

/// How many frames a connect holds during catch-up before it gives up on them.
@visibleForTesting
int heldFrameCap = 5000;

/// How many held-frame overflows in a row restart quietly before the connect is treated as failed.
const maxQuickOverflowRestarts = 3;

/// Whether the store-side handler does anything with [event].
///
/// Everything else is ephemeral or a view signal; it reaches the live-event
/// stream directly, so holding it during catch-up would only fill the cap.
bool isAppliedToStore(api.ServerEvent event) => switch (event) {
  api.MessageCreated() ||
  api.MessageEdited() ||
  api.MessageLinkPreviewsRemoved() ||
  api.MessageEmbedsChanged() ||
  api.MessageAttachmentsChanged() ||
  api.MessageDeleted() ||
  api.ReadStateChanged() ||
  api.NotificationOverrideChanged() ||
  api.CategoryMuteChanged() ||
  api.BlocksChanged() ||
  api.AccountNotificationsChanged() ||
  api.ChannelCreated() ||
  api.ChannelUpdated() ||
  api.ChannelDeleted() ||
  api.OverwriteChanged() ||
  api.MemberTimeoutChanged() ||
  api.OwnerChanged() ||
  api.DmChanged() ||
  api.RoleChanged() ||
  api.MemberRoleChanged() ||
  api.JoinGateChanged() ||
  api.CategoryChanged() ||
  api.SpaceSettingsChanged() ||
  api.ImportedPeopleChanged() ||
  api.SpaceThemesChanged() => true,
  api.ErrorEvent(:final needsResync) => needsResync,
  _ => false,
};

/// Serialises the handling of one socket's frames.
///
/// `Stream.listen` does not wait for an async listener, so without this every
/// frame is handled while the previous one is still awaiting the store, and a
/// handler that reads a cursor, decides and writes it back races the next
/// frame's read. It also holds frames back until [flush], which is how a
/// connect keeps what the socket delivers while it catches up over REST.
class SerialFrameQueue {
  SerialFrameQueue(this._handle, {required this.onError, int? maxHeld})
    : maxHeld = maxHeld ?? heldFrameCap;

  /// The most frames held before [flush]; past it they are dropped and [overflowed] is set.
  final int maxHeld;

  final Future<void> Function(api.ServerEvent event) _handle;

  /// Called for a handler that fails once the queue is live; before that the
  /// failure is thrown out of [flush] to the connect that is draining it.
  final void Function(Object error, StackTrace stack) onError;

  final _pending = Queue<api.ServerEvent>();
  bool _held = true;
  bool _pumping = false;
  final _drained = <Completer<void>>[];

  /// Completes once every frame added so far has been applied, or dropped.
  Future<void> applied() {
    if (!_pumping && _pending.isEmpty) return Future.value();
    final waiter = Completer<void>();
    _drained.add(waiter);
    return waiter.future;
  }

  void _completeDrained() {
    for (final waiter in _drained) {
      waiter.complete();
    }
    _drained.clear();
  }

  /// How many frames are waiting to be applied.
  int get heldCount => _pending.length;

  /// Whether held frames were dropped for exceeding [maxHeld].
  bool overflowed = false;

  /// Whether the socket behind this queue has closed.
  bool closed = false;

  void add(api.ServerEvent event) {
    if (_held && !isAppliedToStore(event)) return;
    if (_held && (overflowed || _pending.length >= maxHeld)) {
      overflowed = true;
      _pending.clear();
      return;
    }
    _pending.add(event);
    if (!_held) unawaited(_pump());
  }

  /// Applies everything held so far, in order, then goes live; throws [FrameBacklogOverflow] if frames were dropped meanwhile.
  ///
  /// A frame arriving while this drains joins the same drain, and the switch
  /// to live happens with no await after the last emptiness check, so no frame
  /// can fall between the drain and the live pump.
  Future<void> flush() async {
    while (_pending.isNotEmpty) {
      await _handle(_pending.removeFirst());
    }
    // Frames dropped while the drain awaited the store are never replayed, so the connect must restart.
    if (overflowed) throw const FrameBacklogOverflow();
    _held = false;
    _completeDrained();
  }

  /// Drops what is still waiting, for a socket that is being torn down.
  void clear() {
    _pending.clear();
    _completeDrained();
  }

  Future<void> _pump() async {
    if (_pumping) return;
    _pumping = true;
    try {
      while (_pending.isNotEmpty) {
        try {
          await _handle(_pending.removeFirst());
        } catch (error, stack) {
          onError(error, stack);
        }
      }
    } finally {
      _pumping = false;
      _completeDrained();
    }
  }
}
