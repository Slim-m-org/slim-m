// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One request for the rosters of channels that are asked about at the same moment, as after a wake.
/// A channel that polls on its own timer asks alone, as ever.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import '../../../semaphore.dart';

/// How many rosters of channels nobody has open are read one by one at a time, so a rail full of them leaves the page its share of the server.
const voiceRosterReadsAtOnce = 4;

final voiceRosterReadsProvider = Provider<VoiceRosterReads>((ref) {
  return VoiceRosterReads(ref.watch(apiProvider));
});

class VoiceRosterReads {
  VoiceRosterReads(this._client);

  final api.SlimmApi _client;

  /// For the channels that are read one by one.
  final turns = Semaphore(voiceRosterReadsAtOnce);

  final _waiting = <String, Completer<api.VoiceRoster?>>{};

  /// A server from before the shared read says so once.
  bool _isMissing = false;

  /// [channelId]'s roster out of one read shared with everyone asking now; null when the caller has to read it alone.
  Future<api.VoiceRoster?> together(String channelId) {
    if (_isMissing) return Future.value();
    // Run after whatever set several rows asking: one build, one wake or one going live.
    if (_waiting.isEmpty) scheduleMicrotask(() => unawaited(_send()));
    return _waiting.putIfAbsent(channelId, Completer.new).future;
  }

  Future<void> _send() async {
    final waiting = Map.of(_waiting);
    _waiting.clear();
    var rosters = const <String, api.VoiceRoster>{};
    try {
      // One channel alone is not worth asking about all of them.
      if (waiting.length > 1) rosters = await _client.voiceRosters();
    } on api.NotFoundException catch (error, stack) {
      _isMissing = true;
      api.AppLog.swallowed(
        api.LogTag.voice,
        'This server has no shared roster read; reading each channel alone',
        error,
        stack,
      );
    } on Object catch (error, stack) {
      // Each row then asks for itself and reports what it is told.
      api.AppLog.swallowed(
        api.LogTag.voice,
        'The shared roster read failed; reading each channel alone',
        error,
        stack,
      );
    }
    for (final MapEntry(key: channelId, value: ask) in waiting.entries) {
      ask.complete(rosters[channelId]);
    }
  }
}
