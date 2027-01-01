// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who is in a voice channel the caller has not joined, kept current by
/// polling, now nudged promptly by a live event rather than waiting out the
/// interval.
///
/// `autoDispose` and keyed per channel, so this only ever polls a channel a
/// rail row is actually rendering right now; scrolling one away or switching
/// servers cancels its timer with it. Ordinary rebuilds of that row do not
/// restart the poll: Riverpod caches the stream by channel id, so only the
/// interval below governs the network's steady-state cost.
library;

import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/app_lifecycle.dart';
import '../../../providers/live_events.dart';
import '../../../providers/providers.dart';
import '../../../providers/sync_controller.dart';
import '../../../sync/providers/sync_settling.dart';
import '../../channels/providers/mounted_channels.dart';
import 'voice_roster_reads.dart';

/// How often an unjoined voice channel's roster is re-fetched. A real round
/// trip to the server's SFU, not a cheap read, so this stays well clear of a
/// per-frame or per-rebuild cost.
const voiceRosterPollInterval = Duration(seconds: 15);

/// The poll interval while the socket is live: events already nudge a refetch,
/// so the poll is only a backstop.
const voiceRosterLiveInterval = Duration(seconds: 60);

/// The wait before the one quick retry of a fetch that was meant to refresh a stale roster.
const voiceRosterStaleRetry = Duration(seconds: 2);

/// How long one roster request may run before it counts as a failure, so a hung connection cannot freeze the poll.
const voiceRosterRequestTimeout = Duration(seconds: 8);

/// How long the app must have been hidden before its roster counts as stale on return; shorter than a poll, nothing is likely to have changed.
const voiceRosterStaleAfterHidden = voiceRosterPollInterval;

/// The longest a failing poll backs off to.
const voiceRosterMaxBackoff = Duration(minutes: 2);

/// What a pre-join surface says while the roster is unknown, whether it has not answered yet or is failing.
const voiceRosterUnknownLine = "Can't see who is here.";

/// The clock the hidden-time check reads, so a test can move it.
final voiceRosterClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

/// Whether the live socket is up, so events can be trusted to nudge the roster.
final voiceRosterSocketLiveProvider = Provider<bool>(
  (ref) => ref.watch(syncControllerProvider) == SyncStatus.live,
);

/// The wait before the next poll after [failures] unbroken failures.
///
/// While [awaitingFresh] (the roster may have missed events and has not been
/// refreshed since) the first retry is quick and the backstop is the short
/// interval even on a live socket.
Duration voiceRosterDelay({
  required bool live,
  required int failures,
  bool awaitingFresh = false,
}) {
  if (failures > 0) {
    if (awaitingFresh && failures == 1) return voiceRosterStaleRetry;
    final factor = 1 << (failures - 1).clamp(0, 10);
    final backoff = voiceRosterPollInterval * factor;
    return backoff > voiceRosterMaxBackoff ? voiceRosterMaxBackoff : backoff;
  }
  return live && !awaitingFresh
      ? voiceRosterLiveInterval
      : voiceRosterPollInterval;
}

/// Consecutive non-`NotConfigured` failures before this stops treating the
/// SFU as merely having a bad tick and surfaces it as an [AsyncValue] error
/// instead - the [AsyncValue.hasError] a caller can check to tell "have not
/// heard back yet" apart from "have been asking and it keeps failing", per
/// `docs/reports/screen-review/voice.md`'s own request for a distinct state
/// here rather than staying silent forever. One flaky tick is not this; a
/// short unbroken run of them is.
const persistentRosterFailureThreshold = 3;

/// Failures of a refresh that was meant to replace a stale roster before it is an error: the fetch and its quick retry.
const staleRosterFailureThreshold = 2;

/// Whether [channelId]'s roster may have missed events since its last answer, so it must not be shown as current.
final voiceRosterStaleProvider = StateProvider.autoDispose.family<bool, String>(
  (ref, channelId) => false,
);

/// [voiceRosterProvider] as a screen should read it.
///
/// While the roster is stale the last list stays on screen as a loading value, and only a refresh that failed
/// (the quick retry included) drops it for the error.
final currentVoiceRosterProvider = Provider.autoDispose
    .family<AsyncValue<List<api.VoiceRosterParticipant>>, String>((
      ref,
      channelId,
    ) {
      final raw = ref.watch(voiceRosterProvider(channelId));
      if (!ref.watch(voiceRosterStaleProvider(channelId))) return raw;
      final error = raw.error;
      return error == null
          ? const AsyncLoading<List<api.VoiceRosterParticipant>>()
                .copyWithPrevious(raw)
          : AsyncError(error, raw.stackTrace ?? StackTrace.empty);
    });

/// When [channelId]'s call started by the server's clock, as of the last
/// roster poll; null for an empty room or a server that does not say.
final voiceRosterStartProvider = StateProvider.family<DateTime?, String>(
  (ref, channelId) => null,
);

/// When each channel's roster last listed this account itself, which the
/// per-channel roster hides; the join check reads it to spot a call open on
/// another device.
final voiceSelfSeenProvider = StateProvider<Map<String, DateTime>>(
  (ref) => const {},
);

/// This account's own entry in [channelId]'s room while it is in the call on another device, else null.
///
/// The per-channel roster hides this account, so a surface that shows the
/// call (the rail) reads it here and marks it as elsewhere.
final voiceSelfElsewhereProvider =
    StateProvider.family<api.VoiceRosterParticipant?, String>(
      (ref, channelId) => null,
    );

/// Who the server reports as connected to [channelId]'s voice room.
///
/// A hidden participant is never in this list for any viewer but themselves;
/// the server enforces that, not this provider. An empty, present list means
/// a checked, genuinely empty room; [AsyncLoading] means not known yet, and
/// those two must not be rendered the same way.
///
/// This client's own identity is dropped from every answer, always. Whether
/// this client is in the call is `voiceControllerProvider`'s job, driven by
/// the live session, never this roster's: the SFU only reaps a dead
/// connection on its own schedule, and the heartbeat sweep (see
/// `crates/slimm-server/src/voice/heartbeat.rs`) is a bounded backstop for
/// that, not an instant one, so a client relaunched moments after being
/// killed can poll this and still see the identity it just lost. Rendering
/// that back as "you are in this call" is exactly the bug filtering it out
/// here fixes; see `voice_roster_test.dart` and
/// `channel_rail_voice_roster_test.dart`.
///
/// A channel with no voice configured closes the stream on its first answer
/// rather than polling a server that will only ever say the same thing
/// again, which is why [AsyncLoading] is also what a text-only deployment
/// settles on forever. A single transient failure - unreachable SFU, a blip
/// in authentication - adds nothing this tick and simply waits for the next
/// one, so the last roster this client actually saw stays on screen instead
/// of being cleared to looking empty. [persistentRosterFailureThreshold]
/// unbroken failures in a row is no longer "this tick's bad luck" though,
/// and surfaces as [AsyncValue.hasError] - a caller can check that
/// alongside [AsyncValue.valueOrNull] (which the error keeps, if there was
/// one) to tell a genuinely broken poll apart from one that just has not
/// answered yet.
///
/// `voice.activity` (`api.VoiceActivityChanged`) refreshes this promptly
/// rather than leaving a join or hangup to surface on the next poll tick, up
/// to [voiceRosterPollInterval] later. It names no participant - see the
/// event's own doc comment - so this is a nudge to re-ask, exactly what a
/// stray or duplicate frame already costs nothing extra to trigger.
///
/// While the connection is being made or checked ([syncSettlingProvider]) a
/// first or a waking read waits for it, since going live reads again anyway.
/// The channel whose page is open does not wait, and does not queue behind
/// the rail's.
///
/// `voice.participant_joined`/`_left`/`screen_share_changed` nudge the same
/// way, on deployments with LiveKit's webhook configured (see
/// docs/decisions/0032-voice-participant-webhooks.md); a re-poll rather than
/// a targeted merge, since it is the one code path that already has to
/// handle the appear-offline filter and the persistent-failure state above.
final voiceRosterProvider = StreamProvider.autoDispose
    .family<List<api.VoiceRosterParticipant>, String>((ref, channelId) {
      final client = ref.watch(apiProvider);
      final controller = StreamController<List<api.VoiceRosterParticipant>>();
      final openPages = ref.read(openVoiceChannelsProvider);
      final poller = _RosterPoller(
        client,
        channelId,
        controller,
        isLive: () => ref.read(voiceRosterSocketLiveProvider),
        isVisible: () => isWindowVisible(ref.read(appLifecycleProvider)),
        isSettling: () => ref.read(syncSettlingProvider),
        isOpen: () => openPages.isOpen(channelId),
        reads: ref.read(voiceRosterReadsProvider),
        now: ref.read(voiceRosterClockProvider),
        onCallStart: (start) =>
            ref.read(voiceRosterStartProvider(channelId).notifier).state =
                start,
        onSelf: (self) => _markSelf(ref, channelId, self),
        onStale: (stale) =>
            ref.read(voiceRosterStaleProvider(channelId).notifier).state =
                stale,
      );
      poller.tickOnceSettled();
      openPages.addListener(poller.stopWaitingIfOpen);

      ref.listen<bool>(syncSettlingProvider, (_, settling) {
        if (!settling) poller.stopWaiting();
      });
      ref.listen<bool>(voiceRosterSocketLiveProvider, (_, _) {
        poller.reschedule();
      });
      ref.listen<int>(syncResyncProvider, (_, _) {
        if (!poller.isVisible()) return;
        poller.markStale();
        unawaited(poller.tick());
      });

      ref.listen<AppLifecycleState>(appLifecycleProvider, (was, now) {
        final visible = isWindowVisible(now);
        if (was != null && isWindowVisible(was) == visible) return;
        if (visible) {
          poller.resume();
        } else {
          poller.pause();
        }
      });

      final liveSub = ref.read(liveEventsProvider).listen((event) {
        if (_eventChannelId(event) == channelId && poller.isVisible()) {
          unawaited(poller.tick());
        }
      });

      ref.onDispose(() {
        openPages.removeListener(poller.stopWaitingIfOpen);
        poller.dispose();
        unawaited(liveSub.cancel());
        unawaited(controller.close());
      });

      return controller.stream;
    });

void _markSelf(Ref ref, String channelId, api.VoiceRosterParticipant? self) {
  final present = self != null;
  ref.read(voiceSelfElsewhereProvider(channelId).notifier).state = self;
  final notifier = ref.read(voiceSelfSeenProvider.notifier);
  final seen = {...notifier.state};
  if (present) {
    seen[channelId] = DateTime.now();
  } else {
    seen.remove(channelId);
  }
  notifier.state = seen;
}

String? _eventChannelId(api.ServerEvent event) => switch (event) {
  api.VoiceActivityChanged(:final channelId) => channelId,
  api.VoiceParticipantJoined(:final channelId) => channelId,
  api.VoiceParticipantLeft(:final channelId) => channelId,
  api.VoiceScreenShareChanged(:final channelId) => channelId,
  _ => null,
};

class _RosterPoller {
  _RosterPoller(
    this._client,
    this._channelId,
    this._controller, {
    required this.isLive,
    required this.isVisible,
    required this.isSettling,
    required this.isOpen,
    required this.reads,
    required this.now,
    required this.onCallStart,
    required this.onSelf,
    required this.onStale,
  });

  final api.SlimmApi _client;
  final String _channelId;
  final StreamController<List<api.VoiceRosterParticipant>> _controller;
  final bool Function() isLive;
  final bool Function() isVisible;
  final bool Function() isSettling;
  final bool Function() isOpen;
  final VoiceRosterReads reads;
  final DateTime Function() now;
  DateTime? _hiddenAt;
  final void Function(DateTime? start) onCallStart;
  final void Function(api.VoiceRosterParticipant? self) onSelf;
  final void Function(bool stale) onStale;
  Timer? _timer;
  Timer? _deadline;
  bool _awaitingFresh = false;
  bool _stopped = false;
  int _consecutiveFailures = 0;
  bool _inFlight = false;
  bool _askedAgain = false;
  bool _waiting = false;
  Completer<void>? _openedInQueue;
  final _gone = Completer<void>();

  /// A deadline [dispose] can cancel, so a request that never answers leaves no timer behind.
  Future<T> _withDeadline<T>(Future<T> request) {
    final result = Completer<T>();
    _deadline = Timer(voiceRosterRequestTimeout, () {
      if (!result.isCompleted) result.completeError(TimeoutException(null));
    });
    request.then(
      (value) {
        if (!result.isCompleted) result.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        if (!result.isCompleted) result.completeError(error, stack);
      },
    );
    return result.future.whenComplete(() => _deadline?.cancel());
  }

  /// Reads now and alone for an open page; a row of the rail shares the read of those that ask with it.
  Future<void> _pollInTurn() async {
    final read = isOpen() ? _alone : _asRow;
    await Future.any([_poll(read), _gone.future]);
  }

  Future<api.VoiceRoster?> _alone() =>
      _withDeadline(_client.voiceRosterSnapshot(_channelId));

  /// The rows the shared answer does not cover take turns, and one that left the screen gives its turn back at once.
  Future<api.VoiceRoster?> _asRow() async {
    final shared = await _withDeadline(reads.together(_channelId));
    if (shared != null || _stopped) return shared;
    final turn = reads.turns.acquire();
    final opened = _openedInQueue = Completer<void>();
    await Future.any([turn, opened.future, _gone.future]);
    try {
      if (_stopped) return null;
      return await Future.any([_alone(), _gone.future.then((_) => null)]);
    } finally {
      unawaited(turn.then((_) => reads.turns.release()));
    }
  }

  Future<void> _poll(Future<api.VoiceRoster?> Function() read) async {
    try {
      final snapshot = await read();
      if (snapshot == null) return;
      final roster = snapshot.participants;
      _consecutiveFailures = 0;
      final selfId = _client.session.tokens?.userId;
      final visible = selfId == null
          ? roster
          : roster.where((p) => p.userId != selfId).toList(growable: false);
      if (_controller.isClosed) return;
      if (selfId != null) {
        onSelf(
          roster
              .where((p) => p.userId == selfId && p.thisDevice != true)
              .firstOrNull,
        );
      }
      final age = snapshot.callAge;
      onCallStart(
        age == null || roster.isEmpty ? null : DateTime.now().subtract(age),
      );
      _controller.add(visible);
      if (!_askedAgain) {
        _awaitingFresh = false;
        onStale(false);
      }
    } on api.NotConfiguredException catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.voice,
        'Could not refresh who is in the call; will try again',
        error,
        stack,
      );
      dispose();
      unawaited(_controller.close());
    } on Object catch (e) {
      // Unavailable, forbidden, rate-limited or an unreadable body: try again, unless this has gone on long enough to say so.
      _consecutiveFailures++;
      final threshold = _awaitingFresh
          ? staleRosterFailureThreshold
          : persistentRosterFailureThreshold;
      if (_consecutiveFailures >= threshold && !_controller.isClosed) {
        _controller.addError(e);
      }
    }
  }

  // Single-flight: a nudge mid-poll re-asks once after it, so answers cannot reorder.
  Future<void> tick() async {
    _waiting = false;
    _timer?.cancel();
    if (_inFlight) {
      _askedAgain = true;
      return;
    }
    _inFlight = true;
    try {
      await _pollInTurn();
    } finally {
      _inFlight = false;
    }
    if (_askedAgain && !_controller.isClosed) {
      _askedAgain = false;
      await tick();
      return;
    }
    _schedule();
  }

  /// Ticks now, or once the connection being made has settled.
  void tickOnceSettled() {
    if (isSettling() && !isOpen()) {
      _waiting = true;
      _timer?.cancel();
      _timer = Timer(syncSettleLimit, stopWaiting);
      return;
    }
    unawaited(tick());
  }

  /// Also in a hidden window: a row that appears there is read once, as ever.
  void stopWaiting() {
    if (_waiting && !_stopped) unawaited(tick());
  }

  /// The page was opened: its roster goes ahead of whatever it waited for.
  void stopWaitingIfOpen() {
    if (!isOpen()) return;
    final queued = _openedInQueue;
    if (queued != null && !queued.isCompleted) queued.complete();
    stopWaiting();
  }

  void _schedule() {
    _timer?.cancel();
    if (_stopped || !isVisible() || _controller.isClosed) return;
    final delay = voiceRosterDelay(
      live: isLive(),
      failures: _consecutiveFailures,
      awaitingFresh: _awaitingFresh,
    );
    // Reading liveness can find a change, whose listener has just set a timer too.
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(tick()));
  }

  /// The next ask re-reads liveness, for a socket that changed since the timer was set.
  void reschedule() {
    if (!_inFlight && !_waiting) _schedule();
  }

  /// Marks what is on screen as possibly out of date until the next answer lands.
  void markStale() {
    if (_stopped) return;
    _awaitingFresh = true;
    _consecutiveFailures = 0;
    onStale(true);
  }

  /// Back on screen: the list is stale only if the window was away long enough to miss something.
  void resume() {
    final hiddenAt = _hiddenAt;
    _hiddenAt = null;
    if (hiddenAt != null &&
        now().difference(hiddenAt) >= voiceRosterStaleAfterHidden) {
      markStale();
    }
    // After the other listeners of the same change, one of which starts the check of the connection.
    scheduleMicrotask(() {
      if (!_stopped && isVisible()) tickOnceSettled();
    });
  }

  /// Stops asking while nothing is in front of the user; focus resumes with a tick.
  void pause() {
    _hiddenAt ??= now();
    _waiting = false;
    _timer?.cancel();
  }

  void dispose() {
    _stopped = true;
    if (!_gone.isCompleted) _gone.complete();
    _timer?.cancel();
    _deadline?.cancel();
  }
}
