// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How the call's audio is doing, for the call tiles and the Troubleshooting page.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller.dart';

/// Mirrors a [ValueListenable] as provider state.
class ListenableState<T> extends StateNotifier<T> {
  ListenableState(this._source) : super(_source.value) {
    _source.addListener(_sync);
  }

  final ValueListenable<T> _source;

  void _sync() => state = _source.value;

  @override
  void dispose() {
    _source.removeListener(_sync);
    super.dispose();
  }
}

/// Whose trouble breaking-up audio is; null while all is well.
final connectionCauseProvider =
    StateNotifierProvider.autoDispose<
      ListenableState<ConnectionCause?>,
      ConnectionCause?
    >(
      (ref) => ListenableState(
        ref.watch(voiceControllerProvider.notifier).health.cause,
      ),
    );

/// Whether the marks blame nobody, because the cause cannot be told.
final connectionUnclearProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(connectionCauseProvider) == ConnectionCause.unclear,
);

/// People whose tile is marked: their own trouble, or a cause that cannot be told.
final poorConnectionsProvider =
    StateNotifierProvider<ListenableState<Set<String>>, Set<String>>(
      (ref) => ListenableState(
        ref.watch(voiceControllerProvider.notifier).health.poorConnections,
      ),
    );

/// Moves once per reading; see [VoiceHealth.sampled].
final _sampledProvider =
    StateNotifierProvider.autoDispose<ListenableState<int>, int>(
      (ref) => ListenableState(
        ref.watch(voiceControllerProvider.notifier).health.sampled,
      ),
    );

/// What an open connection card says about one person; nothing else watches it.
final connectionReadingProvider = Provider.autoDispose
    .family<ConnectionReading, String>((ref, identity) {
      ref.watch(_sampledProvider);
      return ref
          .watch(voiceControllerProvider.notifier)
          .health
          .readingFor(identity);
    });

/// Whether the call's media path is being rebuilt, as opposed to only its signalling.
final voiceRestartingProvider =
    StateNotifierProvider<ListenableState<bool>, bool>(
      (ref) => ListenableState(
        ref.watch(voiceControllerProvider.notifier).health.reconnect.restarting,
      ),
    );

/// The call's media and signalling legs; null outside a call.
final voiceLinkProvider =
    StateNotifierProvider<ListenableState<CallLink?>, CallLink?>(
      (ref) => ListenableState(
        ref.watch(voiceControllerProvider.notifier).health.link,
      ),
    );

/// The last finished call's numbers, or null before any call has ended.
final lastCallHealthProvider =
    StateNotifierProvider<
      ListenableState<CallHealthSummary?>,
      CallHealthSummary?
    >(
      (ref) => ListenableState(
        ref.watch(voiceControllerProvider.notifier).health.lastCall,
      ),
    );
