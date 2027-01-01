// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Calling a direct message's other person again along with a join.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'dm_call_ring_controller.dart';
import 'voice_roster.dart';

/// The ring of [channelId] that last ran its course unanswered, if any.
String? endedDmRing(WidgetRef ref, String channelId) {
  final end = ref.read(dmCallRingControllerProvider).lastOutgoingEnd;
  return end?.channelId == channelId ? end?.ringId : null;
}

/// Joins, and rings unless the other person is in the room, a ring is out, or one other than [spent] has run its course.
Future<void> joinAndRingDm(
  WidgetRef ref,
  String channelId,
  Future<void> Function() join, {
  required String spent,
}) async {
  // Read before the join, which forgets how the last ring ended.
  final ended = endedDmRing(ref, channelId);
  final rang =
      ref.read(dmCallRingControllerProvider).isCallingFrom(channelId) ||
      (ended != null && ended != spent);
  final joined = join();
  final roster = ref.read(currentVoiceRosterProvider(channelId)).valueOrNull;
  if (!rang && !(roster?.isNotEmpty ?? false)) {
    final ring = ref.read(dmCallRingControllerProvider.notifier);
    unawaited(ring.startOutgoingRing(channelId));
  }
  await joined;
}
