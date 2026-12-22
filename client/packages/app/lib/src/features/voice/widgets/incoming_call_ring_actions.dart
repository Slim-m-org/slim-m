// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What answering or dismissing a ring does, shared by both width surfaces.
library;

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/call_audio_ask.dart';
import '../providers/dm_call_ring_controller.dart';
import 'overlay_escape.dart';

void acceptRing(WidgetRef ref, IncomingDmCallRing ring) =>
    unawaited(ref.read(dmCallRingControllerProvider.notifier).accept(ring));

void declineRing(WidgetRef ref, IncomingDmCallRing ring) =>
    unawaited(ref.read(dmCallRingControllerProvider.notifier).decline(ring));

/// Escape declines rather than merely dismissing to a lesser state: the ring
/// keeps going on the caller's own side either way (`dm_call_ring_controller.dart`'s
/// own doc), so silently hiding this without telling the caller would leave
/// them waiting on an answer that already happened.
class RingShortcuts extends ConsumerWidget {
  const RingShortcuts({super.key, required this.ring, required this.child});

  final IncomingDmCallRing ring;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) => OverlayEscape(
    // The consent prompt is drawn over the ring, so its Escape comes first.
    enabled: ref.watch(pendingCallAudioAskProvider) == null,
    onEscape: () => declineRing(ref, ring),
    child: child,
  );
}
