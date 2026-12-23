// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A microphone on an SFU that decides who may publish, and a room that says so.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';

import 'session_fakes.dart';

class _LocalPerson extends Fake implements lk.LocalParticipant {}

class _Publication extends Fake implements lk.LocalTrackPublication {
  _Publication(this.source);

  @override
  final lk.TrackSource source;

  @override
  lk.LocalTrack? get track => null;
}

/// An [InstantRoom] whose SFU can grant and revoke Speak mid-call.
class GrantingRoom extends InstantRoom {
  GrantingRoom({super.camera, super.videos, super.sharing});

  void permit(bool canPublish) => emit(lk.ParticipantPermissionsUpdatedEvent(
        participant: _LocalPerson(),
        permissions: lk.ParticipantPermissions(canPublish: canPublish),
        oldPermissions: lk.ParticipantPermissions(canPublish: !canPublish),
      ));

  void emit(lk.RoomEvent event) => events.streamCtrl.add(event);

  /// livekit published [source] by itself, as after a full restart.
  void published(lk.TrackSource source) => emit(lk.LocalTrackPublishedEvent(
      participant: _LocalPerson(), publication: _Publication(source)));
}

/// Publishes only while [allowed]; asks run one after another, as livekit's publish queue does.
class SfuMic implements MicPort {
  bool allowed = true;
  bool published = false;
  bool muted = true;

  /// Publishes begun, whatever came of them.
  int publishes = 0;

  /// Holds the next publish until completed.
  Completer<void>? publishGate;

  /// Holds the next [discard] until completed.
  Completer<void>? discardGate;
  int strayStops = 0;
  final _lost = StreamController<void>.broadcast();
  Future<void> _queue = Future.value();

  /// The SFU dropped the track, as it does after a revoke.
  void unpublish() {
    if (!published) return;
    published = false;
    _lost.add(null);
  }

  @override
  bool get hasTrack => published;
  @override
  bool get open => published && !muted;

  @override
  Future<void> setEnabled(bool enabled, lk.AudioCaptureOptions? options) {
    final run = _queue.then((_) => _set(enabled));
    // The queue goes on after a failed ask, whose caller has the error.
    _queue = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  Future<void> _set(bool enabled) async {
    if (published) {
      muted = !enabled;
      return;
    }
    if (!enabled) return;
    publishes++;
    await publishGate?.future;
    if (!allowed) throw StateError('not allowed to publish');
    published = true;
    muted = false;
  }

  @override
  Future<void> discard() async {
    published = false;
    await discardGate?.future;
  }

  @override
  Future<void> restart(lk.AudioCaptureOptions options) async {}
  @override
  Future<void> release() async {}
  @override
  Future<void> reopenMuted(lk.AudioCaptureOptions options) async {}
  @override
  void adoptOptions(lk.AudioCaptureOptions options) {}
  @override
  Future<double?> senderLevelDb() async => null;
  @override
  Future<double?> capturedSeconds() async => null;
  @override
  Stream<void> get lost => _lost.stream;
  @override
  void onRoomEvent(lk.RoomEvent event) {}
  @override
  Future<void> stopUnpublished() async => strayStops++;
}
