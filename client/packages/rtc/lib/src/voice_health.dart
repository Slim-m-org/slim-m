// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How a call's audio is doing, per person, from the counters `getStats` keeps.
///
/// Thresholds and their basis are in `docs/voice-health.md`.
library;

import 'package:flutter/foundation.dart';

import 'audio_stats.dart';
import 'call_ping_share.dart';
import 'call_link.dart';
import 'voice_reconnect_tracker.dart';
import 'voice_health_intervals.dart';
import 'voice_health_summary.dart';
import 'voice_health_window.dart';
import 'voice_quality_gate.dart';
import 'voice_verdict.dart';

export 'voice_quality_gate.dart';
export 'voice_verdict.dart' show ConnectionCause;

/// Concealed share of a stream at which it is heard as static.
const double kPoorConcealmentShare = 0.05;

/// Concealed share a poor stream must fall under before it counts as recovered.
const double kRecoveredConcealmentShare = 0.03;

/// Mean jitter buffer at which delay is noticeable (plan target at 50 ms jitter).
const double kPoorJitterBufferMs = 160;
const double kRecoveredJitterBufferMs = 120;

/// Round trip at which conversation breaks down (ITU-T G.114 planning ceiling).
const double kPoorRttMs = 400;
const double kRecoveredRttMs = 300;

/// Loss our own audio suffers on the way out, as the far end reports it.
const double kPoorSendLossShare = 0.05;
const double kRecoveredSendLossShare = 0.03;

/// How far back the once-a-minute line and its window look.
const Duration kHealthLogEvery = Duration(seconds: 60);

/// How far back the loss a person is shown looks.
const Duration kRecentLossSpan = Duration(seconds: 15);

/// One person's numbers beside the [cause] they belong to: our own when that
/// cause is ours, else theirs.
typedef ConnectionReading = ({
  ConnectionCause cause,
  int? pingMs,
  double? lossShare,
});

/// The longest history kept per stream for the end-of-call summary.
const int kHealthHistoryCap = 2880;

/// A sampling timer this far behind says the device is not keeping up.
const Duration kTimerLateBy = Duration(seconds: 1);

/// A stream without a new interval for this long has no say any more.
const Duration kStaleAfter = Duration(seconds: 30);

class _Stream {
  _Stream(this.name);

  String name;
  AudioReceiveSample? previousReceive;
  AudioSendSample? previousSend;
  final window = HealthWindow(kHealthLogEvery);
  final recent = HealthWindow(kRecentLossSpan);
  final history = <HealthInterval>[];
  final gate = QualityGate();
  bool present = true;

  /// False for screen-share audio, which says nothing about a voice.
  bool gated = true;
  DateTime? poorSince;
  DateTime? readAt;
  ConnectionCause? held;

  /// Set when the track went missing, until the next minute line names it once.
  bool wentMissing = false;

  /// Why the last read gave nothing, until an interval lands; the minute line names it.
  String? quietReason;

  /// Drops what the live reading and hint were built from, keeping the history.
  void forget(String reason) {
    quietReason = reason;
    previousReceive = null;
    previousSend = null;
    poorSince = null;
    held = null;
    gate.reset();
    window.clear();
    recent.clear();
  }

  void add(HealthInterval interval, DateTime at) {
    quietReason = null;
    readAt = at;
    window.add(interval);
    recent.add(interval);
    history.add(interval);
    if (history.length > kHealthHistoryCap) history.removeAt(0);
  }
}

class VoiceHealth {
  VoiceHealth({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final _remote = <String, _Stream>{};
  _Stream? _local;
  DateTime? _lastLogAt;

  /// Pings told and heard over the call; see [CallPingShare].
  late final CallPingShare pings = CallPingShare(clock: _clock);

  /// Moves on every reading, so what shows [readingFor] knows to look again.
  final ValueNotifier<int> sampled = ValueNotifier(0);

  /// Identities whose tile is marked: theirs for [ConnectionCause.person], and
  /// blaming nobody for [ConnectionCause.unclear]. Empty for any other [cause].
  final ValueNotifier<Set<String>> poorConnections = ValueNotifier(const {});

  /// Whose trouble it is, null while the audio is fine.
  final ValueNotifier<ConnectionCause?> cause = ValueNotifier(null);

  DateTime? _tickedAt;
  DateTime? _lateAt;
  Duration _lateBy = Duration.zero;
  bool _inRound = false;
  final _minuteCauses = <ConnectionCause, String>{};

  /// Round trip to the voice server in whole milliseconds, null before the
  /// first sample and once the call ends.
  final ValueNotifier<int?> pingMs = ValueNotifier(null);

  /// The call's media path and signalling socket, null outside a call; see [CallLink].
  final ValueNotifier<CallLink?> link = ValueNotifier(null);

  /// Where the call's signalling socket connects, for a route check; null outside a call.
  Uri? signalUrl;
  bool _disposed = false;

  /// The SDK's own transport repair, watched; see [ReconnectTracker].
  final ReconnectTracker reconnect = ReconnectTracker();

  double? _localPing;
  double? _remotePing;

  /// The previous call's summary, kept until the next call ends.
  final ValueNotifier<CallHealthSummary?> lastCall = ValueNotifier(null);

  /// What [cause] says about [id], with the numbers that go with it.
  ConnectionReading readingFor(String id) {
    final said = cause.value ?? ConnectionCause.person;
    if (said == ConnectionCause.connection || said == ConnectionCause.device) {
      return (
        cause: said,
        pingMs: _localPing?.round() ?? pingMs.value,
        lossShare: _local?.recent.lossShare,
      );
    }
    final stream = _remote[id];
    return (
      cause: said,
      pingMs: pings.pingOf(id),
      lossShare:
          stream != null && stream.present ? stream.recent.lossShare : null,
    );
  }

  bool get hasData =>
      _remote.values.any((s) => s.history.isNotEmpty) ||
      (_local?.history.isNotEmpty ?? false);

  /// A [gated] false stream is recorded but never flags a poor connection; screen-share audio is one.
  void observeRemote(
    String id,
    String name,
    AudioReceiveSample now, {
    bool gated = true,
  }) {
    _remotePing = now.rttMs;
    _publishPing();
    _tick();
    final stream = _remote.putIfAbsent(id, () => _Stream(name))
      ..name = name
      ..gated = gated
      ..present = true;
    final before = stream.previousReceive;
    if (before == null || wentBackwards(before, now)) {
      stream.previousReceive = now;
      return;
    }
    final interval = receiveInterval(before, now);
    if (interval == null) return;
    stream.previousReceive = now;
    stream.add(interval, _clock());
    final share = interval.concealShare;
    final buffer = interval.bufferMs;
    if (!gated) return;
    _gate(
      stream,
      interval.seconds,
      bad: (share ?? 0) >= kPoorConcealmentShare ||
          (buffer ?? 0) >= kPoorJitterBufferMs,
      clear: (share ?? 0) < kRecoveredConcealmentShare &&
          (buffer ?? 0) < kRecoveredJitterBufferMs,
    );
    _publish();
  }

  void observeLocal(AudioSendSample now) {
    _localPing = now.pingMs;
    _publishPing();
    _tick();
    final stream = _local ??= _Stream('you');
    final before = stream.previousSend;
    if (before == null || sentBackwards(before, now)) {
      stream.previousSend = now;
      return;
    }
    final interval = sendInterval(before, now);
    if (interval == null) return;
    stream.previousSend = now;
    stream.add(interval, _clock());
    final loss = interval.lossShare;
    // The far end's report stands still while we send nothing, as when muted.
    final rtt = interval.receivedPackets > 0 ? interval.rttMs : now.pingMs;
    _gate(
      stream,
      interval.seconds,
      bad: (rtt ?? 0) >= kPoorRttMs || (loss ?? 0) >= kPoorSendLossShare,
      clear:
          (rtt ?? 0) < kRecoveredRttMs && (loss ?? 0) < kRecoveredSendLossShare,
    );
    _publish();
  }

  /// Holds the verdict until [endRound], so a half-read call is not judged.
  void beginRound() => _inRound = true;

  void endRound() {
    _inRound = false;
    _dropStale();
    _publish();
    _tick();
  }

  /// A stream that stopped giving numbers must not hold its last verdict.
  void _dropStale() {
    final now = _clock();
    for (final s in [..._remote.values, if (_local case final l?) l]) {
      final at = s.readAt;
      if (!s.gated || s.recent.isEmpty || at == null) continue;
      if (now.difference(at) >= kStaleAfter) s.forget('no fresh stats');
    }
  }

  /// Told each time the sampling timer fires; a late one is remembered a while.
  void noteTimer(Duration interval) {
    final now = _clock();
    final before = _tickedAt;
    _tickedAt = now;
    if (before == null) return;
    final over = now.difference(before) - interval;
    if (over < kTimerLateBy) return;
    _lateAt = now;
    _lateBy = over;
  }

  /// Sampling stopped, for a reconnect or the end: nothing read before it is
  /// compared with what comes after.
  void pause() {
    _tickedAt = null;
    _lateAt = null;
    for (final s in [..._remote.values, if (_local case final l?) l]) {
      s.forget('reconnecting');
    }
    _publish();
  }

  /// Forgets what a stream last read, so a gap (muted, resubscribed) is not
  /// counted as concealment when it comes back. A stream with no audio has no
  /// connection to flag, so its hint goes too.
  void skip(String id) {
    final stream = _remote[id];
    if (stream == null) return;
    stream.forget('muted or no stats yet');
    _publish();
  }

  /// Our microphone is not being sent, so nothing says how it arrives.
  void skipLocal() {
    _local?.forget('not sending');
    _publish();
  }

  /// Drops people no longer in the call from the hint, keeping their history.
  void retain(Set<String> ids) {
    for (final entry in _remote.entries) {
      if (ids.contains(entry.key)) continue;
      final stream = entry.value;
      if (stream.present) stream.wentMissing = true;
      stream
        ..present = false
        ..forget('not subscribed');
    }
    _publish();
  }

  /// Each person's last minute so far, for a screen that shows it live.
  List<NamedWindow> recentWindows() => _windows();

  /// The once-a-minute line, or null when none is due or there is nothing to say.
  String? takeMinuteLine() {
    final now = _clock();
    final last = _lastLogAt ??= now;
    if (now.difference(last) < kHealthLogEvery) return null;
    _lastLogAt = now;
    final line = minuteLine(
      _windows(),
      quiet: _quiet(),
      causes: _minuteCauses.values.toList(),
    );
    _minuteCauses.clear();
    for (final s in _remote.values) {
      s.wentMissing = false;
    }
    return line;
  }

  /// Whether the last minute belongs in the debug log: someone reached a
  /// recovered threshold, so a quiet, healthy minute is left out of it.
  bool minuteIsNotable() =>
      _minuteCauses.isNotEmpty ||
      _windows().any((w) {
        final win = w.window;
        final slow = (win.rttMs ?? 0) >= kRecoveredRttMs;
        if (w.local) {
          return slow || (win.lossShare ?? 0) >= kRecoveredSendLossShare;
        }
        return slow ||
            (win.concealShare ?? 0) >= kRecoveredConcealmentShare ||
            (win.bufferMs ?? 0) >= kRecoveredJitterBufferMs;
      });

  /// Ends the call: the summary lines for the log, and the summary kept for
  /// the Troubleshooting page. Empty when nothing was sampled.
  List<String> finish() {
    // An episode still open when the call ends is a blip of this call, not the next.
    reconnect.ended('call ended');
    final blips = reconnect.stats;
    if (!hasData) {
      reset();
      return [if (blips.line case final line?) line];
    }
    final summary = CallHealthSummary.of(
      endedAt: _clock(),
      remote: _historiesByLabel(),
      local: _local?.history,
      reconnects: blips,
    );
    // Sitting alone must not erase the numbers of the call before.
    if (summary.peers.isNotEmpty || lastCall.value == null) {
      lastCall.value = summary;
    }
    reset();
    return summaryLines(summary);
  }

  /// Each person's history under their name, or name and id when two share one.
  Map<String, List<HealthInterval>> _historiesByLabel() {
    final withData = _remote.entries.where((e) => e.value.history.isNotEmpty);
    final names = <String, int>{};
    for (final e in withData) {
      names.update(e.value.name, (n) => n + 1, ifAbsent: () => 1);
    }
    return {
      for (final e in withData)
        names[e.value.name]! > 1 ? '${e.value.name} (${e.key})' : e.value.name:
            e.value.history,
    };
  }

  void reset() {
    reconnect.resetStats();
    _remote.clear();
    _local = null;
    _tickedAt = null;
    _lateAt = null;
    _inRound = false;
    _minuteCauses.clear();
    _lastLogAt = null;
    _localPing = null;
    _remotePing = null;
    _clearLink();
    signalUrl = null;
    pings.clear();
    _publishPing();
    _publish();
    _tick();
  }

  void _tick() {
    if (!_disposed) sampled.value++;
  }

  /// Publishes a reading of the call's legs; a sample landing after dispose is dropped.
  void noteLink(CallLink next) {
    if (!_disposed) link.value = next;
  }

  // A teardown after dispose still stops sampling, which clears the reading.
  void _clearLink() {
    if (!_disposed) link.value = null;
  }

  void dispose() {
    _disposed = true;
    reconnect.dispose();
    poorConnections.dispose();
    cause.dispose();
    pingMs.dispose();
    link.dispose();
    lastCall.dispose();
    sampled.dispose();
  }

  List<NamedWindow> _windows() => [
        for (final s in _remote.values)
          if (s.present && !s.window.isEmpty) NamedWindow(s.name, s.window),
        if (_local case final l? when !l.window.isEmpty)
          NamedWindow('you', l.window, local: true),
      ];

  List<QuietPerson> _quiet() => [
        for (final s in _remote.values)
          if (s.present && s.window.isEmpty && s.quietReason != null)
            QuietPerson(s.name, s.quietReason!)
          else if (!s.present && s.wentMissing)
            QuietPerson(s.name, 'no audio track'),
      ];

  void _publish() {
    if (_inRound || _disposed) return;
    final late = _lateAt;
    final timersLate =
        late != null && _clock().difference(late) <= kRecentLossSpan;
    final voices = [
      for (final e in _remote.entries)
        if (e.value.present && e.value.gated && !e.value.recent.isEmpty)
          VoiceEvidence(
            id: e.key,
            poorSince: e.value.gate.poor ? e.value.poorSince : null,
            stumbling: e.value.gate.stumbling,
            gapsOnly: gapsWithoutLoss(
              e.value.recent,
              poorBufferMs: kPoorJitterBufferMs,
            ),
            lossy: (e.value.recent.lossShare ?? 0) >= kArrivalFaultShare,
            held: e.value.held,
          ),
    ];
    final verdict = judgeCall(
      voices: voices,
      ownPoor: _local?.gate.poor ?? false,
      timersLate: timersLate,
    );
    final said = verdict.cause;
    _hold(said);
    if (said != null) {
      _minuteCauses[said] = _causeNote(said, voices, timersLate);
    }
    if (!setEquals(verdict.marked, poorConnections.value)) {
      poorConnections.value = verdict.marked;
    }
    cause.value = said;
  }

  /// Keeps [said] with every poor voice until it recovers, so the words do not
  /// change with each read. One long found to be theirs stays theirs when a
  /// shared trouble comes and goes.
  void _hold(ConnectionCause? said) {
    if (said == null || said == ConnectionCause.unclear) return;
    for (final s in _remote.values) {
      final since = s.poorSince;
      if (!s.gate.poor || since == null) continue;
      final settled = s.held == ConnectionCause.person &&
          _clock().difference(since) > kBadTogether;
      if (!settled) s.held = said;
    }
  }

  /// The verdict and the numbers it rests on, for the minute line.
  String _causeNote(
    ConnectionCause said,
    List<VoiceEvidence> voices,
    bool timersLate,
  ) {
    String pct(double? v) =>
        v == null ? 'none' : '${(v * 100).toStringAsFixed(1)}%';
    final bad = voices.where((v) => v.poorSince != null).toList();
    final each = [
      for (final v in bad)
        if (_remote[v.id] case final s?)
          '${s.name} loss=${pct(s.recent.lossShare)} '
              'conceal=${pct(s.recent.concealShare)} '
              'late=${s.recent.discardedPackets?.round() ?? 0} '
              'jitter=${s.recent.jitterMs?.round() ?? 0}ms',
    ];
    final own = _local?.recent;
    return 'cause=${said.name} (${bad.length} of ${voices.length} bad; '
        'own rtt=${own?.rttMs?.round() ?? 0}ms '
        'loss=${pct(own?.lossShare)}; '
        'timer late=${timersLate ? _lateBy.inMilliseconds : 0}ms'
        '${each.isEmpty ? '' : '; ${each.join(', ')}'})';
  }

  void _gate(
    _Stream stream,
    double seconds, {
    required bool bad,
    required bool clear,
  }) {
    if (!stream.gate.update(seconds: seconds, bad: bad, clear: clear)) return;
    stream
      ..poorSince = stream.gate.poor ? _clock() : null
      ..held = null;
  }

  /// Drops the reading while sampling is paused, so a reconnecting call does
  /// not show a stale number.
  void clearPing() {
    _localPing = null;
    _remotePing = null;
    _clearLink();
    _publishPing();
  }

  void _publishPing() {
    final ping = _localPing ?? _remotePing;
    pings.noteOwn(ping);
    final rounded = ping?.round();
    if (rounded != pingMs.value) pingMs.value = rounded;
  }
}
