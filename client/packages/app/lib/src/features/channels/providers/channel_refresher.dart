// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps the channel listing (and each channel's read marker) current,
/// deduplicating a concurrent refresh into the one already running.
///
/// Split out of `sync_controller.dart`: unlike catch-up and the live socket,
/// this never touches the connection's own state, so it is a seam that does
/// not disturb the reconnect logic around it.
library;

import 'dart:async';

import 'package:slimm_api/api.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_data/data.dart' as local show Channel;

import 'dms.dart';
import '../../../providers/rate_limit_retry.dart';

/// Refreshes both channel listings the server keeps apart, and hydrates
/// their read markers, deduplicating a concurrent caller into the refresh
/// already running rather than starting a second.
class ChannelRefresher {
  ChannelRefresher({
    this.onLost,
    this.onCategoriesNest,
    this.onDmCalls,
    this.onRights,
  });

  /// Told the channels a refresh dropped because the server stopped listing them, by id with their name.
  final void Function(Map<String, String> lost)? onLost;

  /// Told this person's rights in every channel a listing carried.
  final void Function(Map<String, int> rights)? onRights;

  /// Told whether a non-empty category listing came from a server that nests them.
  final void Function(bool nests)? onCategoriesNest;

  /// Told the direct messages the listing says have a call running.
  final void Function(List<String> channelIds)? onDmCalls;

  Future<void>? _inFlight;
  Completer<void>? _trailing;
  _Request? _trailingRequest;

  /// Refreshes both channel listings the server keeps apart: the
  /// deployment's own channels, and the caller's DM conversations (which
  /// `GET /channels` deliberately excludes). Both land in the same local
  /// channel table under the same shape, so everything downstream (the
  /// rail, sync cursors, read state) treats a DM exactly like any other
  /// channel once it is here. Also prunes any channel the server no longer
  /// lists, so one whose view was just revoked leaves the rail rather than
  /// sitting there until sign-out.
  ///
  /// Also replaces the local category list from its own `GET /categories`
  /// request - a separate route from `GET /channels`, since the wire is
  /// additive-only and folding the list into that response would have
  /// reshaped it - on its own store path ([MessageStore.replaceCategories])
  /// rather than folded into [MessageStore.replaceChannels]: a category is
  /// not a channel and never appears in that list, so pruning it there would
  /// wipe every category on the very first refresh. See docs/decisions/
  /// 0006-channel-categories.md.
  ///
  /// Also hydrates each channel's read marker from the server. `ScopeDelta`
  /// carries no read state, so `/sync` can never do this, and
  /// `MessageStore.clear()` wipes the local marker on every sign-out; without
  /// this, a reinstall or a second device shows every channel unread
  /// forever, however recently it was actually read elsewhere.
  /// [isCurrent] is checked immediately before every write, never only on
  /// entry. Three network round trips happen first, and a sign-out landing in
  /// any of those windows clears the store; without this the answer to a
  /// request made by the account signing out lands in the database afterwards
  /// and the next person on the device reads the previous account's channel
  /// list. The caller owns the definition of current, because only it knows
  /// what supersedes it.
  Future<void> refresh(
    SlimmApi api,
    MessageStore store, {
    required bool Function() isCurrent,
    RateLimitWait wait = sleepFor,
  }) async {
    // What was held when the listing was asked for: a channel added locally since (one just created) is neither stale nor lost.
    final before = {for (final c in await store.allChannels()) c.id};
    // Three independent reads issued concurrently, then awaited together; Future.wait rethrows the first failure and consumes the rest, abandoning the write.
    final channelsFuture = api.listChannels();
    final categoriesFuture = api.listCategories();
    final dmsFuture = api.listDirectMessages();
    await Future.wait([channelsFuture, categoriesFuture, dmsFuture]);
    final held = await store.allChannels();
    if (!isCurrent()) return;
    final channels = await channelsFuture;
    final categories = await categoriesFuture;
    final dms = await dmsFuture;
    onRights?.call({for (final c in channels) c.id: c.permissions ?? 0});
    final selfId = api.session.tokens?.userId;
    final all = [
      ...channels,
      ...dms.map((dm) => channelFromDm(dm, selfId: selfId)),
    ];
    final arrived = {
      for (final c in held)
        if (!before.contains(c.id)) c.id,
    };
    await store.replaceChannels(all, alsoKeep: arrived);
    if (!isCurrent()) return;
    onDmCalls?.call([
      for (final dm in dms)
        if (dm.inCall) dm.channelId,
    ]);
    final lost = lostChannels(
      [
        for (final c in held)
          if (before.contains(c.id)) c,
      ],
      {for (final c in all) c.id},
    );
    if (lost.isNotEmpty) onLost?.call(lost);
    await store.replaceCategories(categories);
    if (categories.isNotEmpty) {
      onCategoriesNest?.call(categories.first.serverNests);
    }

    await _hydrateReadMarkers(api, store, isCurrent: isCurrent, wait: wait);
  }

  /// One `GET /read-states` for every channel, not one request per channel:
  /// each of those spends an `AuthedRead` token, and a deployment past about
  /// forty channels ran the bucket dry on the sign-in alone. Best-effort, as
  /// the per-channel reads were: a failure leaves every channel reading
  /// unread until the next refresh.
  Future<void> _hydrateReadMarkers(
    SlimmApi api,
    MessageStore store, {
    required bool Function() isCurrent,
    required RateLimitWait wait,
  }) async {
    final List<ChannelReadState> states;
    try {
      states = await retryWhenRateLimited(api.listReadStates, wait: wait);
    } on NotFoundException catch (error, stack) {
      AppLog.swallowed(
        LogTag.ui,
        'This server does not support read markers; skipping them',
        error,
        stack,
      );
      await _hydratePerChannel(api, store, isCurrent: isCurrent);
      return;
    } on ApiException catch (error, stack) {
      reportFailure(LogTag.ui, 'load read markers', error, stack);
      return;
    }
    if (!isCurrent()) return;
    await store.setReadMarkers([
      for (final read in states)
        (
          channelId: read.channelId,
          seq: read.state.lastReadSeq,
          manuallyUnread: read.state.manuallyUnread,
        ),
    ]);
    await _sendMarkersAhead(api, store, states, isCurrent: isCurrent);
  }

  /// Sends the server each marker this device holds ahead of it.
  ///
  /// Reading moves the local marker first, so a send that failed, or a channel
  /// read while offline, leaves the server behind with nothing to retry it:
  /// the marker only moves forward, so hydration never notices, and every
  /// other device keeps the channel unread. Best-effort and capped; whatever
  /// is left is sent by the next refresh.
  ///
  /// A channel the server holds marked unread is skipped: marking it read
  /// would clear that mark, which is newer than any debt left here.
  Future<void> _sendMarkersAhead(
    SlimmApi api,
    MessageStore store,
    List<ChannelReadState> states, {
    required bool Function() isCurrent,
  }) async {
    final server = {
      for (final s in states)
        if (!s.state.manuallyUnread) s.channelId: s.state.lastReadSeq,
    };
    final ahead = [
      for (final channel in await store.allChannels())
        if (server[channel.id] case final seq? when channel.lastReadSeq > seq)
          channel,
    ];
    for (final channel in ahead.take(_markersAheadPerRefresh)) {
      if (!isCurrent()) return;
      try {
        await api.markRead(channelId: channel.id, seq: channel.lastReadSeq);
      } on ApiException catch (error, stack) {
        reportFailure(LogTag.ui, 'save the read position', error, stack);
        return;
      }
    }
  }

  /// A server that predates `GET /read-states` answers 404 to it, and only
  /// the per-channel route can hydrate its markers. One channel's failure
  /// must not stop the rest.
  Future<void> _hydratePerChannel(
    SlimmApi api,
    MessageStore store, {
    required bool Function() isCurrent,
  }) async {
    final channels = await store.allChannels();
    if (!isCurrent()) return;
    await Future.wait(
      channels.map((channel) async {
        try {
          final read = await api.readState(channel.id);
          if (!isCurrent()) return;
          await store.setReadMarker(
            channel.id,
            read.lastReadSeq,
            manuallyUnread: read.manuallyUnread,
          );
        } on ApiException catch (error, stack) {
          reportFailure(
            LogTag.ui,
            'load the read marker for a channel',
            error,
            stack,
          );
          // Best-effort: the next refresh retries; until then it just reads as unread.
        }
      }),
    );
  }

  /// [refresh], but a concurrent caller joins the one already running
  /// instead of starting a second. For a caller that only needs the listing
  /// to be current by the time the run ends, such as a message in a channel
  /// not held yet.
  Future<void> refreshOnce(
    SlimmApi api,
    MessageStore store, {
    required bool Function() isCurrent,
  }) => _inFlight ?? _start(_Request(api, store, isCurrent));

  /// [refreshOnce] for a caller told that server state just changed. The
  /// running refresh may already have read the old state, so a caller
  /// arriving mid-run waits on one trailing run instead of joining it.
  Future<void> refreshAfterChange(
    SlimmApi api,
    MessageStore store, {
    required bool Function() isCurrent,
  }) {
    if (_inFlight == null) return _start(_Request(api, store, isCurrent));
    _trailingRequest = _Request(api, store, isCurrent);
    return (_trailing ??= Completer<void>()).future;
  }

  Future<void> _start(_Request request) {
    late final Future<void> run;
    run = refresh(request.api, request.store, isCurrent: request.isCurrent)
        .whenComplete(() {
          if (identical(_inFlight, run)) _inFlight = null;
          _startTrailing();
        });
    return _inFlight = run;
  }

  void _startTrailing() {
    final waiting = _trailing;
    final request = _trailingRequest;
    // A newer run is in flight: it may have listed before the change, so it picks the request up when it ends.
    if (waiting != null && request != null && _inFlight != null) return;
    _trailing = null;
    _trailingRequest = null;
    if (waiting == null || request == null) {
      waiting?.complete();
      return;
    }
    _start(request).then(waiting.complete, onError: waiting.completeError);
  }

  /// Stops a later caller joining a refresh started before it, without
  /// cancelling that refresh: its own [isCurrent] is what stops its writes.
  /// Sharing across that boundary would hand a caller from the new session a
  /// future guarded by the old one's predicate, which aborts, so the work it
  /// asked for silently never happens.
  void discardInFlight() {
    _inFlight = null;
    _trailingRequest = null;
    _trailing?.complete();
    _trailing = null;
  }
}

/// Most markers one refresh sends, so a store far ahead cannot spend the write limit.
const _markersAheadPerRefresh = 25;

class _Request {
  const _Request(this.api, this.store, this.isCurrent);
  final SlimmApi api;
  final MessageStore store;
  final bool Function() isCurrent;
}

/// The channels in [held] that [listed] no longer has, by id with their name.
/// Threads are never listed and DMs and rooms leave by other paths, so neither counts.
Map<String, String> lostChannels(
  List<local.Channel> held,
  Set<String> listed,
) => {
  for (final c in held)
    if (!listed.contains(c.id) &&
        c.parentMessageId == null &&
        c.roomOwnerId == null &&
        c.kind != 'dm' &&
        c.name.isNotEmpty)
      c.id: c.name,
};
