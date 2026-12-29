// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which voice channels this account asked to hear about, held for the session.
///
/// A view of the server's answer (`/voice-notifications/channels`), not a second source of
/// truth: a channel absent here is off. Every change round-trips through the API and rolls back
/// when it fails, so the menu never claims a choice the server did not take.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import '../../../providers/session_scope.dart';

class VoiceNotificationState {
  const VoiceNotificationState({this.byChannel = const {}});

  final Map<String, api.VoiceNotification> byChannel;

  /// [channelId]'s choice, off when none was made.
  api.VoiceNotification forChannel(String channelId) =>
      byChannel[channelId] ??
      api.VoiceNotification(
        channelId: channelId,
        joins: api.VoiceJoinMode.off,
        streams: false,
      );
}

class VoiceNotificationController extends Notifier<VoiceNotificationState> {
  /// Moves when what is held stops being anyone's here, so a late answer is dropped.
  var _generation = 0;
  final _editedChannels = <String>[];

  @override
  VoiceNotificationState build() {
    followSession(ref);
    _editedChannels.clear();
    ref.onDispose(() => _generation++);
    unawaited(Future.microtask(refresh));
    return const VoiceNotificationState();
  }

  Future<void> refresh() async {
    final editsAtStart = _editedChannels.length;
    final generation = _generation;
    try {
      final choices = await ref.read(apiProvider).listVoiceNotifications();
      if (generation != _generation) return;
      // A channel edited while this was in flight keeps the edit; every other one takes the server's answer.
      final edited = _editedChannels.skip(editsAtStart).toSet();
      state = VoiceNotificationState(
        byChannel: {
          for (final c in choices)
            if (!edited.contains(c.channelId)) c.channelId: c,
          for (final id in edited)
            if (state.byChannel[id] case final mine?) id: mine,
        },
      );
    } catch (error, stack) {
      api.reportFailure(
        api.LogTag.ui,
        'refresh voice notification settings',
        error,
        stack,
      );
    }
  }

  Future<void> setJoins(String channelId, api.VoiceJoinMode joins) =>
      _set(channelId, joins: joins);

  Future<void> setStreams(String channelId, {required bool streams}) =>
      _set(channelId, streams: streams);

  Future<void> _set(
    String channelId, {
    api.VoiceJoinMode? joins,
    bool? streams,
  }) async {
    _editedChannels.add(channelId);
    final generation = _generation;
    final before = state.byChannel[channelId];
    final current = state.forChannel(channelId);
    final next = api.VoiceNotification(
      channelId: channelId,
      joins: joins ?? current.joins,
      streams: streams ?? current.streams,
    );
    final after = {...state.byChannel};
    if (next.joins == api.VoiceJoinMode.off && !next.streams) {
      after.remove(channelId);
    } else {
      after[channelId] = next;
    }
    state = VoiceNotificationState(byChannel: after);
    try {
      await _send(next, joins: joins, streams: streams);
    } catch (_) {
      if (generation == _generation) {
        _rollBack(channelId, from: after[channelId], to: before);
      }
      rethrow;
    }
  }

  /// Sends what was pressed, so another device's other choice stays.
  Future<void> _send(
    api.VoiceNotification next, {
    api.VoiceJoinMode? joins,
    bool? streams,
  }) async {
    final client = ref.read(apiProvider);
    try {
      await client.setVoiceNotification(
        next.channelId,
        joins: joins,
        streams: streams,
      );
    } on api.BadRequestException {
      // An older server takes the choice only whole.
      await client.setVoiceNotification(
        next.channelId,
        joins: next.joins,
        streams: next.streams,
      );
    }
  }

  void _rollBack(
    String channelId, {
    required api.VoiceNotification? from,
    required api.VoiceNotification? to,
  }) {
    if (state.byChannel[channelId] != from) return;
    final restored = {...state.byChannel};
    if (to == null) {
      restored.remove(channelId);
    } else {
      restored[channelId] = to;
    }
    state = VoiceNotificationState(byChannel: restored);
  }
}

/// Session-long, like the channel overrides it sits beside.
final voiceNotificationProvider =
    NotifierProvider<VoiceNotificationController, VoiceNotificationState>(
      VoiceNotificationController.new,
    );
