// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Follows the server's word that this account's call moved: a moderator's
/// move joins the destination and says who did it, and a call taken over by
/// another device of the account says so instead of a bare removal.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/live_events.dart';
import '../../../providers/providers.dart';
import '../../../providers/toasts.dart';
import '../../../routing/router.dart';
import '../../../routing/router_position.dart';
import '../../../routing/routes.dart';
import 'call_encryption.dart';
import 'voice_controller.dart';

class VoiceMoveFollower {
  VoiceMoveFollower(this._ref) {
    final sub = _ref.read(liveEventsProvider).listen(_onEvent);
    _ref.onDispose(() => unawaited(sub.cancel()));
  }

  final Ref _ref;

  void _onEvent(api.ServerEvent event) {
    if (event is api.MemberTimeoutChanged &&
        event.userId == _ref.read(sessionProvider).tokens?.userId) {
      final voice = _ref.read(voiceControllerProvider.notifier);
      voice.serverWord.noteTimeout(event.until);
    }
    if (event is api.VoiceRemoved &&
        event.reason == api.VoiceRemovalReason.otherDevice) {
      _ref
          .read(voiceControllerProvider.notifier)
          .serverWord
          .noteMovedAway(event.channelId);
    }
    if (event is api.VoiceRemoved &&
        event.reason == api.VoiceRemovalReason.afkTimeout) {
      _onAfkDisconnect(event.channelId);
    }
    if (event is! api.VoiceMoved) return;
    final controller = _ref.read(voiceControllerProvider.notifier);
    // Another device of this account may be the one in that call.
    if (_ref.read(voiceControllerProvider).channelId != event.fromChannelId) {
      return;
    }
    final word = controller.serverWord;
    if (word.heldElsewhere(event.fromChannelId) ||
        word.movedAway(event.fromChannelId)) {
      return;
    }
    _ref.read(callEncryptionProvider.notifier).movesTo(event.toChannelId);
    // Joined first, so the new call's page finds its call under way instead of asking to switch.
    unawaited(controller.joinMoved(event.toChannelId));
    // Whoever looks at something else stays there.
    final router = _ref.read(routerProvider);
    if (channelOnTop(router) == event.fromChannelId) {
      router.go(Routes.channel(event.toChannelId));
    }
    _ref
        .read(toastsProvider.notifier)
        .show('${event.movedByName} moved you to ${event.toChannelName}.');
  }

  /// The call ended for silence, so it must not rejoin itself; say why.
  void _onAfkDisconnect(String channelId) {
    final controller = _ref.read(voiceControllerProvider.notifier);
    if (_ref.read(voiceControllerProvider).channelId != channelId) return;
    controller.serverWord.noteMovedAway(channelId, because: _silentTooLong);
    _ref.read(toastsProvider.notifier).show(_silentTooLong);
  }

  static const _silentTooLong =
      'You were disconnected for being silent too long.';
}

/// Watched from the signed-in shell so it lives for the session.
final voiceMoveFollowerProvider = Provider<VoiceMoveFollower>(
  (ref) => VoiceMoveFollower(ref),
);
