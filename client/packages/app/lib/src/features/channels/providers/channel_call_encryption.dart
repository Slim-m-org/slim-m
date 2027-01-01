// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The encrypted calls switch of a channel, asked of the server when its settings open.
library;

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../../../providers/providers.dart';
import '../../settings/providers/space_settings.dart';

@immutable
class ChannelCallEncryption {
  const ChannelCallEncryption({
    required this.isOn,
    required this.isForbidden,
    required this.isRunning,
  });

  final bool isOn;

  /// The Space allows no encrypted calls, so the switch can only be turned off.
  final bool isForbidden;

  /// A call runs now, which keeps what it began with.
  final bool isRunning;
}

/// Null where the server has no encrypted voice channels, so nothing about them shows.
final channelCallEncryptionProvider = FutureProvider.autoDispose
    .family<ChannelCallEncryption?, String>((ref, channelId) async {
      final api = ref.watch(apiProvider);
      final space =
          ref.watch(myPermissionsProvider).hasPermission(Perm.manageServer)
          ? ref.watch(spaceEncryptedCallsProvider.future)
          : null;
      final CallEncryption call;
      try {
        call = await api.callEncryption(channelId);
      } on NotConfiguredException {
        return null;
      } on ForbiddenException {
        return null;
      } on NotFoundException {
        return null;
      }
      final known = await space;
      if (space != null && known?.available != EncryptedCallsAvailable.all) {
        return null;
      }
      final channel = (await api.listChannels())
          .where((channel) => channel.id == channelId)
          .firstOrNull;
      if (channel == null) return null;
      final because = call.mode.normalBecause;
      final isOn = channel.callEncrypted;
      // Switched on and still normal by the channel's own word: only direct calls are encrypted here.
      if (isOn && !call.isRunning && because == NormalCallReason.channel) {
        return null;
      }
      return ChannelCallEncryption(
        isOn: isOn,
        isForbidden: known == null
            ? because == NormalCallReason.space
            : !known.isAllowed,
        isRunning: call.isRunning,
      );
    });

/// What a new channel's calls begin as: null where nobody can choose, or this account cannot learn it.
final newChannelCallEncryptionProvider = FutureProvider.autoDispose<bool?>((
  ref,
) async {
  if (!ref.watch(myPermissionsProvider).hasPermission(Perm.manageServer)) {
    return null;
  }
  final calls = await ref.watch(spaceEncryptedCallsProvider.future);
  if (calls == null ||
      !calls.isAllowed ||
      calls.available != EncryptedCallsAvailable.all) {
    return null;
  }
  final settings = await ref.watch(spaceSettingsProvider.future);
  return settings.callTranscription != CallTranscriptionMode.always;
});
